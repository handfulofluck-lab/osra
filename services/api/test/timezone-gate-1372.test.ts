import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { fillFamilyTimeZone } from "../src/lib/familyTimeZone.js";
import { familyRoutes } from "../src/routes/family.js";

/** #1372: the family's time zone can close a child. Every row runs with the release gate switched on. */
const US_ZONE = "America/New_York";
const DUBAI = "Asia/Dubai";
type Row = { id: string; displayName: string; birthDate: Date | null; protectionEndConfirmedAt: Date | null };
const child = (id: string, displayName: string, born: string): Row =>
  ({ id, displayName, birthDate: new Date(`${born}T00:00:00Z`), protectionEndConfirmedAt: null });
const layla = child("c-young", "Layla", "2016-06-15");
const omar = child("c-young-2", "Omar", "2017-01-02");
const sami = child("c-teen", "Sami", "2011-06-15");

let sent: EmailMessage[];
const stored = (timezone: string, timezoneSource: string, children: Row[]) =>
  prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", region: "OTHER", timezone, timezoneSource, children, parents: [] });
const alerts = () => prismaMock.alert.create.mock.calls.map(([call]: [{ data: Record<string, unknown> }]) => call.data);

async function choose(payload: object, role = "owner") {
  const app = await buildApp(familyRoutes, "/v1/family");
  prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role, displayName: "Nadia", email: "nadia@example.test" });
  const res = await app.inject({ method: "PATCH", url: "/v1/family/me", headers: authHeader(app), payload });
  await app.close();
  return res;
}

beforeEach(() => {
  resetPrismaMock();
  vi.stubEnv("NODE_ENV", "production");
  vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
  sent = [];
  setEmailSender({ name: "test", send: async (message) => { sent.push(message); return { ok: true }; } });
  prismaMock.$transaction.mockImplementation(async (run: (tx: unknown) => unknown) => run(prismaMock));
  prismaMock.$queryRaw.mockResolvedValue([]);
  prismaMock.device.findMany.mockResolvedValue([]);
  prismaMock.parent.count.mockResolvedValue(1);
  prismaMock.parent.findMany.mockResolvedValue([{ id: "p2", email: "b@example.test" }]);
  prismaMock.alert.create.mockImplementation(async ({ data }: { data: object }) => ({ id: "alert-1", ...data }));
  prismaMock.family.update.mockImplementation(async ({ data }: { data: object }) => ({ id: "fam-1", ...data }));
});
afterEach(() => { vi.unstubAllEnvs(); setEmailSender(null); });

describe("the owner chooses a zone that would close a child", () => {
  // Synthetic names and addresses only.
  // Mutants: save first and ask later; name every child; name nobody.
  it("is refused the first time, names each child it would close, and changes nothing", async () => {
    stored(DUBAI, "parent", [layla, sami, omar]);
    const res = await choose({ timezone: US_ZONE });
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({
      error: "timezone_closes_child", otherParents: true,
      children: [{ id: "c-young", displayName: "Layla" }, { id: "c-young-2", displayName: "Omar" }],
    });
    expect(prismaMock.family.update).not.toHaveBeenCalled();
    expect(prismaMock.child.updateMany).not.toHaveBeenCalled();
    expect(alerts()).toEqual([]);
    expect(sent).toEqual([]);
  });

  it("is saved with the confirmation: who and when are stored, and the other parents are told", async () => {
    stored(DUBAI, "parent", [layla, sami]);
    const res = await choose({ timezone: US_ZONE, confirmEndsProtection: true });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.child.updateMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.child.updateMany).toHaveBeenCalledWith({
      where: { id: { in: ["c-young"] } },
      data: { protectionEndConfirmedAt: expect.any(Date), protectionEndConfirmedBy: "parent-1" },
    });
    expect(alerts()).toHaveLength(1);
    expect(alerts()[0]).toMatchObject({
      childId: "c-young", severity: "critical",
      metadata: { type: "protection_ended", bodyKey: "alertBodyTimeZoneEnded", bodyParams: { child: "Layla" } },
    });
    expect(prismaMock.parent.findMany).toHaveBeenCalledWith({
      where: { familyId: "fam-1", id: { not: "parent-1" }, OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }] }, select: { email: true },
    });
    expect(sent.map((m) => m.to)).toEqual(["b@example.test"]);
    expect(JSON.stringify([alerts(), sent])).not.toMatch(/New_York|America/);
  });

  it.each(["co-parent", "guardian"])("is refused for a %s, also with the confirmation", async (role) => {
    stored(DUBAI, "parent", [layla]);
    expect((await choose({ timezone: US_ZONE, confirmEndsProtection: true }, role)).statusCode).toBe(403);
    expect(prismaMock.family.update).not.toHaveBeenCalled();
  });

  it("a zone that closes nobody is saved without a question", async () => {
    stored(DUBAI, "parent", [layla, sami]);
    expect((await choose({ timezone: "Europe/Paris" })).statusCode).toBe(200);
    stored(DUBAI, "parent", [sami]);
    expect((await choose({ timezone: US_ZONE })).statusCode).toBe(200);
    expect(prismaMock.child.updateMany).not.toHaveBeenCalled();
    expect(alerts()).toEqual([]);
  });
});

