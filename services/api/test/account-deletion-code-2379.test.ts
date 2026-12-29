import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { accountRoutes, settleDeletionRequests } from "../src/routes/account.js";
import { authRoutes } from "../src/routes/auth.js";
import { FAMILY_SCOPED_DELETES } from "../src/lib/accountDeletion.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { settleFamilyDeletedMails } from "../src/lib/familyDeletedMail.js";
import { hashRecoveryCode } from "../src/lib/mfaRecovery.js";
import { setOtpSender, type OtpMessage } from "../src/lib/otp/index.js";
import { computePhoneChallengeDigest, resetPhoneMfaFallbackState } from "../src/lib/phoneMfa.js";
import { CHILD_SCOPED_DELETE_ORDER } from "../src/lib/usageModel.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #2379: a parent with two steps and no authenticator deletes the account on the web page, with the mailed
 * link, the password, and a code sent to their phone or one recovery code. Ahmed's six conditions
 * (osra#2379, 26 Dec) are the rows C1 to C6.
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
    smembers: async () => [], sadd: async () => 1, srem: async () => 1, publish: async () => 0, eval: async () => null,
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
const OWNER = {
  id: "parent-1", familyId: "fam-1", email: "owner@example.com", displayName: "Owner", role: "owner", permissions: [] as string[],
  passwordHash: "argon2$owner", mfaEnabled: true, mfaSecret: null as string | null, mfaSmsEnabled: true,
  phoneNumber: PHONE as string | null, phoneVerifiedAt: new Date(Date.now() - 48 * HOUR) as Date | null, sessionVersion: 3,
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

let parent: typeof OWNER;
let links: Row[];
let challenges: Row[];
let recovery: Row[];
const mails: EmailMessage[] = [];
const codes: OtpMessage[] = [];
let otpStatus: "accepted" | "temporarily_failed" | "permanently_failed";

beforeEach(() => {
  resetPrismaMock();
  resetPhoneMfaFallbackState();
  store.clear();
  vi.mocked(argon2.verify).mockReset().mockImplementation(async (_h, given) => given === PASSWORD);
  mails.length = 0;
  codes.length = 0;
  otpStatus = "accepted";
  setEmailSender({ name: "test", send: async (m) => { mails.push(m); return { ok: true }; } });
  setOtpSender({ name: "test", channel: "sms", sendOtp: async (m) => { codes.push(m); return { status: otpStatus } as never; } });
  for (const model of new Set([...CHILD_SCOPED_DELETE_ORDER, ...Object.keys(FAMILY_SCOPED_DELETES)])) {
    if (model !== "child") (prismaMock as unknown as Record<string, Record<string, ReturnType<typeof vi.fn>>>)[model].deleteMany.mockResolvedValue({ count: 1 });
  }
  links = table("accountDeletionToken", { id: "", usedAt: null });
  challenges = table("phoneVerificationChallenge", { id: "", attempts: 0, lockedAt: null, usedAt: null, invalidatedAt: null, parentSessionVersion: null });
  recovery = table("parentMfaRecoveryCode", { id: "", usedAt: null });
  recovery.push({ id: "rc-1", parentId: OWNER.id, codeHash: hashRecoveryCode(RECOVERY), usedAt: null });
  parent = { ...OWNER };
  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: Where }) =>
    where.id === parent.id || where.email === parent.email ? { ...parent } : null);
  prismaMock.parent.findMany.mockResolvedValue([{ id: OWNER.id, email: OWNER.email }]);
  prismaMock.child.findMany.mockResolvedValue([{ id: "child-1" }]);
  prismaMock.family.findUnique.mockResolvedValue({ timezone: "Asia/Dubai" });
});
afterEach(() => {
  setEmailSender(null);
  setOtpSender(null);
});

type App = Awaited<ReturnType<typeof buildApp>>;
const app = () => buildApp(accountRoutes, "/v1/account");
const post = (a: App, fields: Record<string, string>) =>
  a.inject({
    method: "POST", url: "/v1/account/delete/confirm",
    headers: { "content-type": "application/x-www-form-urlencoded" }, payload: new URLSearchParams(fields).toString(),
  });
