import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

import { authRoutes } from "../src/routes/auth.js";
import { getRedis } from "../src/redis.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { SUPPORTED_EMAIL_LOCALES, mfaResetNoticeEmail, securityChangeEmail } from "../src/lib/email/templates.js";
import { hashRecoveryCode } from "../src/lib/mfaRecovery.js";
import { AUTH_RATE_LIMIT } from "../src/lib/rateLimits.js";
import { decryptSecret, encryptSecret } from "../src/lib/secretVault.js";
import { sendDueSecurityChangeNotices, settleSecurityChangeNotices } from "../src/lib/securityNotices.js";
import { totpAtCounter } from "../src/lib/totp.js";

/**
 * #894: what a new authenticator and new recovery codes ask for, when a new authenticator starts to count, and the
 * email afterwards. The account, the recovery codes and Redis live in memory here, and a failed transaction puts the
 * account and the codes back.
 */

const PASSWORD = "CorrectHorseBatteryStaple!";
const EMAIL = "parent@example.com";
const OLD = "JBSWY3DPEHPK3PXP";
const NOW = new Date("2026-12-28T06:00:05Z");
const MINUTE = 60_000;

type App = Awaited<ReturnType<typeof buildApp>>;
let app: App;
let account: Record<string, unknown> & { mfaSecret: string | null; sessionVersion: number };
let codes: Array<Record<string, unknown> & { id: string; codeHash: string; usedAt: Date | null }>;
let sent: EmailMessage[];
let mailWorks: boolean;
let passwordHash: string;

const counter = () => Math.floor(Date.now() / 1000 / 30);
const oldCode = (step = 0) => totpAtCounter(OLD, counter() + step);
const redis = () => getRedis() as unknown as MockRedis;

/** One signed-in phone. Its `jti` tells it from another one. */
const session = (jti = "phone-a") => ({
  authorization: `Bearer ${app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent", jti, sv: account.sessionVersion })}`,
});
const post = (path: string, payload: Record<string, unknown>, headers: Record<string, string> = session()) =>
  app.inject({ method: "POST", url: `/v1/auth${path}`, headers: { "accept-language": "en", ...headers }, payload });
const enroll = (payload: Record<string, unknown> = { password: PASSWORD, code: oldCode() }, headers?: Record<string, string>) =>
  post("/mfa/enroll", payload, headers);
const verify = (secret: string, headers?: Record<string, string>, step = 0) =>
  post("/mfa/verify", { code: totpAtCounter(secret, counter() + step) }, headers);
const login = (code: string) => post("/login", { email: EMAIL, password: PASSWORD, code }, {});

function wireRedis() {
  const store = new Map<string, { value: string; until: number }>();
  const live = (key: string) => {
    const entry = store.get(key);
    if (entry && entry.until <= Date.now()) store.delete(key);
    return store.get(key) ?? null;
  };
  const r = redis();
  r.hashes.clear();
  r.get.mockImplementation(async (key: string) => live(key)?.value ?? null);
  r.set.mockImplementation(async (...args: unknown[]) => {
    const key = String(args[0]);
    if (args.includes("NX") && live(key)) return null;
    const ex = args.indexOf("EX");
    store.set(key, { value: String(args[1]), until: ex === -1 ? Infinity : Date.now() + Number(args[ex + 1]) * 1000 });
    return "OK";
  });
  r.del.mockImplementation(async (...keys: string[]) => keys.filter((key) => store.delete(key)).length);
  r.incrby.mockImplementation(async (key: string, by: number) => {
    const entry = live(key);
    const value = Number(entry?.value ?? 0) + by;
    store.set(key, { value: String(value), until: entry?.until ?? Infinity });
    return value;
  });
}