describe("the server fills an unset zone", () => {
  // Mutants: mark the end as confirmed; tell nobody; skip the owner.
  it("counts at once, stores no confirmation, and tells every parent", async () => {
    prismaMock.family.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.parent.findMany.mockResolvedValue([{ email: "a@example.test", role: "owner" }, { email: "b@example.test", role: "co-parent" }]);
    stored(US_ZONE, "device", [layla, sami]);
    await fillFamilyTimeZone("fam-1", US_ZONE);
    expect(prismaMock.child.updateMany).not.toHaveBeenCalled();
    expect(alerts().map((a: Record<string, unknown>) => a.childId)).toEqual(["c-young"]);
    expect(alerts()[0]).toMatchObject({
      title: "Check the family's time zone", severity: "critical",
      metadata: { type: "time_zone_check", bodyKey: "alertBodyTimeZoneCheck", bodyParams: { child: "Layla", zone: US_ZONE } },
    });
    // Mutant: mail a guardian without `alerts`, who gets no push either.
    expect(prismaMock.parent.findMany).toHaveBeenCalledWith({ where: { familyId: "fam-1", OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }] }, select: { email: true, role: true } });
    // Mutants: say that OSRA has ended; ask a parent who cannot answer.
    const plain = sent.map((m) => ({ to: m.to, text: m.text.replace(/[\u2066-\u2069]/g, "") }));
    expect(plain.map((m) => m.to)).toEqual(["a@example.test", "b@example.test"]);
    expect(plain[0]!.text).toMatch(/With the time zone New York \(GMT-[45]\), OSRA has stopped for Layla\. Is this time zone right\?/);
    expect(plain[1]!.text).toContain("OSRA has stopped for Layla. The family owner is asked to check it.");
    expect(plain[1]!.text).not.toContain("New York");
    expect(JSON.stringify([alerts(), sent])).not.toContain("OSRA ends");
  });

  it("a zone that was already set, or one that closes nobody, tells nobody", async () => {
    prismaMock.family.updateMany.mockResolvedValue({ count: 0 });
    stored(US_ZONE, "device", [layla]);
    await fillFamilyTimeZone("fam-1", US_ZONE);
    prismaMock.family.updateMany.mockResolvedValue({ count: 1 });
    stored(DUBAI, "device", [layla]);
    await fillFamilyTimeZone("fam-1", DUBAI);
    expect(alerts()).toEqual([]);
  });

  it("a failure afterwards does not refuse the sign-in", async () => {
    prismaMock.family.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.family.findUnique.mockRejectedValue(new Error("synthetic"));
    await expect(fillFamilyTimeZone("fam-1", US_ZONE)).resolves.toBeUndefined();
  });
});

