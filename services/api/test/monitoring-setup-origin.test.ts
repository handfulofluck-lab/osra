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
