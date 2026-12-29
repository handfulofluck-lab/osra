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
 * #2400: an only parent who lost the authenticator can have the family deleted after 14 days (Karim, 28 December 2026).
 * The days are written out here, not read from the code.
 */

const store = vi.hoisted(() => new Map<string, string>());
/** When a key ends, as in Redis: a mark that is gone notes nothing. */
const endsAt = vi.hoisted(() => new Map<string, number>());
vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("../src/redis.js", () => {
  const redis = {
    get: async (k: string) => ((endsAt.get(k) ?? Infinity) > Date.now() ? store.get(k) ?? null : null),
    set: async (k: string, v: string, ...args: unknown[]) => {
      if (args.includes("NX") && store.has(k)) return null;
      store.set(k, v);
      const ex = args.indexOf("EX");
      if (ex >= 0) endsAt.set(k, Date.now() + Number(args[ex + 1]) * 1000);
      else endsAt.delete(k);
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
  passwordHash: "argon2$owner", mfaEnabled: true, mfaSecret: "enc:secret" as string | null, mfaSmsEnabled: false,
  phoneNumber: "+971500000001" as string | null, phoneVerifiedAt: null as Date | null, sessionVersion: 3,
  lastSecurityChangeAt: new Date(START.getTime() - 20 * DAY) as Date | null,
};
const GUARDIAN = { ...OWNER, id: "parent-2", email: "guardian@example.com", displayName: "Guardian", role: "guardian", phoneNumber: null };

interface Row {
  id: string; familyId: string; parentId: string; state: string; createdAt: Date; deleteAt: Date;
  withoutAuthenticator?: boolean; remindedAt: Date | null; claimedAt: Date | null; outcomeAt: Date | null;
}
let parents: (typeof OWNER)[];
let rows: Row[];
let links: { id: string; parentId: string; tokenHash: string; expiresAt: Date; usedAt: Date | null; createdAt: Date }[];
let codesLeft: number;
let pairedDevices: number;
let membersChangedAt: Date;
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
      return !!owner && Object.entries(is).every(([k, v]) => (k === "mfaSecret" ? (v === null) === (owner.mfaSecret === null) : Number((owner as Record<string, unknown>)[k] ?? 0) === Number(v ?? 0)));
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
  endsAt.clear();
  vi.mocked(argon2.verify).mockReset().mockImplementation(async (_h, given) => given === PASSWORD);
  parents = [{ ...OWNER }];
  membersChangedAt = new Date(START.getTime() - 20 * DAY);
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
    const row = { id: `wait-${++next}`, state: "waiting", days: 7, ownerOnly: false, withoutAuthenticator: false, remindedAt: null, claimedAt: null, outcomeAt: null, ...data } as Row;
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
  prismaMock.parent.count.mockImplementation(async ({ where }: { where: { familyId: string; id: { not: string }; role?: { in: string[] } } }) =>
    parents.filter((p) => p.familyId === where.familyId && p.id !== where.id.not && (!where.role || where.role.in.includes(p.role))).length);
  prismaMock.parentMfaRecoveryCode.count.mockImplementation(async () => codesLeft);
  prismaMock.device.count.mockImplementation(async () => pairedDevices);
  prismaMock.parentPushToken.findMany.mockImplementation(async ({ where }: { where: { parentId: string } }) => [{ id: `push-${where.parentId}`, token: `phone-of-${where.parentId}` }]);
  prismaMock.child.findMany.mockResolvedValue([]);
  prismaMock.family.findUnique.mockImplementation(async () => ({ timezone: "Asia/Dubai", membersChangedAt }));
  prismaMock.family.delete.mockImplementation(async () => { rows = []; parents = []; return {}; });
  app = await buildApp(async (root) => {
    await root.register(accountRoutes, { prefix: "/v1/account" });
    await root.register(familyRoutes, { prefix: "/v1/family" });
  }, "", { sessionGuard: true });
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
  const res = await step(await newLink(), "lost-wait");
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
const signedIn = (parentId: string, familyId = "fam-1") => authHeader(app, familyId, parentId);
const inApp = (parentId: string) => app.inject({ method: "GET", url: "/v1/family/deletion", headers: signedIn(parentId) });
const cancelInApp = (parentId: string, id: string) =>
  app.inject({ method: "POST", url: "/v1/family/deletion/cancel", headers: signedIn(parentId), payload: { id } });
const OFFER = "Delete the family after 14 days";
const NOT_NOW = "without your authenticator right now";
const page = (token: string) => app.inject({ method: "GET", url: `/v1/account/delete/confirm?token=${token}&way=lost` });

describe("#2400 deletion without the authenticator, after 14 days", () => {
  it("link, password, offer, password again, and after 14 days the family is gone", async () => {
    const token = await newLink();
    const form = (await app.inject({ method: "GET", url: `/v1/account/delete/confirm?token=${token}` })).body;
    expect(form).toContain("Lost your authenticator?");
    expect(form).toContain("way=lost");
    expect((await page(token)).body).toContain("Then we show you what you can do.");
    const offer = await step(token, "lost");
    expect(offer.statusCode).toBe(200);
    expect(offer.body).toContain(OFFER);
    expect(rows).toHaveLength(0); // the offer starts nothing
    const running = await step(token, "lost-wait");
    expect(running.body).toContain("24 Jan 2027");
    expect(running.body).toContain("we stop the deletion");
    expect(rows[0]).toMatchObject({ days: 14, ownerOnly: false, withoutAuthenticator: true });
    expect(links[0]!.usedAt).not.toBeNull();
    await settleFamilyWaits();
    for (let at = 0; at < 14 * DAY; at += 6 * HOUR) expect((await tick(at)).deleted, `${at / DAY}`).toBe(0);
    expect(deleted()).toBe(false);
    expect(await tick(14 * DAY)).toEqual({ deleted: 1, ended: 0, failed: 0 });
    expect(deleted()).toBe(true);
  });

  it("a wrong or missing password gets the first page again", async () => {
    const token = await newLink();
    for (const name of ["lost", "lost-wait"]) {
      const wrong = await step(token, name, { password: "nope" });
      expect(wrong.statusCode).toBe(401);
      expect(wrong.body).toContain("Then we show you what you can do.");
      expect((await step(token, name, { password: "" })).statusCode).toBe(400);
    }
    expect(rows).toHaveLength(0);
  });

  it("the steps are only for an account with an authenticator, and never delete at once", async () => {
    parents[0]!.mfaEnabled = false;
    parents[0]!.mfaSecret = null;
    const token = await newLink();
    expect((await app.inject({ method: "GET", url: `/v1/account/delete/confirm?token=${token}` })).body).not.toContain("way=lost");
    expect((await page(token)).body).not.toContain("Then we show you");
    parents[0]!.mfaEnabled = true;
    expect((await step(token, "lost-wait")).body).not.toContain("will be deleted on");
    expect(rows).toHaveLength(0);
    expect(deleted()).toBe(false);
  });

  const obstacles: [string, () => void, string][] = [
    ["a recovery code is left", () => { codesLeft = 1; }, "ended_changed"],
    ["a child's phone is paired", () => { pairedDevices = 1; }, "ended_family"],
    ["there is a co-parent", () => { parents.push({ ...GUARDIAN, role: "co-parent" }); }, "ended_family"],
    ["there is a guardian", () => { parents.push({ ...GUARDIAN }); }, "ended_family"],
    ["the password or a second step changed", () => { parents[0]!.lastSecurityChangeAt = new Date(Date.now() - 1000); }, "ended_changed"],
    ["the phone number changed", () => { parents[0]!.phoneVerifiedAt = new Date(Date.now() - 1000); }, "ended_changed"],
    ["a parent or a device left the family", () => { membersChangedAt = new Date(Date.now() - 1000); }, "ended_family"],
  ];
  it("says exactly the same whatever is in the way, and starts nothing", async () => {
    const answers = new Set<string>();
    for (const [name, change] of obstacles) {
      const before = { codesLeft, pairedDevices, membersChangedAt, owner: { ...parents[0]! } };
      change();
      const token = await newLink();
      for (const at of ["lost", "lost-wait"]) {
        const res = await step(token, at);
        expect(res.statusCode, name).toBe(409);
        expect(res.body, name).toContain(NOT_NOW);
        answers.add(res.body);
      }
      ({ codesLeft, pairedDevices, membersChangedAt } = before);
      parents = [before.owner];
    }
    expect(answers.size).toBe(1);
    expect(rows).toHaveLength(0);
  });
  it.each(obstacles)("ends in the next round, also on the last day: %s", async (_name, change, reason) => {
    await start();
    await tick(13 * DAY);
    change();
    expect(await tick(14 * DAY)).toEqual({ deleted: 0, ended: 1, failed: 0 });
    expect(rows[0]!.state).toBe(reason);
    expect(deleted()).toBe(false);
  });
  it("a change early in the wait still ends it when it is older than 14 days at the end", async () => {
    await start();
    mailResult = () => ({ ok: false, reason: "down", retryable: true });
    for (const at of [13 * DAY, 14 * DAY]) await tick(at);
    mailResult = () => ({ ok: true });
    await tick(15 * DAY);
    membersChangedAt = new Date(START.getTime() + HOUR);
    expect((await tick(16.5 * DAY)).ended).toBe(1);
    expect(deleted()).toBe(false);
  });
  it.each(["lastSecurityChangeAt", "phoneVerifiedAt", "membersChangedAt"] as const)("the 14 days after a change, to the minute: %s", async (field) => {
    const set = (at: Date) => { if (field === "membersChangedAt") membersChangedAt = at; else parents[0]![field] = at; };
    set(new Date(START.getTime() - 14 * DAY + 60_000));
    const token = await newLink();
    expect((await step(token, "lost")).body).toContain(NOT_NOW);
    set(new Date(START.getTime() - 14 * DAY));
    expect((await step(token, "lost")).body).toContain(OFFER);
  });
  it("ends when the authenticator is taken off or replaced between the check and the deletion", async () => {
    await start();
    await tick(13 * DAY);
    beforeClaim = () => { parents[0]!.mfaSecret = null; };
    expect((await tick(14 * DAY)).deleted).toBe(0);
    expect(deleted()).toBe(false);
  });
  it("only the owner: a guardian alone in the family isn't offered it", async () => {
    parents = [{ ...GUARDIAN }];
    expect((await step(await newLink(GUARDIAN.email), "lost-wait")).body).toContain(NOT_NOW);
    expect(rows).toHaveLength(0);
  });

  describe("somebody still signed in uses the account", () => {
    it("the next request of the app ends it at once, the app says why, and one email says so", async () => {
      await start();
      mails = [];
      const seen = await inApp(OWNER.id);
      expect(seen.statusCode).toBe(200);
      expect(seen.json()).toEqual({ deletion: null, ended: { id: rows[0]!.id, byMe: true, reason: "ended_used" } });
      for (const at of [HOUR, 2 * HOUR, 13 * DAY, 14 * DAY, 15 * DAY]) await tick(at);
      expect(deleted()).toBe(false);
      expect(to(OWNER.email)).toHaveLength(1);
      expect(to(OWNER.email)[0]!.subject).toContain("Deletion stopped");
      expect(to(OWNER.email)[0]!.text).toContain("Somebody used your account in the OSRA app");
    });
    it("also on the last day, after Redis was emptied and the job has run", async () => {
      await start();
      await tick(13 * DAY);
      store.clear();
      await tick(13.995 * DAY);
      await inApp(OWNER.id);
      expect((await tick(14 * DAY)).deleted).toBe(0);
      expect(rows[0]!.state).toBe("ended_used");
      expect(deleted()).toBe(false);
    });
    it.each([1, 13, 20])("also while the job stands still for %s days", async (days) => {
      await start();
      await tick(HOUR);
      vi.setSystemTime(START.getTime() + HOUR + days * DAY);
      await inApp(OWNER.id);
      expect(rows[0]!.state).toBe("ended_used");
      for (const at of [days * DAY + 2 * HOUR, 21 * DAY, 23 * DAY]) await tick(at);
      expect(deleted()).toBe(false);
    });
    it("a request that is refused doesn't count", async () => {
      await start();
      const old = authHeader(app, "fam-1", OWNER.id);
      const revoked = app.jwt.sign({ sub: OWNER.id, familyId: "fam-1", role: "parent", sv: 1, jti: "old" });
      const tokens = [
        { authorization: `Bearer ${revoked}` },
        { authorization: `${old.authorization}x` },
        { authorization: `Bearer ${app.jwt.sign({ sub: OWNER.id, purpose: "password_reset" })}` },
        { authorization: `Bearer ${app.jwt.sign({ sub: OWNER.id, role: "parent", purpose: "mfa_recovery" })}` },
      ];
      for (const headers of tokens) expect((await app.inject({ method: "GET", url: "/v1/family/deletion", headers })).statusCode).toBe(401);
      expect(rows[0]!.state).toBe("waiting");
    });
    it("somebody else's session doesn't count", async () => {
      parents.push({ ...OWNER, id: "parent-9", email: "other@example.com", familyId: "fam-9" });
      await start();
      expect((await app.inject({ method: "GET", url: "/v1/family/deletion", headers: signedIn("parent-9", "fam-9") })).statusCode).toBe(200);
      expect(rows[0]!.state).toBe("waiting");
    });
    it("the app's own request still works when the database can't note it, and the next one does it", async () => {
      await start();
      const works = prismaMock.familyDeletionRequest.updateMany.getMockImplementation()!;
      prismaMock.familyDeletionRequest.updateMany.mockRejectedValueOnce(new Error("down"));
      const quiet = vi.spyOn(console, "error").mockImplementation(() => {});
      expect((await inApp(OWNER.id)).statusCode).toBe(200);
      quiet.mockRestore();
      prismaMock.familyDeletionRequest.updateMany.mockImplementation(works);
      await inApp(OWNER.id);
      expect(rows[0]!.state).toBe("ended_used");
    });
    it("a wait of the first kind goes on when the account is used", async () => {
      await start();
      rows[0]!.withoutAuthenticator = false;
      await inApp(OWNER.id);
      expect(rows[0]!.state).toBe("waiting");
    });
  });

  it("emails and text messages at the start, in the middle and a day before say that the authenticator is passed over", async () => {
    await start();
    for (let at = 0; at <= 14 * DAY; at += HOUR) await tick(at);
    const sent = to(OWNER.email);
    expect(sent).toHaveLength(4);
    for (const [i, mail] of sent.slice(0, 3).entries()) {
      expect(mail.text).toContain("without your authenticator. This happens on");
      expect(mail.html).toContain("<strong>without your authenticator</strong>");
      expect(mail.text).not.toContain("**");
      expect(mail.text.includes("Reminder: somebody with your password")).toBe(i > 0);
      expect(mail.text).toContain("delete/cancel?token=");
    }
    expect(texts).toHaveLength(3);
    for (const text of texts) {
      expect(text.to).toBe(OWNER.phoneNumber);
      expect(text.body).toContain("without your authenticator");
    }
  });
  it("the link in the email cancels it, and so does support", async () => {
    await start();
    const token = cancelToken(to(OWNER.email)[0]!);
    expect((await form("/v1/account/delete/cancel", { token })).body).toContain("The deletion is cancelled");
    rows[0]!.state = "waiting";
    expect(await stopFamilyWait(rows[0]!.id, { error: () => {} })).toBe(true);
    for (const at of [13 * DAY, 14 * DAY, 16 * DAY]) await tick(at);
    expect(deleted()).toBe(false);
  });
  it("nobody gets into the account with it: no session, no code, no change of the parent", async () => {
    const token = await newLink();
    for (const name of ["lost", "lost-wait", "lost"]) expect((await step(token, name)).headers["set-cookie"]).toBeUndefined();
    await settleFamilyWaits();
    expect(prismaMock.parent.update).not.toHaveBeenCalled();
    expect(prismaMock.parent.updateMany).not.toHaveBeenCalled();
  });
});
