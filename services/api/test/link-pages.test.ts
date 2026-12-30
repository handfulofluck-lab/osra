import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authRoutes } from "../src/routes/auth.js";
import { inviteRoutes } from "../src/routes/invites.js";
import { linkPageRoutes } from "../src/routes/linkPages.js";
import { DANGER, PRIMARY } from "../src/lib/htmlPage.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { verifyTotpFresh } from "../src/lib/mfaVerify.js";
import { AUTH_RATE_LIMIT, registerRateLimits, trustProxyFromEnv } from "../src/lib/rateLimits.js";
import { getRedis } from "../src/redis.js";
import { FakeRateLimitRedis, MockRedis, authHeader, buildApp, evalSessionVersionScript, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("argon2", () => ({
  default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$new-hash") },
}));
vi.mock("../src/lib/mfaVerify.js", () => ({ verifyTotpFresh: vi.fn(async () => false) }));

/**
 * #789: the pages the mailed links open. The state changes themselves are tested where they live
 * (auth.test.ts, mfa-reset.test.ts, invites.test.ts); these rows test the page around each one.
 *
 * Each test names its mutant: the one-line change to the production code that makes it fail.
 */

const PARENT = {
  id: "parent-1", familyId: "fam-own", email: "invitee@example.com", displayName: "Invitee",
  role: "owner", permissions: [] as string[], passwordHash: "argon2$hash", mfaEnabled: false, mfaSecret: null as string | null, sessionVersion: 3,
  emailVerifiedAt: new Date(0) as Date | null,
};
const PASSWORD = "CorrectHorseBatteryStaple!";
const NEW_PASSWORD = "NewCorrectHorse12!";
const INVITE_ID = "0b5c1f0e-7a54-4c1e-9d6b-3f2a1c9e8d77";

/** The mocked Redis backed by a Map, with the Lua GET+DEL consume the routes use. */
function wireRedis(): Map<string, string> {
  const redis = getRedis() as unknown as MockRedis;
  const store = new Map<string, string>();
  redis.get.mockImplementation(async (k: string) => store.get(k) ?? null);
  redis.set.mockImplementation(async (k: string, v: string, ...args: unknown[]) => {
    if (args.includes("NX") && store.has(k)) return null;
    store.set(k, String(v));
    return "OK";
  });
  redis.eval.mockImplementation(async (script: string, _n: number, key: string, floorArg?: string, allowCreateArg?: string) => {
    const sv = evalSessionVersionScript(redis, script, key, floorArg, allowCreateArg);
    if (sv !== undefined) return sv;
    const v = store.get(key) ?? null;
    store.delete(key);
    return v;
  });
  redis.del.mockImplementation(async (...ks: string[]) => ks.reduce((n, k) => n + (store.delete(k) ? 1 : 0), 0));
  redis.incrby.mockImplementation(async () => 1);
  redis.smembers.mockImplementation(async () => []);
  redis.sadd.mockImplementation(async () => 1);
  redis.srem.mockImplementation(async () => 1);
  redis.expire.mockImplementation(async () => 1);
  return store;
}

const sent: EmailMessage[] = [];
/** The real auth routes under /v1/auth and the pages at the root, as server.ts mounts them. */
const realApp = () =>
  buildApp(async (app) => {
    await app.register(authRoutes, { prefix: "/v1/auth" });
    await app.register(linkPageRoutes);
  }, "");

const form = (fields: Record<string, string>) => ({
  headers: { "content-type": "application/x-www-form-urlencoded" },
  payload: new URLSearchParams(fields).toString(),
});

/** No parent, family, invite or reset-request row was written. */
function expectNoWrites() {
  expect(prismaMock.parent.update).not.toHaveBeenCalled();
  expect(prismaMock.familyInvite.update).not.toHaveBeenCalled();
  expect(prismaMock.mfaResetRequest.update).not.toHaveBeenCalled();
  expect(prismaMock.mfaResetRequest.updateMany).not.toHaveBeenCalled();
}

function expectPageHeaders(res: { headers: Record<string, unknown> }) {
  expect(res.headers["content-type"]).toBe("text/html; charset=utf-8");
  expect(res.headers["cache-control"]).toBe("no-store");
  expect(res.headers["referrer-policy"]).toBe("no-referrer");
  expect(String(res.headers["content-security-policy"])).toContain("default-src 'none'");
  expect(String(res.headers["content-security-policy"])).toContain("frame-ancestors 'none'");
  // Ahmed's B2: never framed, said both ways. The one-button pages are what a clickjacking frame targets.
  expect(res.headers["x-frame-options"]).toBe("DENY");
}

let store: Map<string, string>;

type VerificationTokenRow = {
  tokenHash: string;
  parentId: string;
  expiresAt: Date;
  usedAt: Date | null;
};

let verificationTokens: VerificationTokenRow[];

function seedVerificationToken(rawToken: string, overrides: Partial<VerificationTokenRow> = {}) {
  verificationTokens.push({
    tokenHash: createHash("sha256").update(rawToken).digest("hex"),
    parentId: PARENT.id,
    expiresAt: new Date(Date.now() + 60_000),
    usedAt: null,
    ...overrides,
  });
}

beforeEach(() => {
  resetPrismaMock();
  verificationTokens = [];
  prismaMock.emailVerificationToken.findUnique.mockImplementation(async ({ where }: { where: { tokenHash: string } }) => {
    const row = verificationTokens.find((candidate) => candidate.tokenHash === where.tokenHash);
    return row ? { ...row } : null;
  });
  prismaMock.emailVerificationToken.updateMany.mockImplementation(async ({ where, data }: {
    where: { tokenHash: string; usedAt: null; expiresAt: { gt: Date } };
    data: { usedAt: Date };
  }) => {
    const matching = verificationTokens.filter((row) =>
      row.tokenHash === where.tokenHash && row.usedAt === null && row.expiresAt > where.expiresAt.gt,
    );
    for (const row of matching) row.usedAt = data.usedAt;
    return { count: matching.length };
  });
  sent.length = 0;
  setEmailSender({ name: "capture", send: async (m) => (sent.push(m), { ok: true as const }) });
  store = wireRedis();
  vi.mocked(argon2.verify).mockResolvedValue(true);
  vi.mocked(verifyTotpFresh).mockResolvedValue(false);
  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) =>
    (where.id !== undefined ? where.id === PARENT.id : where.email === PARENT.email) ? { ...PARENT } : null,
  );
  prismaMock.parent.update.mockResolvedValue({ ...PARENT });
});