beforeEach(async () => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(NOW);
  resetPrismaMock();
  wireRedis();
  passwordHash ??= await argon2.hash(PASSWORD);
  sent = [];
  mailWorks = true;
  setEmailSender({
    name: "capture",
    configured: true,
    send: async (message: EmailMessage) => {
      if (!mailWorks) return { ok: false as const, reason: "provider_unavailable", retryable: true };
      sent.push(message);
      return { ok: true as const };
    },
  } as never);
  account = {
    id: "parent-1", familyId: "fam-1", email: EMAIL, displayName: "Parent", role: "owner", permissions: [], passwordHash,
    mfaEnabled: true, mfaSmsEnabled: false, mfaSecret: encryptSecret(OLD), sessionVersion: 0, lastSecurityChangeAt: null,
    phoneNumber: "+971500000000", locale: "en", family: { timezone: "Asia/Dubai" },
  };
  codes = [{ id: "old-1", parentId: "parent-1", codeHash: hashRecoveryCode("AAAA-BBBB-CCCC-DDDD"), usedAt: null }];
  prismaMock.parent.findUnique.mockImplementation(async () => (account.gone ? null : { ...account }));
  prismaMock.parent.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const { sessionVersion, ...rest } = data;
    Object.assign(account, rest);
    if (sessionVersion) account.sessionVersion += 1;
    return { ...account };
  });
  const table = prismaMock.parentMfaRecoveryCode;
  table.count.mockImplementation(async () => codes.filter((c) => !c.usedAt).length);
  table.findFirst.mockImplementation(async ({ where }: { where: { codeHash: string } }) =>
    codes.find((c) => c.codeHash === where.codeHash && !c.usedAt) ?? null);
  table.updateMany.mockImplementation(async ({ where, data }: { where: { id: string }; data: { usedAt: Date } }) => {
    const row = codes.find((c) => c.id === where.id && !c.usedAt);
    if (row) row.usedAt = data.usedAt;
    return { count: row ? 1 : 0 };
  });
  table.deleteMany.mockImplementation(async ({ where }: { where: { id?: { not: string } } }) => {
    codes = codes.filter((c) => where.id?.not === c.id);
    return { count: 1 };
  });
  table.createMany.mockImplementation(async ({ data }: { data: Array<{ codeHash: string }> }) => {
    codes.push(...data.map((row, i) => ({ ...row, id: `new-${codes.length + i}`, usedAt: null })));
    return { count: data.length };
  });
  prismaMock.$transaction.mockImplementation(async (work: unknown) => {
    if (typeof work !== "function") return Promise.all(work as Promise<unknown>[]);
    const before = { account: { ...account }, codes: codes.map((c) => ({ ...c })) };
    try {
      return await (work as (tx: unknown) => Promise<unknown>)(prismaMock);
    } catch (err) {
      account = before.account;
      codes = before.codes;
      throw err;
    }
  });
  app = await buildApp(authRoutes, "/v1/auth");
});

afterEach(async () => {
  await settleSecurityChangeNotices();
  await app.close();
  setEmailSender(null);
  vi.useRealTimers();
});