const get = (a: App, token: string, extra = "") => a.inject({ method: "GET", url: `/v1/account/delete/confirm?token=${token}${extra}` });
async function newLink(a: App): Promise<string> {
  for (const l of links) l.createdAt = new Date(Date.now() - 2 * 60 * 1000); // past the one-minute mail pause
  await a.inject({ method: "POST", url: "/v1/account/deletion-request", payload: { email: parent.email } });
  await settleDeletionRequests();
  return /token=([a-f0-9]{64})/.exec(mails.at(-1)!.text)![1]!;
}
const password = (a: App, token: string, value = PASSWORD) => post(a, { token, step: "password", password: value });
const code = (a: App, token: string, smsCode: string) => post(a, { token, step: "code", smsCode });
const useRecovery = (a: App, token: string, recoveryCode = RECOVERY, pw = PASSWORD) => post(a, { token, step: "recovery", password: pw, recoveryCode });
const other = (c: string) => (c === "111111" ? "222222" : "111111");
/** Let the next code go out: the sending pause is 60 seconds and has its own tests. */
const pauseOver = () => store.delete(`sms:2fa:cooldown:${OWNER.id}:delete_account`);
const expectKept = () => {
  expect(prismaMock.family.delete).not.toHaveBeenCalled();
  expect(prismaMock.child.delete).not.toHaveBeenCalled();
};

// The random link token can contain the last four digits. Only its two exact HTML slots are exempt.
function checkNoPhoneHint(body: string, token: string) {
  expect(token).toMatch(/^[0-9a-f]{64}$/);
  const page = body
    .replaceAll('<input type="hidden" name="token" value="' + token + '">', "")
    .replaceAll('href="/v1/account/delete/confirm?token=' + token + '"', "")
    .replaceAll('href="/v1/account/delete/confirm?token=' + token + '&amp;way=recovery"', "");
  expect(page).not.toMatch(/\*{2}|0001/);
}

it("accepts the digits only inside the issued token in the form and recovery links", () => {
  const token = "a".repeat(60) + "0001";
  const page = '<input type="hidden" name="token" value="' + token + '">' +
    '<a href="/v1/account/delete/confirm?token=' + token + '&amp;way=recovery">Recovery</a>';
  checkNoPhoneHint(page, token);
  // A visible hint, a mask, a visible copy of this token or a different token must still fail.
  for (const hint of ["0001", "**", token]) expect(() => checkNoPhoneHint(page + hint, token)).toThrow();
  expect(() => checkNoPhoneHint(page, "b".repeat(64))).toThrow();
});

describe("#2379 deleting the account on the web page without an authenticator", () => {
  it("link, password and the code from the phone delete the family", async () => {
    const a = await app();
    const token = await newLink(a);
    const start = await get(a, token);
    expect(start.body).toContain('name="password"');
    expect(start.body).not.toContain('name="mfaCode"');
    expect(codes).toHaveLength(0); // opening the page sends nothing

    const second = await password(a, token);
    expect(second.statusCode).toBe(200);
    expect(second.body).toContain('name="smsCode"');
    expect(second.headers["cache-control"]).toBe("no-store");
    expectKept();
    expect(codes).toMatchObject([{ to: PHONE, purpose: "delete_account" }]);
    expect(second.body).not.toContain(codes[0]!.code);
    expect(second.body).not.toContain(PHONE);

    const typed = `${codes[0]!.code.slice(0, 3)} ${codes[0]!.code.slice(3)}`;
    const done = await code(a, token, typed);
    expect(done.statusCode).toBe(200);
    expect(prismaMock.family.delete).toHaveBeenCalledTimes(1);
    expect((await code(a, token, typed)).statusCode).toBe(404); // the link is spent
  });

  it("the code page cannot be skipped: no code, a wrong code, or a code never sent deletes nothing", async () => {
    const a = await app();
    const token = await newLink(a);
    expect((await code(a, token, "123456")).statusCode).toBe(401);
    await password(a, token);
    expect((await code(a, token, "")).statusCode).toBe(401);
    const wrong = await code(a, token, other(codes[0]!.code));
    expect(wrong.statusCode).toBe(401);
    expect(wrong.body).toContain('name="smsCode"');
    expectKept();
    expect(links[0]!.usedAt).toBeNull();
    expect((await code(a, token, codes[0]!.code)).statusCode).toBe(200);
  });

  it("a recovery code works in place of the code from the phone, once, and only with the password", async () => {
    const a = await app();
    const token = await newLink(a);
    expect((await get(a, token, "&way=recovery")).body).toContain('name="recoveryCode"');
    expect((await useRecovery(a, token, RECOVERY, "wrong")).statusCode).toBe(401);
    expect(recovery[0]!.usedAt).toBeNull();
    expect((await useRecovery(a, token, "ABCD-1234-ABCD-9999")).statusCode).toBe(401);
    recovery[0]!.usedAt = new Date();
    expect((await useRecovery(a, token)).statusCode).toBe(401);
    expectKept();
    recovery[0]!.usedAt = null;
    expect((await useRecovery(a, token, RECOVERY.toLowerCase())).statusCode).toBe(200);
    expect(prismaMock.family.delete).toHaveBeenCalledTimes(1);
    expect(codes).toHaveLength(0);
  });

  it("an account with an authenticator gets no code and takes no recovery code here", async () => {
    parent.mfaSecret = "enc:secret";
    const a = await app();
    const token = await newLink(a);
    expect((await get(a, token, "&way=recovery")).body).toContain('name="mfaCode"');
    expect((await password(a, token)).statusCode).toBe(401);
    expect((await useRecovery(a, token)).statusCode).toBe(401);
    expect(codes).toHaveLength(0);
    expect(recovery[0]!.usedAt).toBeNull();
    expectKept();
  });

  it.each([
    ["the password (sessions version) changed", () => { parent.sessionVersion = 4; }],
    ["the phone changed", () => { parent.phoneNumber = "+971500000002"; }],
    ["an authenticator was set up", () => { parent.mfaSecret = "enc:secret"; }],
    ["text-message codes were turned off", () => { parent.mfaSmsEnabled = false; }],
  ])("a code sent before %s deletes nothing", async (_name, change) => {
    const a = await app();
    const token = await newLink(a);
    await password(a, token);
    change();
    expect([400, 401]).toContain((await code(a, token, codes[0]!.code)).statusCode);
    expectKept();
  });

  it("a second request within a minute sends no second message and shows the code page again", async () => {
    const a = await app();
    const token = await newLink(a);
    await password(a, token);
    const again = await password(a, token);
    expect(again.statusCode).toBe(429);
    expect(again.body).toContain('name="smsCode"');
    expect(codes).toHaveLength(1);
    expect((await code(a, token, codes[0]!.code)).statusCode).toBe(200);
  });

  it("a message that could not be sent leaves no live code and points to the recovery code", async () => {
    otpStatus = "temporarily_failed";
    const a = await app();
    const token = await newLink(a);
    const res = await password(a, token);
    expect(res.statusCode).toBe(503);
    expect(res.body).toContain('name="recoveryCode"');
    expect((await code(a, token, codes[0]!.code)).statusCode).toBe(401);
    expectKept();
  });

});

