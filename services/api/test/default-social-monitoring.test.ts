import { existsSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import { DEFAULT_RULESET, defaultRuleSetRow, newChildRuleSetRow } from "../src/lib/defaultRules.js";

const expected = {
  whatsapp: true,
  instagram: true,
  tiktok: true,
  snapchat: true,
  twitter: true,
  discord: true,
  roblox: true,
  line: true,
  youtube: true,
  telegram: true,
  reddit: true,
  messenger: true,
  sms: true,
  // #1856: dedicated in-app search capture starts OFF by default until the parent opts in.
  in_app_search: false,
};

describe("server-default social monitoring (#1142)", () => {
  it("persists every canonical app ON in the same child-creation rule row", () => {
    // Mutant: an empty map, a missing key, or a client-side follow-up PATCH leaves the first
    // staging scan without an explicit saved setting.
    expect(DEFAULT_RULESET.socialMonitoring).toEqual(expected);
    const lazyA = defaultRuleSetRow("child-1");
    const lazyB = defaultRuleSetRow("child-2");
    const created = newChildRuleSetRow("child-3");
    expect(lazyA.socialMonitoring).toEqual(expected);
    // #1856 / #617 (Karim 14 Dec decision): newly created child profiles explicitly write in_app_search: true,
    // while DEFAULT_RULESET and defaultRuleSetRow keep in_app_search: false for existing/legacy profiles.
    expect(created.socialMonitoring).toEqual({
      ...expected,
      in_app_search: true,
    });
    // #1899 / #1882 combined invariant: both lazy and new-child seeded rows carry origin="seeded",
    // and every call returns an isolated socialMonitoring object (never shared with DEFAULT_RULESET or siblings).
    // Mutants: dropping socialMonitoringOrigin fails the origin assertions; returning
    // DEFAULT_RULESET.socialMonitoring directly fails the reference/mutation isolation assertions.
    expect(lazyA.socialMonitoringOrigin).toBe("seeded");
    expect(created.socialMonitoringOrigin).toBe("seeded");
    expect(lazyA.socialMonitoring).not.toBe(DEFAULT_RULESET.socialMonitoring);
    expect(lazyA.socialMonitoring).not.toBe(lazyB.socialMonitoring);
    expect(created.socialMonitoring).not.toBe(DEFAULT_RULESET.socialMonitoring);
    expect(created.socialMonitoring).not.toBe(lazyA.socialMonitoring);
    lazyA.socialMonitoring.in_app_search = true;
    expect(DEFAULT_RULESET.socialMonitoring.in_app_search).toBe(false);
    expect(lazyB.socialMonitoring.in_app_search).toBe(false);
    created.socialMonitoring.whatsapp = false;
    expect(DEFAULT_RULESET.socialMonitoring.whatsapp).toBe(true);
    expect(lazyB.socialMonitoring.whatsapp).toBe(true);
  });

  it("backfills only empty maps without overwriting a parent's existing choices", () => {
    const path = fileURLToPath(new URL("../prisma/migrations/0045_default_social_monitoring/migration.sql", import.meta.url));
    expect(existsSync(path)).toBe(true);
    const sql = existsSync(path) ? readFileSync(path, "utf8") : "";
    expect(sql).toContain('UPDATE "RuleSet"');
    expect(sql).toContain('WHERE "socialMonitoring" = \'{}\'::jsonb');
    expect(sql).toContain('"whatsapp": true');
    expect(sql).toContain('"messenger": true');
    expect(sql).not.toMatch(/DELETE|DROP TABLE/i);
  });
});
