import { describe, expect, it } from "vitest";
import { agentSchoolHours, toApiRuleSet } from "../src/lib/ruleSync.js";

/**
 * #1202: when a family turns School hours off (`schoolHoursEnabled = false`), `agentSchoolHours`
 * still clears `schoolHours.days` to `[]` (so old and new child builds do not enforce a school
 * blocking window), while preserving `screenTime.schoolDays` so Android's weekend-day limit
 * lookup still knows a Sun–Thu family's weekend is Fri/Sat.
 *
 * Mutant: drop `schoolDays` from `agentSchoolHours` -> row 1 fails.
 */
describe("#1202 agentSchoolHours preserves schoolDays for weekend limits", () => {
  const baseRow = {
    id: "rs-1202",
    childId: "child-1",
    dailyLimitMinutes: 120,
    weekendLimitMinutes: 240,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    bedtimeEnabled: true,
    schoolHoursEnabled: false,
    schoolHoursStart: "08:00",
    schoolHoursEnd: "15:00",
    schoolDays: [7, 1, 2, 3, 4],
    blockedCategories: [],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
    appRules: [],
    routines: [],
    updatedAt: "2026-12-11T00:00:00.000Z",
  };

  it("clears schoolHours.days when schoolHoursEnabled is false while preserving screenTime.schoolDays", () => {
    const api = toApiRuleSet(baseRow);
    const agent = agentSchoolHours(api);
    expect(agent.screenTime.schoolHours).toEqual({ start: "08:00", end: "15:00", days: [] });
    expect((agent.screenTime as Record<string, unknown>).schoolDays).toEqual([7, 1, 2, 3, 4]);
    // Parent-facing API object is never mutated.
    expect(api.screenTime.schoolHours.days).toEqual([7, 1, 2, 3, 4]);
  });

  it("leaves schoolHours.days untouched when schoolHoursEnabled is true", () => {
    const on = toApiRuleSet({ ...baseRow, schoolHoursEnabled: true });
    expect(agentSchoolHours(on)).toBe(on);
    expect(on.screenTime.schoolHours.days).toEqual([7, 1, 2, 3, 4]);
  });
});