describe("what a new authenticator and new recovery codes ask for", () => {
  it.each(["/mfa/enroll", "/mfa/recovery-codes"])("%s: the password alone is enough only without an authenticator", async (path) => {
    expect((await post(path, { password: PASSWORD })).statusCode).toBe(401);
    // Text messages only.
    Object.assign(account, { mfaSecret: null, mfaSmsEnabled: true });
    expect((await post(path, {})).statusCode).toBe(401);
    expect((await post(path, { password: PASSWORD })).statusCode).toBe(200);
    // No second step at all, and a set-up from before #894 that was never finished.
    for (const mfaSecret of [null, encryptSecret(OLD)]) {
      Object.assign(account, { mfaEnabled: false, mfaSmsEnabled: false, mfaSecret });
      expect((await post(path, {})).statusCode).toBe(401);
      expect((await post(path, { password: PASSWORD })).statusCode).toBe(200);
    }
  });

  it("a Parent app from before #894: one of the two alone is refused, both together work", async () => {
    // It asks without a proof first, and then sends what the parent filled in, an empty field left out.
    const bodies = [{}, { password: PASSWORD }, { code: oldCode() }, { password: PASSWORD, code: oldCode() }];
    for (const path of ["/mfa/enroll", "/mfa/recovery-codes"]) {
      const answers = [];
      for (const body of bodies) answers.push(await post(path, "code" in body ? { ...body, code: oldCode(path === "/mfa/enroll" ? 0 : 1) } : body));
      expect(answers.map((r) => r.statusCode)).toEqual([401, 401, 401, 200]);
      for (const refused of answers.slice(0, 3)) expect(refused.json()).toEqual({ error: "reauth_required" });
    }
  });

  it("a code that already signed in is not a proof", async () => {
    const code = oldCode();
    expect((await login(code)).statusCode).toBe(200);
    expect((await enroll({ password: PASSWORD, code })).statusCode).toBe(401);
    expect((await enroll({ password: PASSWORD, code: oldCode(1) })).statusCode).toBe(200);
  });

  it("wrong proofs count for both routes together, and right ones don't count", async () => {
    expect((await enroll()).statusCode).toBe(200);
    for (let i = 0; i < AUTH_RATE_LIMIT.max; i += 1) {
      const res = await post(i % 2 ? "/mfa/enroll" : "/mfa/recovery-codes", { password: PASSWORD, code: "000000" });
      expect(res.statusCode).toBe(401);
    }
    for (const path of ["/mfa/enroll", "/mfa/recovery-codes"]) {
      const res = await post(path, { password: PASSWORD, code: oldCode(1) });
      expect(res.statusCode).toBe(429);
      expect(res.json()).toEqual({ error: "too_many_attempts" });
    }
  });

  it("a wrong code at sign-in counts with them, a wrong password there doesn't, and sign-in itself stays open", async () => {
    for (let i = 0; i < AUTH_RATE_LIMIT.max; i += 1) {
      expect((await post("/login", { email: EMAIL, password: "WrongHorseBatteryStaple!", code: "000000" }, {})).statusCode).toBe(401);
    }
    expect((await enroll()).statusCode).toBe(200);
    for (let i = 0; i < AUTH_RATE_LIMIT.max; i += 1) expect((await login("000000")).statusCode).toBe(401);
    expect((await enroll({ password: PASSWORD, code: oldCode(1) })).statusCode).toBe(429);
    expect((await login(oldCode(1))).statusCode).toBe(200);
  });

  it("wrong proofs at the same moment can't slip past the count", async () => {
    const all = await Promise.all(Array.from({ length: AUTH_RATE_LIMIT.max + 5 }, () => enroll({ password: PASSWORD, code: "000000" })));
    expect(all.filter((r) => r.statusCode === 401)).toHaveLength(AUTH_RATE_LIMIT.max);
    expect(all.filter((r) => r.statusCode === 429)).toHaveLength(5);
  });
});

