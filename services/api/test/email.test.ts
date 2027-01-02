import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock, buildApp, authHeader, MockRedis } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const redis = new MockRedis();
  return {
    getRedis: () => redis,
    setJson: vi.fn(async () => undefined),
    getJson: vi.fn(async () => null),
    publishJson: vi.fn(async () => undefined),
    setJsonNx: vi.fn(async () => true),
  };
});

import { ConsoleEmailSender, ResendEmailSender, SesEmailSender, emailConfigured, getEmailSender, setEmailSender, type EmailMessage, type EmailSender } from "../src/lib/email/index.js";
import { digestEmail, inviteEmail, passwordResetEmail } from "../src/lib/email/templates.js";
import { runDigestsDue, sendFamilyDigest } from "../src/jobs/digestScheduler.js";
import { digestsDueAt } from "../src/lib/digestSchedule.js";
import { authRoutes } from "../src/routes/auth.js";
import { inviteRoutes } from "../src/routes/invites.js";
import { meRoutes } from "../src/routes/me.js";

class CaptureSender implements EmailSender {
  readonly name = "capture";
  sent: EmailMessage[] = [];
  async send(message: EmailMessage) {
    this.sent.push(message);
    return { ok: true as const };
  }
}

describe("templates", () => {
  it("password reset carries the link in both languages, HTML-escaped", () => {
    const m = passwordResetEmail("p@example.com", "https://app.osra.family/reset?token=a<b");
    expect(m.to).toBe("p@example.com");
    expect(m.text).toContain("https://app.osra.family/reset?token=a<b");
    expect(m.html).toContain("https://app.osra.family/reset?token=a&lt;b");
    expect(m.html).toContain('dir="rtl"');
    expect(m.html).toContain("إعادة تعيين");
  });

  it("invite names the inviter, family and role, with an idempotency key", () => {
    const m = inviteEmail("co@example.com", { inviterName: "Sara", familyName: "Haddad", role: "co-parent", link: "https://x/invite/accept?token=i1" });
    expect(m.subject).toContain("Haddad");
    expect(m.text).toContain(String.fromCharCode(0x2068) + "Sara" + String.fromCharCode(0x2069) + " invited you to the " + String.fromCharCode(0x2068) + "Haddad" + String.fromCharCode(0x2069) + " family");
    expect(m.text).toContain("co-parent");
    expect(m.idempotencyKey).toBe("invite:https://x/invite/accept?token=i1");
  });

  it("digest lists each child once and handles an empty week", () => {
    const m = digestEmail(["a@x", "b@x"], {
      familyName: "Demo",
      days: 7,
      link: "https://x/dashboard",
      children: [{ displayName: "Alex", totalAppMinutes: 310, topApps: [{ name: "YouTube", minutes: 120 }], urlVisits: 44, topBlockedDomains: [{ domain: "bad.example", count: 3 }], socialConcerns: 1, calls: 2, sms: 5 }],
    });
    expect(m.to).toEqual(["a@x", "b@x"]);
    expect(m.text).toContain("Alex: 310 min on screen; top apps YouTube 120m; 44 sites visited, 1 blocked; 1 social concern; 2 calls, 5 SMS.");
    const empty = digestEmail("a@x", { familyName: "Demo", days: 1, link: "l", children: [] });
    expect(empty.text).toContain("No activity was recorded.");
  });

  it("clips a stored name to 80 characters, so a long row cannot stretch a digest (roadmap 2.7)", () => {
    // The writes are bounded too, but a row created before that bound is what this protects.
    // Mutant: remove `clip(...)` around `opts.familyName` in digestEmail -> the subject carries all 200.
    const longFamily = "F".repeat(200);
    const m = digestEmail("a@x", {
      familyName: longFamily,
      days: 7,
      link: "https://x/dashboard",
      children: [
        {
          displayName: "C".repeat(200),
          totalAppMinutes: 1,
          topApps: [],
          urlVisits: 0,
          topBlockedDomains: [],
          socialConcerns: 0,
          calls: 0,
          sms: 0,
        },
      ],
    });
    expect(m.subject).toContain("F".repeat(80));
    expect(m.subject).not.toContain("F".repeat(81));
    expect(m.text).toContain(`${"C".repeat(80)}: 1 min on screen`);
    expect(m.text).not.toContain("C".repeat(81));
    // The invite carries the same two names; it is the other way out of the family.
    const invite = inviteEmail("co@example.com", { inviterName: "I".repeat(200), familyName: longFamily, role: "guardian", link: "l" });
    expect(invite.subject).not.toContain("F".repeat(81));
    expect(invite.text).not.toContain("I".repeat(81));
  });
});

