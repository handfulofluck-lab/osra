import { beforeEach, describe, expect, it, vi } from "vitest";
import { rulesRoutes } from "../src/routes/rules.js";
import { defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { toApiRuleSet } from "../src/lib/ruleSync.js";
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
const homework = {
  id: "r1", name: "Homework", startTime: "16:00", endTime: "18:00", days: [1], blockedApps: [], allowedApps: [],
};

function row(overrides: Record<string, unknown> = {}) {
  return { id: "rs-1", updatedAt: "2026-12-25T00:00:00.000Z", ...defaultRuleSetRow(CHILD_ID), ...overrides };
}

/** #1627: school hours and routines block an iPhone only after the parent said yes to it. */
describe("#1627 the parent's yes for an iPhone", () => {
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.upsert.mockImplementation(async ({ update }: { update: Record<string, unknown> }) => ({
      ...row(),
      ...update,
      rulesVersion: 2,
    }));
  });

  async function save(method: "PUT" | "PATCH", payload: unknown) {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    const res = await app.inject({ method, url: `/v1/rules/${CHILD_ID}`, headers: authHeader(app), payload: payload as object });
    await app.close();
    return { res, update: prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update };
  }

  /** The whole ruleset as the parent app read it, with `routines` and `screenTime` changed. */
  function full(routines: unknown[], screenTime: Record<string, unknown> = {}) {
    const { screenTime: st, webFilter } = toApiRuleSet(row());
    const { schoolHoursOnIphone: _omit, ...older } = st;
    return { screenTime: { ...older, ...screenTime }, webFilter, appRules: [], routines };
  }

  it("is no for a new child and for a row from before the column", () => {
    expect(defaultRuleSetRow(CHILD_ID).schoolHoursOnIphone).toBe(false);
    const { schoolHoursOnIphone: _omit, ...legacy } = row({ schoolHoursEnabled: true });
    expect(toApiRuleSet(legacy).screenTime.schoolHoursOnIphone).toBe(false);
  });

  it("is saved and reaches the phone", async () => {
    prismaMock.ruleSet.findUnique.mockResolvedValue(row());
    const { res, update } = await save("PATCH", {
      screenTime: { schoolHoursEnabled: true, schoolHoursOnIphone: true },
      routines: [{ ...homework, blocksIphone: true }],
    });
    expect(res.statusCode).toBe(200);
    expect(update).toMatchObject({ schoolHoursOnIphone: true, routines: [{ blocksIphone: true }] });

    prismaMock.ruleSet.findUnique.mockResolvedValue(row(update));
    const app = await buildApp(rulesRoutes, "/v1/rules");
    const phone = (await app.inject({ method: "GET", url: `/v1/rules/${CHILD_ID}`, headers: deviceHeader(app) })).json();
    expect(phone.screenTime).toMatchObject({ schoolHoursOnIphone: true, schoolHours: { days: [1, 2, 3, 4, 5] } });
    expect(phone.routines[0].blocksIphone).toBe(true);
    await app.close();
  });

  it("a routine nobody was asked about has no answer, not a no", async () => {
    prismaMock.ruleSet.findUnique.mockResolvedValue(row());
    const { update } = await save("PATCH", { routines: [homework] });
    expect(update.routines[0]).not.toHaveProperty("blocksIphone");
  });

  it("a save from an older parent app keeps both answers", async () => {
    prismaMock.ruleSet.findUnique.mockResolvedValue(
      row({ schoolHoursOnIphone: true, routines: [{ ...homework, blocksIphone: true }] }),
    );
    const renamed = { ...homework, name: "Study" };

    const put = await save("PUT", full([renamed, { ...homework, id: "r2" }]));
    expect(put.res.statusCode).toBe(200);
    expect(put.update).not.toHaveProperty("schoolHoursOnIphone");
    expect(put.update.routines).toEqual([{ ...renamed, blocksIphone: true }, { ...homework, id: "r2" }]);

    const patch = await save("PATCH", { routines: [renamed], screenTime: { dailyLimitMinutes: 60 } });
    expect(patch.update).toMatchObject({ schoolHoursOnIphone: true, routines: [{ name: "Study", blocksIphone: true }] });
  });

  it("the parent can take the yes back", async () => {
    prismaMock.ruleSet.findUnique.mockResolvedValue(
      row({ schoolHoursOnIphone: true, routines: [{ ...homework, blocksIphone: true }] }),
    );
    const { update } = await save("PUT", full([{ ...homework, blocksIphone: false }], { schoolHoursOnIphone: false }));
    expect(update).toMatchObject({ schoolHoursOnIphone: false, routines: [{ blocksIphone: false }] });
  });
});