afterEach(() => setEmailSender(null));

async function mailedResetToken(app: FastifyInstance): Promise<string> {
  const res = await app.inject({ method: "POST", url: "/v1/auth/reset/request", payload: { email: PARENT.email } });
  expect(res.statusCode).toBe(200);
  const match = sent.at(-1)!.text.match(/(\/reset\?token=)([^\s"'<]+)/);
  expect(match).toBeTruthy();
  return decodeURIComponent(match![2]);
}

describe("email verification page", () => {
  it("V1 GET only renders the explicit form; POST verifies once and replay gets the dead-link page", async () => {
    // Mutants: consume on GET, answer success without consuming, or allow the replay to verify again.
    const rawToken = "a".repeat(64);
    seedVerificationToken(rawToken);
    const app = await realApp();

    const get = await app.inject({ method: "GET", url: `/verify-email?token=${rawToken}` });
    expect(get.statusCode).toBe(200);
    expectPageHeaders(get);
    expect(get.body).toContain('<form method="post" action="/verify-email">');
    expect(get.body).toContain(`name="token" value="${rawToken}"`);
    expect(get.body).toContain("تأكيد بريدك الإلكتروني");
    expect(verificationTokens[0].usedAt).toBeNull();
    expect(prismaMock.emailVerificationToken.updateMany).not.toHaveBeenCalled();
    expectNoWrites();

    const post = await app.inject({ method: "POST", url: "/verify-email", ...form({ token: rawToken }) });
    expect(post.statusCode).toBe(200);
    expectPageHeaders(post);
    expect(post.body).toContain("Email confirmed");
    expect(verificationTokens[0].usedAt).toBeInstanceOf(Date);
    expect(prismaMock.parent.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.parent.update).toHaveBeenCalledWith({
      where: { id: PARENT.id },
      data: { emailVerifiedAt: expect.any(Date) },
    });

    const replay = await app.inject({ method: "POST", url: "/verify-email", ...form({ token: rawToken }) });
    expect(replay.statusCode).toBe(404);
    expect(replay.body).toContain("expired or was already used");
    expect(prismaMock.parent.update).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("V2 malformed, unknown, expired, retired and spent links render one public result and never write", async () => {
    // Mutants: differentiate a dead-token branch, echo its input, or spend/write while rendering it.
    const expired = "b".repeat(64);
    const retired = "c".repeat(64);
    const spent = "d".repeat(64);
    seedVerificationToken(expired, { expiresAt: new Date(Date.now() - 1) });
    seedVerificationToken(retired, { usedAt: new Date(Date.now() - 2_000) });
    seedVerificationToken(spent, { usedAt: new Date(Date.now() - 1_000) });
    const app = await realApp();
    const bodies = new Set<string>();
    const usedAtBefore = verificationTokens.map((row) => row.usedAt);

    for (const token of ['"><script>alert(1)</script>', "0".repeat(64), expired, retired, spent]) {
      const get = await app.inject({ method: "GET", url: `/verify-email?token=${encodeURIComponent(token)}` });
      expect(get.statusCode).toBe(404);
      expectPageHeaders(get);
      expect(get.body).not.toContain("<script");
      bodies.add(get.body);

      const post = await app.inject({ method: "POST", url: "/verify-email", ...form({ token }) });
      expect(post.statusCode).toBe(404);
      expectPageHeaders(post);
      expect(post.body).not.toContain("<script");
      bodies.add(post.body);
    }
    expect(bodies.size).toBe(1);
    expect([...bodies][0]).toContain("expired or was already used");
    expect(verificationTokens.map((row) => row.usedAt)).toEqual(usedAtBefore);
    expectNoWrites();
    await app.close();
  });
});

describe("password reset page", () => {
  it("L1 the mailed link opens a form that posts to /reset, and opening it spends nothing", async () => {
    // Mutant: make GET /reset call /v1/auth/reset/confirm, or drop the route.
    const app = await realApp();
    const token = await mailedResetToken(app);
    const before = new Map(store);
    const res = await app.inject({ method: "GET", url: `/reset?token=${encodeURIComponent(token)}` });
    expect(res.statusCode).toBe(200);
    expectPageHeaders(res);
    expect(res.body).toContain('<form method="post" action="/reset">');
    expect(res.body).toContain(`name="token" value="${token}"`);
    expect(res.body).toContain("اختيار كلمة مرور جديدة");
    expect(res.body).not.toContain("<script");
    expect(new Map(store)).toEqual(before);
    expectNoWrites();
  });

  it("L2 the form changes the password once; the same link then shows the expired page", async () => {
    // Mutant: answer the done page without calling the confirm route.
    const app = await realApp();
    const token = await mailedResetToken(app);
    const ok = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    expect(ok.statusCode).toBe(200);
    expect(ok.body).toContain("Password changed");
    expect(prismaMock.parent.update).toHaveBeenCalledWith({ where: { id: PARENT.id }, data: { passwordHash: "argon2$new-hash", lastSecurityChangeAt: expect.any(Date) } });
    const again = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    expect(again.statusCode).toBe(404);
    expect(again.body).toContain("expired or was already used");
  });

  it("L3 two different passwords, or a short one, show the form again and do not spend the link", async () => {
    // Mutant: drop the `password !== passwordRepeat` check (the first password would be set). A short
    // password is refused twice (here and by the JSON route), so no single mutant shows it.
    const app = await realApp();
    const token = await mailedResetToken(app);
    const mismatch = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: `${NEW_PASSWORD}x` }) });
    expect(mismatch.statusCode).toBe(400);
    expect(mismatch.body).toContain("The two passwords are not the same.");
    expect(mismatch.body).toContain(`name="token" value="${token}"`);
    const short = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: "short", passwordRepeat: "short" }) });
    expect(short.statusCode).toBe(400);
    expect(short.body).toContain("at least 12 characters");
    expectNoWrites();
    const ok = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    expect(ok.statusCode).toBe(200);
  });

  it("L4 a failure on our side shows the form again with the link still usable (#162 retry contract)", async () => {
    // Mutant: map a 5xx from the confirm route to the expired page.
    const app = await realApp();
    const token = await mailedResetToken(app);
    prismaMock.parent.update.mockRejectedValueOnce(new Error("connection reset"));
    const failed = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    expect(failed.statusCode).toBe(503);
    expect(failed.body).toContain("Something went wrong on our side");
    expect(failed.body).toContain(`name="token" value="${token}"`);
    const retry = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    expect(retry.statusCode).toBe(200);
  });

  it("L5 a malformed token, a token of another purpose and a forged one all get the same page, and none is echoed", async () => {
    // Mutant: drop the purpose comparison in `signedFor`, or render the token without the pattern check.
    const app = await realApp();
    const session = app.jwt.sign({ sub: PARENT.id, familyId: PARENT.familyId, role: "parent" });
    const forged = Fastify().register(fastifyJwt, { secret: "another-secret" });
    await forged.ready();
    const other = (forged as unknown as FastifyInstance).jwt.sign({ sub: PARENT.id, purpose: "password_reset", jti: "j1" });
    const bodies = new Set<string>();
    for (const token of ['"><script>alert(1)</script>', "", session, other]) {
      const res = await app.inject({ method: "GET", url: `/reset?token=${encodeURIComponent(token)}` });
      expect(res.statusCode).toBe(404);
      expect(res.body).not.toContain("<script");
      expect(res.body).not.toContain('<form');
      bodies.add(res.body);
      const post = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
      expect(post.statusCode).toBe(404);
    }
    expect(bodies.size).toBe(1);
    expectNoWrites();
  });
});

