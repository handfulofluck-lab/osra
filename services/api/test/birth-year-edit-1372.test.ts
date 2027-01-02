import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { checkActiveConsent } from "../src/lib/consent.js";
import { updateChildProfile } from "../src/lib/childProfile.js";
import { setEmailSender, type EmailMessage } from "../src/lib/email/index.js";
import { familyRoutes } from "../src/routes/family.js";

const NOW = new Date("2026-12-23T12:00:00Z");
const US = { region: "US", timezone: "America/New_York", timezoneSource: "device" };
const UAE = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" };
const born = (day: string) => new Date(`${day}T00:00:00Z`);

function stored(day: string | null, family = UAE, birthYear = Number(day?.slice(0, 4))) {
  const child = { id: "child-1", familyId: "fam-1", displayName: "Layla", birthYear, birthDate: day === null ? null : born(day) };
  prismaMock.child.findUnique.mockResolvedValue({ ...child, family });
  prismaMock.child.update.mockImplementation(async ({ data }: { data: object }) => ({ ...child, ...data }));
  prismaMock.ruleSet.updateMany.mockResolvedValue({ count: 1 });
}
const edit = (day: string) => updateChildProfile({ childId: "child-1", parentId: "parent-1", data: { birthDate: born(day) } });
const LOCKED = { ok: false, status: 403, error: "birth_date_locked" };

