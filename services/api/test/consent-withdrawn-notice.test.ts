import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { familyRoutes } from "../src/routes/family.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { settleConsentWithdrawnNotices } from "../src/lib/consentWithdrawn.js";
import { authHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * Every parent hears that a consent was withdrawn. Mutants: leave out the parent who did it; send on every tap; wait for
 * the messages; let a failed one undo or refuse the withdrawal; say that something was deleted.
 */
const OWNER = { id: "parent-1", email: "owner@example.test", displayName: "Nadia" };
const OTHER = { id: "parent-2", email: "other@example.test", displayName: "Omar" };
const plain = (text: string) => text.replace(/[\u2066-\u2069]/g, "");

describe("a parent withdraws the consent for a child", () => {
  let app: FastifyInstance;
  let sent: EmailMessage[];

  beforeEach(async () => {
    resetPrismaMock();
    sent = [];
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Layla" });
    prismaMock.parent.findMany.mockResolvedValue([OWNER, OTHER]);
    prismaMock.consentRecord.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.create.mockClear();
    setEmailSender({ name: "test", send: async (message) => { sent.push(message); return { ok: true }; } });
    app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    await app.register(familyRoutes, { prefix: "/v1/family" });
    await app.ready();
  });
  afterEach(async () => {
    setEmailSender(null);
    setPushProviders([]);
    await app.close();
  });

  const withdraw = (headers: Record<string, string> = {}) =>
    app.inject({ method: "POST", url: "/v1/family/children/child-1/consent/revoke", headers: { ...authHeader(app, "fam-1"), ...headers } });
  const alerts = () => prismaMock.alert.create.mock.calls.map(([arg]: [{ data: Record<string, unknown> }]) => arg.data);

  it("asks for the parents the push may reach, so the mail goes no further", async () => {
    // Mutant: read every parent; a guardian without `alerts` gets the mail and no push.
    expect((await withdraw()).statusCode).toBe(200);
    await settleConsentWithdrawnNotices();
    expect(prismaMock.parent.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: { familyId: "fam-1", OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }] },
    }));
  });

  it("one alert for the family, a push to every parent also when the family muted them, and one email to each", async () => {
    const pushed: string[] = [];
    setPushProviders([{ platform: "android", canWakeDevices: true, send: async (token) => { pushed.push(token); return { ok: true }; } }]);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", createdAt: new Date(), lastActivityAt: new Date(), acknowledged: false, ...data }));
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", pushEnabled: false, dailyEmail: false, weeklyEmail: false, emails: [] });
    prismaMock.parent.findMany.mockResolvedValue([{ ...OWNER, sessionVersion: 1 }, { ...OTHER, sessionVersion: 1 }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t1", parentId: OWNER.id, token: "tok-owner", platform: "android", sessionVersion: 1 },
      { id: "t2", parentId: OTHER.id, token: "tok-other", platform: "android", sessionVersion: 1 },
    ]);
    expect((await withdraw({ "accept-language": "en" })).statusCode).toBe(200);
    await settleConsentWithdrawnNotices();

    expect(alerts()).toHaveLength(1);
    const [alert] = alerts();
    expect(alert).toMatchObject({
      childId: "child-1", familyId: "fam-1", category: "tamper", severity: "critical", title: "OSRA has stopped for Layla",
      metadata: { type: "consent_withdrawn", bodyKey: "alertBodyConsentWithdrawn", bodyParams: { who: "Nadia", childName: "Layla" } },
    });
    expect(pushed.sort()).toEqual(["tok-other", "tok-owner"]);

    expect(sent.map((message) => message.to).sort()).toEqual(["other@example.test", "owner@example.test"]);
    const own = plain(sent.find((message) => message.to === OWNER.email)!.text);
    const other = plain(sent.find((message) => message.to === OTHER.email)!.text);
    expect(own).toContain("You withdrew consent for Layla. SOS, alerts, location, rules and Lock stop working on Layla's devices.");
    expect(own).toContain("If this wasn't you, change your password now.");
    expect(other).toContain("Nadia withdrew consent for Layla. SOS, alerts, location, rules and Lock stop working on Layla's devices.");
    expect(other).not.toContain("password");
    for (const text of [own, other, alert!.body as string]) expect(text).toContain("Data collected before isn't deleted by this.");
  });

  it("a second tap finds no consent left and tells nobody again", async () => {
    prismaMock.consentRecord.updateMany.mockResolvedValue({ count: 0 });
    expect((await withdraw()).json()).toMatchObject({ revoked: true, count: 0 });
    await settleConsentWithdrawnNotices();
    expect(alerts()).toHaveLength(0);
    expect(sent).toHaveLength(0);
  });

  it("the answer doesn't wait for a message", async () => {
    let release = () => {};
    const slow = new Promise<void>((resolve) => { release = resolve; });
    setEmailSender({ name: "slow", send: async (message) => { await slow; sent.push(message); return { ok: true }; } });
    expect((await withdraw()).statusCode).toBe(200);
    expect(sent).toHaveLength(0);
    release();
    await settleConsentWithdrawnNotices();
    expect(sent).toHaveLength(2);
  });

  it("a message that fails takes nothing back and holds up no other", async () => {
    prismaMock.alert.create.mockRejectedValueOnce(new Error("synthetic"));
    setEmailSender({ name: "test", send: async (message) => {
      if (message.to === OWNER.email) throw new Error("synthetic");
      sent.push(message);
      return { ok: true };
    } });
    expect((await withdraw()).json()).toMatchObject({ revoked: true, count: 1 });
    await settleConsentWithdrawnNotices();
    expect(sent.map((message) => message.to)).toEqual([OTHER.email]);
    expect(prismaMock.consentRecord.updateMany).toHaveBeenCalledTimes(1);
  });

  it("not even the names can be read: the withdrawal stands", async () => {
    prismaMock.parent.findMany.mockRejectedValue(new Error("synthetic"));
    expect((await withdraw()).statusCode).toBe(200);
    await settleConsentWithdrawnNotices();
    expect(alerts()).toHaveLength(0);
  });

  it("a second withdrawal, after a new consent, is told again", async () => {
    await withdraw();
    prismaMock.consentRecord.updateMany.mockResolvedValue({ count: 0 });
    await withdraw();
    prismaMock.consentRecord.updateMany.mockResolvedValue({ count: 1 }); // the new consent
    await withdraw();
    await settleConsentWithdrawnNotices();
    expect(alerts()).toHaveLength(2);
    expect(sent.filter((message) => message.to === OTHER.email)).toHaveLength(2);
  });

  it("without a name it says the family owner, in each parent's own language", async () => {
    prismaMock.parent.findMany.mockResolvedValue([{ ...OWNER, displayName: null }, OTHER]);
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({ locale: "fr" });
    await withdraw({ "accept-language": "tr" });
    await settleConsentWithdrawnNotices();
    expect(alerts()[0]).toMatchObject({ metadata: { bodyKey: "alertBodyConsentWithdrawnNoName", bodyParams: { childName: "Layla" } } });
    expect(alerts()[0]!.body).toMatch(/^The family owner withdrew consent for Layla\..*The family owner can give consent again/);
    expect(plain(sent.find((message) => message.to === OWNER.email)!.text)).toContain("Layla için verilen onayı geri çektiniz.");
    expect(plain(sent.find((message) => message.to === OTHER.email)!.text)).toContain("Le responsable de la famille a retiré le consentement pour Layla.");
  });
});