describe("MFA reset pages (ADR-0031)", () => {
  const REQUEST = { id: "req-1", parentId: PARENT.id, familyId: PARENT.familyId, state: "requested" };

  function seedConfirm(app: FastifyInstance): string {
    store.set("mfa:reset:confirm:jti-1", `${REQUEST.id}|${PARENT.id}`);
    return app.jwt.sign({ sub: PARENT.id, purpose: "mfa_reset_confirm", jti: "jti-1" }, { expiresIn: "30m" });
  }

  it("L6 GET /mfa/reset/confirm shows one button and changes no state; the button then confirms", async () => {
    // Mutant: confirm on GET (a mail scanner following the link would pass the mailbox step).
    const app = await realApp();
    const token = seedConfirm(app);
    const state = { ...REQUEST };
    prismaMock.mfaResetRequest.findUnique.mockImplementation(async () => ({ ...state }));
    prismaMock.mfaResetRequest.updateMany.mockImplementation(async ({ data }: { data: { state: string } }) => {
      state.state = data.state;
      return { count: 1 };
    });
    prismaMock.device.findMany.mockResolvedValue([]);

    const get = await app.inject({ method: "GET", url: `/mfa/reset/confirm?token=${encodeURIComponent(token)}` });
    expect(get.statusCode).toBe(200);
    expectPageHeaders(get);
    expect(get.body).toContain('<form method="post" action="/mfa/reset/confirm">');
    expect(store.has("mfa:reset:confirm:jti-1")).toBe(true);
    expect(state.state).toBe("requested");
    expectNoWrites();

    const post = await app.inject({ method: "POST", url: "/mfa/reset/confirm", ...form({ token }) });
    expect(post.statusCode).toBe(200);
    expect(post.body).toContain("Another parent in your family must now approve");
    expect(state.state).toBe("mailbox_confirmed");
    expect(store.has("mfa:reset:confirm:jti-1")).toBe(false);

    const again = await app.inject({ method: "POST", url: "/mfa/reset/confirm", ...form({ token }) });
    expect(again.statusCode).toBe(404);
    expect(again.body).toContain("expired or was already used");
  });

  it("L7 GET /mfa/reset/cancel changes no state; the button cancels, and only a cancelled request is called cancelled", async () => {
    // Mutants: cancel on GET; report "cancelled" for any 200 (a completed reset would read as stopped).
    const app = await realApp();
    const token = app.jwt.sign({ sub: PARENT.id, purpose: "mfa_reset_cancel", requestId: REQUEST.id }, { expiresIn: "7d" });
    const state = { ...REQUEST };
    prismaMock.mfaResetRequest.findUnique.mockImplementation(async () => ({ ...state }));
    prismaMock.mfaResetRequest.updateMany.mockImplementation(async ({ data }: { data: { state: string } }) => {
      if (state.state === "completed") return { count: 0 };
      state.state = data.state;
      return { count: 1 };
    });

    const get = await app.inject({ method: "GET", url: `/mfa/reset/cancel?token=${encodeURIComponent(token)}` });
    expect(get.statusCode).toBe(200);
    expect(get.body).toContain('<form method="post" action="/mfa/reset/cancel">');
    expect(state.state).toBe("requested");
    expectNoWrites();
    // UI/UX Bureau (#804): cancelling is the safe action, so its button is the primary colour, not red.
    expect(get.body).toContain(`background:${PRIMARY}">Cancel the reset</button>`);
    expect(get.body).not.toContain(DANGER);

    const post = await app.inject({ method: "POST", url: "/mfa/reset/cancel", ...form({ token }) });
    expect(post.statusCode).toBe(200);
    expect(post.body).toContain("The reset was cancelled");
    expect(state.state).toBe("cancelled_by_link");

    state.state = "completed";
    const late = await app.inject({ method: "POST", url: "/mfa/reset/cancel", ...form({ token }) });
    expect(late.statusCode).toBe(200);
    expect(late.body).toContain("This request is already closed");
    expect(late.body).not.toContain("The reset was cancelled");
  });

  it("L8 a confirm token does not open the cancel page, nor the other way round", async () => {
    // Mutant: one shared purpose check for both pages.
    const app = await realApp();
    const confirm = seedConfirm(app);
    const cancel = app.jwt.sign({ sub: PARENT.id, purpose: "mfa_reset_cancel", requestId: REQUEST.id });
    expect((await app.inject({ method: "GET", url: `/mfa/reset/cancel?token=${confirm}` })).statusCode).toBe(404);
    expect((await app.inject({ method: "GET", url: `/mfa/reset/confirm?token=${cancel}` })).statusCode).toBe(404);
    expect((await app.inject({ method: "POST", url: "/mfa/reset/confirm", ...form({ token: cancel }) })).statusCode).toBe(404);
    expectNoWrites();
  });
});