describe("SES sender (Play decision 11 A)", () => {
  // The client is injected, so these rows assert the *request* SES receives without the SDK reaching the
  // network — the same shape the Resend rows use with a fetch mock.
  it("sends FromEmailAddress, the destination and both bodies, and returns the MessageId", async () => {
    const sent: unknown[] = [];
    const client = {
      send: vi.fn(async (cmd: unknown) => {
        sent.push(cmd);
        return { MessageId: "ses-1" };
      }),
    };
    const sender = new SesEmailSender(client.send as never, "OSRA <no-reply@osratech.com>");
    const r = await sender.send({ to: ["p@x", "q@y"], subject: "S", html: "<b>h</b>", text: "t" });
    expect(r).toEqual({ ok: true, id: "ses-1" });
    expect(sent[0]).toEqual({
      FromEmailAddress: "OSRA <no-reply@osratech.com>",
      Destination: { ToAddresses: ["p@x", "q@y"] },
      Content: {
        Simple: {
          Subject: { Data: "S", Charset: "UTF-8" },
          Body: { Html: { Data: "<b>h</b>", Charset: "UTF-8" }, Text: { Data: "t", Charset: "UTF-8" } },
        },
      },
    });
  });

  it("#1450: an SES rejection keeps its name and text but never the recipient address (gate #637)", async () => {
    const transport = vi.fn(async () => {
      throw {
        name: "MessageRejected",
        message: "Email address is not verified. The following identities failed the check in region EU-NORTH-1: parent.one+test@example.co.uk",
        $metadata: { httpStatusCode: 400 },
      };
    });
    const r = await new SesEmailSender(transport as never, "a@b").send({ to: "parent.one+test@example.co.uk", subject: "S", html: "", text: "" });
    expect(r.ok).toBe(false);
    const reason = r.ok === false ? r.reason : "";
    expect(reason).toContain("MessageRejected: Email address is not verified");
    expect(reason).toContain("[address]");
    expect(reason).not.toContain("example.co.uk");
    expect(r.ok === false && r.retryable).toBe(false);
  });

  it("a single recipient is still a list, because SES takes lists", async () => {
    const sent: unknown[] = [];
    const client = { send: vi.fn(async (cmd: unknown) => { sent.push(cmd); return { MessageId: "x" }; }) };
    await new SesEmailSender(client.send as never, "a@b").send({ to: "only@x", subject: "S", html: "", text: "" });
    expect((sent[0] as { Destination: { ToAddresses: string[] } }).Destination.ToAddresses).toEqual(["only@x"]);
  });

  it("a 429 with an unknown error name is still retryable, on the status alone", async () => {
    // Claude's optional row: the name and the status clauses overlap for ThrottlingException, so dropping the
    // status check stayed green. This pins the status on its own, which is what an unfamiliar provider error
    // (a proxy, a new SES error code) looks like.
    const transport = vi.fn(async () => {
      throw { name: "SomeNewError", message: "slow down", $metadata: { httpStatusCode: 429 } };
    });
    const r = await new SesEmailSender(transport as never, "a@b").send({ to: "p@x", subject: "S", html: "", text: "" });
    expect(r.ok).toBe(false);
    expect(r.ok === false && r.retryable).toBe(true);
  });

  it("classifies provider errors instead of throwing, on the same rule as Resend", async () => {
    const msg = { to: "p@x", subject: "S", html: "", text: "" };
    const rejects = (err: unknown) => vi.fn(async () => { throw err; });
    // Throttling and 5xx are the provider's fault: retry.
    const throttled = await new SesEmailSender(
      rejects({ name: "ThrottlingException", $metadata: { httpStatusCode: 429 } }) as never, "a@b",
    ).send(msg);
    expect(throttled).toEqual({ ok: false, reason: expect.stringContaining("ThrottlingException"), retryable: true });
    const server = await new SesEmailSender(
      rejects({ name: "InternalFailure", $metadata: { httpStatusCode: 500 } }) as never, "a@b",
    ).send(msg);
    expect(server.ok).toBe(false);
    expect(server.ok === false && server.retryable).toBe(true);
    // A rejected message is about this message: a retry sends the same bad request.
    const rejected = await new SesEmailSender(
      rejects({ name: "MessageRejected", message: "Email address is not verified", $metadata: { httpStatusCode: 400 } }) as never,
      "a@b",
    ).send(msg);
    expect(rejected).toEqual({ ok: false, reason: "MessageRejected: Email address is not verified", retryable: false });
    // A network failure has no status and is transient.
    const network = await new SesEmailSender(rejects(new Error("socket hang up")) as never, "a@b").send(msg);
    expect(network.ok === false && network.retryable).toBe(true);
  });
});