beforeEach(() => {
  resetPrismaMock();
  vi.useFakeTimers({ toFake: ["Date"], now: NOW });
  vi.stubEnv("NODE_ENV", "production");
  vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

describe("correcting a child's date of birth (#1372)", () => {
  // Under 13 no message is kept for training (ADR-0100). Mutants: leave the rows to the monthly batch; delete them at every edit.
  it.each([["2013-12-24", 1], ["2013-12-23", 0]])("with the new date %s deletes the child's stored training messages %i times", async (day, times) => {
    stored("2012-06-15");
    expect(await edit(day)).toMatchObject({ ok: true });
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledTimes(times);
    if (times) expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { childId: "child-1" } });
  });

  // Mutants: drop the gate comparison; drop the record; drop the rules version bump.
  it("refuses a date that would take a US child out of the under-13 block, and changes nothing", async () => {
    stored("2013-12-24", US);
    expect(await edit("2013-12-23")).toEqual(LOCKED);
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
  });

  it("refuses a date that would restart monitoring of a child who has turned 18", async () => {
    stored("2008-12-23");
    expect(await edit("2008-12-24")).toEqual(LOCKED);
    expect(prismaMock.child.update).not.toHaveBeenCalled();
  });

  // Mutant: drop the check, so one wrong digit ends rules, Lock, location and SOS for good. Each date is one day
  // past the limit, and the day before the limit is still accepted.
  it.each([
    ["an adult's date", "2016-06-15", "1986-06-15", UAE],
    ["the 18th birthday is today", "2008-12-24", "2008-12-23", UAE],
    ["one day under 13 in the US", "2013-12-23", "2013-12-24", US],
  ])("refuses a date that would close an open child (%s), and changes nothing", async (_name, from, to, family) => {
    stored(from, family);
    expect(await updateChildProfile({
      childId: "child-1", parentId: "parent-1", data: { displayName: "Sara", birthDate: born(to) },
    })).toEqual({ ok: false, status: 409, error: "birth_date_closes_child", otherParents: false });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
    expect(prismaMock.ruleSet.updateMany).not.toHaveBeenCalled();
    stored("2012-06-15", family);
    expect(await edit(from)).toMatchObject({ ok: true });
  });

  // Mutants: skip the owner check; skip the notice; put the date or the age in it.
  describe("a date that would close the child, sent with the confirmation", () => {
    const confirm = (day: string) => updateChildProfile({
      childId: "child-1", parentId: "parent-1", data: { birthDate: born(day) }, confirmEndsProtection: true,
    });
    const parent = (role: string) => prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1", familyId: "fam-1", role, displayName: "Nadia", email: "nadia@example.test",
    });
    beforeEach(() => {
      prismaMock.parent.findMany.mockResolvedValue([]);
      prismaMock.device.findMany.mockResolvedValue([]);
      prismaMock.alert.create.mockImplementation(async ({ data }: { data: object }) => ({ id: "alert-1", ...data }));
    });

    it.each([["2013-12-23", "2013-12-24", US], ["2008-12-24", "2008-12-23", UAE]])("is saved for the owner, closes the child and tells the other parents (%s to %s)", async (from, to, family) => {
      stored(from, family);
      parent("owner");
      expect(await confirm(to)).toMatchObject({ ok: true, child: { birthDate: born(to) } });
      expect(prismaMock.childBirthYearChange.create).toHaveBeenCalledTimes(1);
      // Mutant: store the end without who confirmed it and when.
      expect(prismaMock.child.update.mock.calls[0]![0].data).toMatchObject({ protectionEndConfirmedAt: NOW, protectionEndConfirmedBy: "parent-1" });
      const alerts = prismaMock.alert.create.mock.calls.map(([call]: [{ data: Record<string, unknown> }]) => call.data);
      expect(alerts).toHaveLength(1);
      expect(alerts[0]).toMatchObject({
        childId: "child-1", familyId: "fam-1", category: "tamper", severity: "critical",
        metadata: { type: "protection_ended", bodyKey: "alertBodyProtectionEnded", bodyParams: { who: "Nadia", child: "Layla" } },
      });
      expect(alerts[0]!.body).toContain("SOS no longer work");
      expect(JSON.stringify(alerts)).not.toMatch(/20\d\d|\b1[38]\b/);
      stored(to, family);
      prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "c1", childId: "child-1", jurisdiction: family.region, revokedAt: null, expiresAt: null });
      expect((await checkActiveConsent("child-1", family.region)).active).toBe(false);
    });

    // Mutants: skip the email; send it to the owner too; let a failed email undo the change.
    it("emails every other parent the alert's own words, and a failed email changes nothing", async () => {
      const sent: EmailMessage[] = [];
      setEmailSender({ name: "test", send: async (message) => {
        sent.push(message);
        if (message.to === "a@example.test") throw new Error("synthetic");
        return { ok: true };
      } });
      try {
        stored("2008-12-24", UAE);
        parent("owner");
        prismaMock.parent.findMany.mockResolvedValue([{ id: "p2", email: "a@example.test" }, { id: "p3", email: "b@example.test" }]);
        expect(await confirm("2008-12-23")).toMatchObject({ ok: true });
      } finally {
        setEmailSender(null);
      }
      expect(prismaMock.parent.findMany).toHaveBeenCalledWith({
        where: { familyId: "fam-1", id: { not: "parent-1" }, OR: [{ role: { not: "guardian" } }, { role: "guardian", permissions: { has: "alerts" } }] }, select: { email: true },
      });
      expect(sent.map((message) => message.to)).toEqual(["a@example.test", "b@example.test"]);
      const text = sent[1]!.text.replace(/[\u2066-\u2069]/g, "");
      expect(sent[1]!.subject).toContain("OSRA protection has ended");
      expect(text).toContain("Nadia confirmed a date of birth that ends OSRA for Layla. Rules, Lock, location, alerts and SOS no longer work on Layla's devices.");
      expect(text).not.toMatch(/2008|\b1[78]\b/);
    });

    it.each([[0, false], [1, true]])("the first refusal says whether another parent will be told (%i others)", async (count, otherParents) => {
      stored("2008-12-24", UAE);
      prismaMock.parent.count.mockResolvedValue(count);
      expect(await edit("2008-12-23")).toEqual({ ok: false, status: 409, error: "birth_date_closes_child", otherParents });
    });

    it.each(["co-parent", "guardian"])("is refused for a %s and changes nothing", async (role) => {
      stored("2013-12-23", US);
      parent(role);
      expect(await confirm("2013-12-24")).toEqual({ ok: false, status: 403, error: "owner_role_required" });
      expect(prismaMock.child.update).not.toHaveBeenCalled();
      expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
      expect(prismaMock.alert.create).not.toHaveBeenCalled();
    });

    it("never opens a closed child, and an ordinary correction tells nobody", async () => {
      parent("owner");
      stored("2015-06-15", US);
      expect(await confirm("2011-06-15")).toEqual(LOCKED);
      stored("2016-06-15");
      expect(await confirm("2015-01-31")).toMatchObject({ ok: true });
      expect(prismaMock.alert.create).not.toHaveBeenCalled();
    });
  });

  // Mutant: accept any first date, so an old US child under 13 is unblocked by typing another year.
  it("a child without a date gets one only inside the birth year already stored", async () => {
    stored(null, US, 2012);
    expect(await edit("2012-06-15")).toMatchObject({ ok: true });
    stored(null, US, 2015);
    expect(await edit("2012-06-15")).toEqual(LOCKED);
  });

  it("records who changed it, from what and to what, and tells the phones", async () => {
    stored("2016-06-15");
    prismaMock.ruleSet.findUnique.mockResolvedValue({ childId: "child-1", rulesVersion: 4, socialMonitoring: {} });
    prismaMock.device.findMany.mockResolvedValue([]);
    prismaMock.parent.findMany.mockResolvedValue([]);
    expect(await edit("2015-01-31")).toMatchObject({ ok: true, child: { birthYear: 2015, birthDate: born("2015-01-31") } });
    expect(prismaMock.childBirthYearChange.create.mock.calls).toEqual([[{
      data: {
        familyId: "fam-1", childId: "child-1", parentId: "parent-1", fromYear: 2016, toYear: 2015,
        fromDate: born("2016-06-15"), toDate: born("2015-01-31"),
      },
    }]]);
    expect(prismaMock.ruleSet.updateMany).toHaveBeenCalledWith({
      where: { childId: "child-1" }, data: { rulesVersion: { increment: 1 } },
    });
    expect(prismaMock.ruleSet.findUnique).toHaveBeenCalled();
  });

  it.each([[{ displayName: "Sara" }], [{ birthDate: born("2016-06-15") }]])("records nothing when the date stays the same (%j)", async (data) => {
    stored("2016-06-15");
    expect(await updateChildProfile({ childId: "child-1", parentId: "parent-1", data })).toMatchObject({ ok: true });
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
    expect(prismaMock.ruleSet.updateMany).not.toHaveBeenCalled();
  });

  it("the route never lets a blocked US child through", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    stored("2015-06-15", US);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...US });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1", childId: "child-1", method: "checkbox_attestation", jurisdiction: "US",
      grantedAt: NOW, expiresAt: null, revokedAt: null,
    });
    const res = await app.inject({
      method: "PATCH", url: "/v1/family/children/child-1", headers: authHeader(app), payload: { birthDate: "2011-06-15" },
    });
    expect([403, 428]).toContain(res.statusCode);
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    await app.close();
  });
});

