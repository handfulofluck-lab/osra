import { beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

import { filterAgentRules, needsTeenNotice } from "../src/lib/ruleSync.js";

const day = (value: string) => new Date(`${value}T00:00:00.000Z`);

beforeEach(() => resetPrismaMock());

describe("teen page of the child notice (#1374)", () => {
  // Mutants: count years only, `> 13`, ignore the zone, take the oldest age when the zone is unknown.
  it.each([
    ["the day before the 13th birthday", "2013-12-25", "Asia/Dubai", "2026-12-24T19:59:00Z", false],
    ["from midnight in the family's zone", "2013-12-25", "Asia/Dubai", "2026-12-24T20:00:00Z", true],
    ["the same moment further west", "2013-12-25", "America/New_York", "2026-12-24T20:00:00Z", false],
    ["no zone: the day has not come everywhere", "2013-12-25", null, "2026-12-25T11:59:00Z", false],
    ["no zone: the day has come everywhere", "2013-12-25", null, "2026-12-25T12:00:00Z", true],
    ["born on 29 February", "2012-02-29", "Asia/Dubai", "2025-02-28T21:00:00Z", true],
    ["the 13th year, before the birthday", "2013-12-31", "Asia/Dubai", "2026-01-01T10:00:00Z", false],
  ])("%s", (_name, birth, zone, now, expected) => {
    expect(needsTeenNotice(day(birth), zone, new Date(now))).toBe(expected);
  });

  it("without a date of birth there is no teen page", () => {
    expect([needsTeenNotice(null, "Asia/Dubai"), needsTeenNotice(undefined, null)]).toEqual([false, false]);
  });

  // Mutants: send the date or the year along; pass the column's default zone as if a parent had set it.
  it.each([
    [15, true],
    [8, undefined],
  ])("tells the phone only whether the page is needed, never the date (age %s)", async (age, expected) => {
    const year = new Date().getUTCFullYear() - age;
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1", familyId: "fam-1", birthDate: day(`${year}-01-01`), birthYear: year,
      family: { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "parent" },
    });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const rules = (await filterAgentRules("child-1", { childId: "child-1" })) as Record<string, unknown>;
    expect(rules.teenNotice).toBe(expected);
    expect(JSON.stringify(rules)).not.toMatch(new RegExp(`${year}|birth`));
  });

  it("a zone nobody set does not decide the day", async () => {
    vi.useFakeTimers({ now: new Date("2026-12-25T00:30:00Z"), toFake: ["Date"] });
    try {
      const child = (timezoneSource: string) => ({
        id: "child-1", familyId: "fam-1", birthDate: day("2013-12-25"), family: { region: "OTHER", timezone: "UTC", timezoneSource },
      });
      prismaMock.parent.findMany.mockResolvedValue([]);
      const teen = async (source: string) => {
        prismaMock.child.findUnique.mockResolvedValue(child(source));
        return ((await filterAgentRules("child-1", { childId: "child-1" })) as Record<string, unknown>).teenNotice;
      };
      expect([await teen("parent"), await teen("default")]).toEqual([true, undefined]);
    } finally {
      vi.useRealTimers();
    }
  });
});
