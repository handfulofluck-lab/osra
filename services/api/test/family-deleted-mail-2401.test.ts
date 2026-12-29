import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createHash } from "node:crypto";
import { accountRoutes } from "../src/routes/account.js";
import { familyRoutes } from "../src/routes/family.js";
import { FAMILY_SCOPED_DELETES } from "../src/lib/accountDeletion.js";
import { setEmailSender, type EmailMessage, type EmailSender } from "../src/lib/email/index.js";
import { eraseFamilyAndTell, settleFamilyDeletedMails } from "../src/lib/familyDeletedMail.js";
import { DELETED_SESSION_MARKER } from "../src/lib/sessions.js";
import { CHILD_SCOPED_DELETE_ORDER } from "../src/lib/usageModel.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("argon2", () => ({
  default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") },
}));

/** #2401: the owner deletes the family, and everybody whose account goes with it is told once. */

const OWNER = {
  id: "parent-1", familyId: "fam-1", email: "owner@example.com", displayName: "Omar",
  role: "owner", permissions: [] as string[], passwordHash: "h", mfaEnabled: false, mfaSecret: null, sessionVersion: 3,
};
const SARA = { ...OWNER, id: "parent-2", email: "sara@example.com", displayName: "Sara", role: "co-parent" };
const AUNT = { ...OWNER, id: "parent-3", email: "aunt@example.com", displayName: "Huda", role: "guardian" };
const CHILD = "Yusuf";
const BODY = { password: "CorrectHorseBatteryStaple!" };

type Where = Record<string, any>;
let parents = [OWNER, SARA, AUNT];
let gone = false;
let mails: EmailMessage[] = [];
const sender = (send: EmailSender["send"]) => setEmailSender({ name: "test", send });
const mailTo = (email: string) => mails.filter((m) => m.to === email);

beforeEach(() => {
  resetPrismaMock();
  parents = [OWNER, SARA, AUNT];
  gone = false;
  mails = [];
  sender(async (m) => { mails.push(m); return { ok: true }; });
  const redis = getRedis() as unknown as MockRedis;
  redis.get.mockResolvedValue(null);
  redis.set.mockResolvedValue("OK");
  redis.smembers.mockResolvedValue([]);
  redis.publish.mockResolvedValue(0);
  prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: Where }) => parents.find((p) => p.id === where.id) ?? null);
  // Like the database: after the deletion there is nobody left to read.
  prismaMock.parent.findMany.mockImplementation(async () => (gone ? [] : parents.map(({ id, email }) => ({ id, email }))));
  prismaMock.parent.update.mockResolvedValue({});
  prismaMock.child.findMany.mockResolvedValue([{ id: "child-1", displayName: CHILD }]);
  prismaMock.child.delete.mockResolvedValue({});
  prismaMock.consentRecord.count.mockResolvedValue(0);
  prismaMock.family.findUnique.mockImplementation(async () => (gone ? null : { timezone: "Asia/Dubai" }));
  prismaMock.family.delete.mockImplementation(async () => { gone = true; return {}; });
  prismaMock.parentConsentEvent.findFirst.mockImplementation(async ({ where }: { where: Where }) =>
    !gone && where.parentId === SARA.id ? { locale: "fr" } : null);
  for (const model of new Set([...CHILD_SCOPED_DELETE_ORDER, ...Object.keys(FAMILY_SCOPED_DELETES)])) {
    if (model !== "child") (prismaMock as unknown as Record<string, Record<string, ReturnType<typeof vi.fn>>>)[model].deleteMany.mockResolvedValue({ count: 1 });
  }
});
afterEach(async () => {
  await settleFamilyDeletedMails();
  setEmailSender(null);
});

async function deleteInApp(language?: string) {
  const app = await buildApp(familyRoutes, "/v1/family");
  const token = app.jwt.sign({ sub: OWNER.id, familyId: "fam-1", role: "parent" });
  return app.inject({
    method: "DELETE", url: "/v1/family", payload: BODY,
    headers: { authorization: `Bearer ${token}`, ...(language ? { "accept-language": language } : {}) },
  });
}

async function deleteOnWeb() {
  const token = "a".repeat(64);
  const link = {
    id: "link-1", parentId: OWNER.id, usedAt: null, createdAt: new Date(), expiresAt: new Date(Date.now() + 60_000),
    tokenHash: createHash("sha256").update(token).digest("hex"),
  };
  prismaMock.accountDeletionToken.findUnique.mockResolvedValue(link);
  prismaMock.accountDeletionToken.findFirst.mockResolvedValue(link);
  prismaMock.accountDeletionToken.updateMany.mockResolvedValue({ count: 1 });
  const app = await buildApp(accountRoutes, "/v1/account");
  return app.inject({ method: "POST", url: "/v1/account/delete/confirm", payload: { token, ...BODY } });
}