// Ahmed, review of #2047: the route's own consent check asked the gate first, so the missing date could never be entered.
describe("a child stored without a date of birth, through the route with the gate switched on", () => {
  const CONSENT = { id: "consent-1", childId: "child-1", method: "checkbox_attestation", grantedAt: NOW, expiresAt: null, revokedAt: null };
  async function patch(payload: object, { day = null as string | null, family = UAE, birthYear = 2015, consent = true } = {}) {
    stored(day, family, day === null ? birthYear : undefined);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...family });
    prismaMock.consentRecord.findFirst.mockResolvedValue(consent ? { ...CONSENT, jurisdiction: family.region } : null);
    prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }]);
    prismaMock.ruleSet.findUnique.mockResolvedValue({ childId: "child-1", rulesVersion: 4 });
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method: "PATCH", url: "/v1/family/children/child-1", headers: authHeader(app), payload });
    await app.close();
    return res;
  }
  const unchanged = () => {
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
  };

  // Mutant: the plain `requireConsent`.
  it("a date in the stored year is saved, and the child is open", async () => {
    const res = await patch({ birthDate: "2015-06-15" });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.child.update.mock.calls[0][0]).toMatchObject({ data: { birthDate: born("2015-06-15"), protectionRestartedAt: NOW } });
    stored("2015-06-15");
    expect(await checkActiveConsent("child-1", "OTHER")).toMatchObject({ active: true });
  });

  it("another year that would open a closed US child is refused", async () => {
    const res = await patch({ birthDate: "2012-06-15" }, { family: US });
    expect([res.statusCode, res.json().error]).toEqual([403, "birth_date_locked"]);
    unchanged();
  });

  // Mutant: skip the consent check altogether.
  it("without valid consent the date is refused", async () => {
    const res = await patch({ birthDate: "2015-06-15" }, { consent: false });
    expect([res.statusCode, res.json().error]).toEqual([428, "parental_consent_required"]);
    unchanged();
  });

  // Mutant: open the route for every closed child.
  it("a US child under 13 who has a date is refused as before", async () => {
    const res = await patch({ birthDate: "2012-06-15" }, { day: "2015-06-15", family: US });
    expect([res.statusCode, res.json().error]).toEqual([428, "not_yet_available"]);
    unchanged();
  });

  it("an edit that brings no date is refused too", async () => {
    const res = await patch({ displayName: "Sara" });
    expect([res.statusCode, res.json().error]).toEqual([428, "not_yet_available"]);
    unchanged();
  });

  // Mutant: name the reason in the command. The phone reads it.
  it("the phone is told only that its rules changed", async () => {
    expect((await patch({ birthDate: "2015-06-15" })).statusCode).toBe(200);
    const sent = JSON.stringify(prismaMock.deviceCommand.create.mock.calls);
    expect(sent).toContain('"rules_changed"');
    expect(sent).not.toMatch(/birth|timezone/i);
  });
});
