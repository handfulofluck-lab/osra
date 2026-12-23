import { readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { ageGroup, parseBirthDate } from "../src/lib/childAge.js";
import { updateChildProfile } from "../src/lib/childProfile.js";
import { CHILD_REF } from "../src/middleware/requireFamily.js";
import { familyRoutes } from "../src/routes/family.js";

const NOW = new Date("2026-12-23T12:00:00Z");
const US = { region: "US", timezone: "America/New_York", timezoneSource: "device" };
const UAE = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" };
const born = (day: string) => new Date(`${day}T00:00:00Z`);

function stored(day: string | null, family = UAE, birthYear = Number(day?.slice(0, 4))) {
  const child = { id: "child-1", familyId: "fam-1", birthYear, birthDate: day === null ? null : born(day) };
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

  it("allows a correction that closes the gate, so the true age always wins", async () => {
    stored("2013-12-23", US);
    expect(await edit("2013-12-24")).toMatchObject({ ok: true });
    stored("2008-12-24");
    expect(await edit("2008-12-23")).toMatchObject({ ok: true });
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

describe("adding a child needs the full date of birth (#1372)", () => {
  async function add(child: object, family: object = UAE) {
    vi.stubEnv("NODE_ENV", "test");
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...family });
    prismaMock.child.create.mockResolvedValue({ id: "child-1" });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-1" });
    const region = (family as { region: string }).region;
    const res = await app.inject({
      method: "POST", url: "/v1/family/children", headers: authHeader(app),
      payload: { displayName: "Sam", consent: { method: "checkbox_attestation", jurisdiction: region }, ...child },
    });
    await app.close();
    return res.statusCode;
  }

  // Mutants: make the date optional; fall back to the year; accept a day that does not exist.
  it.each([
    ["no date", {}],
    ["the year only", { birthYear: 2015 }],
    ["a year and month", { birthDate: "2015-06" }],
    ["a day that does not exist", { birthDate: "2015-02-29" }],
    ["a time", { birthDate: "2015-06-15T00:00:00Z" }],
    ["tomorrow everywhere", { birthDate: "2026-12-25" }],
    ["an empty date", { birthDate: null }],
  ])("refuses %s", async (_name, child) => {
    expect(await add(child)).toBe(400);
    expect(prismaMock.child.create).not.toHaveBeenCalled();
  });

  // Mutant: drop `birthYear` from the edit schema, so an older app is told "saved" while nothing changed.
  it("an edit that still sends the year is refused, not ignored", async () => {
    vi.stubEnv("NODE_ENV", "test");
    const app = await buildApp(familyRoutes, "/v1/family");
    stored("2015-06-15");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...UAE });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1", childId: "child-1", method: "checkbox_attestation", jurisdiction: "OTHER", grantedAt: NOW, expiresAt: null, revokedAt: null,
    });
    const res = await app.inject({
      method: "PATCH", url: "/v1/family/children/child-1", headers: authHeader(app), payload: { birthYear: 2014 },
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("stores the date, and the consent record holds the age group but never the date", async () => {
    expect(await add({ birthDate: "2013-12-24" })).toBe(201);
    expect(prismaMock.child.create.mock.calls[0][0]).toMatchObject({ data: { birthDate: born("2013-12-24"), birthYear: 2013 } });
    const consent = (prismaMock.consentRecord.create.mock.calls[0][0] as { data: object }).data;
    expect(consent).toMatchObject({ ageGroup: "under_13" });
    expect(JSON.stringify(consent)).not.toContain("2013");
  });

  it("consent given again records the age group of that day", async () => {
    vi.stubEnv("NODE_ENV", "test");
    const app = await buildApp(familyRoutes, "/v1/family");
    stored("2013-12-23");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...UAE });
    prismaMock.consentRecord.create.mockResolvedValue({ id: "consent-2" });
    prismaMock.device.findMany.mockResolvedValue([]);
    const res = await app.inject({
      method: "POST", url: "/v1/family/children/child-1/consent", headers: authHeader(app),
      payload: { method: "checkbox_attestation", jurisdiction: "OTHER" },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.consentRecord.create.mock.calls[0][0]).toMatchObject({ data: { ageGroup: "13_to_17" } });
    await app.close();
  });
});

describe("age group", () => {
  it.each([
    ["2013-12-24", "under_13"], ["2013-12-23", "13_to_17"], ["2008-12-24", "13_to_17"], ["2008-12-23", null], [null, null],
  ])("%s is %s", (day, group) => expect(ageGroup(day === null ? null : born(day), "Asia/Dubai", NOW)).toBe(group));

  it("takes the younger group while the day is still running somewhere", () => {
    expect(ageGroup(born("2013-12-23"), null, new Date("2026-12-23T11:00:00Z"))).toBe("under_13");
  });

  it("reads a date exactly", () => {
    expect(parseBirthDate("2016-02-29")).toEqual(born("2016-02-29"));
    expect(parseBirthDate("2015-02-29")).toBeNull();
    expect(parseBirthDate("15/06/2015")).toBeNull();
  });
});

describe("the date stays with the parent (#1372)", () => {
  // The files that may read it. A new one is a decision for the privacy review, not a test update.
  it("no other server file reads the date of birth", () => {
    const root = join(import.meta.dirname, "../src");
    const files = readdirSync(root, { recursive: true, encoding: "utf8" })
      .filter((file) => file.endsWith(".ts") && readFileSync(join(root, file), "utf8").includes("birthDate"))
      .map((file) => file.replaceAll("\\", "/")).sort();
    expect(files).toEqual([
      "jobs/trainingFeedbackBatch.ts", "lib/childAge.ts", "lib/childProfile.ts", "lib/marketGate.ts", "lib/trainingFeedback.ts",
      "routes/family.ts",
    ]);
  });

  it("a child inside a device, alert or place answer carries neither the date nor the year", () => {
    expect(Object.keys(CHILD_REF.select).sort()).toEqual(["avatarUrl", "createdAt", "displayName", "familyId", "id"]);
  });

  it("the child's age is not sent to the text checker", () => {
    const root = join(import.meta.dirname, "../src");
    for (const file of ["lib/contentAnalysis.ts", "routes/social.ts", "routes/content.ts"]) {
      expect(readFileSync(join(root, file), "utf8"), file).not.toMatch(/child_age|childAge/);
    }
  });
});
