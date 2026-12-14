import { beforeEach, describe, expect, it, vi } from "vitest";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { getRedis } from "../src/redis.js";
import { filterAgentRules, toApiRuleSet } from "../src/lib/ruleSync.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const legacySocialMonitoring = { twitter: true, sms: true, in_app_search: false };

function resetFixtures() {
  resetPrismaMock();
  (getRedis() as unknown as MockRedis).publish.mockClear();
  prismaMock.device.findMany.mockResolvedValue([]);
  prismaMock.ruleSet.upsert.mockImplementation(async ({ create }: { create: Record<string, unknown> }) => ({
    ...create,
    id: "rules-write",
    rulesVersion: 3,
    updatedAt: "2026-12-14T00:01:00.000Z",
  }));
}

describe("monitoring setup provenance (#1899)", () => {
  beforeEach(() => resetFixtures());

  it("marks a genuine no-row default as seeded without inspecting the social map", () => {
    // Mutant: omitting server-owned provenance leaves Parent to guess from app keys and values.
    expect(DEFAULT_RULESET).not.toHaveProperty("socialMonitoringOrigin");
    expect(defaultRuleSetRow("child-1").socialMonitoringOrigin).toBe("seeded");
  });

  it("returns seeded from the actual no-row Parent GET without writing rules", async () => {
    // Mutant: marking only defaultRuleSetRow leaves rules.ts:259's separate GET fallback ambiguous.
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(null);
    const res = await app.inject({
      method: "GET",
      url: "/v1/rules/child-1",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().socialMonitoringOrigin).toBe("seeded");
    expect(res.json().socialMonitoring).toEqual(DEFAULT_RULESET.socialMonitoring);
    expect(res.json().socialMonitoring.in_app_search).toBe(false);
    for (const write of ["create", "createMany", "update", "updateMany", "upsert"]) {
      expect(prismaMock.ruleSet[write]).not.toHaveBeenCalled();
    }
    await app.close();
  });

  it("projects submitted provenance to the Parent rules response", () => {
    // Mutant: dropping the column in toApiRuleSet makes a deliberate saved choice look pristine again.
    const api = toApiRuleSet({
      id: "rules-1",
      childId: "child-1",
      socialMonitoring: { twitter: true },
      socialMonitoringOrigin: "submitted",
    });
    expect(api.socialMonitoringOrigin).toBe("submitted");
    expect(api.socialMonitoring).toEqual({ twitter: true });
  });

  it.each([
    ["explicit unknown", "unknown"],
    ["absent", undefined],
    ["null", null],
  ])("projects %s legacy provenance as unknown without changing selections", (_label, origin) => {
    // Mutant: treating absent or null as seeded silently enables uninstalled X on legacy rows.
    const api = toApiRuleSet({
      id: "rules-legacy",
      childId: "child-legacy",
      socialMonitoring: legacySocialMonitoring,
      ...(origin !== undefined ? { socialMonitoringOrigin: origin } : {}),
    });
    expect(api.socialMonitoringOrigin).toBe("unknown");
    expect(api.socialMonitoring).toEqual(legacySocialMonitoring);
  });

  it("strips provenance from the agent projection without mutating the Parent object", async () => {
    // Mutant: spreading the Parent object without deleting socialMonitoringOrigin exposes setup metadata.
    const parentRules = {
      childId: "child-1",
      socialMonitoring: { twitter: true },
      socialMonitoringOrigin: "seeded",
    };
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const agentRules = await filterAgentRules("child-1", parentRules);
    expect(agentRules).not.toHaveProperty("socialMonitoringOrigin");
    expect(agentRules.socialMonitoring).toEqual({ twitter: true });
    expect(parentRules.socialMonitoringOrigin).toBe("seeded");
  });

  it("keeps provenance out of the actual device GET", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...defaultRuleSetRow("child-1"),
      id: "rules-device",
      socialMonitoringOrigin: "seeded",
    });
    const res = await app.inject({
      method: "GET",
      url: "/v1/rules/child-1",
      headers: deviceHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json()).not.toHaveProperty("socialMonitoringOrigin");
    expect(res.json().socialMonitoring).toEqual(DEFAULT_RULESET.socialMonitoring);
    await app.close();
  });
});