describe("the module is valid ESM at runtime, not only under the test runner", () => {
  // Claude compiled this head with tsc and called the path from plain Node: `require is not defined`. Vitest
  // supplies `require`, so a runtime test cannot see it — and the production image runs `node dist/server.js`.
  // This row is the guard that does: the email module must not use `require`.
  const source = readFileSync(new URL("../src/lib/email/index.ts", import.meta.url), "utf8");
  it("uses no `require(`, which plain Node ESM does not have", () => {
    expect(source).not.toMatch(/require\s*\(/);
  });
  it("and the one SDK it needs is imported statically, so the import itself cannot throw", () => {
    expect(source).toMatch(/^import \{[^}]*SESv2Client[^}]*\} from "@aws-sdk\/client-sesv2";/m);
  });
});

describe("email provider selection", () => {
  // The row Claude asked for: the *selection* path, not only the sender. Its absence is why a `require(...)`
  // in an ESM module shipped past everything else — the sender rows never called `getEmailSender`.
  afterEach(() => setEmailSender(null));

  it("EMAIL_PROVIDER=ses selects the SES sender, and needs only EMAIL_FROM", () => {
    setEmailSender(null);
    const sender = getEmailSender({ EMAIL_PROVIDER: "ses", EMAIL_FROM: "OSRA <no-reply@osratech.com>" } as NodeJS.ProcessEnv);
    expect(sender.name).toBe("ses");
  });

  it("emailConfigured is true for ses with EMAIL_FROM, and false without it", () => {
    expect(emailConfigured({ EMAIL_PROVIDER: "ses", EMAIL_FROM: "a@b" } as NodeJS.ProcessEnv)).toBe(true);
    // No EMAIL_FROM is not a configured provider: the route must keep echoing tokens in dev.
    expect(emailConfigured({ EMAIL_PROVIDER: "ses" } as NodeJS.ProcessEnv)).toBe(false);
    // Resend still needs its key, so the two providers do not share a rule by accident.
    expect(emailConfigured({ RESEND_API_KEY: "re_x", EMAIL_FROM: "a@b" } as NodeJS.ProcessEnv)).toBe(true);
    expect(emailConfigured({ EMAIL_PROVIDER: "ses", RESEND_API_KEY: "re_x" } as NodeJS.ProcessEnv)).toBe(false);
  });

  it("an unset provider keeps the previous behaviour", () => {
    setEmailSender(null);
    expect(getEmailSender({ EMAIL_FROM: "a@b" } as NodeJS.ProcessEnv).name).toBe("console");
    setEmailSender(null);
    expect(getEmailSender({ RESEND_API_KEY: "re_x", EMAIL_FROM: "a@b" } as NodeJS.ProcessEnv).name).toBe("resend");
  });
});

