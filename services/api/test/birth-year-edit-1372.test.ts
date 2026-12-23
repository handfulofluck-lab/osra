import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { updateChildProfile } from "../src/lib/childProfile.js";
import { familyRoutes } from "../src/routes/family.js";

const year = new Date().getUTCFullYear();
const US = { region: "US", timezone: "America/New_York", timezoneSource: "device" };
const UAE = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" };

function stored(birthYear: number, family = UAE) {
  prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", birthYear, family });
  prismaMock.child.update.mockImplementation(async ({ data }: { data: object }) => ({ id: "child-1", birthYear, ...data }));
  prismaMock.ruleSet.updateMany.mockResolvedValue({ count: 1 });
}
const edit = (data: object) => updateChildProfile({ childId: "child-1", parentId: "parent-1", data });

beforeEach(() => {
  resetPrismaMock();
  vi.stubEnv("NODE_ENV", "production");
  vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
});
afterEach(() => vi.unstubAllEnvs());

describe("correcting a child's birth year (#1372)", () => {
  // Mutants: drop the gate comparison; drop the record; drop the rules version bump.
  it("refuses a year that would take a US child out of the under-13 block, and changes nothing", async () => {
    stored(year - 11, US);
    expect(await edit({ birthYear: year - 15 })).toEqual({ ok: false, status: 403, error: "birth_year_locked" });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
  });

  it("refuses a year that would restart monitoring of a child who may be 18", async () => {
    stored(year - 18);
    expect(await edit({ birthYear: year - 15 })).toMatchObject({ ok: false, error: "birth_year_locked" });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
  });

  // Mutant: drop the check, so one wrong digit ends rules, Lock, location and SOS for good.
  it.each([
    ["an adult's year", 10, 40, UAE], ["the year of the 18th birthday", 17, 18, UAE], ["under 13 in the US", 15, 11, US],
  ])("refuses a year that would close an open child (%s), and changes nothing", async (_name, from, to, family) => {
    stored(year - from, family);
    expect(await edit({ displayName: "Sara", birthYear: year - to })).toEqual({ ok: false, status: 409, error: "birth_year_closes_child" });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
    expect(prismaMock.ruleSet.updateMany).not.toHaveBeenCalled();
  });

  it("records who changed it, from what and to what, and tells the phones", async () => {
    stored(year - 10);
    prismaMock.ruleSet.findUnique.mockResolvedValue({ childId: "child-1", rulesVersion: 4, socialMonitoring: {} });
    prismaMock.device.findMany.mockResolvedValue([]);
    prismaMock.parent.findMany.mockResolvedValue([]);
    expect(await edit({ birthYear: year - 11 })).toMatchObject({ ok: true, child: { birthYear: year - 11 } });
    expect(prismaMock.childBirthYearChange.create).toHaveBeenCalledWith({
      data: { familyId: "fam-1", childId: "child-1", parentId: "parent-1", fromYear: year - 10, toYear: year - 11 },
    });
    expect(prismaMock.ruleSet.updateMany).toHaveBeenCalledWith({
      where: { childId: "child-1" }, data: { rulesVersion: { increment: 1 } },
    });
    expect(prismaMock.childBirthYearChange.create).toHaveBeenCalledTimes(1);
    expect(prismaMock.ruleSet.findUnique).toHaveBeenCalled();
  });

  it.each([[{ displayName: "Sara" }], [{ birthYear: year - 10 }]])("records nothing when the year stays the same (%j)", async (data) => {
    stored(year - 10);
    expect(await edit(data)).toMatchObject({ ok: true });
    expect(prismaMock.childBirthYearChange.create).not.toHaveBeenCalled();
    expect(prismaMock.ruleSet.updateMany).not.toHaveBeenCalled();
  });

  it("the route never lets a blocked US child through", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    stored(year - 11, US);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...US });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1", childId: "child-1", method: "checkbox_attestation", jurisdiction: "US",
      grantedAt: new Date(), expiresAt: null, revokedAt: null,
    });
    const res = await app.inject({
      method: "PATCH", url: "/v1/family/children/child-1", headers: authHeader(app), payload: { birthYear: year - 15 },
    });
    expect([403, 428]).toContain(res.statusCode);
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    await app.close();
  });
});