const WRITE_CHILD_ID = "child-write";
const fullRulesPayload = () => ({
  screenTime: {
    dailyLimitMinutes: 180,
    weekendLimitMinutes: 300,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
  },
  webFilter: {
    blockedCategories: ["pornography"],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
  },
  appRules: [],
  routines: [],
  socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring },
});

const selectionPayload = (socialMonitoring: Record<string, boolean>) => ({
  socialMonitoring,
  socialMonitoringSelection: true,
  expectedRulesVersion: 2,
});

async function writeFromOrigin(
  origin: "seeded" | "submitted" | "unknown",
  method: "PUT" | "PATCH",
  payload: Record<string, unknown>,
  storedInAppSearch?: boolean,
) {
  const app = await buildApp(rulesRoutes, "/v1/rules");
  const defaults = defaultRuleSetRow(WRITE_CHILD_ID);
  prismaMock.child.findUnique.mockResolvedValue({ id: WRITE_CHILD_ID, familyId: "fam-1" });
  prismaMock.ruleSet.findUnique.mockResolvedValue({
    ...defaults,
    socialMonitoring: {
      ...defaults.socialMonitoring,
      ...(storedInAppSearch === undefined ? {} : { in_app_search: storedInAppSearch }),
    },
    id: "rules-write",
    rulesVersion: 2,
    updatedAt: "2026-12-14T00:00:00.000Z",
    socialMonitoringOrigin: origin,
  });
  prismaMock.ruleSet.upsert.mockImplementation(async ({ create }: { create: Record<string, unknown> }) => ({
    ...create,
    id: "rules-write",
    rulesVersion: 3,
    updatedAt: "2026-12-14T00:01:00.000Z",
  }));
  prismaMock.device.findMany.mockResolvedValue([]);
  const res = await app.inject({
    method,
    url: `/v1/rules/${WRITE_CHILD_ID}`,
    headers: authHeader(app),
    payload,
  });
  expect(res.statusCode).toBe(200);
  expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
  const update = prismaMock.ruleSet.upsert.mock.calls[0][0].update as Record<string, unknown>;
  await app.close();
  return update;
}