describe("senders", () => {
  it("Resend sender posts the envelope with bearer auth and idempotency header", async () => {
    const fetchMock = vi.fn(async () => new Response(JSON.stringify({ id: "em_1" }), { status: 200 }));
    const sender = new ResendEmailSender("re_test", "OSRA <no-reply@osra.family>", fetchMock as never);
    const r = await sender.send({ to: "p@x", subject: "S", html: "<b>h</b>", text: "t", idempotencyKey: "k1" });
    expect(r).toEqual({ ok: true, id: "em_1" });
    const [url, init] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe("https://api.resend.com/emails");
    expect(init.headers).toMatchObject({ authorization: "Bearer re_test", "idempotency-key": "k1" });
    expect(JSON.parse(init.body as string)).toEqual({ from: "OSRA <no-reply@osra.family>", to: ["p@x"], subject: "S", html: "<b>h</b>", text: "t" });
  });

  it("Resend sender surfaces provider errors without throwing", async () => {
    const fetchMock = vi.fn(async () => new Response("rate limited", { status: 429 }));
    const sender = new ResendEmailSender("re_test", "a@b", fetchMock as never);
    expect(await sender.send({ to: "p@x", subject: "S", html: "", text: "" })).toEqual({
      ok: false,
      reason: "HTTP 429 rate limited",
      retryable: true,
    });
  });

  it("Resend sender calls 5xx and rate limits retryable, other 4xx permanent (ADR-0024)", async () => {
    const msg = { to: "p@x", subject: "S", html: "", text: "" };
    const withStatus = (status: number) =>
      new ResendEmailSender("re_test", "a@b", (async () => new Response("no", { status })) as never);
    expect(await withStatus(503).send(msg)).toMatchObject({ ok: false, retryable: true });
    expect(await withStatus(408).send(msg)).toMatchObject({ ok: false, retryable: true });
    expect(await withStatus(422).send(msg)).toMatchObject({ ok: false, retryable: false });
    expect(await withStatus(403).send(msg)).toMatchObject({ ok: false, retryable: false });
  });

  // Gate #637 + #1305 Item 15. Mutant: put `to` or `message.subject` back into the production line,
  // or return `{ ok: true }` without `delivered: false` so callers miscount unsent console mail as sent.
  it("console sender prints no body, recipient or subject in production and marks delivered: false", async () => {
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const prodRes = await new ConsoleEmailSender(true).send({ to: ["parent@family.example", "second@family.example"], subject: "Weekly report for Layla", html: "", text: "SECRET-LINK" });
    expect(prodRes).toEqual({ ok: true, delivered: false });
    expect(log).not.toHaveBeenCalled();
    expect(warn).toHaveBeenCalledTimes(1);
    const line = warn.mock.calls.flat().join(" ");
    expect(line).not.toContain("SECRET-LINK");
    expect(line).not.toContain("family.example");
    expect(line).not.toContain("Layla");
    expect(line).toContain("EMAIL_PROVIDER");
    warn.mockClear();
    const devRes = await new ConsoleEmailSender(false).send({ to: "p@x", subject: "Reset", html: "", text: "DEV-LINK" });
    expect(devRes).toEqual({ ok: true, delivered: false });
    expect(log.mock.calls[0][0]).toContain("DEV-LINK");
    log.mockRestore();
    warn.mockRestore();
  });
});

