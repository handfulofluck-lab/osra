import { beforeEach, describe, expect, it, vi } from "vitest";
import { rulesRoutes } from "../src/routes/rules.js";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { agentBedtime, agentSchoolHours, toApiRuleSet } from "../src/lib/ruleSync.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD_ID = "child-1";

function row(overrides: Record<string, unknown> = {}) {
  return {
    id: "rs-1",
    childId: CHILD_ID,
    dailyLimitMinutes: 180,
    weekendLimitMinutes: 300,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    bedtimeEnabled: true,
    schoolHoursEnabled: true,
    schoolHoursStart: "08:00",
    schoolHoursEnd: "15:00",
    schoolDays: [1, 2, 3, 4, 5],
    blockedCategories: ["pornography"],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
    appRules: [],
    routines: [],
    updatedAt: "2026-11-26T00:00:00.000Z",
    ...overrides,
  };
}

/**
 * #1172 (Ahmed): a new child got School hours (08:00-15:00, Mon-Fri) and Bedtime (21:00-07:00) switched on
 * before the parent chose anything, and School hours blocked the owner's phone in the middle of setup.
 * No routine may run until a parent turns it on; existing children keep what they have.
 *
 * UI/UX Bureau (8 Dec): a new child keeps Mon-Fri as its school days, because the limits editor (#1552) reads
 * them to say which daily limit is today's; only the routines themselves (Bedtime, School-hours blocking)
 * start switched off.
 */
