import { describe, expect, it } from "vitest";
import { parseCapabilities, setupFor } from "../src/lib/capabilities.js";

/**
 * #2100: the iPhone's report says whether "Precise Location" is on. Mutants: another platform accepted; the state put
 * on the "what to fix" list; a missing answer shown as off.
 */
const AT = new Date("2026-12-28T08:00:00.000Z");

const report = (extra: Record<string, unknown> = {}) => ({
  client: { app: "child-ios", version: "0.1.0", build: 1, flavour: "testflight" },
  grants: { family_controls: "granted", location: "granted" },
  features: { location: "ready" },
  ...extra,
});

const setup = (capabilities: unknown) =>
  setupFor({ capabilities, capabilitiesReportedAt: AT } as Parameters<typeof setupFor>[0], AT.getTime());

describe("the precise location switch in the iPhone's report (#2100)", () => {
  it("takes on and off from an iPhone, and nothing else", () => {
    expect(parseCapabilities(report({ preciseLocation: true })).ok).toBe(true);
    expect(parseCapabilities(report({ preciseLocation: false })).ok).toBe(true);
    expect(parseCapabilities(report({ preciseLocation: "off" })).ok).toBe(false);
    const android = { client: { app: "child-android", version: "0.2.0", build: 2, flavour: "play" } };
    expect(parseCapabilities(report({ preciseLocation: false, ...android })).ok).toBe(false);
  });

  it("shows the state to the parent, but not as something to fix", () => {
    expect(setup(report({ preciseLocation: false }))).toMatchObject({ preciseLocation: false, missing: [] });
    expect(setup(report({ preciseLocation: true }))).toMatchObject({ preciseLocation: true, missing: [] });
  });

  it("says nothing when the phone did not say it", () => {
    const shown = setup(report());
    expect(shown.reportedAt).toBe(AT.toISOString());
    expect(shown).not.toHaveProperty("preciseLocation");
  });
});