describe("#2401 the emails after the owner deleted the family", () => {
  it("F1 an owner alone gets one email, and it says that it happened in the app", async () => {
    parents = [OWNER];
    expect((await deleteInApp("en")).statusCode).toBe(200);
    await settleFamilyDeletedMails();
    expect(mails).toHaveLength(1);
    expect(mails[0]).toMatchObject({ to: OWNER.email, subject: "Your family and its data were deleted" });
    expect(mails[0]!.text).toMatch(/were deleted on .*Asia\/Dubai.* in the OSRA app\./);
    expect(mails[0]!.text).not.toContain("web page");
  });

  it("F2 the other parent and the guardian get one each, in their own language, without a name or an address", async () => {
    expect((await deleteInApp("en")).statusCode).toBe(200);
    await settleFamilyDeletedMails();
    expect(mails.map((m) => m.to).sort()).toEqual([AUNT.email, OWNER.email, SARA.email]);
    expect(mailTo(SARA.email)[0]!.subject).toBe("Votre famille OSRA a été supprimée");
    const aunt = mailTo(AUNT.email)[0]!; // no stored language: English and Arabic
    expect(aunt.text).toContain("The family's owner deleted it and all its data on");
    expect(aunt.text).toContain("Asia/Dubai");
    expect(aunt.text).toContain("OSRA no longer protects the children's devices.");
    expect(aunt.text).toContain("talk to the family's owner");
    expect(aunt.text).toContain("حُذفت عائلتك");
    for (const m of [mailTo(SARA.email)[0]!, aunt]) {
      const all = `${m.subject}\n${m.text}\n${m.html}`;
      for (const secret of [...parents.flatMap((p) => [p.displayName, p.email]), CHILD, "{when}"]) expect(all).not.toContain(secret);
    }
  });

  it("F3 the web page tells the same people, and the owner's email names the web page", async () => {
    const res = await deleteOnWeb();
    expect(res.statusCode).toBe(200);
    expect(res.body).toContain("The family and all its data have been deleted");
    await settleFamilyDeletedMails();
    expect(mails.map((m) => m.to).sort()).toEqual([AUNT.email, OWNER.email, SARA.email]);
    expect(mailTo(OWNER.email)[0]!.text).toContain("from the web page");
  });

  it("F4 a deletion that fails tells nobody, and the one that works afterwards tells everybody once", async () => {
    prismaMock.family.delete.mockRejectedValueOnce(new Error("database away"));
    expect((await deleteInApp()).statusCode).toBe(500);
    await settleFamilyDeletedMails();
    expect(mails).toHaveLength(0);
    expect((await deleteInApp()).statusCode).toBe(200);
    await settleFamilyDeletedMails();
    expect(mails).toHaveLength(3);
  });

  it("F5 the family is gone but the last step in Redis failed: they are told, because nobody can repeat it", async () => {
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockImplementation(async (_key: string, value: string) => {
      if (value === DELETED_SESSION_MARKER) throw new Error("redis away");
      return "OK";
    });
    expect((await deleteInApp()).statusCode).toBe(500);
    await settleFamilyDeletedMails();
    expect(gone).toBe(true);
    expect(mails).toHaveLength(3);
  });

  it("F6 one email that fails stops neither the others nor the deletion", async () => {
    sender(async (m) => {
      if (m.to === OWNER.email) throw new Error(`rejected ${m.to}`);
      if (m.to === SARA.email) return { ok: false, reason: "HTTP 400", retryable: false };
      mails.push(m);
      return { ok: true };
    });
    expect((await deleteInApp()).statusCode).toBe(200);
    await settleFamilyDeletedMails();
    expect(mails.map((m) => m.to)).toEqual([AUNT.email]);
  });

  it("F6 the log says that an email failed, without the address", async () => {
    sender(async (m) => { throw new Error(`rejected ${m.to}`); });
    const error = vi.fn();
    await eraseFamilyAndTell({ id: OWNER.id, familyId: "fam-1", from: "app", locale: "en" }, { error });
    await settleFamilyDeletedMails();
    expect(error).toHaveBeenCalledTimes(3);
    expect(JSON.stringify(error.mock.calls)).not.toContain("@");
  });

  it("F7 the answer doesn't wait for an email service that hangs", async () => {
    let release = () => {};
    const hanging = new Promise<void>((resolve) => { release = resolve; });
    sender(async (m) => { await hanging; mails.push(m); return { ok: true }; });
    expect((await deleteInApp()).statusCode).toBe(200);
    expect(mails).toHaveLength(0);
    release();
    await settleFamilyDeletedMails();
    expect(mails).toHaveLength(3);
  });

  it("F8 addresses that can't be read don't stop the deletion", async () => {
    prismaMock.parent.findMany.mockImplementation(async ({ select }: { select: Where }) => {
      if (select.email) throw new Error("no addresses");
      return parents.map(({ id }) => ({ id }));
    });
    expect((await deleteInApp()).statusCode).toBe(200);
    await settleFamilyDeletedMails();
    expect(gone).toBe(true);
    expect(mails).toHaveLength(0);
  });
});