describe("#1172 routines start off", () => {
  beforeEach(() => resetPrismaMock());

  it("a new child's defaults have Mon-Fri school days, School-hours blocking off and Bedtime off", () => {
    expect(DEFAULT_RULESET.screenTime.bedtimeEnabled).toBe(false);
    expect(DEFAULT_RULESET.screenTime.schoolHoursEnabled).toBe(false);
    expect(DEFAULT_RULESET.screenTime.schoolHours.days).toEqual([1, 2, 3, 4, 5]);
    const created = defaultRuleSetRow("child-new");
    expect(created.bedtimeEnabled).toBe(false);
    expect(created.schoolHoursEnabled).toBe(false);
    // The weekday/weekend split the limits use stays as before.
    expect(created.schoolDays).toEqual([1, 2, 3, 4, 5]);
    // The times stay as the suggestion a parent turns on.
    expect(created.bedtimeStart).toBe("21:00");
    expect(created.bedtimeEnd).toBe("07:00");
    expect(created.schoolHoursStart).toBe("08:00");
    expect(created.schoolHoursEnd).toBe("15:00");
  });

  it("a row from before the columns reads Bedtime and School hours on, so existing children keep them", () => {
    const { bedtimeEnabled: _omit, schoolHoursEnabled: _omit2, ...legacy } = row();
    expect(toApiRuleSet(legacy).screenTime.bedtimeEnabled).toBe(true);
    expect(toApiRuleSet(legacy).screenTime.schoolHoursEnabled).toBe(true);
    expect(toApiRuleSet(row({ bedtimeEnabled: false })).screenTime.bedtimeEnabled).toBe(false);
    expect(toApiRuleSet(row({ schoolHoursEnabled: false })).screenTime.schoolHoursEnabled).toBe(false);
  });

  it("an agent gets no school days when School hours are off; the parent keeps the stored days", () => {
    const api = toApiRuleSet(row({ schoolHoursEnabled: false }));
    const agent = agentSchoolHours(api);
    expect(agent.screenTime.schoolHours).toEqual({ start: "08:00", end: "15:00", days: [] });
    expect(api.screenTime.schoolHours.days).toEqual([1, 2, 3, 4, 5]);
    // The limits an agent reads are untouched.
    expect(agent.screenTime).toMatchObject({ dailyLimitMinutes: 180, weekendLimitMinutes: 300 });
    // School hours on: untouched.
    const on = toApiRuleSet(row());
    expect(agentSchoolHours(on)).toBe(on);
  });

  it("an agent gets blank bedtime times when Bedtime is off; the parent keeps the stored times", () => {
    const api = toApiRuleSet(row({ bedtimeEnabled: false }));
    const agent = agentBedtime(api);
    expect(agent.screenTime).toMatchObject({ bedtimeStart: "", bedtimeEnd: "", bedtimeEnabled: false });
    expect(api.screenTime.bedtimeStart).toBe("21:00");
    // Bedtime on: untouched.
    const on = toApiRuleSet(row());
    expect(agentBedtime(on)).toBe(on);
  });

  it("a device reading a new child's default rules gets no bedtime and no school window", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    // Exactly what a new child is created with.
    prismaMock.ruleSet.findUnique.mockResolvedValue({ id: "rs-1", updatedAt: "2026-11-26T00:00:00.000Z", ...defaultRuleSetRow(CHILD_ID) });
    const res = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    const st = res.json().screenTime;
    expect(st.bedtimeStart).toBe("");
    expect(st.bedtimeEnd).toBe("");
    // Empty days is what every agent build already reads as "no school window".
    expect(st.schoolHours.days).toEqual([]);
    // The limits are what the agent always applied: weekday daily, Saturday/Sunday weekend.
    expect(st.dailyLimitMinutes).toBe(180);
    expect(st.weekendLimitMinutes).toBe(300);
    await app.close();
  });

  it("a device reading rules with no stored row (defaults) gets no school window either", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    const res = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().screenTime.schoolHours.days).toEqual([]);
    expect(res.json().screenTime.bedtimeStart).toBe("");
    await app.close();
  });

  it("a parent reading a new child's rules sees Mon-Fri school days with both switches off", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({ id: "rs-1", updatedAt: "2026-11-26T00:00:00.000Z", ...defaultRuleSetRow(CHILD_ID) });
    const res = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().screenTime).toMatchObject({
      bedtimeEnabled: false,
      schoolHoursEnabled: false,
      schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
    });
    await app.close();
  });

  it("an existing child with School hours on still sends its school days to the agent", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(row());
    const res = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: deviceHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().screenTime.schoolHours.days).toEqual([1, 2, 3, 4, 5]);
    await app.close();
  });

  it("a parent reading the same rules sees the stored times and the switch off", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(row({ bedtimeEnabled: false }));
    const res = await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().screenTime).toMatchObject({ bedtimeStart: "21:00", bedtimeEnd: "07:00", bedtimeEnabled: false });
    await app.close();
  });

  function upsertEcho() {
    prismaMock.ruleSet.upsert.mockImplementation(async ({ create }: { create: Record<string, unknown> }) => ({
      id: "rs-1",
      updatedAt: "2026-11-26T00:00:00.000Z",
      ...create,
    }));
    prismaMock.device.findMany.mockResolvedValue([]);
  }

  it("PATCH turns Bedtime on and off and keeps it through unrelated patches", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(row({ bedtimeEnabled: false, schoolDays: [] }));
    upsertEcho();

    const on = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { bedtimeEnabled: true } },
    });
    expect(on.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update.bedtimeEnabled).toBe(true);

    const other = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { dailyLimitMinutes: 120 } },
    });
    expect(other.statusCode).toBe(200);
    // The stored value (off) is carried, never reset to on by a patch that didn't mention it.
    expect(prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update.bedtimeEnabled).toBe(false);
    await app.close();
  });

  it("PATCH turns School hours on and off and keeps it through unrelated patches", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(row({ bedtimeEnabled: false, schoolHoursEnabled: false }));
    upsertEcho();

    const on = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { schoolHoursEnabled: true } },
    });
    expect(on.statusCode).toBe(200);
    const update = prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update;
    expect(update.schoolHoursEnabled).toBe(true);
    expect(update.schoolDays).toEqual([1, 2, 3, 4, 5]);

    const other = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { dailyLimitMinutes: 120 } },
    });
    expect(other.statusCode).toBe(200);
    // The stored value (off) is carried, never reset to on by a patch that didn't mention it.
    expect(prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update.schoolHoursEnabled).toBe(false);
    await app.close();
  });

  it("School hours that are off never collide with Bedtime; switching them on is checked", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    // Bedtime 09:00-10:00 is on and would overlap 08:00-15:00 Mon-Fri, but School hours are off.
    prismaMock.ruleSet.findUnique.mockResolvedValue(
      row({ bedtimeStart: "09:00", bedtimeEnd: "10:00", bedtimeEnabled: true, schoolHoursEnabled: false }),
    );
    upsertEcho();
    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { bedtimeStart: "09:00", bedtimeEnd: "10:00" } },
    });
    expect(res.statusCode).toBe(200);

    const clash = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { schoolHoursEnabled: true } },
    });
    expect(clash.statusCode).toBe(400);
    expect(clash.json().error).toBe("schedule_overlap");
    await app.close();
  });

  it("a PUT from an older parent app without the fields leaves the stored switches alone", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    upsertEcho();
    const res = await app.inject({
      method: "PUT",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: {
        screenTime: {
          dailyLimitMinutes: 180,
          weekendLimitMinutes: 300,
          bedtimeStart: "21:00",
          bedtimeEnd: "07:00",
          schoolHours: { start: "08:00", end: "15:00", days: [] },
        },
        webFilter: { blockedCategories: [], allowedDomains: [], blockedDomains: [], safeSearchEnforced: true },
        appRules: [],
        routines: [],
      },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update).not.toHaveProperty("bedtimeEnabled");
    expect(prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update).not.toHaveProperty("schoolHoursEnabled");
    await app.close();
  });

  /**
   * #1172 review (Codex, 7533423647): an older parent app saves its whole ruleset, including the saved times,
   * without the switches. The overlap check and a first insert must use the switches in force: the stored ones,
   * or off for a child with no rules row yet.
   */
  function legacyOverlappingPut() {
    return {
      screenTime: {
        dailyLimitMinutes: 120, // the unrelated limit the parent changed
        weekendLimitMinutes: 300,
        bedtimeStart: "09:00",
        bedtimeEnd: "10:00", // meets School hours 08:00-15:00 Mon-Fri
        schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
      },
      webFilter: { blockedCategories: [], allowedDomains: [], blockedDomains: [], safeSearchEnforced: true },
      appRules: [],
      routines: [],
    };
  }

  it.each([
    ["Bedtime", { bedtimeEnabled: false, schoolHoursEnabled: true }],
    ["School hours", { bedtimeEnabled: true, schoolHoursEnabled: false }],
  ])("a legacy PUT with overlapping saved times saves when %s is off in the stored row", async (_name, stored) => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(row({ bedtimeStart: "09:00", bedtimeEnd: "10:00", ...stored }));
    upsertEcho();
    const res = await app.inject({
      method: "PUT", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app), payload: legacyOverlappingPut(),
    });
    expect(res.statusCode).toBe(200);
    const call = prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0];
    expect(call.update.dailyLimitMinutes).toBe(120);
    // The omitted switches are not written over the stored ones.
    expect(call.update).not.toHaveProperty("bedtimeEnabled");
    expect(call.update).not.toHaveProperty("schoolHoursEnabled");
    await app.close();
  });

  it("a legacy PUT with overlapping saved times is still refused when both stored routines are on", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(
      row({ bedtimeStart: "09:00", bedtimeEnd: "10:00", bedtimeEnabled: true, schoolHoursEnabled: true }),
    );
    upsertEcho();
    const res = await app.inject({
      method: "PUT", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app), payload: legacyOverlappingPut(),
    });
    expect(res.statusCode).toBe(400);
    expect(res.json().error).toBe("schedule_overlap");
    expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    await app.close();
  });

  it("a legacy PUT for a child with no rules row inserts both routines off, as the no-row read shows", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    upsertEcho();
    const res = await app.inject({
      method: "PUT", url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app), payload: legacyOverlappingPut(),
    });
    // Off routines cannot collide, so the overlapping saved times are accepted too.
    expect(res.statusCode).toBe(200);
    const call = prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0];
    expect(call.create.bedtimeEnabled).toBe(false);
    expect(call.create.schoolHoursEnabled).toBe(false);
    expect(call.update).not.toHaveProperty("bedtimeEnabled");
    expect(call.update).not.toHaveProperty("schoolHoursEnabled");
    expect(res.json().screenTime.bedtimeEnabled).toBe(false);
    expect(res.json().screenTime.schoolHoursEnabled).toBe(false);
    await app.close();
  });

  it("a Bedtime that is off never collides with School hours", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    // Stored bedtime 09:00-10:00 would overlap 08:00-15:00 school hours, but it is off.
    prismaMock.ruleSet.findUnique.mockResolvedValue(
      row({ bedtimeStart: "09:00", bedtimeEnd: "10:00", bedtimeEnabled: false, schoolDays: [] }),
    );
    upsertEcho();
    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: { screenTime: { schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] } } },
    });
    expect(res.statusCode).toBe(200);

    // Turning that Bedtime on is checked, and refused.
    const clash = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${CHILD_ID}`,
      headers: authHeader(app),
      payload: {
        screenTime: { bedtimeEnabled: true, schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] } },
      },
    });
    expect(clash.statusCode).toBe(400);
    expect(clash.json().error).toBe("schedule_overlap");
    await app.close();
  });
});