describe("routes use the email sender", () => {
  const capture = new CaptureSender();
  beforeEach(() => {
    resetPrismaMock();
    capture.sent = [];
    setEmailSender(capture);
    process.env.APP_PUBLIC_URL = "https://app.osra.family/";
  });
  afterEach(() => {
    setEmailSender(null);
    delete process.env.APP_PUBLIC_URL;
    delete process.env.RESEND_API_KEY;
    delete process.env.EMAIL_FROM;
  });

  it("password reset emails a 15-minute link and does not log the token", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    const log = vi.spyOn(console, "log").mockImplementation(() => undefined);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", email: "p@example.com" });
    const res = await app.inject({ method: "POST", url: "/v1/auth/reset/request", payload: { email: "P@Example.com" } });
    expect(res.statusCode).toBe(200);
    expect(capture.sent).toHaveLength(1);
    const link = capture.sent[0].text.match(/https:\/\/app\.osra\.family\/reset\?token=([^\s]+)/)?.[1];
    expect(link).toBeTruthy();
    const payload = app.jwt.verify<{ sub: string; purpose: string }>(decodeURIComponent(link!));
    expect(payload).toMatchObject({ sub: "parent-1", purpose: "password_reset" });
    expect(log.mock.calls.flat().join(" ")).not.toContain(decodeURIComponent(link!));
    log.mockRestore();
    await app.close();
  });

  it("unknown email still returns 200 and sends nothing (no account enumeration)", async () => {
    const app = await buildApp(authRoutes, "/v1/auth");
    prismaMock.parent.findUnique.mockResolvedValue(null);
    const res = await app.inject({ method: "POST", url: "/v1/auth/reset/request", payload: { email: "nobody@example.com" } });
    expect(res.statusCode).toBe(200);
    expect(capture.sent).toHaveLength(0);
    await app.close();
  });

  it("invite emails the accept link; the token is echoed only without a provider", async () => {
    const app = await buildApp(inviteRoutes, "/v1/family");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", displayName: "Sara", emailVerifiedAt: new Date(0) });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", name: "Haddad", region: "US" });
    prismaMock.familyInvite.create.mockResolvedValue({ id: "inv-1", familyId: "fam-1", email: "co@example.com", role: "co-parent", permissions: [], status: "pending" });

    const dev = await app.inject({ method: "POST", url: "/v1/family/invites", headers: authHeader(app), payload: { email: "co@example.com", role: "co-parent" } });
    expect(dev.statusCode).toBe(201);
    expect(dev.json()).toMatchObject({ acceptToken: "inv-1", emailed: false });
    // #804 (Ahmed's B1): the mailed link carries its own secret, never the invite id the inviter can see.
    expect(capture.sent[0].text).toMatch(/https:\/\/app\.osra\.family\/invite\/accept\?token=[0-9a-f]{64}(\s|$)/);
    expect(capture.sent[0].text).not.toContain("token=inv-1");
    expect(capture.sent[0].text).toContain(String.fromCharCode(0x2068) + "Sara" + String.fromCharCode(0x2069) + " invited you to the " + String.fromCharCode(0x2068) + "Haddad" + String.fromCharCode(0x2069) + " family");

    process.env.RESEND_API_KEY = "re_x";
    process.env.EMAIL_FROM = "a@b";
    const prod = await app.inject({ method: "POST", url: "/v1/family/invites", headers: authHeader(app), payload: { email: "co@example.com", role: "co-parent" } });
    expect(prod.json()).toMatchObject({ emailed: true });
    expect(prod.json().acceptToken).toBeUndefined();
    await app.close();
  });

  it("does not invent an inviter or family name when the rows are missing", async () => {
    const app = await buildApp(inviteRoutes, "/v1/family");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [], displayName: null, emailVerifiedAt: new Date(0) });
    prismaMock.family.findUnique.mockResolvedValue(null);
    prismaMock.familyInvite.create.mockResolvedValue({ id: "inv-1", familyId: "fam-1", email: "co@example.com", role: "co-parent", permissions: [], status: "pending" });

    const res = await app.inject({ method: "POST", url: "/v1/family/invites", headers: authHeader(app), payload: { email: "co@example.com", role: "co-parent" } });

    expect(res.statusCode).toBe(201);
    const text = capture.sent[0].text;
    expect(text).not.toContain("A parent");
    expect(text).not.toContain("the your");
    expect(text).not.toContain("null");
    expect(text).toContain("You have been invited to a family on OSRA");
    expect(text).toContain("دعوة للانضمام إلى عائلة في تطبيق أسرة");
    await app.close();
  });
});