describe("a new authenticator waits", () => {
  it("and until it is accepted the old one alone counts", async () => {
    const secret = (await enroll()).json().secret as string;
    expect(decryptSecret(account.mfaSecret)).toBe(OLD);
    expect(account).toMatchObject({ sessionVersion: 0, lastSecurityChangeAt: null });
    expect(codes).toHaveLength(1);
    expect((await login(totpAtCounter(secret, counter() + 1))).statusCode).toBe(401);
    expect((await login(oldCode(1))).statusCode).toBe(200);
  });

  it("15 minutes and no longer", async () => {
    const secret = (await enroll()).json().secret as string;
    vi.setSystemTime(NOW.getTime() + 15 * MINUTE);
    const late = await verify(secret);
    expect(late.statusCode).toBe(400);
    expect(late.json().error).toBe("mfa_not_enrolled");

    const again = (await enroll()).json().secret as string;
    vi.setSystemTime(NOW.getTime() + 30 * MINUTE - 1000);
    expect((await verify(again)).statusCode).toBe(200);
  });

  it("for the session that asked, not for another one", async () => {
    const secret = (await enroll()).json().secret as string;
    expect((await verify(secret, session("phone-b"))).statusCode).toBe(400);
    expect(decryptSecret(account.mfaSecret)).toBe(OLD);
    expect((await verify(secret)).statusCode).toBe(200);
  });

  it("and a second request replaces the first, also at the same moment", async () => {
    const first = (await enroll()).json().secret as string;
    const second = (await enroll({ password: PASSWORD, code: oldCode(1) })).json().secret as string;
    expect((await verify(first)).statusCode).toBe(401);
    expect((await verify(second)).statusCode).toBe(200);
    expect(decryptSecret(account.mfaSecret)).toBe(second);

    Object.assign(account, { mfaEnabled: false, mfaSecret: null });
    const both = await Promise.all([enroll({ password: PASSWORD }), enroll({ password: PASSWORD })]);
    const results = [];
    for (const res of both) results.push((await verify(res.json().secret)).statusCode);
    expect(results.filter((status) => status === 200)).toHaveLength(1);
  });
});

describe("accepting it", () => {
  it("changes the account, starts the 24 hours, signs the others out and voids the old codes in one step", async () => {
    const other = session("phone-b");
    const secret = (await enroll()).json().secret as string;
    // In the same 30 seconds as the code from the old one.
    const res = await verify(secret);
    expect(res.statusCode).toBe(200);
    expect(decryptSecret(account.mfaSecret)).toBe(secret);
    expect(account).toMatchObject({ mfaEnabled: true, sessionVersion: 1, lastSecurityChangeAt: NOW });
    const writes = prismaMock.parent.update.mock.calls.map((call) => (call[0] as { data: object }).data);
    expect(writes).toHaveLength(1);
    expect(Object.keys(writes[0]).sort()).toEqual(["lastSecurityChangeAt", "mfaEnabled", "mfaSecret", "sessionVersion"]);
    expect(codes.map((c) => c.codeHash)).toEqual((res.json().recoveryCodes as string[]).map((c) => hashRecoveryCode(c)));

    expect((await enroll({ password: PASSWORD }, other)).json().error).not.toBe("reauth_required");
    expect((await login(oldCode(1))).statusCode).toBe(401);
    // The accepted code is used up, the next one signs in.
    expect((await login(totpAtCounter(secret, counter()))).statusCode).toBe(401);
    expect((await login(totpAtCounter(secret, counter() + 1))).statusCode).toBe(200);
  });

  it("never makes a used code of the old one work again, also when the database fails", async () => {
    // The old one's next code is used first, the new one's code is from the step before.
    const used = oldCode(1);
    const secret = (await enroll({ password: PASSWORD, code: used })).json().secret as string;
    prismaMock.parentMfaRecoveryCode.createMany.mockRejectedValueOnce(new Error("database"));
    expect((await verify(secret, undefined, -1)).statusCode).toBe(500);
    expect((await login(used)).statusCode).toBe(401);
    expect((await login(oldCode())).statusCode).toBe(401);
  });

  it("leaves everything as it was when the database fails, and the parent can type a code again", async () => {
    const secret = (await enroll()).json().secret as string;
    prismaMock.parentMfaRecoveryCode.createMany.mockRejectedValueOnce(new Error("database"));
    expect((await verify(secret)).statusCode).toBe(500);
    expect(decryptSecret(account.mfaSecret)).toBe(OLD);
    expect(account).toMatchObject({ sessionVersion: 0, lastSecurityChangeAt: null });
    expect(codes.map((c) => c.id)).toEqual(["old-1"]);
    await settleSecurityChangeNotices();
    expect(sent).toHaveLength(0);
    expect((await verify(secret, undefined, 1)).statusCode).toBe(200);
  });

  it("happens once for two requests with the same code", async () => {
    const secret = (await enroll()).json().secret as string;
    // Hold each one after its code was found right, until both are there.
    let release = () => {};
    const bothThere = new Promise<void>((resolve) => { release = resolve; });
    const set = redis().set.getMockImplementation()!;
    let arrived = 0;
    redis().set.mockImplementation(async (...args: unknown[]) => {
      if (String(args[0]).startsWith("mfa:lastcounter:")) {
        if (++arrived === 2) release();
        await bothThere;
      }
      return set(...args);
    });
    const both = await Promise.all([verify(secret), verify(secret)]);
    expect(both.filter((r) => r.statusCode === 200)).toHaveLength(1);
    expect(account.sessionVersion).toBe(1);
    expect(codes).toHaveLength(10);
    await settleSecurityChangeNotices();
    expect(sent).toHaveLength(1);
  });

  it("works with a recovery code for a parent who lost the old one, once, and keeps its 24 hours", async () => {
    const recover = () => post("/mfa/recover", { email: EMAIL, password: PASSWORD, code: "AAAA-BBBB-CCCC-DDDD" }, {});
    const recovered = await recover();
    expect(recovered.statusCode).toBe(200);
    expect((await recover()).statusCode).toBe(401);
    account.lastSecurityChangeAt = null;
    const token = { authorization: `Bearer ${recovered.json().recoveryToken}` };
    // No password and no old code.
    const secret = (await enroll({}, token)).json().secret as string;
    expect((await verify(secret, token)).statusCode).toBe(200);
    expect(decryptSecret(account.mfaSecret)).toBe(secret);
    expect(account.lastSecurityChangeAt).toEqual(NOW);
  });
});

