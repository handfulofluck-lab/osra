import { readFileSync, readdirSync } from "node:fs";
import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { accountRoutes, settleDeletionRequests } from "../src/routes/account.js";
import { familyRoutes } from "../src/routes/family.js";
import { FAMILY_SCOPED_DELETES } from "../src/lib/accountDeletion.js";
import { setEmailSender, type EmailMessage, type EmailResult } from "../src/lib/email/index.js";
import { runFamilyWaits, settleFamilyWaits, stopFamilyWait } from "../src/lib/familyDeletionWait.js";
import { settleFamilyDeletedMails } from "../src/lib/familyDeletedMail.js";
import { setOtpSender } from "../src/lib/otp/index.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider } from "../src/lib/push/types.js";
import { setSmsSender, type SmsMessage } from "../src/lib/sms/index.js";
import { CHILD_SCOPED_DELETE_ORDER } from "../src/lib/usageModel.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * #2400: deleting the family after seven days. Ahmed's seven conditions of 28 December 2026 are the rows K1 to K7.
 * The days are written out here, not read from the code.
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
    del: async (...keys: string[]) => keys.filter((k) => store.delete(k)).length,
    smembers: async () => [], sadd: async () => 1, srem: async () => 1, publish: async () => 0, eval: async () => null,
    pipeline: () => { const p: Record<string, unknown> = { exec: async () => [] }; return new Proxy(p, { get: (t, k) => (k === "exec" ? t.exec : k === "then" ? undefined : () => p) }); },
  };
  return { getRedis: () => redis, publishJson: async () => undefined, getJson: async () => null, setJson: async () => undefined, setJsonNx: async () => true };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("argon2", () => ({ default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") } }));

const HOUR = 60 * 60 * 1000;
const DAY = 24 * HOUR;
const PASSWORD = "CorrectHorseBatteryStaple!";
const START = new Date("2027-01-10T08:00:00.000Z");

const OWNER = {
  id: "parent-1", familyId: "fam-1", email: "owner@example.com", displayName: "Owner", role: "owner", permissions: [] as string[],
  passwordHash: "argon2$owner", mfaEnabled: true, mfaSecret: null as string | null, mfaSmsEnabled: false,
  phoneNumber: "+971500000001" as string | null, phoneVerifiedAt: null as Date | null, sessionVersion: 3,
  lastSecurityChangeAt: new Date(START.getTime() - 8 * DAY) as Date | null,
};
const GUARDIAN = { ...OWNER, id: "parent-2", email: "guardian@example.com", displayName: "Guardian", role: "guardian", phoneNumber: null };

interface Row {
  id: string; familyId: string; parentId: string; state: string; createdAt: Date; deleteAt: Date;
  remindedAt: Date | null; claimedAt: Date | null; outcomeAt: Date | null;
}
let parents: (typeof OWNER)[];
let rows: Row[];
let links: { id: string; parentId: string; tokenHash: string; expiresAt: Date; usedAt: Date | null; createdAt: Date }[];
let codesLeft: number;
let pairedDevices: number;
let mails: EmailMessage[];
let texts: SmsMessage[];
let pushes: { token: string; message: PushMessage }[];
let mailResult: (to: string) => EmailResult;
/** Runs right before the conditional update that starts the deletion: a parent who is a moment faster. */
let beforeClaim: () => void;

const fits = (row: Record<string, unknown>, where: Record<string, unknown>): boolean =>
  Object.entries(where).every(([key, cond]) => {
    if (key === "OR") return (cond as Record<string, unknown>[]).some((w) => fits(row, w));
    if (key === "parent") {
      const is = (cond as { is: Record<string, unknown> }).is;
      const owner = parents.find((p) => p.id === row.parentId);
      return !!owner && Object.entries(is).every(([k, v]) => Number((owner as Record<string, unknown>)[k] ?? 0) === Number(v ?? 0));
    }
    const value = row[key] ?? null;
    if (cond === null || typeof cond !== "object") return value === cond;
    if (cond instanceof Date) return (value as Date | null)?.getTime() === cond.getTime();
    return Object.entries(cond as Record<string, unknown>).every(([op, arg]) => {
      if (op === "in") return (arg as unknown[]).includes(value);
      if (op === "not") return value !== arg;
      if (value === null) return false;
      const [a, b] = [(value as Date).getTime(), (arg as Date).getTime()];
      return op === "lte" ? a <= b : op === "lt" ? a < b : a > b;
    });
  });

type App = Awaited<ReturnType<typeof buildApp>>;
let app: App;
let next = 0;

beforeEach(async () => {
  vi.useFakeTimers({ toFake: ["Date"], now: START });
  resetPrismaMock();
  store.clear();
  vi.mocked(argon2.verify).mockReset().mockImplementation(async (_h, given) => given === PASSWORD);
  parents = [{ ...OWNER }, { ...GUARDIAN }];
  rows = [];
  links = [];
  codesLeft = 0;
  pairedDevices = 0;
  mails = [];
  texts = [];
  pushes = [];
  mailResult = () => ({ ok: true });
  beforeClaim = () => {};
  setEmailSender({ name: "test", send: async (m) => { const r = mailResult(m.to); if (r.ok) mails.push(m); return r; } });
  setSmsSender({ name: "test", send: async (m) => { texts.push(m); return { status: "accepted" }; } });
  setOtpSender({ name: "test", channel: "sms", sendOtp: async () => { throw new Error("no code goes out here"); } });
  setPushProviders([{ platform: "android", send: async (token: string, message: PushMessage) => { pushes.push({ token, message }); return { ok: true }; } } as unknown as PushProvider]);
  for (const model of new Set([...CHILD_SCOPED_DELETE_ORDER, ...Object.keys(FAMILY_SCOPED_DELETES)])) {
    if (model !== "child") (prismaMock as unknown as Record<string, Record<string, ReturnType<typeof vi.fn>>>)[model].deleteMany.mockResolvedValue({ count: 0 });
  }
  const m = prismaMock.familyDeletionRequest;
  m.findUnique.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => { const r = rows.find((x) => fits(x as never, where)); return r ? { ...r } : null; });
  m.findFirst.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => { const r = rows.find((x) => fits(x as never, where)); return r ? { ...r } : null; });
  m.findMany.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => rows.filter((x) => fits(x as never, where)).map((r) => ({ ...r })));
  m.create.mockImplementation(async ({ data }: { data: Partial<Row> }) => {
    if (rows.some((r) => r.familyId === data.familyId)) throw Object.assign(new Error("unique"), { code: "P2002" });
    const row = { id: `wait-${++next}`, state: "waiting", days: 7, ownerOnly: false, remindedAt: null, claimedAt: null, outcomeAt: null, ...data } as Row;
    rows.push(row);
    return { ...row };
  });
  m.deleteMany.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => {
    const gone = rows.filter((r) => fits(r as never, where));
    rows = rows.filter((r) => !gone.includes(r));
    return { count: gone.length };
  });
  m.updateMany.mockImplementation(async ({ where, data }: { where: Record<string, unknown>; data: Partial<Row> }) => {
    if (data.state === "deleting") beforeClaim();
    const hit = rows.filter((r) => fits(r as never, where));
    for (const r of hit) Object.assign(r, data);
    return { count: hit.length };
  });
  prismaMock.accountDeletionToken.findFirst.mockResolvedValue(null);
  prismaMock.accountDeletionToken.create.mockImplementation(async ({ data }: { data: (typeof links)[number] }) => { links = [{ ...data, id: `link-${++next}`, usedAt: null }]; return links[0]; });
  prismaMock.accountDeletionToken.findUnique.mockImplementation(async ({ where }: { where: { tokenHash: string } }) => links.find((l) => l.tokenHash === where.tokenHash) ?? null);
  prismaMock.accountDeletionToken.updateMany.mockImplementation(async ({ where, data }: { where: { id: string }; data: { usedAt: Date } }) => {
    const hit = links.filter((l) => l.id === where.id && !l.usedAt);
    for (const l of hit) l.usedAt = data.usedAt;
    return { count: hit.length };
  });
  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id?: string; email?: string } }) => {
    const p = parents.find((x) => x.id === where.id || x.email === where.email);
    return p ? { ...p } : null;
  });
  prismaMock.parent.findMany.mockImplementation(async ({ where }: { where: { familyId: string } }) => parents.filter((p) => p.familyId === where.familyId).map((p) => ({ ...p })));
  prismaMock.parent.count.mockImplementation(async ({ where }: { where: { familyId: string; id: { not: string }; role: { in: string[] } } }) =>
    parents.filter((p) => p.familyId === where.familyId && p.id !== where.id.not && where.role.in.includes(p.role)).length);
  prismaMock.parentMfaRecoveryCode.count.mockImplementation(async () => codesLeft);
  prismaMock.device.count.mockImplementation(async () => pairedDevices);
  prismaMock.parentPushToken.findMany.mockImplementation(async ({ where }: { where: { parentId: string } }) => [{ id: `push-${where.parentId}`, token: `phone-of-${where.parentId}` }]);
  prismaMock.child.findMany.mockResolvedValue([]);
  prismaMock.consentRecord.count.mockResolvedValue(0);
  prismaMock.family.findUnique.mockResolvedValue({ timezone: "Asia/Dubai" });
  prismaMock.family.delete.mockImplementation(async () => { rows = []; parents = []; return {}; });
  app = await buildApp(async (root) => {
    await root.register(accountRoutes, { prefix: "/v1/account" });
    await root.register(familyRoutes, { prefix: "/v1/family" });
  }, "");
});
afterEach(() => {
  vi.useRealTimers();
  setEmailSender(null);
  setSmsSender(null);
  setOtpSender(null);
  setPushProviders(null);
});

