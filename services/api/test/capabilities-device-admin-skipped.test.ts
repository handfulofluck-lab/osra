import { describe, expect, it } from "vitest";
import { parseCapabilities } from "../src/lib/capabilities.js";

const report = (extra: object = {}) => ({
  client: { app: "child-android", version: "0.2.0", build: 2, flavour: "play" },
  grants: { device_admin: "missing" },
  features: {},
  ...extra,
});

describe("a report that says device admin was left out", () => {
  it("is taken from an Android phone only, and only as yes", () => {
    expect(parseCapabilities(report()).ok).toBe(true);
    expect(parseCapabilities(report({ deviceAdminSkipped: true })).ok).toBe(true);
    expect(parseCapabilities(report({ deviceAdminSkipped: false })).ok).toBe(false);
    const iphone = { client: { app: "child-ios", version: "0.2.0", build: 2, flavour: "testflight" }, grants: {} };
    expect(parseCapabilities(report({ deviceAdminSkipped: true, ...iphone })).ok).toBe(false);
  });
});