describe("the email", () => {
  const mail = async () => {
    await settleSecurityChangeNotices();
    return sent;
  };

  it("says which of the three it was and when, with no code, phone or link in it", async () => {
    const issued = (await post("/mfa/recovery-codes", { password: PASSWORD, code: oldCode() })).json().recoveryCodes as string[];
    expect((await mail()).map((m) => m.subject)).toEqual(["New recovery codes were created for your account"]);
    const secret = (await enroll({ password: PASSWORD, code: oldCode(1) })).json().secret as string;
    // Asking for one changes nothing, so it sends nothing.
    expect(await mail()).toHaveLength(1);
    expect((await verify(secret)).statusCode).toBe(200);
    expect((await mail()).at(-1)!.subject).toBe("Your authenticator app was changed");
    Object.assign(account, { mfaEnabled: false, mfaSecret: null });
    const added = (await enroll({ password: PASSWORD })).json().secret as string;
    expect((await verify(added)).statusCode).toBe(200);
    expect((await mail()).at(-1)!.subject).toBe("An authenticator app was added to your account");

    expect(sent).toHaveLength(3);
    for (const message of sent) {
      expect(message.to).toBe(EMAIL);
      expect(message.text).toContain("10:00");
      expect(message.text).toContain("If it wasn't you");
      for (const secretText of [...issued, secret, added, "500000000"]) expect(message.text + message.html).not.toContain(secretText);
      expect(message.text).not.toMatch(/https?:/);
    }
  });

  it("also comes when text-message codes make the first recovery codes, and not when there are some", async () => {
    Object.assign(account, { mfaEnabled: false, mfaSecret: null, phoneVerifiedAt: NOW });
    codes = [];
    const first = await post("/mfa/sms/enable", { password: PASSWORD });
    expect(first.json().recoveryCodes).toHaveLength(10);
    expect((await mail()).map((m) => m.subject)).toEqual(["New recovery codes were created for your account"]);
    expect((await post("/mfa/sms/enable", { password: PASSWORD })).statusCode).toBe(200);
    expect(await mail()).toHaveLength(1);
  });

  it("is sent later when it fails, once, and the change stands", async () => {
    mailWorks = false;
    const res = await post("/mfa/recovery-codes", { password: PASSWORD, code: oldCode() });
    expect(res.statusCode).toBe(200);
    expect(res.json().recoveryCodes).toHaveLength(10);
    expect(await mail()).toHaveLength(0);
    expect(JSON.stringify([...redis().hashes.values()])).not.toContain(EMAIL);

    expect(await sendDueSecurityChangeNotices()).toBe(0);
    mailWorks = true;
    vi.setSystemTime(NOW.getTime() + 5 * MINUTE);
    expect(await sendDueSecurityChangeNotices()).toBe(1);
    // It says when the change was, not when the email went out.
    expect(sent[0].text).toContain("10:00");
    vi.setSystemTime(NOW.getTime() + 60 * MINUTE);
    expect(await sendDueSecurityChangeNotices()).toBe(0);
    expect(sent).toHaveLength(1);
  });

  it("is given up after a day, and when the account is gone", async () => {
    mailWorks = false;
    await post("/mfa/recovery-codes", { password: PASSWORD, code: oldCode() });
    await settleSecurityChangeNotices();
    mailWorks = true;
    expect(await sendDueSecurityChangeNotices(new Date(NOW.getTime() + 24 * 60 * MINUTE + 1))).toBe(0);
    expect(await sendDueSecurityChangeNotices()).toBe(0);

    mailWorks = false;
    await post("/mfa/recovery-codes", { password: PASSWORD, code: oldCode(1) });
    await settleSecurityChangeNotices();
    mailWorks = true;
    account.gone = true;
    expect(await sendDueSecurityChangeNotices()).toBe(0);
    expect(Object.keys(redis().hashes.get("mfa:change:due") ?? {})).toHaveLength(0);
    expect(sent).toHaveLength(0);
  });

  it("never holds the answer up", async () => {
    let release = () => {};
    const blocked = new Promise<void>((resolve) => { release = resolve; });
    setEmailSender({ name: "slow", configured: true, send: async () => (await blocked, { ok: true as const }) } as never);
    expect((await post("/mfa/recovery-codes", { password: PASSWORD, code: oldCode() })).statusCode).toBe(200);
    release();
  });

  it("says first to make the mailbox safe, then to choose a new OSRA password", () => {
    const first = "If it wasn't you, first change the password of your email account and sign out all other devices there. Then open OSRA";
    const changed = securityChangeEmail(EMAIL, { what: "authenticator_replaced", at: NOW }, "en");
    const reset = (about: string | null) =>
      mfaResetNoticeEmail(EMAIL, { stage: "done", about, at: NOW, daysToFinish: 7, cancelLink: "https://example.test/cancel" }, "en");
    expect(changed.text).toContain(first);
    expect(reset(null).text).toContain(first);
    // It is about the reader's own mailbox, so the other parents don't get it.
    expect(reset("Sam").text).not.toContain("email account");
  });

  it("is written in every language", () => {
    for (const lang of SUPPORTED_EMAIL_LOCALES) {
      for (const what of ["authenticator_added", "authenticator_replaced", "recovery_codes"] as const) {
        const message = securityChangeEmail(EMAIL, { what, at: NOW, timeZone: "Asia/Dubai" }, lang);
        expect(message.text).not.toContain("{");
        if (lang !== "en") expect(message.subject).not.toBe(securityChangeEmail(EMAIL, { what, at: NOW }, "en").subject);
      }
    }
  });
});

it("needs a session or a recovery token", async () => {
  expect((await post("/mfa/enroll", { password: PASSWORD, code: oldCode() }, {})).statusCode).toBe(401);
  expect((await post("/mfa/recovery-codes", { password: PASSWORD, code: oldCode() }, {})).statusCode).toBe(401);
  expect((await enroll(undefined, authHeader(app))).statusCode).toBe(200);
});