describe("monitoring setup provenance transitions (#1899)", () => {
  beforeEach(() => resetFixtures());

  it("keeps seeded provenance across an unrelated edit", async () => {
    // Mutant: deriving origin from rulesVersion or social values loses pristine setup after bonus time.
    const update = await writeFromOrigin("seeded", "PATCH", { screenTime: { dailyLimitMinutes: 200 } });
    expect(update.socialMonitoringOrigin).toBe("seeded");
  });

  it("marks an identifiable selection write submitted and preserves X off", async () => {
    // Mutant: treating an explicit selection as initialization re-enables uninstalled X later.
    const update = await writeFromOrigin("seeded", "PATCH", selectionPayload({
      ...DEFAULT_RULESET.socialMonitoring,
      twitter: false,
    }));
    expect(update.socialMonitoringOrigin).toBe("submitted");
    expect(update.socialMonitoring).toMatchObject({ twitter: false });
  });

  it("marks a seeded changed full write without the marker unknown", async () => {
    // Mutant: treating every map-bearing PUT as explicit misclassifies unrelated rules-editor saves.
    const update = await writeFromOrigin("seeded", "PUT", {
      ...fullRulesPayload(),
      socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, twitter: false },
    });
    expect(update.socialMonitoringOrigin).toBe("unknown");
  });

  it("keeps seeded through an unchanged generic full-ruleset round trip", async () => {
    // Mutant: treating map presence as intent ends preselection on an unrelated screen's unchanged save.
    const update = await writeFromOrigin("seeded", "PUT", fullRulesPayload());
    expect(update.socialMonitoringOrigin).toBe("seeded");
  });

  it("keeps submitted through a generic versioned round trip", async () => {
    // Mutant: an unchanged generic save must not reset provenance or choices.
    const update = await writeFromOrigin("submitted", "PUT", {
      ...fullRulesPayload(),
      expectedRulesVersion: 2,
    });
    expect(update.socialMonitoringOrigin).toBe("submitted");
  });

  it("keeps submitted through an unchanged explicit selection save", async () => {
    // Mutant: requiring a value change before recording intent loses an unchanged explicit save.
    const update = await writeFromOrigin("submitted", "PATCH", selectionPayload({
      ...DEFAULT_RULESET.socialMonitoring,
    }));
    expect(update.socialMonitoringOrigin).toBe("submitted");
  });

  it("advances seeded to submitted on an unchanged explicit selection", async () => {
    // Mutant: requiring a value change only when leaving seeded loses a pristine parent's confirmation.
    const update = await writeFromOrigin("seeded", "PATCH", selectionPayload({
      ...DEFAULT_RULESET.socialMonitoring,
    }));
    expect(update.socialMonitoringOrigin).toBe("submitted");
  });

  it.each([
    [true, "seeded"],
    [false, "unknown"],
  ] as const)("preserves stored in_app_search=%s through the real Parent selection payload", async (stored, origin) => {
    const parentSelection = Object.fromEntries([
      "whatsapp", "instagram", "tiktok", "snapchat", "twitter", "discord", "roblox",
      "line", "youtube", "telegram", "reddit", "messenger", "facebook", "facebook_lite",
    ].map((key) => [key, true]));
    expect(parentSelection).not.toHaveProperty("in_app_search");
    const update = await writeFromOrigin(origin, "PATCH", selectionPayload(parentSelection), stored);
    expect(update.socialMonitoringOrigin).toBe("submitted");
    expect(update.socialMonitoring).toMatchObject({ in_app_search: stored });
  });

  it("advances unknown only after an identifiable selection write", async () => {
    // Mutant: leaving legacy unknown after a deliberate new selection ignores the parent's choice.
    const update = await writeFromOrigin("unknown", "PATCH", selectionPayload({
      ...DEFAULT_RULESET.socialMonitoring,
      twitter: true,
    }));
    expect(update.socialMonitoringOrigin).toBe("submitted");
  });

  it("preserves unknown and values through a legacy collision round trip", async () => {
    // Mutant: inferring seeded from this legacy map overwrites an ambiguous explicit X choice.
    const update = await writeFromOrigin("unknown", "PUT", fullRulesPayload());
    expect(update.socialMonitoringOrigin).toBe("unknown");
    expect(update.socialMonitoring).toMatchObject({ twitter: true, sms: true });
  });

  it("keeps submitted when an unmarked write changes the map", async () => {
    const update = await writeFromOrigin("submitted", "PUT", {
      ...fullRulesPayload(),
      socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, twitter: false },
    });
    expect(update.socialMonitoringOrigin).toBe("submitted");
  });

  it("does not let a request body directly move provenance back to seeded", async () => {
    // Mutant: persisting a client-supplied origin could re-enable preselection after a parental choice.
    const update = await writeFromOrigin("submitted", "PATCH", {
      screenTime: { dailyLimitMinutes: 200 },
      socialMonitoringOrigin: "seeded",
    });
    expect(update.socialMonitoringOrigin).toBe("submitted");
  });

  it("keeps provenance out of the Redis agent publish", async () => {
    const redis = getRedis() as unknown as MockRedis;
    redis.publish.mockClear();
    await writeFromOrigin("seeded", "PATCH", { screenTime: { dailyLimitMinutes: 200 } });
    const published = redis.publish.mock.calls.find(([channel]) => channel === `child:${WRITE_CHILD_ID}:rules`);
    expect(published).toBeDefined();
    const agentRules = JSON.parse(published?.[1] as string) as Record<string, unknown>;
    expect(agentRules).not.toHaveProperty("socialMonitoringOrigin");
    expect(agentRules.socialMonitoring).toEqual(DEFAULT_RULESET.socialMonitoring);
  });

  it("rejects a stale save without writing or changing provenance", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: WRITE_CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...defaultRuleSetRow(WRITE_CHILD_ID),
      id: "rules-write",
      rulesVersion: 3,
      socialMonitoringOrigin: "submitted",
    });
    const res = await app.inject({
      method: "PUT",
      url: `/v1/rules/${WRITE_CHILD_ID}`,
      headers: authHeader(app),
      payload: { ...fullRulesPayload(), expectedRulesVersion: 2 },
    });
    expect(res.statusCode).toBe(409);
    expect(res.json()).toMatchObject({ error: "rules_version_conflict", currentRulesVersion: 3 });
    expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects a stale explicit PATCH selection without writing", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: WRITE_CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...defaultRuleSetRow(WRITE_CHILD_ID),
      id: "rules-write",
      rulesVersion: 3,
      socialMonitoringOrigin: "seeded",
    });
    const res = await app.inject({
      method: "PATCH",
      url: `/v1/rules/${WRITE_CHILD_ID}`,
      headers: authHeader(app),
      payload: selectionPayload({ ...DEFAULT_RULESET.socialMonitoring }),
    });
    expect(res.statusCode).toBe(409);
    expect(res.json()).toMatchObject({ error: "rules_version_conflict", currentRulesVersion: 3 });
    expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    await app.close();
  });

  it.each(["PUT", "PATCH"] as const)("rejects a %s selection marker without expectedRulesVersion", async (method) => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: WRITE_CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...defaultRuleSetRow(WRITE_CHILD_ID),
      id: "rules-write",
      rulesVersion: 2,
      socialMonitoringOrigin: "seeded",
    });
    const res = await app.inject({
      method,
      url: `/v1/rules/${WRITE_CHILD_ID}`,
      headers: authHeader(app),
      payload: {
        ...(method === "PUT" ? fullRulesPayload() : {}),
        socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring },
        socialMonitoringSelection: true,
      },
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    await app.close();
  });
});