describe("#2379 Ahmed's conditions", () => {
  it("C1 a number verified less than 24 hours ago gets no code; a recovery code still works", async () => {
    parent.phoneVerifiedAt = new Date(Date.now() - 24 * HOUR + 60_000);
    const a = await app();
    const token = await newLink(a);
    const res = await password(a, token);
    expect(res.statusCode).toBe(409);
    expect(res.body).toContain("less than 24 hours ago");
    // The time it works from, in the family's zone, on a full minute that is not before the end of the wait.
    const shown = /try again after <bdi>(.+?) \(Asia\/Dubai\)<\/bdi>\./.exec(res.body)![1]!;
    const shownAt = Date.parse(`${shown.replace(",", "")} GMT+0400`);
    const until = parent.phoneVerifiedAt!.getTime() + 24 * HOUR;
    expect(shownAt).toBeGreaterThanOrEqual(until);
    expect(shownAt - until).toBeLessThan(60_000);
    expect(res.body).not.toContain("{time}");
    expect(res.body).toContain('name="recoveryCode"');
    expect(codes).toHaveLength(0);
    parent.phoneVerifiedAt = new Date(Date.now() - 24 * HOUR - 60_000);
    expect((await password(a, token)).statusCode).toBe(200);
    expect(codes).toHaveLength(1);
    parent.phoneVerifiedAt = new Date(); // verified again after the code went out
    expect((await code(a, token, codes[0]!.code)).statusCode).toBe(401);
    expectKept();
    expect((await useRecovery(a, token)).statusCode).toBe(200);
  });

  it("C2 a sign-in code deletes nothing, and a deletion code signs nobody in and changes no phone", async () => {
    const a = await app();
    const token = await newLink(a);
    const signIn = { challengeId: "ch-login", parentId: OWNER.id, purpose: "login" as const, targetPhone: PHONE, code: "135790" };
    challenges.push({
      id: "ch-login", parentId: OWNER.id, purpose: "login", targetPhone: PHONE, codeDigest: computePhoneChallengeDigest(signIn),
      expiresAt: new Date(Date.now() + HOUR), attempts: 0, lockedAt: null, usedAt: null, invalidatedAt: null, parentSessionVersion: 3,
    });
    expect((await code(a, token, "135790")).statusCode).toBe(401);
    expectKept();
    expect(challenges[0]!.usedAt).toBeNull();

    await password(a, token);
    const mine = challenges.at(-1)!;
    const auth = await buildApp(authRoutes, "/v1/auth");
    const login = await auth.inject({ method: "POST", url: "/v1/auth/login/sms-verify", payload: { challengeId: mine.id, code: codes[0]!.code } });
    expect(login.statusCode).toBe(401);
    expect(login.json()).toEqual({ error: "invalid_or_expired_challenge" });
    const phone = await auth.inject({
      method: "POST", url: "/v1/auth/phone/confirm", headers: authHeader(auth), payload: { challengeId: mine.id, code: codes[0]!.code },
    });
    expect(phone.statusCode).toBe(401);
    expect(mine.usedAt).toBeNull();
    expect(mine.attempts).toBe(0);
  });

  it("C3 the code belongs to one link: a new link ends it, and even an open row fails with another link", async () => {
    const a = await app();
    await password(a, await newLink(a));
    const second = await newLink(a);
    expect(challenges[0]!.invalidatedAt).toBeInstanceOf(Date);
    expect((await code(a, second, codes[0]!.code)).statusCode).toBe(401);
    challenges[0]!.invalidatedAt = null; // as if the new link had not ended it
    expect((await code(a, second, codes[0]!.code)).statusCode).toBe(401);
    expect(challenges[0]!.usedAt).toBeNull();
    expectKept();
  });

  it("C3 wrong codes count for the account: ten in all, over any number of links and both kinds of code", async () => {
    const a = await app();
    let token = await newLink(a);
    for (let i = 0; i < 4; i++) await useRecovery(a, token, "ABCD-1234-ABCD-9999");
    await password(a, token);
    for (let i = 0; i < 4; i++) expect((await code(a, token, other(codes[0]!.code))).statusCode).toBe(401);
    token = await newLink(a);
    pauseOver();
    await password(a, token);
    expect((await code(a, token, other(codes[1]!.code))).statusCode).toBe(401);
    expect((await code(a, token, other(codes[1]!.code))).statusCode).toBe(429);
    token = await newLink(a);
    pauseOver();
    expect((await password(a, token)).statusCode).toBe(429);
    expect((await useRecovery(a, token)).statusCode).toBe(429);
    expect(codes).toHaveLength(2);
    expect(recovery[0]!.usedAt).toBeNull();
    expectKept();
  });

  it("C4 until link and password are right, an account without a phone gets the very same pages", async () => {
    const a = await app();
    const token = await newLink(a);
    const pages = async () => [
      (await get(a, token)).body, (await get(a, token, "&way=recovery")).body,
      (await password(a, token, "wrong")).body, (await useRecovery(a, token, RECOVERY, "wrong")).body,
    ];
    const withPhone = await pages();
    parent.phoneNumber = null;
    parent.phoneVerifiedAt = null;
    parent.mfaSmsEnabled = false;
    expect(await pages()).toEqual(withPhone);
    for (const body of withPhone) checkNoPhoneHint(body, token);
    expect(codes).toHaveLength(0);
    const right = await password(a, token);
    expect(right.statusCode).toBe(409);
    expect(right.body).toContain("no phone number");
    expect(right.body).not.toContain("Get a code on your phone instead");
  });

  it("C5 one mail after the deletion says what and when, and where to write", async () => {
    const a = await app();
    const token = await newLink(a);
    await password(a, token);
    mails.length = 0;
    await code(a, token, codes[0]!.code);
    await settleFamilyDeletedMails();
    expect(mails).toHaveLength(1);
    expect(mails[0]!.to).toBe(OWNER.email);
    expect(mails[0]!.subject).toContain("Your family and its data were deleted");
    expect(mails[0]!.text).toContain("Your family and its data were deleted");
    expect(mails[0]!.text).toContain("The family and all its data were deleted on");
    expect(mails[0]!.text).toContain("Asia/Dubai");
    expect(mails[0]!.text).toContain("support@osratech.com");
    expect(mails[0]!.text).not.toContain("{");
    expect(mails[0]!.text).not.toContain(PHONE);
  });

  it("C5 a mail that fails, or a refused deletion, changes nothing else", async () => {
    const a = await app();
    const token = await newLink(a);
    await password(a, token);
    mails.length = 0;
    await code(a, token, other(codes[0]!.code));
    await settleFamilyDeletedMails();
    expect(mails).toHaveLength(0);
    setEmailSender({ name: "down", send: async () => { throw new Error("down"); } });
    expect((await code(a, token, codes[0]!.code)).statusCode).toBe(200);
  });

  it("C6 a co-parent deletes only their own account", async () => {
    parent.role = "co-parent";
    const a = await app();
    const token = await newLink(a);
    const page = await password(a, token);
    expect(page.body).toContain("Delete my account");
    mails.length = 0;
    expect((await code(a, token, codes[0]!.code)).statusCode).toBe(200);
    expectKept();
    expect(prismaMock.parent.deleteMany).toHaveBeenCalledWith({ where: { id: OWNER.id } });
    expect(mails[0]!.text).toContain("Your account was deleted on");
    expect(mails[0]!.subject).toContain("Your OSRA account was deleted");
    expect(mails[0]!.subject).not.toContain("family");
  });
});