/**
 * The pages in front of stand-in JSON routes, to pin how each answer is shown and which address the
 * inner call counts against. The stand-ins answer what the real routes answer (auth.ts).
 */
describe("how the pages read the JSON routes' answers", () => {
  type Answer = { status: number; body: Record<string, unknown> };
  async function stubApp(answer: Answer, seen: { ip?: string; payload?: unknown } = {}, trustProxy: ReturnType<typeof trustProxyFromEnv> = false) {
    const app = Fastify({ logger: false, trustProxy });
    await app.register(fastifyJwt, { secret: "test-secret" });
    for (const url of ["/v1/auth/reset/confirm", "/v1/auth/mfa/reset/confirm", "/v1/auth/mfa/reset/cancel"]) {
      app.post(url, async (req, reply) => {
        seen.ip = req.ip;
        seen.payload = req.body;
        return reply.code(answer.status).send(answer.body);
      });
    }
    await app.register(linkPageRoutes);
    await app.ready();
    return app;
  }
  const confirmToken = (app: FastifyInstance) => app.jwt.sign({ sub: "p", purpose: "mfa_reset_confirm", jti: "j" });

  it("L9 the confirm page tells a device witness from a parent witness", async () => {
    // Mutant: always show the "another parent" page.
    const app = await stubApp({ status: 200, body: { ok: true, witness: "device" } });
    const res = await app.inject({ method: "POST", url: "/mfa/reset/confirm", ...form({ token: confirmToken(app) }) });
    expect(res.statusCode).toBe(200);
    expect(res.body).toContain("A code is now shown on your child's phone");
  });

  it("L10 not-open, store-down, dispatch-failed and rate-limited each get their own page", async () => {
    // Mutant: collapse the branches into the expired page.
    const cases: Array<[Answer, number, string, boolean]> = [
      [{ status: 409, body: { error: "request_not_open" } }, 409, "no longer open", false],
      [{ status: 503, body: { error: "reset_unavailable" } }, 503, "Try again in a minute", true],
      [{ status: 503, body: { error: "witness_dispatch_failed" } }, 503, "start the reset again", false],
      [{ status: 429, body: { error: "rate_limited" } }, 429, "Too many attempts", true],
      [{ status: 401, body: { error: "invalid_or_expired_token" } }, 404, "expired or was already used", false],
    ];
    for (const [answer, status, text, keepsButton] of cases) {
      const app = await stubApp(answer);
      const res = await app.inject({ method: "POST", url: "/mfa/reset/confirm", ...form({ token: confirmToken(app) }) });
      expect(res.statusCode).toBe(status);
      expect(res.body).toContain(text);
      expect(res.body.includes("<form")).toBe(keepsButton);
    }
  });

  it("L11 the inner call carries the caller's address, with and without a trusted proxy", async () => {
    // Mutant: drop `remoteAddress: req.ip` from `call`: every web reset would then share 127.0.0.1's
    // auth bucket. Behind the ALB `req.ip` is already the forwarded address, so the same line covers both.
    const direct: { ip?: string } = {};
    const a = await stubApp({ status: 200, body: { ok: true, witness: "parent" } }, direct, false);
    await a.inject({ method: "POST", url: "/mfa/reset/confirm", remoteAddress: "203.0.113.7", ...form({ token: confirmToken(a) }) });
    expect(direct.ip).toBe("203.0.113.7");

    const proxied: { ip?: string } = {};
    const b = await stubApp({ status: 200, body: { ok: true, witness: "parent" } }, proxied, trustProxyFromEnv("1"));
    await b.inject({
      method: "POST",
      url: "/mfa/reset/confirm",
      remoteAddress: "10.0.0.5",
      headers: { "content-type": "application/x-www-form-urlencoded", "x-forwarded-for": "198.51.100.9" },
      payload: new URLSearchParams({ token: confirmToken(b) }).toString(),
    });
    expect(proxied.ip).toBe("198.51.100.9");
  });

  it("L12 the auth bucket counts a web reset against the person, so one address cannot lock the form for all", async () => {
    // Mutant: as L11. Twenty-one submits from one address: the 21st is refused there; another address still passes.
    const redis = new FakeRateLimitRedis();
    const app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    await registerRateLimits(app, redis as never);
    app.post("/v1/auth/reset/confirm", { config: { rateLimit: AUTH_RATE_LIMIT } }, async () => ({ ok: true }));
    await app.register(linkPageRoutes);
    await app.ready();
    const token = app.jwt.sign({ sub: "p", purpose: "password_reset", jti: "j" });
    const submit = (ip: string) =>
      app.inject({ method: "POST", url: "/reset", remoteAddress: ip, ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    for (let i = 0; i < AUTH_RATE_LIMIT.max; i++) expect((await submit("203.0.113.7")).statusCode).toBe(200);
    const blocked = await submit("203.0.113.7");
    expect(blocked.statusCode).toBe(429);
    expect(blocked.body).toContain("Too many attempts");
    expect((await submit("203.0.113.8")).statusCode).toBe(200);
  });

  it("L13 the rate-limited page says it in the parent app's own words, in English and Arabic", async () => {
    // Mutant: reword either language of COMMON.too_many / RESET_ERRORS.too_many away from the app's
    // `mfaTooManyAttempts` (Arabic Language Bureau: the same message reads the same everywhere).
    const arb = (lang: string) =>
      JSON.parse(readFileSync(fileURLToPath(new URL(`../../../apps/parent-app/lib/l10n/app_${lang}.arb`, import.meta.url)), "utf8")) as Record<string, string>;
    const en = arb("en").mfaTooManyAttempts;
    const ar = arb("ar").mfaTooManyAttempts;
    expect(ar).toBe("محاولات كثيرة جدًا. انتظر دقيقة ثم حاول مرة أخرى.");
    const app = await stubApp({ status: 429, body: { error: "rate_limited" } });
    const res = await app.inject({ method: "POST", url: "/mfa/reset/confirm", ...form({ token: confirmToken(app) }) });
    expect(res.statusCode).toBe(429);
    expect(res.body).toContain(en);
    expect(res.body).toContain(ar);
  });
});

describe("family invite page", () => {
  const TOKEN = { familyId: "fam-inviting", email: PARENT.email, role: "co-parent", permissions: ["alerts"] };
  const invite = { id: INVITE_ID, familyId: TOKEN.familyId, email: PARENT.email, role: "co-parent", permissions: ["alerts"], status: "pending" };
  /** What the mail carries: 256 random bits. Redis holds only its SHA-256, pointing at the invite. */
  const SECRET = "5e".repeat(32);
  const secretKey = (secret: string) => `invite:accept:${createHash("sha256").update(secret).digest("hex")}`;

  beforeEach(() => {
    store.set(`invite:${INVITE_ID}`, JSON.stringify(TOKEN));
    store.set(secretKey(SECRET), INVITE_ID);
    invite.status = "pending";
    prismaMock.familyInvite.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => (where.id === INVITE_ID ? { ...invite } : null));
    prismaMock.familyInvite.update.mockImplementation(async ({ data }: { data: { status: string } }) => {
      invite.status = data.status;
      return { ...invite };
    });
  });

  const app = () => buildApp(linkPageRoutes, "");
  const withMfa = () => prismaMock.parent.findUnique.mockResolvedValue({ ...PARENT, mfaEnabled: true, mfaSecret: "enc:secret" });
  const noAccount = () => prismaMock.parent.findUnique.mockResolvedValue(null);

  it("L13 the mailed secret opens the password form; opening it changes nothing and reads no account", async () => {
    // Mutants: accept on GET; look the account up on GET.
    const res = await (await app()).inject({ method: "GET", url: `/invite/accept?token=${SECRET}` });
    expect(res.statusCode).toBe(200);
    expectPageHeaders(res);
    expect(res.body).toContain('<form method="post" action="/invite/accept">');
    expect(res.body).toContain(`name="token" value="${SECRET}"`);
    expect(res.body).not.toContain(PARENT.email);
    expect(res.body).not.toContain(INVITE_ID);
    expect(prismaMock.parent.findUnique).not.toHaveBeenCalled();
    expect(invite.status).toBe("pending");
    expectNoWrites();
  });

  it("L14 the invite id, which the inviter can see, opens nothing (Ahmed's B1)", async () => {
    // Mutant: accept `invite.id` as the link's token, as the first version did.
    const a = await app();
    const get = await a.inject({ method: "GET", url: `/invite/accept?token=${INVITE_ID}` });
    expect(get.statusCode).toBe(404);
    expect(get.body).toContain("expired or was already used");
    expect(get.body).not.toContain("<form");
    const post = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: INVITE_ID, password: PASSWORD }) });
    expect(post.statusCode).toBe(404);
    expect(argon2.verify).not.toHaveBeenCalled();
    expectNoWrites();
  });

  it("L15 the right password moves the account into the inviting family and spends the invitation", async () => {
    // Mutant: skip `acceptInvite` and answer the done page.
    const a = await app();
    const res = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD, mfaCode: "" }) });
    expect(res.statusCode).toBe(200);
    expect(res.body).toContain("You have joined the family");
    expect(argon2.verify).toHaveBeenCalledWith(PARENT.passwordHash, PASSWORD);
    expect(prismaMock.parent.update).toHaveBeenCalledWith({
      where: { id: PARENT.id },
      data: { familyId: "fam-inviting", role: "co-parent", permissions: ["alerts"] },
    });
    // Every session minted in the previous family dies with the move (#117).
    expect(prismaMock.parent.update).toHaveBeenCalledWith({ where: { id: PARENT.id }, data: { sessionVersion: { increment: 1 } } });
    expect(invite.status).toBe("accepted");
    const again = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD }) });
    expect(again.statusCode).toBe(404);
    expect(again.body).toContain("expired or was already used");
  });

  it.each([
    ["a child", () => prismaMock.child.count.mockResolvedValue(1), "delete your own family first", "احذف عائلتك"],
    ["a paid plan", () => prismaMock.familyPurchase.findMany.mockResolvedValue([{ source: "app_store", status: "on_hold", expiresAt: null }]), "still has a paid plan", "باقة مدفوعة"],
  ])("L15c an owner whose own family has %s is told so, in both languages, and only after the right password", async (_name, arrange, en, ar) => {
    // Mutants: answer with the page for an ended invitation; show the reason before the password was checked.
    prismaMock.parent.findUnique.mockResolvedValue(PARENT);
    arrange();
    const a = await app();
    const post = (password: string) => a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password }) });
    vi.mocked(argon2.verify).mockResolvedValueOnce(false);
    const wrong = await post("wrong-password");
    expect(wrong.statusCode).toBe(401);
    expect(wrong.body).not.toContain(en);
    const res = await post(PASSWORD);
    expect(res.statusCode).toBe(409);
    expect(res.body).toContain(en);
    expect(res.body).toContain(ar);
    expect(res.body).toContain("Nothing was changed.");
    expect(invite.status).toBe("pending");
  });

  it("L15d an owner who opens an invitation to the family they own reads that they are in it, and nothing changes", async () => {
    // Mutants: give it the words for a family in use, or the heading "You have not joined the family".
    prismaMock.parent.findUnique.mockResolvedValue({ ...PARENT, role: "owner", familyId: TOKEN.familyId });
    const res = await (await app()).inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD }) });
    expect(res.statusCode).toBe(409);
    for (const words of ["You are already in this family", "أنت بالفعل في هذه العائلة", "Nothing was changed."]) expect(res.body).toContain(words);
    expect(res.body).not.toContain("not joined");
    expect(invite.status).toBe("pending");
  });

  it("L15e the page says before the button what happens to the family they are in now", async () => {
    const page = (await (await app()).inject({ method: "GET", url: `/invite/accept?token=${SECRET}` })).body;
    for (const words of ["you leave the family you are in now", "it is empty, we delete it", "وستغادر العائلة التي أنت فيها الآن"]) expect(page).toContain(words);
  });

  it("L15b the mailed secret together with the password confirms the address; the page or the secret alone doesn't", async () => {
    // Mutants: confirm on GET; confirm before the password is checked; refuse an unconfirmed address here.
    prismaMock.parent.findUnique.mockResolvedValue({ ...PARENT, emailVerifiedAt: null, emailVerificationRequiredAt: new Date(0) });
    const confirmed = () => [...prismaMock.parent.update.mock.calls, ...prismaMock.parent.updateMany.mock.calls]
      .filter(([arg]) => (arg as { data: Record<string, unknown> }).data.emailVerifiedAt instanceof Date).length;
    const a = await app();
    await a.inject({ method: "GET", url: `/invite/accept?token=${SECRET}` });
    vi.mocked(argon2.verify).mockResolvedValueOnce(false);
    expect((await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: "wrong-password" }) })).statusCode).toBe(401);
    expect(confirmed()).toBe(0);
    const res = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD, mfaCode: "" }) });
    expect(res.statusCode).toBe(200);
    expect(confirmed()).toBe(1);
    expect(invite.status).toBe("accepted");
    // The address is proven, then an open reset ends (#2510), then the parent moves. Mutant: any other order.
    const order = (mock: { mock: { calls: unknown[][]; invocationCallOrder: number[] } }, matches: (data: Record<string, unknown>) => boolean) =>
      mock.mock.invocationCallOrder[mock.mock.calls.findIndex(([arg]) => matches((arg as { data: Record<string, unknown> }).data))]!;
    const proven = order(prismaMock.parent.updateMany, (data) => data.emailVerifiedAt instanceof Date);
    const ended = order(prismaMock.mfaResetRequest.updateMany, (data) => data.cancelledReason === "joined_family");
    const moved = order(prismaMock.parent.update, (data) => data.familyId === "fam-inviting");
    expect(proven).toBeLessThan(ended);
    expect(ended).toBeLessThan(moved);
  });

  it("L16 holding the mail is not enough: a wrong password moves nobody and leaves the invitation usable", async () => {
    // Mutant: drop the `checkReauth` call.
    vi.mocked(argon2.verify).mockResolvedValue(false);
    const a = await app();
    const res = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: "wrong-password" }) });
    expect(res.statusCode).toBe(401);
    expect(res.body).toContain("is not right");
    expect(res.body).toContain(`name="token" value="${SECRET}"`);
    expect(invite.status).toBe("pending");
    expectNoWrites();
    const empty = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: "" }) });
    expect(empty.statusCode).toBe(400);
    expect(empty.body).toContain("Enter your password.");
    // The empty-password answer is given before any account is read, so it cannot depend on one.
    expect(prismaMock.parent.findUnique).toHaveBeenCalledTimes(1);
  });

  it("L17 an account with two-step verification must give its code too", async () => {
    // Mutant: pass `{ password }` to `checkReauth` and ignore MFA.
    withMfa();
    const a = await app();
    for (const mfaCode of ["", "000000", "12345", "abcdef"]) {
      const res = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD, mfaCode }) });
      expect(res.statusCode).toBe(401);
    }
    expectNoWrites();
    vi.mocked(verifyTotpFresh).mockResolvedValue(true);
    const ok = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD, mfaCode: "123 456" }) });
    expect(ok.statusCode).toBe(200);
    expect(verifyTotpFresh).toHaveBeenLastCalledWith(PARENT.id, "enc:secret", "123456");
    expect(invite.status).toBe("accepted");
  });

  it.each([["Arabic", "١٢٣ ٤٥٦"], ["Persian and Urdu", "۱۲۳۴۵۶"]])(
    "L17b a code typed with %s digits is the same code (#771)",
    async (_name, mfaCode) => {
      // Mutants: test `typed` with /^\d{6}$/ before normalising; put `pattern="[0-9 ]{6,7}"` back.
      withMfa();
      vi.mocked(verifyTotpFresh).mockResolvedValue(true);
      const a = await app();
      const page = (await a.inject({ method: "GET", url: `/invite/accept?token=${SECRET}` })).body;
      const pattern = /name="mfaCode"[^>]*pattern="([^"]+)"/.exec(page)![1]!;
      const allowed = new RegExp(`^(?:${pattern})$`, "u");
      for (const good of [mfaCode, "123456", "123 456"]) expect(allowed.test(good)).toBe(true);
      for (const bad of ["12345", "abcdef", "½23456"]) expect(allowed.test(bad)).toBe(false);
      const ok = await a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, password: PASSWORD, mfaCode }) });
      expect(ok.statusCode).toBe(200);
      expect(verifyTotpFresh).toHaveBeenLastCalledWith(PARENT.id, "enc:secret", "123456");
    },
  );

  it("L18 unknown, revoked and malformed links get one page; the POST carries the auth rate limit", async () => {
    // Mutants: render for a non-pending invite; drop `config: { rateLimit: AUTH_RATE_LIMIT }`.
    const a = await app();
    const bodies = new Set<string>();
    bodies.add((await a.inject({ method: "GET", url: `/invite/accept?token=${"0f".repeat(32)}` })).body);
    const bad = await a.inject({ method: "GET", url: `/invite/accept?token=${encodeURIComponent('"><script>x</script>')}` });
    expect(bad.statusCode).toBe(404);
    bodies.add(bad.body);
    invite.status = "revoked";
    const revoked = await a.inject({ method: "GET", url: `/invite/accept?token=${SECRET}` });
    expect(revoked.statusCode).toBe(404);
    bodies.add(revoked.body);
    expect(bodies.size).toBe(1);
    expect([...bodies][0]).not.toContain("<script");

    const seen = new Map<string, unknown>();
    const f = Fastify({ logger: false });
    await f.register(fastifyJwt, { secret: "test-secret" });
    f.addHook("onRoute", (route) => {
      if (route.method === "POST") seen.set(route.url, (route.config as { rateLimit?: unknown } | undefined)?.rateLimit);
    });
    await f.register(linkPageRoutes);
    await f.ready();
    expect(seen.get("/invite/accept")).toBe(AUTH_RATE_LIMIT);
  });

  it("L20 the page is byte-identical whether the address has an account, has none, or uses two-step verification", async () => {
    // Mutants: show the code field only for an MFA account; show a "create your account" page when none exists.
    const a = await app();
    const get = async () => (await a.inject({ method: "GET", url: `/invite/accept?token=${SECRET}` })).body;
    const existing = await get();
    withMfa();
    const mfa = await get();
    noAccount();
    const missing = await get();
    expect(mfa).toBe(existing);
    expect(missing).toBe(existing);
    expect(existing).toContain('name="mfaCode"');
    expect(existing).not.toContain('name="mfaCode" required');
    expect(existing).toContain("No OSRA account yet?");
  });

  it("L21 every refusal is one answer: no account, wrong password, missing code, no authenticator bound", async () => {
    // Mutants: a separate page or status for a missing account; skip the password check when none exists
    // (it would answer faster); a separate message for `mfa_reenroll_required`.
    const a = await app();
    const refuse = (fields: Record<string, string>) => a.inject({ method: "POST", url: "/invite/accept", ...form({ token: SECRET, ...fields }) });

    vi.mocked(argon2.verify).mockResolvedValue(false);
    const wrong = await refuse({ password: "wrong-password" });
    vi.mocked(argon2.verify).mockResolvedValue(true);

    noAccount();
    vi.mocked(argon2.verify).mockClear();
    const missing = await refuse({ password: PASSWORD });
    // A real argon2 verification ran although there is no account to check against.
    expect(argon2.verify).toHaveBeenCalledTimes(1);
    expect(vi.mocked(argon2.verify).mock.calls[0][1]).toBe(PASSWORD);

    withMfa();
    const noCode = await refuse({ password: PASSWORD, mfaCode: "" });
    prismaMock.parent.findUnique.mockResolvedValue({ ...PARENT, mfaEnabled: true, mfaSecret: null });
    const unbound = await refuse({ password: PASSWORD, mfaCode: "123456" });

    for (const res of [wrong, missing, noCode, unbound]) {
      expect(res.statusCode).toBe(401);
      expect(res.body).toBe(wrong.body);
    }
    expect(invite.status).toBe("pending");
    expectNoWrites();
  });

  it("L22 creating an invite mails a secret the inviter never sees, and only that secret opens the page", async () => {
    // Mutants: build the link from `invite.id`; return the secret in the create response; store it unhashed.
    const a = await buildApp(async (f) => {
      await f.register(inviteRoutes, { prefix: "/v1/family" });
      await f.register(linkPageRoutes);
    }, "");
    prismaMock.parent.findUnique.mockResolvedValue({ ...PARENT, id: "owner-1", familyId: "fam-inviting", email: "owner@example.com" });
    prismaMock.familyInvite.count.mockResolvedValue(0);
    prismaMock.familyInvite.create.mockResolvedValue({ ...invite });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-inviting", name: "Haddad" });
    store.delete(secretKey(SECRET));

    const created = await a.inject({
      method: "POST",
      url: "/v1/family/invites",
      headers: authHeader(a, "fam-inviting", "owner-1"),
      payload: { email: PARENT.email, role: "co-parent", permissions: ["alerts"] },
    });
    expect(created.statusCode).toBe(201);
    const mailed = sent.at(-1)!.text.match(/\/invite\/accept\?token=([^\s"'<]+)/)![1];
    expect(mailed).toMatch(/^[0-9a-f]{64}$/);
    expect(mailed).not.toContain(INVITE_ID);
    // Not in the answer the inviter gets, and not in the store in the clear.
    expect(created.body).not.toContain(mailed);
    for (const [key, value] of store) expect(`${key} ${value}`).not.toContain(mailed);
    expect(store.get(secretKey(mailed))).toBe(INVITE_ID);

    prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { email?: string } }) => (where.email === PARENT.email ? { ...PARENT } : null));
    expect((await a.inject({ method: "GET", url: `/invite/accept?token=${mailed}` })).statusCode).toBe(200);
    expect((await a.inject({ method: "GET", url: `/invite/accept?token=${INVITE_ID}` })).statusCode).toBe(404);
  });
});

