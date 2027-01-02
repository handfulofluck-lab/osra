import { describe, expect, it } from "vitest";
import { parseCapabilities, setupFor } from "../src/lib/capabilities.js";

/**
 * ADR-0039 D1: Android child reports whether another OSRA Kids edition is installed on the same phone.
 *
 * Mutants:
 * 1. Removing the `child-android` guard in `CapabilitiesSchema` accepts `duplicateAgent` from iOS/desktop.
 * 2. Dropping `duplicateAgent` in `setupFor` hides an active duplicate-app warning from the parent.
 * 3. Defaulting an omitted `duplicateAgent` to `false` turns a read failure or older build into "all fine".
 */
const AT = new Date("2027-01-01T04:00:00.000Z");

const androidReport = (flavour: "play" | "full" = "full", extra: Record<string, unknown> = {}) => ({
  client: { app: "child-android", version: "0.2.0", build: 2, flavour },
  grants: { accessibility: "granted", overlay: "granted", usage_access: "granted" },
  features: { lock_screen: "ready" },
  ...extra,
});

const setup = (capabilities: unknown) =>
  setupFor({ capabilities, capabilitiesReportedAt: AT } as Parameters<typeof setupFor>[0], AT.getTime());

describe("duplicateAgent in Android child capability reports (ADR-0039 D1)", () => {
  it("accepts boolean duplicateAgent from both Play and Full Android child builds, and rejects non-booleans", () => {
    for (const flavour of ["play", "full"] as const) {
      expect(parseCapabilities(androidReport(flavour, { duplicateAgent: true }), "android").ok, `${flavour} true`).toBe(true);
      expect(parseCapabilities(androidReport(flavour, { duplicateAgent: false }), "android").ok, `${flavour} false`).toBe(true);
    }
    expect(parseCapabilities(androidReport("full", { duplicateAgent: "yes" }), "android").ok).toBe(false);
    expect(parseCapabilities(androidReport("full", { duplicateAgent: 1 }), "android").ok).toBe(false);
    expect(parseCapabilities(androidReport("full", { duplicateAgent: null }), "android").ok).toBe(false);
  });

  it("refuses duplicateAgent from non-Android clients", () => {
    const ios = {
      client: { app: "child-ios", version: "0.1.0", build: 1, flavour: "testflight" },
      grants: {},
      features: {},
      duplicateAgent: true,
    };
    const windows = {
      client: { app: "agent-desktop", version: "0.1.0", build: 1, flavour: "dev" },
      grants: {},
      features: {},
      duplicateAgent: false,
    };
    const macos = {
      client: { app: "agent-macos", version: "0.1.0", build: 1, flavour: "dev" },
      grants: {},
      features: {},
      duplicateAgent: true,
    };
    expect(parseCapabilities(ios, "ios").ok).toBe(false);
    expect(parseCapabilities(windows, "windows").ok).toBe(false);
    expect(parseCapabilities(macos, "macos").ok).toBe(false);
  });

  it("passes duplicateAgent through setupFor without putting it in missing grants", () => {
    expect(setup(androidReport("full", { duplicateAgent: true }))).toMatchObject({ duplicateAgent: true, missing: [] });
    expect(setup(androidReport("play", { duplicateAgent: false }))).toMatchObject({ duplicateAgent: false, missing: [] });
  });

  it("omits duplicateAgent when the phone omitted it (older build or read failure)", () => {
    const shown = setup(androidReport("full"));
    expect(shown.reportedAt).toBe(AT.toISOString());
    expect(shown).not.toHaveProperty("duplicateAgent");
  });
});