describe("first selection on a missing row (#1899)", () => {
  beforeEach(() => resetFixtures());

  async function statefulNoRowApp() {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    let stored: Record<string, unknown> | null = null;
    prismaMock.child.findUnique.mockResolvedValue({ id: WRITE_CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockImplementation(async () => stored);
    prismaMock.ruleSet.upsert.mockImplementation(async ({ create }: { create: Record<string, unknown> }) => {
      stored = {
        ...create,
        id: "rules-write",
        rulesVersion: 1,
        updatedAt: "2026-12-14T00:01:00.000Z",
      };
      return stored;
    });
    prismaMock.device.findMany.mockResolvedValue([]);
    return { app, stored: () => stored };
  }

  function firstSelectionPayload(method: "PUT" | "PATCH", expectedRulesVersion = 0) {
    return {
      ...(method === "PUT" ? fullRulesPayload() : {}),
      ...selectionPayload({ ...DEFAULT_RULESET.socialMonitoring }),
      expectedRulesVersion,
    };
  }

  it.each(["PUT", "PATCH"] as const)("no-row GET derives version 0 for the first explicit %s save", async (method) => {
    const { app } = await statefulNoRowApp();
    try {
      const read = await app.inject({
        method: "GET",
        url: `/v1/rules/${WRITE_CHILD_ID}`,
        headers: authHeader(app),
      });
      expect(read.statusCode).toBe(200);
      expect(read.json().socialMonitoringOrigin).toBe("seeded");
      expect(read.json()).not.toHaveProperty("rulesVersion");
      expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();

      const body = read.json();
      const derivedVersion = body.socialMonitoringOrigin === "seeded" && !Object.hasOwn(body, "rulesVersion")
        ? 0
        : body.rulesVersion;
      expect(derivedVersion).toBe(0);
      const res = await app.inject({
        method,
        url: `/v1/rules/${WRITE_CHILD_ID}`,
        headers: authHeader(app),
        payload: firstSelectionPayload(method, derivedVersion),
      });
      expect(res.statusCode).toBe(200);
      expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
      expect(prismaMock.ruleSet.upsert.mock.calls[0][0].create.socialMonitoringOrigin).toBe("submitted");
      expect(prismaMock.ruleSet.upsert.mock.calls[0][0].create.rulesVersion).toBeUndefined();
    } finally {
      await app.close();
    }
  });

  it.each(["PUT", "PATCH"] as const)("a competing create makes the stale initial %s save a 409 with no write or publish", async (method) => {
    const { app, stored } = await statefulNoRowApp();
    const redis = getRedis() as unknown as MockRedis;
    try {
      const first = await app.inject({
        method,
        url: `/v1/rules/${WRITE_CHILD_ID}`,
        headers: authHeader(app),
        payload: firstSelectionPayload(method),
      });
      expect(first.statusCode).toBe(200);
      expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
      const firstChoice = structuredClone(stored());
      const publishesAfterFirst = redis.publish.mock.calls.length;
      expect(publishesAfterFirst).toBeGreaterThan(0);
      expect(redis.publish.mock.calls.some(([channel]) => channel === `child:${WRITE_CHILD_ID}:rules`)).toBe(true);

      const stale = await app.inject({
        method,
        url: `/v1/rules/${WRITE_CHILD_ID}`,
        headers: authHeader(app),
        payload: {
          ...firstSelectionPayload(method),
          socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, twitter: false },
        },
      });
      expect(stale.statusCode).toBe(409);
      expect(stale.json()).toMatchObject({ error: "rules_version_conflict", currentRulesVersion: 1 });
      expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
      expect(redis.publish.mock.calls).toHaveLength(publishesAfterFirst);
      expect(stored()).toEqual(firstChoice);
    } finally {
      await app.close();
    }
  });

  it.each(["PUT", "PATCH"] as const)("a positive expected version with no row rejects %s without writing", async (method) => {
    const { app } = await statefulNoRowApp();
    const redis = getRedis() as unknown as MockRedis;
    try {
      const res = await app.inject({
        method,
        url: `/v1/rules/${WRITE_CHILD_ID}`,
        headers: authHeader(app),
        payload: firstSelectionPayload(method, 1),
      });
      expect(res.statusCode).toBe(409);
      expect(res.json()).toMatchObject({ error: "rules_version_conflict" });
      expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
      expect(redis.publish).not.toHaveBeenCalled();
    } finally {
      await app.close();
    }
  });

  it.each([
    ["same", "seeded"],
    ["changed", "unknown"],
  ] as const)("an unmarked no-row PUT with a %s map creates %s origin", async (change, origin) => {
    const { app } = await statefulNoRowApp();
    try {
      const socialMonitoring = {
        ...DEFAULT_RULESET.socialMonitoring,
        ...(change === "changed" ? { twitter: false } : {}),
      };
      const res = await app.inject({
        method: "PUT",
        url: `/v1/rules/${WRITE_CHILD_ID}`,
        headers: authHeader(app),
        payload: { ...fullRulesPayload(), socialMonitoring, expectedRulesVersion: 0 },
      });
      expect(res.statusCode).toBe(200);
      expect(prismaMock.ruleSet.upsert).toHaveBeenCalledTimes(1);
      expect(prismaMock.ruleSet.upsert.mock.calls[0][0].create.socialMonitoringOrigin).toBe(origin);
    } finally {
      await app.close();
    }
  });
});