describe("email verification page (ADR-0051 Task 3)", () => {
  const RAW = "ab".repeat(32);
  const DIGEST = createHash("sha256").update(RAW).digest("hex");

  /** One live token row for PARENT; spending it sets usedAt, so a second spend finds nothing to update. */
  function seedToken(opts: { expired?: boolean } = {}) {
    const row = { tokenHash: DIGEST, parentId: PARENT.id, usedAt: null as Date | null, expiresAt: new Date(Date.now() + (opts.expired ? -1 : 1) * 3_600_000) };
    prismaMock.emailVerificationToken.findUnique.mockImplementation(async ({ where }: { where: { tokenHash: string } }) =>
      where.tokenHash === row.tokenHash ? { parentId: row.parentId, usedAt: row.usedAt, expiresAt: row.expiresAt } : null,
    );
    prismaMock.emailVerificationToken.updateMany.mockImplementation(async ({ where }: { where: { tokenHash: string; expiresAt: { gt: Date } } }) => {
      if (where.tokenHash !== row.tokenHash || row.usedAt || row.expiresAt <= where.expiresAt.gt) return { count: 0 };
      row.usedAt = new Date();
      return { count: 1 };
    });
    prismaMock.$queryRaw.mockResolvedValue([{ id: PARENT.id }]);
    return row;
  }

  it("V1 the mailed link opens one button that posts to /verify-email; opening it spends nothing", async () => {
    // Mutant: spend the token on GET (a mail scanner's prefetch would verify the address).
    const app = await realApp();
    const row = seedToken();
    const res = await app.inject({ method: "GET", url: `/verify-email?token=${RAW}` });
    expect(res.statusCode).toBe(200);
    expectPageHeaders(res);
    expect(res.body).toContain('<form method="post" action="/verify-email">');
    expect(res.body).toContain(`name="token" value="${RAW}"`);
    expect(res.body).toContain("تأكيد بريدك الإلكتروني");
    expect(res.body).not.toContain("<script");
    expect(row.usedAt).toBeNull();
    expect(prismaMock.emailVerificationToken.updateMany).not.toHaveBeenCalled();
    expectNoWrites();
  });

  it("V2 the button verifies the address once; the same link then shows the one expired page", async () => {
    // Mutant: answer the done page without spending the token, or let a replay verify again.
    const app = await realApp();
    const row = seedToken();
    const ok = await app.inject({ method: "POST", url: "/verify-email", ...form({ token: RAW }) });
    expect(ok.statusCode).toBe(200);
    expect(ok.body).toContain("Email confirmed");
    expect(row.usedAt).not.toBeNull();
    expect(prismaMock.parent.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.parent.update).toHaveBeenCalledWith({ where: { id: PARENT.id }, data: { emailVerifiedAt: expect.any(Date) } });
    const again = await app.inject({ method: "POST", url: "/verify-email", ...form({ token: RAW }) });
    expect(again.statusCode).toBe(404);
    expect(again.body).toContain("expired or was already used");
    expect(prismaMock.parent.update).toHaveBeenCalledTimes(1);
  });

  it("V3 unknown, expired and malformed links give the same page and the same JSON answer", async () => {
    const app = await realApp();
    seedToken({ expired: true });
    const pages: string[] = [];
    for (const token of [RAW, "cd".repeat(32), "not-a-token"]) {
      const res = await app.inject({ method: "POST", url: "/verify-email", ...form({ token }) });
      expect(res.statusCode).toBe(404);
      pages.push(res.body);
      const json = await app.inject({ method: "POST", url: "/v1/auth/email-verification/confirm", payload: { token } });
      expect(json.statusCode).toBe(400);
      expect(json.json()).toEqual({ error: "invalid_or_expired_link" });
    }
    expect(new Set(pages).size).toBe(1);
    expect(prismaMock.parent.update).not.toHaveBeenCalled();
  });

  it("V4 a store failure spends nothing and brings the button back", async () => {
    const app = await realApp();
    seedToken();
    prismaMock.$queryRaw.mockRejectedValue(new Error("db down"));
    const res = await app.inject({ method: "POST", url: "/verify-email", ...form({ token: RAW }) });
    expect(res.statusCode).toBe(503);
    expect(res.body).toContain('<form method="post" action="/verify-email">');
    expect(res.body).not.toContain("Email confirmed");
  });

  it("V5 a spent password-reset link marks an unverified address verified (ADR-0051 §5)", async () => {
    // Mutant: drop the mailbox-proof mark from the password-reset path.
    const app = await realApp();
    prismaMock.$queryRaw.mockResolvedValue([{ id: PARENT.id }]);
    const token = await mailedResetToken(app);
    const ok = await app.inject({ method: "POST", url: "/reset", ...form({ token, password: NEW_PASSWORD, passwordRepeat: NEW_PASSWORD }) });
    expect(ok.statusCode).toBe(200);
    expect(prismaMock.parent.updateMany).toHaveBeenCalledWith({
      where: { id: PARENT.id, emailVerifiedAt: null },
      data: { emailVerifiedAt: expect.any(Date) },
    });
  });
});

