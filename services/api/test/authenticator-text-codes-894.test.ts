import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authRoutes } from "../src/routes/auth.js";
import { setEmailSender } from "../src/lib/email/index.js";
import { hashRecoveryCode } from "../src/lib/mfaRecovery.js";
import { setOtpSender, type OtpMessage } from "../src/lib/otp/index.js";
import { buildPhoneVerificationSmsBody, computePhoneChallengeDigest, resetPhoneMfaFallbackState } from "../src/lib/phoneMfa.js";
import { AUTH_RATE_LIMIT } from "../src/lib/rateLimits.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #894: a parent with two steps and no authenticator adds one, or makes new recovery codes, with the password and a code
 * sent to the phone they sign in with, or one unused recovery code.
 */

const store = vi.hoisted(() => new Map<string, string>());
vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("../src/redis.js", () => {
  const redis = {
    get: async (k: string) => store.get(k) ?? null,
    set: async (k: string, v: string, ...args: unknown[]) => {
      if (args.includes("NX") && store.has(k)) return null;
      store.set(k, v);
      return "OK";
    },
    incr: async (k: string) => { const n = Number(store.get(k) ?? "0") + 1; store.set(k, String(n)); return n; },
    expire: async () => 1,
    del: async (k: string) => (store.delete(k) ? 1 : 0),
    smembers: async () => [], sadd: async () => 1, srem: async () => 1, publish: async () => 0, eval: async (script: string, _n: number, k: string) => {
      const by = script.includes("return-proof-attempt") ? -1 : script.includes("take-proof-attempt") ? 1 : 0;
      if (by === 0) return null;
      const n = Number(store.get(k) ?? "0") + by;
      store.set(k, String(n));
      return n;
    },
    pipeline: () => { const p: Record<string, unknown> = { exec: async () => [] }; return new Proxy(p, { get: (t, k) => (k === "exec" ? t.exec : k === "then" ? undefined : () => p) }); },
  };
  return { getRedis: () => redis, publishJson: async () => undefined, getJson: async () => null, setJson: async () => undefined, setJsonNx: async () => true };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("argon2", () => ({ default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") } }));

const HOUR = 60 * 60 * 1000;
const PASSWORD = "CorrectHorseBatteryStaple!";
const PHONE = "+971500000001";
const RECOVERY = "ABCD-1234-ABCD-1234";
const PARENT = {
  id: "parent-1", familyId: "fam-1", email: "owner@example.com", displayName: "Owner", role: "owner", permissions: [] as string[],
  passwordHash: "argon2$owner", mfaEnabled: true, mfaSecret: null as string | null, mfaSmsEnabled: true,
  phoneNumber: PHONE as string | null, phoneVerifiedAt: new Date() as Date | null, sessionVersion: 3,
};

type Row = Record<string, unknown> & { id: string };
type Where = Record<string, unknown>;
const matches = (row: Row, where: Where) =>
  Object.entries(where).every(([key, cond]) => {
    const value = row[key] ?? null;
    if (cond === null || typeof cond !== "object" || cond instanceof Date) return value === cond;
    const c = cond as { gt?: Date; gte?: number; lt?: number; in?: unknown[] };
    if (c.in) return c.in.includes(value);
    if (c.gt) return (value as Date) > c.gt;
    if (c.gte !== undefined) return (value as number) >= c.gte;
    return (value as number) < c.lt!;
  });

/** A small table behind one prisma model, for the `where` and `data` shapes the code sends. */
function table(model: string, defaults: Row): Row[] {
  const rows: Row[] = [];
  let next = 0;
  const m = (prismaMock as unknown as Record<string, Record<string, ReturnType<typeof vi.fn>>>)[model];
  const newestFirst = () => [...rows].reverse();
  m.findUnique.mockImplementation(async ({ where }: { where: Where }) => { const r = rows.find((x) => matches(x, where)); return r ? { ...r } : null; });
  m.findFirst.mockImplementation(async ({ where }: { where: Where }) => { const r = newestFirst().find((x) => matches(x, where)); return r ? { ...r } : null; });
  m.count.mockImplementation(async ({ where }: { where: Where }) => rows.filter((r) => matches(r, where)).length);
  m.create.mockImplementation(async ({ data }: { data: Row }) => { const r = { ...defaults, ...data, id: data.id ?? `${model}-${++next}` }; rows.push(r); return r; });
  m.deleteMany.mockImplementation(async ({ where }: { where: Where }) => {
    const gone = rows.filter((r) => matches(r, where));
    for (const r of gone) rows.splice(rows.indexOf(r), 1);
    return { count: gone.length };
  });
  m.updateMany.mockImplementation(async ({ where, data }: { where: Where; data: Row }) => {
    const hit = rows.filter((r) => matches(r, where));
    for (const r of hit) for (const [k, v] of Object.entries(data)) {
      r[k] = v && typeof v === "object" && "increment" in v ? (r[k] as number) + (v as { increment: number }).increment : v;
    }
    return { count: hit.length };
  });
  return rows;
}

type App = Awaited<ReturnType<typeof buildApp>>;
let app: App;
let parent: typeof PARENT;
let challenges: Row[];
let recovery: Row[];
const codes: OtpMessage[] = [];
let otpStatus: "accepted" | "temporarily_failed";

beforeEach(async () => {
  resetPrismaMock();
  resetPhoneMfaFallbackState();
  store.clear();
  vi.mocked(argon2.verify).mockReset().mockImplementation(async (_h, given) => given === PASSWORD);
  codes.length = 0;
  otpStatus = "accepted";
  setEmailSender({ name: "test", send: async () => ({ ok: true }) });
  setOtpSender({ name: "test", channel: "sms", sendOtp: async (m) => { codes.push(m); return { status: otpStatus } as never; } });
  challenges = table("phoneVerificationChallenge", { id: "", attempts: 0, lockedAt: null, usedAt: null, invalidatedAt: null, parentSessionVersion: null });
  recovery = table("parentMfaRecoveryCode", { id: "", usedAt: null });
  recovery.push({ id: "rc-1", parentId: PARENT.id, codeHash: hashRecoveryCode(RECOVERY), usedAt: null });
  prismaMock.parentMfaRecoveryCode.createMany.mockResolvedValue({ count: 10 });
  prismaMock.$transaction.mockImplementation(async (work: unknown) =>
    typeof work === "function" ? (work as (tx: unknown) => unknown)(prismaMock) : Promise.all(work as Promise<unknown>[]));
  parent = { ...PARENT, phoneVerifiedAt: new Date(Date.now() - 48 * HOUR) };
  prismaMock.parent.findUnique.mockImplementation(async () => ({ ...parent }));
  app = await buildApp(authRoutes, "/v1/auth");
});
afterEach(() => {
  setEmailSender(null);
  setOtpSender(null);
});

const post = (path: string, payload: Record<string, unknown>, jti = "phone-a") =>
  app.inject({
    method: "POST", url: `/v1/auth${path}`, payload,
    headers: { authorization: `Bearer ${app.jwt.sign({ sub: parent.id, familyId: "fam-1", role: "parent", jti, sv: parent.sessionVersion })}` },
  });
const ask = (jti?: string, password = PASSWORD) => post("/mfa/change-code", { password }, jti);
const other = (c: string) => (c === "111111" ? "222222" : "111111");
const refused = { error: "reauth_required" };

describe.each(["/mfa/enroll", "/mfa/recovery-codes"])("%s with text-message codes only", (path) => {
  it("needs the password and the code from the message, and takes the code once", async () => {
    expect((await post(path, { password: PASSWORD })).json()).toEqual(refused);
    const sent = await ask();
    expect(sent.statusCode).toBe(200);
    expect(sent.body).not.toContain(PHONE);
    expect(sent.body).not.toContain(codes[0]!.code);
    expect(codes).toMatchObject([{ to: PHONE, purpose: "change_authenticator" }]);

    const code = codes[0]!.code;
    expect((await post(path, { code })).json()).toEqual(refused);
    expect((await post(path, { password: PASSWORD, code: other(code) })).json()).toEqual(refused);
    // A wrong password doesn't use the code up.
    expect((await post(path, { password: "wrong", code })).json()).toEqual(refused);
    expect((await post(path, { password: PASSWORD, code })).statusCode).toBe(200);
    expect((await post(path, { password: PASSWORD, code })).json()).toEqual(refused);
  });

  it("the code belongs to the session that asked", async () => {
    await ask("phone-a");
    const code = codes[0]!.code;
    expect((await post(path, { password: PASSWORD, code }, "phone-b")).json()).toEqual(refused);
    expect((await post(path, { password: PASSWORD, code }, "phone-a")).statusCode).toBe(200);
  });

  it.each(["login", "delete_account"] as const)("a %s code proves nothing here", async (purpose) => {
    const id = "challenge-x";
    challenges.push({
      id, parentId: parent.id, purpose, targetPhone: PHONE, attempts: 0, lockedAt: null, usedAt: null, invalidatedAt: null,
      createdAt: new Date(), expiresAt: new Date(Date.now() + HOUR), parentSessionVersion: 3,
      codeDigest: computePhoneChallengeDigest({ challengeId: id, parentId: parent.id, purpose, targetPhone: PHONE, code: "123456" }),
    });
    expect((await post(path, { password: PASSWORD, code: "123456" })).json()).toEqual(refused);
    expect(challenges[0]!.usedAt).toBeNull();
  });

  it("a recovery code works in its place, once, and only with the password", async () => {
    expect((await post(path, { password: "wrong", recoveryCode: RECOVERY })).json()).toEqual(refused);
    expect(recovery[0]!.usedAt).toBeNull();
    expect((await post(path, { password: PASSWORD, recoveryCode: "ZZZZ-ZZZZ-ZZZZ-ZZZZ" })).json()).toEqual(refused);
    expect((await post(path, { password: PASSWORD, recoveryCode: RECOVERY })).statusCode).toBe(200);
    expect((await post(path, { password: PASSWORD, recoveryCode: RECOVERY })).json()).toEqual(refused);
  });

  it("a code asked for before the sessions ended or the number changed is refused", async () => {
    await ask();
    parent.sessionVersion += 1;
    expect((await post(path, { password: PASSWORD, code: codes[0]!.code })).json()).toEqual(refused);

    store.clear();
    await ask();
    parent.phoneNumber = "+971500000009";
    expect((await post(path, { password: PASSWORD, code: codes[1]!.code })).json()).toEqual(refused);
  });

  it("with an authenticator, neither the message nor a recovery code replaces its code", async () => {
    await ask();
    parent.mfaSecret = encryptSecret("JBSWY3DPEHPK3PXP");
    expect((await post(path, { password: PASSWORD, code: codes[0]!.code })).json()).toEqual(refused);
    expect((await post(path, { password: PASSWORD, recoveryCode: RECOVERY })).json()).toEqual(refused);
    expect(recovery[0]!.usedAt).toBeNull();
  });
});

describe("/mfa/change-code", () => {
  it("sends nothing without the right password, and wrong ones share the count of the other routes", async () => {
    expect((await ask("phone-a", "wrong")).json()).toEqual(refused);
    expect(codes).toHaveLength(0);
    store.set(`mfa:proof:${parent.id}`, String(AUTH_RATE_LIMIT.max));
    expect((await ask()).statusCode).toBe(429);
    expect(codes).toHaveLength(0);
  });

  it("sends nothing to a number verified less than 24 hours ago, and says from when", async () => {
    parent.phoneVerifiedAt = new Date(Date.now() - HOUR);
    const res = await ask();
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "phone_too_new", availableAt: new Date(parent.phoneVerifiedAt.getTime() + 24 * HOUR).toISOString() });
    expect(codes).toHaveLength(0);
    expect((await post("/mfa/enroll", { password: PASSWORD, recoveryCode: RECOVERY })).statusCode).toBe(200);
  });

  it("is only for an account with two steps and no authenticator", async () => {
    parent.mfaSecret = encryptSecret("JBSWY3DPEHPK3PXP");
    expect((await ask()).json()).toEqual({ error: "code_not_needed" });
    Object.assign(parent, { mfaSecret: null, mfaEnabled: false, mfaSmsEnabled: false });
    expect((await ask()).json()).toEqual({ error: "code_not_needed" });
    expect(codes).toHaveLength(0);
  });

  it("waits a minute between two messages, and a failed one can be asked for again at once", async () => {
    otpStatus = "temporarily_failed";
    expect((await ask()).statusCode).toBe(503);
    otpStatus = "accepted";
    expect((await ask()).statusCode).toBe(200);
    expect((await ask()).json()).toEqual({ error: "sms_cooldown_active" });
    expect((await post("/mfa/enroll", { password: PASSWORD, code: codes[0]!.code })).statusCode).toBe(401);
  });

  it("the message says what the code is for", () => {
    const body = buildPhoneVerificationSmsBody("123456", "change_authenticator");
    expect(body).toContain("CHANGE your authenticator or recovery codes");
    expect(body).toContain("رمز تغيير تطبيق المصادقة");
  });
});
