import { describe, expect, it } from "vitest";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { toApiRuleSet } from "../src/lib/ruleSync.js";

describe("monitoring setup provenance (#1899)", () => {
  it("marks a genuine no-row default as seeded without inspecting the social map", () => {
    // Mutant: omitting server-owned provenance leaves Parent to guess from app keys and values.
    expect(DEFAULT_RULESET).not.toHaveProperty("monitoringSetupOrigin");
    expect(defaultRuleSetRow("child-1").monitoringSetupOrigin).toBe("seeded");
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

  it("projects explicit unknown instead of treating a legacy row as seeded", () => {
    // Mutant: defaulting a missing legacy origin to seeded silently enables uninstalled X.
    const api = toApiRuleSet({
      id: "rules-legacy",
      childId: "child-legacy",
      socialMonitoring: { twitter: true, sms: true, in_app_search: false },
      monitoringSetupOrigin: "unknown",
    });
    expect(api.monitoringSetupOrigin).toBe("unknown");
  });
});
