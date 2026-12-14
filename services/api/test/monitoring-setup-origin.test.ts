import { beforeEach, describe, expect, it, vi } from "vitest";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { toApiRuleSet } from "../src/lib/ruleSync.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const legacySocialMonitoring = { twitter: true, sms: true, in_app_search: false };

describe("monitoring setup provenance (#1899)", () => {
  beforeEach(() => resetPrismaMock());

  it("marks a genuine no-row default as seeded without inspecting the social map", () => {
    // Mutant: omitting server-owned provenance leaves Parent to guess from app keys and values.
    expect(DEFAULT_RULESET).not.toHaveProperty("monitoringSetupOrigin");
    expect(defaultRuleSetRow("child-1").monitoringSetupOrigin).toBe("seeded");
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
    expect(res.json().monitoringSetupOrigin).toBe("seeded");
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
      monitoringSetupOrigin: "submitted",
    });
    expect(api.monitoringSetupOrigin).toBe("submitted");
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
      ...(origin !== undefined ? { monitoringSetupOrigin: origin } : {}),
    });
    expect(api.monitoringSetupOrigin).toBe("unknown");
    expect(api.socialMonitoring).toEqual(legacySocialMonitoring);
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
    monitoringSetupOrigin: origin,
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
  beforeEach(() => resetPrismaMock());

  it("keeps seeded provenance across an unrelated edit", async () => {
    // Mutant: deriving origin from rulesVersion or social values loses pristine setup after bonus time.
    const update = await writeFromOrigin("seeded", "PATCH", { screenTime: { dailyLimitMinutes: 200 } });
    expect(update.monitoringSetupOrigin).toBe("seeded");
  });

  it("marks an identifiable selection write submitted and preserves X off", async () => {
    // Mutant: treating an explicit selection as initialization re-enables uninstalled X later.
    const update = await writeFromOrigin("seeded", "PATCH", {
      socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, twitter: false },
    });
    expect(update.monitoringSetupOrigin).toBe("submitted");
    expect(update.socialMonitoring).toMatchObject({ twitter: false });
  });

  it("marks a seeded ambiguous full write unknown", async () => {
    // Mutant: preserving seeded through an ambiguous legacy full save repeats the map-shape collision.
    const update = await writeFromOrigin("seeded", "PUT", fullRulesPayload());
    expect(update.monitoringSetupOrigin).toBe("unknown");
  });

  it("keeps submitted through a generic versioned round trip", async () => {
    // Mutant: an unchanged generic save must not reset provenance or choices.
    const update = await writeFromOrigin("submitted", "PUT", {
      ...fullRulesPayload(),
      expectedRulesVersion: 2,
    });
    expect(update.monitoringSetupOrigin).toBe("submitted");
  });

  it("keeps submitted through an unchanged explicit selection save", async () => {
    // Mutant: requiring a value change before recording intent loses an unchanged explicit save.
    const update = await writeFromOrigin("submitted", "PATCH", {
      socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring },
    });
    expect(update.monitoringSetupOrigin).toBe("submitted");
  });

  it("advances seeded to submitted on an unchanged explicit selection", async () => {
    // Mutant: requiring a value change only when leaving seeded loses a pristine parent's confirmation.
    const update = await writeFromOrigin("seeded", "PATCH", {
      socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring },
    });
    expect(update.monitoringSetupOrigin).toBe("submitted");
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
    const update = await writeFromOrigin(origin, "PATCH", { socialMonitoring: parentSelection }, stored);
    expect(update.monitoringSetupOrigin).toBe("submitted");
    expect(update.socialMonitoring).toMatchObject({ in_app_search: stored });
  });

  it("advances unknown only after an identifiable selection write", async () => {
    // Mutant: leaving legacy unknown after a deliberate new selection ignores the parent's choice.
    const update = await writeFromOrigin("unknown", "PATCH", {
      socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, twitter: true },
    });
    expect(update.monitoringSetupOrigin).toBe("submitted");
  });

  it("preserves unknown and values through a legacy collision round trip", async () => {
    // Mutant: inferring seeded from this legacy map overwrites an ambiguous explicit X choice.
    const update = await writeFromOrigin("unknown", "PUT", fullRulesPayload());
    expect(update.monitoringSetupOrigin).toBe("unknown");
    expect(update.socialMonitoring).toMatchObject({ twitter: true, sms: true });
  });

  it("rejects a stale save without writing or changing provenance", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue({ id: WRITE_CHILD_ID, familyId: "fam-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue({
      ...defaultRuleSetRow(WRITE_CHILD_ID),
      id: "rules-write",
      rulesVersion: 3,
      monitoringSetupOrigin: "submitted",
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
});