describe("the owner's answer to a filled zone", () => {
  // Mutant: treat the same zone as "no change", so the question can never be answered.
  it("the same zone again still asks, and the confirmation makes it final", async () => {
    stored(US_ZONE, "device", [layla]);
    expect((await choose({ timezone: US_ZONE })).statusCode).toBe(409);
    expect((await choose({ timezone: US_ZONE, confirmEndsProtection: true })).statusCode).toBe(200);
    expect(prismaMock.child.updateMany).toHaveBeenCalledWith({
      where: { id: { in: ["c-young"] } },
      data: { protectionEndConfirmedAt: expect.any(Date), protectionEndConfirmedBy: "parent-1" },
    });
  });

  // Mutants: leave the old confirmation in place; forget to tell the phone that protection is back.
  it.each(["device", "parent"])("the right zone opens the child again without a new pairing (zone set by: %s)", async (source) => {
    stored(US_ZONE, source, [{ ...layla, protectionEndConfirmedAt: source === "parent" ? new Date() : null }]);
    prismaMock.child.findUnique.mockResolvedValue({ ...layla, family: { region: "OTHER", timezone: DUBAI, timezoneSource: "parent" } });
    expect((await choose({ timezone: DUBAI })).statusCode).toBe(200);
    expect(prismaMock.child.updateMany).toHaveBeenCalledWith({
      where: { id: { in: ["c-young"] } },
      data: { protectionEndConfirmedAt: null, protectionEndConfirmedBy: null, protectionRestartedAt: expect.any(Date) },
    });
    expect(prismaMock.ruleSet.updateMany).toHaveBeenCalledWith({ where: { childId: { in: ["c-young"] } }, data: { rulesVersion: { increment: 1 } } });
    // Every parent, the owner too, sees that it is on again. Mutants: tell nobody; leave out the owner.
    expect(alerts()).toHaveLength(1);
    expect(alerts()[0]).toMatchObject({
      childId: "c-young", severity: "info", title: "OSRA protection is on again",
      metadata: { type: "protection_on_again", bodyKey: "alertBodyProtectionOnAgain", bodyParams: { child: "Layla" } },
    });
    // No command from before comes back. Mutant: open the child without the clean-up.
    expect(prismaMock.deviceCommand.updateMany).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({ device: { childId: "c-young" } }), data: { status: "expired" },
    }));
  });

  // Mutant: announce protection that isn't there.
  it("without consent the right zone opens the gate, but nobody is told that protection is on", async () => {
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);
    stored(US_ZONE, "device", [layla]);
    prismaMock.child.findUnique.mockResolvedValue({ ...layla, family: { region: "OTHER", timezone: DUBAI, timezoneSource: "parent" } });
    expect((await choose({ timezone: DUBAI })).statusCode).toBe(200);
    expect(alerts()).toEqual([]);
  });

  it.each([["owner", "device", null, true], ["owner", "parent", null, false], ["owner", "device", new Date(), false], ["co-parent", "device", null, false]])(
    "the family answer carries the question for: %s, zone from %s, confirmed %s = %s",
    async (role, source, confirmedAt, asks) => {
      const app = await buildApp(familyRoutes, "/v1/family");
      const parents = [{ id: "parent-1", role, email: "a@example.test" }, { id: "p2", role: "co-parent", email: "b@example.test" }];
      prismaMock.family.findUnique.mockResolvedValue({
        id: "fam-1", name: "F", region: "OTHER", timezone: US_ZONE, timezoneSource: source, parents,
        children: [{ ...layla, protectionEndConfirmedAt: confirmedAt, devices: [], ruleSet: null }],
      });
      const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
      expect(res.statusCode).toBe(200);
      expect(res.json().family.timezoneQuestion).toEqual(asks ? { children: [{ id: "c-young", displayName: "Layla" }], otherParents: true } : undefined);
      expect(res.body).not.toContain("protectionEndConfirmed");
      await app.close();
    });
});