const FORM = { "content-type": "application/x-www-form-urlencoded" };
const form = (url: string, fields: Record<string, string>) =>
  app.inject({ method: "POST", url, headers: FORM, payload: new URLSearchParams(fields).toString() });
const step = (token: string, name: string, extra: Record<string, string> = {}) =>
  form("/v1/account/delete/confirm", { token, step: name, password: PASSWORD, ...extra });
async function newLink(email = OWNER.email): Promise<string> {
  await app.inject({ method: "POST", url: "/v1/account/deletion-request", payload: { email } });
  await settleDeletionRequests();
  return /token=([a-f0-9]{64})/.exec(mails.pop()!.text)![1]!;
}
async function start(): Promise<void> {
  const res = await step(await newLink(), "wait");
  expect(res.statusCode).toBe(200);
  await settleFamilyWaits();
}
const tick = async (at: number) => {
  vi.setSystemTime(START.getTime() + at);
  const run = await runFamilyWaits((payload) => app.jwt.sign(payload), new Date(), { error: () => {} });
  await settleFamilyDeletedMails();
  return run;
};
const to = (email: string) => mails.filter((m) => m.to === email);
const cancelToken = (mail: EmailMessage) => decodeURIComponent(/delete\/cancel\?token=([^\s"]+)/.exec(mail.text)![1]!);
const deleted = () => prismaMock.family.delete.mock.calls.length > 0;
const signedIn = (parentId: string, familyId = parents.find((p) => p.id === parentId)?.familyId ?? "fam-1") => authHeader(app, familyId, parentId);
const inApp = (parentId: string) => app.inject({ method: "GET", url: "/v1/family/deletion", headers: signedIn(parentId) });
const cancelInApp = (parentId: string, id: string) =>
  app.inject({ method: "POST", url: "/v1/family/deletion/cancel", headers: signedIn(parentId), payload: { id } });
const OFFER = "Delete the family after seven days";

describe("#2400 the family is deleted after seven days", () => {
  it("password, offer, password again, reminder, and after seven days the family is gone", async () => {
    const token = await newLink();
    const offer = await step(token, "password");
    expect(offer.statusCode).toBe(200);
    expect(offer.body).toContain(OFFER);
    expect(rows).toHaveLength(0); // the offer starts nothing

    const running = await step(token, "wait");
    expect(running.body).toContain("The family will be deleted on");
    expect(running.body).toContain("17 Jan 2027");
    expect(links[0]!.usedAt).not.toBeNull();
    await settleFamilyWaits();

    for (const at of [DAY, 4 * DAY, 6 * DAY - HOUR / 2, 7 * DAY - 1000]) expect((await tick(at)).deleted).toBe(0);
    expect(deleted()).toBe(false);
    expect(await tick(7 * DAY)).toEqual({ deleted: 1, ended: 0, failed: 0 });
    expect(deleted()).toBe(true);
  });

  describe("K1 only without any other way", () => {
    const ways: [string, () => void][] = [
      ["a recovery code is left", () => { codesLeft = 1; }],
      ["a child's phone is paired", () => { pairedDevices = 1; }],
      ["there is a co-parent", () => { parents[1]!.role = "co-parent"; }],
      ["there is a phone for a code", () => { Object.assign(parents[0]!, { mfaSmsEnabled: true, phoneVerifiedAt: new Date(START.getTime() - 9 * DAY) }); }],
      ["there is an authenticator", () => { parents[0]!.mfaSecret = "enc:secret"; }],
    ];
    it.each(ways)("not offered and not started: %s", async (_name, change) => {
      setOtpSender({ name: "test", channel: "sms", sendOtp: async () => ({ status: "accepted" }) as never });
      change();
      const token = await newLink();
      expect((await step(token, "password")).body).not.toContain(OFFER);
      expect((await step(token, "wait")).body).not.toContain("will be deleted on");
      expect(rows).toHaveLength(0);
    });
    it.each(ways)("ends right before the deletion: %s", async (_name, change) => {
      await start();
      await tick(6 * DAY);
      change();
      mails = [];
      pushes = [];
      // In the next round, not on day seven: nobody gets another "will be deleted", and the app stops showing it.
      expect(await tick(6 * DAY + 5 * 60_000)).toEqual({ deleted: 0, ended: 1, failed: 0 });
      const why = pairedDevices > 0 || parents[1]!.role === "co-parent" ? "Something in the family changed" : "Your password or a way to sign in was changed";
      const reason = why.startsWith("Something") ? "ended_family" : "ended_changed";
      expect((await inApp(OWNER.id)).json()).toEqual({ deletion: null, ended: { id: rows[0]!.id, byMe: true, reason } });
      expect((await inApp(GUARDIAN.id)).json()).toEqual({ deletion: null, ended: { id: rows[0]!.id, byMe: false } });
      for (const at of [7 * DAY, 8 * DAY]) expect(await tick(at)).toEqual({ deleted: 0, ended: 0, failed: 0 });
      expect(deleted()).toBe(false);
      expect(pushes).toHaveLength(0);
      expect(to(OWNER.email)).toHaveLength(1);
      expect(to(OWNER.email)[0]!.subject).toContain("Deletion stopped");
      expect(to(OWNER.email)[0]!.text).toContain(why);
      expect(to(GUARDIAN.email)).toHaveLength(1);
      expect(to(GUARDIAN.email)[0]!.text).toContain("Nothing was deleted.");
      expect(to(GUARDIAN.email)[0]!.text).not.toContain("so we stopped it");
      vi.setSystemTime(START.getTime() + 14 * DAY);
      expect((await inApp(OWNER.id)).json()).toEqual({ deletion: null, ended: null });
    });
    it("a guardian deletes only their own account and is never offered this", async () => {
      parents = [parents[1]!]; // no other parent who could count as a way
      expect((await step(await newLink(GUARDIAN.email), "wait")).body).not.toContain("will be deleted on");
      expect(rows).toHaveLength(0);
    });
    it("doesn't end because a parent gave consent for a child in an earlier family", async () => {
      await start();
      await tick(6 * DAY);
      prismaMock.consentRecord.count.mockResolvedValue(1);
      expect(await tick(7 * DAY)).toMatchObject({ deleted: 1, ended: 0 });
    });
    it("ends when the owner has left the family", async () => {
      await start();
      await tick(6 * DAY);
      parents[0]!.familyId = "fam-9";
      expect((await tick(7 * DAY)).ended).toBe(1);
      expect(deleted()).toBe(false);
    });
  });

  describe("K2 not within seven days after a change", () => {
    it.each([
      ["the password or the second step", "lastSecurityChangeAt"],
      ["the phone number", "phoneVerifiedAt"],
    ] as const)("%s", async (_name, field) => {
      parents[0]![field] = new Date(START.getTime() - 7 * DAY + 60_000);
      const token = await newLink();
      const early = await step(token, "wait");
      expect(early.statusCode).toBe(409);
      expect(early.body).toContain("You can ask for this after");
      expect(rows).toHaveLength(0);
      parents[0]![field] = new Date(START.getTime() - 7 * DAY);
      expect((await step(token, "wait")).statusCode).toBe(200);
      expect(rows).toHaveLength(1);
    });
    it("a password changed in the seven days ends the request", async () => {
      await start();
      await tick(6 * DAY);
      parents[0]!.lastSecurityChangeAt = new Date(START.getTime() + 6.5 * DAY);
      expect((await tick(7 * DAY)).ended).toBe(1);
      expect(deleted()).toBe(false);
    });
    // Ahmed's example (osra-security#266): the reminder is late, so on the last day the change is older than seven days.
    it.each(["lastSecurityChangeAt", "phoneVerifiedAt"] as const)("a change during the wait ends it, however old it is by then: %s", async (field) => {
      await start();
      mailResult = () => ({ ok: false, reason: "down", retryable: true });
      for (const at of [6 * DAY, 7 * DAY]) await tick(at);
      mailResult = () => ({ ok: true });
      await tick(8 * DAY);
      expect(rows[0]!.remindedAt).not.toBeNull();
      parents[0]![field] = new Date(START.getTime() + DAY);
      expect((await tick(9 * DAY)).ended).toBe(1);
      expect(deleted()).toBe(false);
    });
    it("also when it changes between the check and the deletion", async () => {
      await start();
      await tick(6 * DAY);
      beforeClaim = () => { parents[0]!.lastSecurityChangeAt = new Date(); };
      expect((await tick(7 * DAY)).deleted).toBe(0);
      expect(deleted()).toBe(false);
    });
  });

  describe("K3 the app shows it on every signed-in phone, and cancels without a proof", () => {
    it("the owner and a guardian see it, another family doesn't", async () => {
      expect((await inApp(OWNER.id)).json()).toEqual({ deletion: null, ended: null });
      await start();
      const deletion = { id: rows[0]!.id, deleteAt: new Date(START.getTime() + 7 * DAY).toISOString() };
      expect((await inApp(OWNER.id)).json()).toEqual({ deletion: { ...deletion, byMe: true, canCancel: true }, ended: null });
      expect((await inApp(GUARDIAN.id)).json()).toEqual({ deletion: { ...deletion, byMe: false, canCancel: true }, ended: null });
      parents.push({ ...OWNER, id: "parent-9", email: "other@example.com", familyId: "fam-9" });
      expect((await inApp("parent-9")).json()).toEqual({ deletion: null, ended: null });
      expect((await cancelInApp("parent-9", rows[0]!.id)).statusCode).toBe(409);
      expect(rows[0]!.state).toBe("waiting");
      expect((await app.inject({ method: "POST", url: "/v1/family/deletion/cancel", payload: { id: rows[0]!.id } })).statusCode).toBe(401);
    });
    it.each([OWNER.id, GUARDIAN.id])("%s cancels with one tap", async (id) => {
      await start();
      expect((await cancelInApp(id, rows[0]!.id)).statusCode).toBe(200);
      await settleFamilyWaits();
      expect((await inApp(id)).json()).toEqual({ deletion: null, ended: null });
      const told = to(OWNER.email).at(-1)!;
      expect(told.subject).toContain("The deletion was cancelled");
      // The owner reads who it was, and nothing about a password when it was another parent (Ahmed, #2400).
      const other = id !== OWNER.id;
      const link = to(OWNER.email)[0]!.text.match(/\/v1\/account\/delete\/cancel\?token=[^\s"]+/)![0];
      const page = (await app.inject({ method: "GET", url: link })).body;
      for (const words of [told.text, page]) {
        expect(words.includes("Another parent in your family cancelled")).toBe(other);
        expect(words.includes("knows your password")).toBe(!other);
      }
      for (const at of [6 * DAY, 7 * DAY, 9 * DAY]) await tick(at);
      expect(deleted()).toBe(false);
    });
  });

  describe("K4 the messages", () => {
    it("emails at the start, in the middle, a day before and at the end, once each, to every parent", async () => {
      await start();
      for (let at = 0; at <= 7 * DAY; at += HOUR) await tick(at);
      for (const email of [OWNER.email, GUARDIAN.email]) expect(to(email), email).toHaveLength(4);
      const [first, middle, last, end] = to(OWNER.email);
      expect(first!.subject).toContain("Your family will be deleted on 17 January 2027");
      expect(middle!.subject).toBe(first!.subject);
      expect(last!.subject).toContain("Last reminder: your family will be deleted on 17 January 2027");
      expect(end!.subject).toContain("Your family and its data were deleted");
      for (const mail of to(GUARDIAN.email)) expect(mail.text).not.toContain("delete/cancel");
    });
    it("a push at the same moments, and one text message at the start also to a number that gets no codes", async () => {
      await start();
      for (let at = 0; at <= 7 * DAY; at += HOUR) await tick(at);
      for (const id of [OWNER.id, GUARDIAN.id]) {
        const bodies = pushes.filter((p) => p.token === `phone-of-${id}`).map((p) => p.message.body);
        expect(bodies).toHaveLength(4);
        expect(bodies.slice(0, 3).every((b) => b!.includes("will be deleted soon"))).toBe(true);
        expect(bodies[3]).toContain("was deleted");
      }
      expect(texts.map((t) => t.to)).toEqual([OWNER.phoneNumber]);
    });
    it("starts nothing without the first email, and keeps the link", async () => {
      mailResult = () => ({ ok: true });
      const token = await newLink();
      mailResult = () => ({ ok: false, reason: "down", retryable: true });
      const res = await step(token, "wait");
      expect(res.statusCode).toBe(503);
      expect(rows).toHaveLength(0);
      expect(links[0]!.usedAt).toBeNull();
      expect(texts).toHaveLength(0);
    });
    it("a text message that fails stops nothing", async () => {
      setSmsSender({ name: "test", send: async () => { throw new Error("off"); } });
      await start();
      expect(rows[0]!.state).toBe("waiting");
    });
    it("an email that failed is sent again", async () => {
      mailResult = (email) => (email === GUARDIAN.email ? { ok: false, reason: "down", retryable: true } : { ok: true });
      await start();
      expect(to(GUARDIAN.email)).toHaveLength(0);
      mailResult = () => ({ ok: true });
      await tick(HOUR);
      expect(to(GUARDIAN.email)).toHaveLength(1);
      expect(to(OWNER.email)).toHaveLength(1);
    });
    it("deletes nothing without the last reminder: the time moves to 24 hours after it", async () => {
      await start();
      mailResult = () => ({ ok: false, reason: "down", retryable: true });
      for (let at = 6 * DAY; at <= 8 * DAY; at += HOUR) await tick(at);
      expect(deleted()).toBe(false);
      mailResult = () => ({ ok: true });
      await tick(9 * DAY);
      expect(rows[0]!.deleteAt).toEqual(new Date(START.getTime() + 10 * DAY));
      expect(to(OWNER.email).at(-1)!.subject).toContain("20 January 2027");
      await tick(10 * DAY - 1000);
      expect(deleted()).toBe(false);
      expect((await tick(10 * DAY)).deleted).toBe(1);
    });
    it("ends when the reminder can't be sent for another seven days", async () => {
      await start();
      mailResult = () => ({ ok: false, reason: "gone", retryable: false });
      for (let at = 6 * DAY; at <= 15 * DAY; at += 6 * HOUR) await tick(at);
      expect(rows[0]!.state).toBe("ended");
      const link = await app.inject({ method: "GET", url: `/v1/account/delete/cancel?token=${cancelToken(to(OWNER.email)[0]!)}` });
      expect(link.body).toContain("Deletion stopped");
      expect(link.body).not.toContain("your password");
      expect(deleted()).toBe(false);
    });
  });

  describe("after another parent has cancelled one (Karim, 28 December 2026)", () => {
    const second = async () => {
      await start();
      expect((await cancelInApp(GUARDIAN.id, rows[0]!.id)).statusCode).toBe(200);
      await settleFamilyWaits();
      mails = [];
      pushes = [];
      const token = await newLink();
      const offer = await step(token, "password");
      expect(offer.body).toContain("Delete the family after 14 days");
      expect(offer.body).toContain("Another parent cancelled your last request");
      expect((await step(token, "wait")).body).toContain("24 Jan 2027");
      await settleFamilyWaits();
    };
    it("the next one waits 14 days, and only the owner can cancel it", async () => {
      await second();
      expect(rows[0]).toMatchObject({ days: 14, ownerOnly: true });
      expect((await inApp(GUARDIAN.id)).json().deletion).toMatchObject({ byMe: false, canCancel: false });
      expect((await inApp(OWNER.id)).json().deletion).toMatchObject({ byMe: true, canCancel: true });
      const refused = await cancelInApp(GUARDIAN.id, rows[0]!.id);
      expect([refused.statusCode, refused.json()]).toEqual([403, { error: "owner_only" }]);
      expect(rows[0]!.state).toBe("waiting");
      expect(await tick(13.9 * DAY)).toEqual({ deleted: 0, ended: 0, failed: 0 });
      expect((await cancelInApp(OWNER.id, rows[0]!.id)).statusCode).toBe(200);
      expect(rows[0]!.state).toBe("cancelled");
    });
    it("the messages: start, middle, one more, a day before, the end; the others read where to write", async () => {
      await second();
      for (let at = 0; at <= 14 * DAY; at += HOUR) {
        await tick(at);
        if (at < 14 * DAY) expect(deleted(), `${at / DAY}`).toBe(false);
      }
      expect(deleted()).toBe(true);
      for (const email of [OWNER.email, GUARDIAN.email]) expect(to(email), email).toHaveLength(5);
      for (const mail of to(GUARDIAN.email).slice(0, 4)) {
        expect(mail.text).toContain("This time only the owner can cancel");
        expect(mail.text).toContain("support@osratech.com");
        expect(mail.text).not.toContain("{");
      }
      const others = pushes.filter((p) => p.token === `phone-of-${GUARDIAN.id}`).map((p) => p.message.body!);
      expect(others).toHaveLength(5);
      for (const body of others.slice(0, 4)) expect(body).not.toContain("cancel");
    });
    it.each(["the owner cancelled it", "the server ended it"])("%s: the one after that is a normal one again", async (how) => {
      await second();
      if (how === "the owner cancelled it") await cancelInApp(OWNER.id, rows[0]!.id);
      else { codesLeft = 1; await tick(HOUR); codesLeft = 0; }
      await settleFamilyWaits();
      expect((await step(await newLink(), "wait")).statusCode).toBe(200);
      expect(rows[0]).toMatchObject({ days: 7, ownerOnly: false });
    });
    it("support stops it, every parent reads that, and nothing is deleted", async () => {
      await second();
      const token = cancelToken(to(OWNER.email)[0]!);
      mails = [];
      expect(await stopFamilyWait(rows[0]!.id, { error: () => {} })).toBe(true);
      expect(await stopFamilyWait(rows[0]!.id, { error: () => {} })).toBe(false);
      expect(to(OWNER.email)).toHaveLength(1);
      expect(to(OWNER.email)[0]!.text).toContain("OSRA support cancelled the deletion");
      expect(to(OWNER.email)[0]!.text).not.toContain("your password");
      expect(to(GUARDIAN.email)).toHaveLength(1);
      expect((await app.inject({ method: "GET", url: `/v1/account/delete/cancel?token=${token}` })).body).toContain("OSRA support cancelled the deletion");
      for (const at of [13 * DAY, 14 * DAY, 15 * DAY]) await tick(at);
      expect(deleted()).toBe(false);
    });
    it("support can't stop one that is being deleted", async () => {
      await second();
      rows[0]!.state = "deleting";
      expect(await stopFamilyWait(rows[0]!.id, { error: () => {} })).toBe(false);
      expect(rows[0]!.state).toBe("deleting");
    });
  });

  it("only the job of the server deletes, and the server starts it after it has compared its database with the restore record", () => {
    const src = new URL("../src/", import.meta.url);
    const users = (readdirSync(src, { recursive: true }) as string[]).filter((f) => f.endsWith(".ts"))
      .filter((f) => /runFamilyWaits|startFamilyDeletionWaitScheduler/.test(readFileSync(new URL(f.replaceAll("\\", "/"), src), "utf8")));
    expect(users.map((f) => f.replaceAll("\\", "/")).sort()).toEqual(["jobs/familyDeletionWait.ts", "lib/familyDeletionWait.ts", "server.ts"]);
    const server = readFileSync(new URL("server.ts", src), "utf8");
    expect(server.indexOf("await startRestoreRecord();")).toBeGreaterThan(0);
    expect(server.lastIndexOf("startFamilyDeletionWaitScheduler(")).toBeGreaterThan(server.indexOf("await startRestoreRecord();"));
  });

  describe("K5 cancelling wins", () => {
    it("opening the link in the email changes nothing, the button cancels, and a second press says the same", async () => {
      await start();
      const token = cancelToken(to(OWNER.email)[0]!);
      const opened = await app.inject({ method: "GET", url: `/v1/account/delete/cancel?token=${token}` });
      expect(opened.body).toContain("Keep the family?");
      expect(rows[0]!.state).toBe("waiting");
      for (let i = 0; i < 2; i += 1) {
        const res = await form("/v1/account/delete/cancel", { token });
        expect(res.statusCode).toBe(200);
        expect(res.body).toContain("The deletion is cancelled");
        expect(res.body).toContain("under Settings");
      }
      await settleFamilyWaits();
      expect(to(OWNER.email).filter((m) => m.subject.includes("cancelled"))).toHaveLength(1);
    });
    it("in the last minute too, even while the server is about to delete", async () => {
      await start();
      await tick(6 * DAY);
      beforeClaim = () => { Object.assign(rows[0]!, { state: "cancelled", outcomeAt: new Date() }); };
      expect(await tick(7 * DAY)).toEqual({ deleted: 0, ended: 0, failed: 0 });
      expect(deleted()).toBe(false);
    });
    it("says so when the deletion has begun, or the family is gone", async () => {
      await start();
      const token = cancelToken(to(OWNER.email)[0]!);
      const id = rows[0]!.id;
      rows[0]!.state = "deleting";
      for (const gone of [false, true]) {
        if (gone) rows = [];
        const res = await form("/v1/account/delete/cancel", { token });
        expect(res.statusCode).toBe(409);
        expect(res.body).toContain("This can't be cancelled any more");
        expect((await cancelInApp(OWNER.id, id)).json()).toEqual({ error: "deletion_not_waiting" });
      }
    });
    it("a new request starts the seven days again, and the old cancel link doesn't stop it", async () => {
      await start();
      const old = cancelToken(to(OWNER.email)[0]!);
      await form("/v1/account/delete/cancel", { token: old });
      vi.setSystemTime(START.getTime() + 3 * DAY);
      await start();
      expect(rows).toHaveLength(1);
      expect(rows[0]!.deleteAt).toEqual(new Date(START.getTime() + 10 * DAY));
      expect((await form("/v1/account/delete/cancel", { token: old })).statusCode).toBe(409);
      expect(rows[0]!.state).toBe("waiting");
    });
    it("another kind of token cancels nothing", async () => {
      await start();
      const token = app.jwt.sign({ sub: OWNER.id, purpose: "mfa_reset_cancel", requestId: rows[0]!.id });
      expect((await form("/v1/account/delete/cancel", { token })).statusCode).toBe(404);
      expect((await form("/v1/account/delete/cancel", { token: "x" })).statusCode).toBe(404);
      expect(rows[0]!.state).toBe("waiting");
    });
  });

  it("K6 a wrong password gets the same page with and without another way", async () => {
    const answers: string[] = [];
    for (const codes of [0, 3]) {
      codesLeft = codes;
      for (const name of ["password", "wait"]) {
        const token = await newLink();
        const res = await step(token, name, { password: "wrong" });
        expect(res.statusCode).toBe(401);
        answers.push(res.body.replaceAll(token, ""));
      }
    }
    expect(new Set(answers).size).toBe(1);
  });

  describe("K7 the same deletion, and nobody else can start, shorten or finish it", () => {
    it("asking again while it runs changes nothing", async () => {
      await start();
      const before = { ...rows[0]! };
      vi.setSystemTime(START.getTime() + 2 * DAY);
      const res = await step(await newLink(), "wait");
      expect(res.body).toContain("17 Jan 2027");
      expect(rows).toEqual([before]);
    });
    it("two requests at the same moment make one", async () => {
      const token = await newLink();
      await Promise.all([step(token, "wait"), step(token, "wait")]);
      await settleFamilyWaits();
      expect(rows).toHaveLength(1);
      expect(to(OWNER.email)).toHaveLength(1);
    });
    it("a server that stopped in the middle is followed by another, after half an hour", async () => {
      await start();
      await tick(6 * DAY);
      prismaMock.child.findMany.mockRejectedValueOnce(new Error("database gone"));
      expect(await tick(7 * DAY)).toEqual({ deleted: 0, ended: 0, failed: 1 });
      expect(rows[0]!.state).toBe("deleting");
      expect((await tick(7 * DAY + 29 * 60_000)).deleted).toBe(0);
      expect((await tick(7 * DAY + 30 * 60_000)).deleted).toBe(1);
    });
  });
});
