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

const now = new Date("2026-12-23T10:00:00Z");
const thisYear = new Date().getUTCFullYear();

beforeEach(() => resetPrismaMock());

describe("teen page of the child notice (#1374)", () => {
  // Mutants: compare with > 13, or drop the null check.
  it.each([
    [2012, true],
    [2013, true],
    [2014, false],
    [2020, false],
    [null, false],
    [undefined, false],
  ])("birth year %s in 2026: %s", (birthYear, expected) => {
    expect(needsTeenNotice(birthYear, now)).toBe(expected);
  });

  it.each([
    [thisYear - 15, true],
    [thisYear - 8, undefined],
  ])("tells the phone only whether the page is needed, never the year (%s)", async (birthYear, expected) => {
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", birthYear });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const rules = (await filterAgentRules("child-1", { childId: "child-1" })) as Record<string, unknown>;
    expect(rules.teenNotice).toBe(expected);
    expect(JSON.stringify(rules)).not.toContain(String(birthYear));
  });
});
