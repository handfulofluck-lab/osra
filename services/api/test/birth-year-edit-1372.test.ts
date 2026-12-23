import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { updateChildProfile } from "../src/lib/childProfile.js";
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