describe("digest scheduler", () => {
  const capture = new CaptureSender();
  /**
   * A faithful stand-in for the `DigestSend` unique key: a create for a period already claimed throws
   * `P2002`, exactly like Postgres. Without it, "the next tick retries" cannot be tested — a mock that
   * always accepts the create hides the bug F1 describes.
   */
  let claims: Map<string, { failedReason?: string }>;
  const ck = (w: { familyId: string; kind: string; period: string }) => `${w.familyId}|${w.kind}|${w.period}`;
  beforeEach(() => {
    resetPrismaMock();
    capture.sent = [];
    setEmailSender(capture);
    delete process.env.DIGEST_HOUR_UTC;
    claims = new Map();
    prismaMock.digestSend.findMany.mockResolvedValue([]);
    prismaMock.digestSend.create.mockImplementation(async ({ data }: { data: { familyId: string; kind: string; period: string } }) => {
      if (claims.has(ck(data))) throw Object.assign(new Error("Unique constraint failed"), { code: "P2002" });
      claims.set(ck(data), {});
      return { id: `send-${claims.size}`, ...data };
    });
    prismaMock.digestSend.delete.mockImplementation(async ({ where }: { where: { familyId_kind_period: { familyId: string; kind: string; period: string } } }) => {
      claims.delete(ck(where.familyId_kind_period));
      return {};
    });
    prismaMock.digestSend.update.mockImplementation(async ({ where, data }: { where: { familyId_kind_period: { familyId: string; kind: string; period: string } }; data: { failedReason?: string } }) => {
      const key = ck(where.familyId_kind_period);
      const row = claims.get(key);
      if (!row) throw new Error("Record to update not found");
      Object.assign(row, data);
      return { id: "send-1", ...where.familyId_kind_period, ...data };
    });
  });
  afterEach(() => setEmailSender(null));

  /** One family, daily digest only, UTC — the 18:00Z tick of 2026-10-14 (a Wednesday) is due. */
  function dueFamily(): void {
    prismaMock.digestPrefs.findMany.mockResolvedValue([{ familyId: "fam-1", dailyEmail: true, weeklyEmail: false, emails: ["a@x"] }]);
    prismaMock.family.findMany.mockResolvedValue([{ id: "fam-1", timezone: "UTC" }]);
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", name: "Demo" });
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", emails: ["a@x"] });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.child.findMany.mockResolvedValue([]);
    // Roadmap 2.7: `a@x` is not one of the family's parents, so it is a recipient only because it
    // confirmed. These tests are about the send/claim state machine, not about who may be mailed.
    prismaMock.digestRecipient.findMany.mockResolvedValue([
      { familyId: "fam-1", email: "a@x", confirmedAt: new Date("2026-10-01T00:00:00Z") },
    ]);
  }

  // Mutant: a create per existing claim logs one uniqueness error per family every 15 minutes.
  it("skips previously claimed daily digests in bounded batches without trying to insert any again", async () => {
    const ids = Array.from({ length: 1101 }, (_, i) => `family-${i}`);
    prismaMock.digestPrefs.findMany.mockResolvedValue(ids.map((familyId) => ({ familyId, dailyEmail: true, weeklyEmail: false })));
    prismaMock.family.findMany.mockResolvedValue(ids.map((id) => ({ id, timezone: "UTC" })));
    for (const id of ids) claims.set(ck({ familyId: id, kind: "daily", period: "2026-10-14" }), {});
    prismaMock.digestSend.findMany.mockImplementation(async ({ where }: { where: { familyId: { in: string[] } } }) =>
      where.familyId.in.map((familyId) => ({ familyId, kind: "daily", period: "2026-10-14" })),
    );
    expect(await runDigestsDue(new Date("2026-10-14T18:15:00Z"))).toEqual({ attempted: 0, sent: 0 });
    expect(prismaMock.digestSend.create.mock.calls.length).toBe(0);
    expect(prismaMock.digestSend.findMany).toHaveBeenCalledTimes(3);
    for (const [args] of prismaMock.digestSend.findMany.mock.calls) {
      expect(args.where.familyId.in.length).toBeLessThanOrEqual(500);
      expect(args.where.OR).toEqual([{ kind: "daily", period: "2026-10-14" }]);
    }
    expect(capture.sent).toHaveLength(0);
  });

  // Mutants: ignoring kind, period or family skips a legitimate digest. Omitting the unique insert sends twice.
  it("keeps families and periods separate and still requires a successful claim after a stale read", async () => {
    dueFamily();
    const tick = new Date("2026-10-14T18:15:00Z");
    prismaMock.digestSend.findMany.mockResolvedValue([
      { familyId: "fam-1", kind: "daily", period: "2026-10-13" },
      { familyId: "fam-1", kind: "weekly", period: "2026-10-14" },
      { familyId: "fam-2", kind: "daily", period: "2026-10-14" },
    ]);
    expect(await runDigestsDue(tick)).toEqual({ attempted: 1, sent: 1 });
    expect(await runDigestsDue(tick)).toEqual({ attempted: 0, sent: 0 });
    expect(prismaMock.digestSend.create).toHaveBeenCalledTimes(2);
    expect(capture.sent).toHaveLength(1);
  });

  // A read outage must leave the original per-family claim and its retry rules in charge.
  it("falls back to the unique insert if the batch lookup fails", async () => {
    dueFamily();
    prismaMock.digestSend.findMany.mockRejectedValueOnce(new Error("read failed"));
    expect(await runDigestsDue(new Date("2026-10-14T18:15:00Z"))).toEqual({ attempted: 1, sent: 1 });
    expect(prismaMock.digestSend.findMany).toHaveBeenCalledOnce();
    expect(capture.sent).toHaveLength(1);
  });

  it("is due from the configured local hour; weekly only on the local Sunday (ADR-0017)", () => {
    expect(digestsDueAt(new Date("2026-10-14T17:30:00Z"), "UTC", 18)).toEqual([]);
    expect(digestsDueAt(new Date("2026-10-14T18:05:00Z"), "UTC", 18)).toEqual(["daily"]); // Wednesday
    expect(digestsDueAt(new Date("2026-10-18T18:05:00Z"), "UTC", 18)).toEqual(["daily", "weekly"]); // Sunday
    // The same instant in Dubai is 22:05 local: past the hour, still the same local Sunday.
    expect(digestsDueAt(new Date("2026-10-18T18:05:00Z"), "Asia/Dubai", 18)).toEqual(["daily", "weekly"]);
  });

  it("sends to the prefs recipients, falling back to parent emails", async () => {
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", name: "Demo" });
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", emails: [], dailyEmail: true, weeklyEmail: true, pushEnabled: true });
    prismaMock.parent.findMany.mockResolvedValue([{ email: "mum@x" }, { email: "dad@x" }]);
    prismaMock.child.findMany.mockResolvedValue([{ id: "child-1", displayName: "Alex", familyId: "fam-1" }]);
    prismaMock.activityEvent.findMany.mockResolvedValue([]);
    prismaMock.socialEvent.count.mockResolvedValue(0);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);
    const r = await sendFamilyDigest("fam-1", "weekly");
    expect(r).toEqual({ sent: true, to: ["mum@x", "dad@x"] });
    expect(capture.sent[0].subject).toContain("Demo");
    expect(capture.sent[0].idempotencyKey).toMatch(/^digest:fam-1:weekly:\d{4}-\d{2}-\d{2}$/);
  });

  it("claims each (family, kind, period) in the database and skips outside the local send hour (ADR-0017)", async () => {
    prismaMock.digestPrefs.findMany.mockResolvedValue([{ familyId: "fam-1", dailyEmail: true, weeklyEmail: true, emails: ["a@x"] }]);
    prismaMock.family.findMany.mockResolvedValue([{ id: "fam-1", timezone: "UTC" }]);
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", name: "Demo" });
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", emails: ["a@x"] });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.child.findMany.mockResolvedValue([]);
    // Roadmap 2.7: the requested address is a recipient because it confirmed (see `dueFamily`).
    prismaMock.digestRecipient.findMany.mockResolvedValue([
      { familyId: "fam-1", email: "a@x", confirmedAt: new Date("2026-10-01T00:00:00Z") },
    ]);
    prismaMock.digestSend.create.mockResolvedValue({ id: "send-1" });

    // 09:00 UTC is before DIGEST_HOUR (18): nothing is claimed, nothing is sent.
    expect(await runDigestsDue(new Date("2026-10-14T09:00:00Z"))).toEqual({ attempted: 0, sent: 0 });
    expect(prismaMock.digestSend.create).not.toHaveBeenCalled();

    // 18:00 UTC on a Wednesday: one daily send, claimed for the local date.
    expect(await runDigestsDue(new Date("2026-10-14T18:00:00Z"))).toEqual({ attempted: 1, sent: 1 });
    expect(prismaMock.digestSend.create).toHaveBeenCalledWith({
      data: { familyId: "fam-1", kind: "daily", period: "2026-10-14" },
    });

    // The unique key is the claim: a duplicate period is skipped, not sent again.
    const dup = Object.assign(new Error("unique"), { code: "P2002" });
    prismaMock.digestSend.create.mockRejectedValueOnce(dup);
    expect(await runDigestsDue(new Date("2026-10-14T18:20:00Z"))).toEqual({ attempted: 0, sent: 0 });
  });

  it("a thrown send releases the claim and the next tick retries the same period (F1)", async () => {
    dueFamily();
    const error = vi.spyOn(console, "error").mockImplementation(() => undefined);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const boom: EmailSender = {
      name: "boom",
      send: async () => {
        throw new Error("provider timeout");
      },
    };
    setEmailSender(boom);

    expect(await runDigestsDue(new Date("2026-10-14T18:00:00Z"))).toEqual({ attempted: 1, sent: 0 });
    expect(prismaMock.digestSend.delete).toHaveBeenCalledWith({
      where: { familyId_kind_period: { familyId: "fam-1", kind: "daily", period: "2026-10-14" } },
    });
    expect(claims.size).toBe(0);
    expect(error.mock.calls.flat().join(" ")).toContain("will retry");

    // The 18:15 tick finds no claim for the period and sends it.
    setEmailSender(capture);
    expect(await runDigestsDue(new Date("2026-10-14T18:15:00Z"))).toEqual({ attempted: 1, sent: 1 });
    expect(capture.sent).toHaveLength(1);
    expect(claims.size).toBe(1);
    error.mockRestore();
    warn.mockRestore();
  });

  it("a permanent provider refusal keeps the claim terminal and is not retried (F2)", async () => {
    dueFamily();
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const send = vi.fn(async () => ({ ok: false as const, reason: "HTTP 422 invalid to", retryable: false }));
    setEmailSender({ name: "refuse", send });

    expect(await runDigestsDue(new Date("2026-10-14T18:00:00Z"))).toEqual({ attempted: 1, sent: 0 });
    expect(prismaMock.digestSend.delete).not.toHaveBeenCalled();
    expect(claims.get("fam-1|daily|2026-10-14")).toEqual({ failedReason: "HTTP 422 invalid to" });

    // Two later ticks in the same period: the unique key skips it, the provider is not called again.
    expect(await runDigestsDue(new Date("2026-10-14T18:15:00Z"))).toEqual({ attempted: 0, sent: 0 });
    expect(await runDigestsDue(new Date("2026-10-14T18:30:00Z"))).toEqual({ attempted: 0, sent: 0 });
    expect(send).toHaveBeenCalledTimes(1);
    warn.mockRestore();
  });

  it("a transient provider refusal releases the claim so the next tick retries", async () => {
    dueFamily();
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const send = vi.fn(async () => ({ ok: false as const, reason: "HTTP 503 unavailable", retryable: true }));
    setEmailSender({ name: "flaky", send });

    expect(await runDigestsDue(new Date("2026-10-14T18:00:00Z"))).toEqual({ attempted: 1, sent: 0 });
    expect(claims.size).toBe(0);

    setEmailSender(capture);
    expect(await runDigestsDue(new Date("2026-10-14T18:15:00Z"))).toEqual({ attempted: 1, sent: 1 });
    expect(capture.sent).toHaveLength(1);
    warn.mockRestore();
  });
});

