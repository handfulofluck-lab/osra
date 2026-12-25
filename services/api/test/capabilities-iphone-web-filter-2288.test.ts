import { describe, expect, it } from "vitest";
import { parseCapabilities, setupFor, withStoredGroups, withStoredProfiles } from "../src/lib/capabilities.js";

/**
 * #2288: an iPhone reports that it blocks adult websites, and how many sites fit. Mutants: another platform accepted;
 * more sites than Apple's limit accepted; `adultFilter: false` accepted, which an app could read as "it reported it";
 * the stored value kept after a report without it; the field missing from what the parent reads.
 */

const NOW = Date.parse("2026-12-25T12:00:00.000Z");
const FILTER = { adultFilter: true, maxBlockedSites: 50, maxAllowedSites: 27 };

function report(webFilter?: unknown, overrides: Record<string, unknown> = {}) {
  return {
    client: { app: "child-ios", version: "0.1.0", build: 1, flavour: "testflight" },
    grants: { family_controls: "granted" },
    features: { web_filter: "degraded" },
    ...(webFilter === undefined ? {} : { webFilter }),
    ...overrides,
  };
}

const ok = (webFilter: unknown, overrides: Record<string, unknown> = {}) =>
  parseCapabilities(report(webFilter, overrides)).ok;

const setup = (capabilities: unknown) =>
  setupFor({ capabilities, capabilitiesReportedAt: new Date(NOW - 60_000) }, NOW);

describe("the iPhone's web filter report (#2288)", () => {
  it("takes the adult filter with two limits of at most 50, and nothing else", () => {
    expect(ok(FILTER)).toBe(true);
    expect(ok({ ...FILTER, maxAllowedSites: 0 })).toBe(true);
    expect(ok({ ...FILTER, maxBlockedSites: 51 })).toBe(false);
    expect(ok({ ...FILTER, maxAllowedSites: -1 })).toBe(false);
    expect(ok({ ...FILTER, adultFilter: false })).toBe(false);
    expect(ok({ adultFilter: true })).toBe(false);
    expect(ok({ ...FILTER, sites: ["example.com"] })).toBe(false);
  });

  it("is refused from any other app", () => {
    for (const [app, flavour] of [["child-android", "play"], ["agent-desktop", "dev"], ["agent-macos", "dev"]]) {
      expect(ok(undefined, { client: { app, version: "0.2.0", build: 2, flavour } }), app).toBe(true);
      expect(ok(FILTER, { client: { app, version: "0.2.0", build: 2, flavour } }), app).toBe(false);
    }
  });

  it("reaches the parent, and web_filter stays degraded for an older parent app", () => {
    expect(setup(report(FILTER))).toMatchObject({ webFilter: FILTER, features: { web_filter: "degraded" } });
    expect(setup(report())).not.toHaveProperty("webFilter");
  });

  it("is gone after a report without it, for example when Screen Time was switched off", () => {
    const next = parseCapabilities(report());
    if (!next.ok) throw new Error(next.issue);
    const stored = report(FILTER);
    expect(setup(withStoredGroups(withStoredProfiles(next.value, stored), stored))).not.toHaveProperty("webFilter");
  });
});