describe("dashboard page and wiring", () => {
  it("L19 /dashboard answers a page, and every path a mail carries has a GET here", async () => {
    // Mutant: drop a route, or change a mailed path without its page (the paths are read from the source).
    const app = await buildApp(linkPageRoutes, "");
    const res = await app.inject({ method: "GET", url: "/dashboard" });
    expect(res.statusCode).toBe(200);
    expectPageHeaders(res);
    expect(res.body).toContain("Open the OSRA app");

    const read = (rel: string) => readFileSync(fileURLToPath(new URL(rel, import.meta.url)), "utf8");
    const sources = ["../src/routes/auth.ts", "../src/routes/me.ts", "../src/routes/invites.ts", "../src/lib/mfaResetNotices.ts", "../src/jobs/digestScheduler.ts"].map(read).join("\n");
    const mailed = new Set<string>();
    for (const m of sources.matchAll(/\$\{appPublicUrl\(\)\}(\/[a-z/-]+)/g)) mailed.add(m[1]);
    expect([...mailed].sort()).toEqual(["/dashboard", "/invite/accept", "/mfa/reset/cancel", "/mfa/reset/confirm", "/reset", "/verify-email"]);
    const pages = read("../src/routes/linkPages.ts");
    for (const path of mailed) expect(pages).toContain(`app.get("${path}"`);
    expect(read("../src/server.ts")).toContain("await app.register(linkPageRoutes);");
  });
});