describe("/v1/me push tokens", () => {
  beforeEach(() => resetPrismaMock());

  it("registers, lists and removes a token for the signed-in parent", async () => {
    const app = await buildApp(meRoutes, "/v1/me");
    const h = { authorization: `Bearer ${app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", sv: 0 })}` };
    prismaMock.parentPushToken.upsert.mockResolvedValue({ id: "t1", platform: "android", createdAt: new Date("2026-10-16T00:00:00Z") });
    const reg = await app.inject({ method: "POST", url: "/v1/me/push-token", headers: h, payload: { token: "f".repeat(40), platform: "android", appVersion: "1.2.0" } });
    expect(reg.statusCode).toBe(201);
    expect(prismaMock.parentPushToken.upsert).toHaveBeenCalledWith(expect.objectContaining({ where: { token: "f".repeat(40) }, create: expect.objectContaining({ parentId: "parent-1", platform: "android", sessionVersion: 0 }) }));

    const bad = await app.inject({ method: "POST", url: "/v1/me/push-token", headers: h, payload: { token: "short", platform: "android" } });
    expect(bad.statusCode).toBe(400);

    prismaMock.parentPushToken.deleteMany.mockResolvedValue({ count: 1 });
    const del = await app.inject({ method: "DELETE", url: "/v1/me/push-token", headers: h, payload: { token: "f".repeat(40) } });
    expect(del.json()).toEqual({ removed: 1 });
    expect(prismaMock.parentPushToken.deleteMany).toHaveBeenCalledWith({ where: { token: "f".repeat(40), parentId: "parent-1" } });

    const anon = await app.inject({ method: "POST", url: "/v1/me/push-token", payload: { token: "f".repeat(40), platform: "ios" } });
    expect(anon.statusCode).toBe(401);
    await app.close();
  });
});
