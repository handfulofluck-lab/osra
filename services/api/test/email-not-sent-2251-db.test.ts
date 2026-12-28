import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { EmailMessage } from "../src/lib/email/index.js";

/**
 * #2251: a confirmation email that was not sent is not reported as sent, from sign-up to the new link, on a real
 * Postgres. Runs on the loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in its own
 * schema. Synthetic rows, no email leaves.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "email_not_sent_2251";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The confirmation email tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "email_not_sent_2251");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const { SIGNUP_CONSENTS, authHeader, buildApp } = await import("./helpers.js");
const { prisma } = await import("../src/db.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { authRoutes } = await import("../src/routes/auth.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { meRoutes } = await import("../src/routes/me.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

const REFUSAL = "synthetic provider refusal";
let refuse = false;
let sent: EmailMessage[] = [];
let app: Awaited<ReturnType<typeof buildApp>>;

const register = (email: string) => app.inject({
  method: "POST", url: "/v1/auth/register",
  payload: { email, password: "correct-horse-9", displayName: "Sam", familyName: "Test", region: "EU", consents: SIGNUP_CONSENTS },
});
const account = async (email: string) => {
  const parent = await prisma.parent.findUniqueOrThrow({ where: { email } });
  const headers = authHeader(app, parent.familyId, parent.id);
  return {
    parent,
    me: async () => (await app.inject({ method: "GET", url: "/v1/family/me", headers })).json(),
    resend: () => app.inject({ method: "POST", url: "/v1/me/email-verification/resend", headers, payload: {} }),
  };
};

describeDatabase("a confirmation email that was not sent, on real Postgres (#2251)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
    app = await buildApp(async (root) => {
      await root.register(authRoutes, { prefix: "/v1/auth" });
      await root.register(familyRoutes, { prefix: "/v1/family" });
      await root.register(meRoutes, { prefix: "/v1/me" });
    }, "");
  }, 120_000);

  beforeEach(() => {
    refuse = false;
    sent = [];
    setEmailSender({
      send: async (message) => {
        if (refuse) return { ok: false, reason: REFUSAL, retryable: true };
        sent.push(message);
        return { ok: true };
      },
    });
  });
  afterEach(() => vi.restoreAllMocks());

  afterAll(async () => {
    setEmailSender(null);
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  /** Mutants: keep the row of an unsent link; answer 202 on a failed resend; send the field to every parent. */
  it("sign-up makes the account, the parent sees that no email went out, and a later link changes that", async () => {
    refuse = true;
    expect((await register("new@example.invalid")).statusCode).toBe(202);
    const { me, resend } = await account("new@example.invalid");
    expect((await me()).parent).toMatchObject({ emailVerified: false, emailVerificationRequired: true, emailVerificationSent: false });
    expect((await me()).parents[0]).not.toHaveProperty("emailVerificationSent");

    const failed = await resend();
    expect(failed.statusCode).toBe(503);
    expect(failed.json()).toEqual({ error: "verification_unavailable" });
    expect((await me()).parent.emailVerificationSent).toBe(false);

    refuse = false;
    expect((await resend()).statusCode).toBe(202);
    expect(sent).toHaveLength(1);
    expect((await me()).parent.emailVerificationSent).toBe(true);
    expect((await resend()).statusCode).toBe(202); // the cooldown looks like "sent", as before
    expect(sent).toHaveLength(1);
  });

  /** ADR-0051 point 2. Mutant: put the outcome into the answer of `register`. */
  it("register answers a new and a taken address the same, sent or not", async () => {
    const bodies = [];
    for (const refused of [false, true]) {
      refuse = refused;
      for (const email of [`a${refused}@example.invalid`, `a${refused}@example.invalid`]) {
        const res = await register(email);
        bodies.push(`${res.statusCode} ${res.body}`);
      }
    }
    expect(new Set(bodies)).toEqual(new Set(['202 {"accepted":true,"verificationRequired":true}']));
    expect((await (await account("afalse@example.invalid")).me()).parent.emailVerificationSent).toBe(true);
  });
});
