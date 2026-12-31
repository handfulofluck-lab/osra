import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { parseCapabilities, setupFor, UPDATE_CHECK_FUTURE_SKEW_MS } from "../src/lib/capabilities.js";
import { lookupDevices } from "../src/ops/clientVersions.js";
import { sanitizeDevice } from "../src/middleware/requireFamily.js";
import { buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * ADR-0060 (#1683), the parts that do not need a database: the Full updater's `update` block in the capability
 * report (contract agreed with K31-Mac on #1683), the OS version refresh from telemetry, and the build fields the
 * parent API returns. The history write itself is pinned on real Postgres in `device-build-history-1683-db.test.ts`.
 */

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };

function report(overrides: Record<string, unknown> = {}, client: Record<string, unknown> = {}) {
  return {
    client: { app: "child-android", version: "0.2.0", build: 1788, flavour: "full", ...client },
    grants: {},
    features: {},
    ...overrides,
  };
}

const CHECK = { channel: "test", lastCheckAt: "2026-12-12T07:00:00.000Z", lastResult: "up_to_date" };

describe("ADR-0060: the Full updater's `update` block", () => {
  it("accepts every agreed result, channel and failure code on Full Android", () => {
    for (const channel of ["production", "stable", "test"]) {
      expect(parseCapabilities(report({ update: { ...CHECK, channel } }), "android").ok).toBe(true);
    }
    for (const lastResult of ["up_to_date", "downloaded", "prompted", "installed"]) {
      expect(parseCapabilities(report({ update: { ...CHECK, lastResult } }), "android").ok).toBe(true);
    }
    const failed = parseCapabilities(report({ update: { ...CHECK, lastResult: "failed", failureCode: "stale_manifest" } }), "android");
    expect(failed.ok && failed.value.update).toEqual({ ...CHECK, lastResult: "failed", failureCode: "stale_manifest" });
  });

  // Mutant: drop the Full-only guard for `update` → the Play and iPhone rows parse.
  it("is refused on Play Android and on any other app (no `source: \"store\"` either)", () => {
    expect(parseCapabilities(report({ update: CHECK }, { flavour: "play" }), "android").ok).toBe(false);
    expect(
      parseCapabilities(report({ update: CHECK }, { app: "child-ios", flavour: "appstore" }), "ios").ok,
    ).toBe(false);
    expect(parseCapabilities(report({ source: "store" }, { flavour: "play" }), "android").ok).toBe(false);
  });

  // Mutant: allow strings in `channel` / `lastResult` (z.string()) → the two unknown-value rows parse.
  it("is enum-only (A2): unknown channel, result or extra key is refused", () => {
    expect(parseCapabilities(report({ update: { ...CHECK, channel: "staging" } }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ update: { ...CHECK, lastResult: "maybe" } }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ update: { ...CHECK, note: "x" } }), "android").ok).toBe(false);
  });

  // Mutant: remove `.catch("other")` → a new Android code costs the whole report and this row fails.
  it("stores an unknown failure code as `other` instead of refusing the report", () => {
    const parsed = parseCapabilities(report({ update: { ...CHECK, lastResult: "failed", failureCode: "brand_new_code" } }), "android");
    expect(parsed.ok && parsed.value.update?.failureCode).toBe("other");
  });

  // Mutant: drop either half of the superRefine → one of these parses.
  it("a failed check names its code, and only a failed check has one", () => {
    expect(parseCapabilities(report({ update: { ...CHECK, lastResult: "failed" } }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ update: { ...CHECK, lastResult: "failed", failureCode: null } }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ update: { ...CHECK, failureCode: "network" } }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ update: { ...CHECK, failureCode: null } }), "android").ok).toBe(true);
  });

  // Mutant: drop the transform → the future date is stored as sent.
  it("a lastCheckAt more than 10 minutes ahead of the server is stored as the server's time", () => {
    const future = new Date(Date.now() + UPDATE_CHECK_FUTURE_SKEW_MS + 60_000).toISOString();
    const before = Date.now();
    const parsed = parseCapabilities(report({ update: { ...CHECK, lastCheckAt: future } }), "android");
    expect(parsed.ok).toBe(true);
    const stored = Date.parse(parsed.ok ? (parsed.value.update?.lastCheckAt ?? "") : "");
    expect(stored).toBeGreaterThanOrEqual(before - 1000);
    expect(stored).toBeLessThan(Date.parse(future));
    const near = new Date(Date.now() + 60_000).toISOString();
    const kept = parseCapabilities(report({ update: { ...CHECK, lastCheckAt: near } }), "android");
    expect(kept.ok && kept.value.update?.lastCheckAt).toBe(near);
  });
});

describe("#628: the Mac's `update` block", () => {
  const mac = (overrides: Record<string, unknown>) =>
    report(overrides, { app: "agent-macos", version: "0.2.0", build: 2, flavour: "dev" });
  const failed = { ...CHECK, channel: "production", lastResult: "failed", failureCode: "wrong_signer", build: 3 };

  // Mutant: keep `update` for Android alone → a Mac that failed to update loses its whole report.
  it("is kept with the reason and the build it is about", () => {
    const parsed = parseCapabilities(mac({ update: failed }), "macos");
    expect(parsed.ok && parsed.value.update).toEqual(failed);
    const noBuild = { ...CHECK, lastResult: "failed", failureCode: "bad_signature" };
    expect(parseCapabilities(mac({ update: noBuild }), "macos").ok).toBe(true);
  });

  // Mutant: forget one of the Mac's words → it is stored as `other` and nobody sees why Macs fall behind.
  it("knows every word the Mac sends (`UpdateProblem` in the Mac agent)", () => {
    for (const failureCode of [
      "bad_signature", "bad_manifest", "wrong_platform", "expired_manifest", "stale_manifest", "bad_url", "download",
      "bad_hash", "no_team", "wrong_signer", "not_notarised", "gatekeeper_off", "wrong_package", "wrong_contents", "installer_failed",
      "not_started", "interrupted",
    ]) {
      const parsed = parseCapabilities(mac({ update: { ...failed, failureCode } }), "macos");
      expect(parsed.ok && parsed.value.update?.failureCode).toBe(failureCode);
    }
  });

  // Mutant: leave `build` out of `updateBlock` → the team can't tell an old failure from today's.
  it("is what the team's lookup shows", async () => {
    const now = new Date();
    const row = { id: "dev-1", childId: "child-1", platform: "macos", lastSeen: now, pairedAt: now, capabilities: mac({ update: failed }) };
    const tx = {
      $executeRaw: async () => 0,
      device: { findMany: async () => [row] },
      deviceClientBuild: { findMany: async () => [] },
    };
    const db = { $transaction: async (fn: (t: typeof tx) => unknown) => fn(tx) };
    const [view] = await lookupDevices(db as never, { deviceId: "dev-1" });
    expect(view?.update).toEqual(failed);
  });

  // Mutant: open the Android-only fields together with `update`, or take any number as a build.
  it("opens nothing else", () => {
    expect(parseCapabilities(mac({ updateStatus: "update_stale" }), "macos").ok).toBe(false);
    expect(parseCapabilities(mac({ pendingUpdate: { currentBuild: 2, readyBuild: 3 } }), "macos").ok).toBe(false);
    expect(parseCapabilities(mac({ update: { ...failed, build: 0 } }), "macos").ok).toBe(false);
    expect(parseCapabilities(mac({ update: { ...failed, path: "/x" } }), "macos").ok).toBe(false);
  });
});

describe("#626: the Windows updater's `update` block", () => {
  const windows = (overrides: Record<string, unknown> = {}) =>
    report(overrides, { app: "agent-desktop", version: "0.2.5", build: 5, flavour: "dev" });
  const failed = { ...CHECK, channel: "production", lastResult: "failed", failureCode: "bad_hash", build: 5 };

  // Mutant: keep `update` for Full Android and the Mac alone -> a Windows failure loses its whole report.
  it("is kept with the reason and the build it is about, on a real Windows report", () => {
    const parsed = parseCapabilities(windows({ source: "tray", update: failed }), "windows");
    expect(parsed.ok && parsed.value.update).toEqual(failed);
    const noBuild = { ...CHECK, lastResult: "failed", failureCode: "bad_signature" };
    expect(parseCapabilities(windows({ source: "tray", update: noBuild }), "windows").ok).toBe(true);
  });

  // Mutant: forget one of the Windows updater's words -> it is stored as `other` and nobody sees why Windows falls behind.
  it("knows every word the Windows updater sends", () => {
    for (const failureCode of [
      "bad_signature", "bad_manifest", "wrong_platform", "expired_manifest", "stale_manifest", "bad_url", "download",
      "bad_hash", "wrong_signer", "wrong_package", "installer_failed", "windows_too_old", "interrupted", "other",
    ]) {
      const parsed = parseCapabilities(windows({ source: "tray", update: { ...failed, failureCode } }), "windows");
      expect(parsed.ok && parsed.value.update?.failureCode).toBe(failureCode);
    }
  });

  // #626 follow-up 3: after msiexec 3010 the Windows updater reports `waiting_for_restart` with the build it waits on,
  // and no failureCode (it is not a failure). Mutant: not knowing the word, or letting a failureCode ride with it.
  it("keeps waiting_for_restart with the build it waits on and no failureCode", () => {
    const waiting = { ...CHECK, channel: "production", lastResult: "waiting_for_restart", build: 5 };
    const parsed = parseCapabilities(windows({ source: "tray", update: waiting }), "windows");
    expect(parsed.ok && parsed.value.update).toEqual(waiting);
    expect(parsed.ok && parsed.value.update?.failureCode).toBeUndefined();
    expect(parseCapabilities(windows({ source: "tray", update: { ...waiting, failureCode: "installer_failed" } }), "windows").ok).toBe(false);
  });

  // #626 follow-up 3 (Codex 8093491185; lead 8093977818 point 5): only Windows may send waiting_for_restart, and only
  // with the number of the build it waits for. Mutants: letting Full Android or the Mac say it; Windows without build.
  it("refuses waiting_for_restart from Full Android and the Mac, and from Windows without the build it waits for", () => {
    const waiting = { ...CHECK, channel: "production", lastResult: "waiting_for_restart", build: 5 };
    expect(parseCapabilities(report({ update: waiting }), "android").ok).toBe(false);
    expect(parseCapabilities(report({ update: waiting }, { app: "agent-macos", version: "0.2.0", build: 2, flavour: "dev" }), "macos").ok).toBe(false);
    expect(parseCapabilities(windows({ source: "tray", update: { ...CHECK, channel: "production", lastResult: "waiting_for_restart" } }), "windows").ok).toBe(false);
  });

  // #2287. Mutants: tell the parent about every failure, or about a Mac; keep telling them after a check that went well.
  it("tells the parent only that Windows is too old, and only until the next good check", () => {
    const shown = (value: ReturnType<typeof report>, platform: string) => {
      const parsed = parseCapabilities(value, platform);
      if (!parsed.ok) throw new Error(parsed.issue);
      return setupFor({ capabilities: parsed.value, capabilitiesReportedAt: new Date() }).updateStatus;
    };
    const tooOld = { ...failed, failureCode: "windows_too_old" };
    expect(shown(windows({ source: "tray", update: tooOld }), "windows")).toBe("windows_too_old");
    expect(shown(windows({ source: "tray", update: failed }), "windows")).toBeUndefined();
    expect(shown(windows({ source: "tray", update: CHECK }), "windows")).toBeUndefined();
    expect(shown(report({ update: tooOld }, { app: "agent-macos", version: "0.2.0", build: 2, flavour: "dev" }), "macos")).toBeUndefined();
  });

  // Mutant: leave `build` out of the Windows report -> the team can't tell an old failure from today's.
  it("is what the team's lookup shows", async () => {
    const now = new Date();
    const row = { id: "dev-1", childId: "child-1", platform: "windows", lastSeen: now, pairedAt: now, capabilities: windows({ source: "tray", update: failed }) };
    const tx = {
      $executeRaw: async () => 0,
      device: { findMany: async () => [row] },
      deviceClientBuild: { findMany: async () => [] },
    };
    const db = { $transaction: async (fn: (t: typeof tx) => unknown) => fn(tx) };
    const [view] = await lookupDevices(db as never, { deviceId: "dev-1" });
    expect(view?.update).toEqual(failed);
  });

  // Mutant: open the Android-only fields together with `update`, or take any number as a build.
  it("opens nothing else", () => {
    expect(parseCapabilities(windows({ source: "tray", updateStatus: "update_stale" }), "windows").ok).toBe(false);
    expect(parseCapabilities(windows({ source: "tray", pendingUpdate: { currentBuild: 5, readyBuild: 6 } }), "windows").ok).toBe(false);
    expect(parseCapabilities(windows({ source: "tray", grants: { install_updates: "ready" } }), "windows").ok).toBe(false);
    expect(parseCapabilities(windows({ source: "tray", update: { ...failed, build: 0 } }), "windows").ok).toBe(false);
    expect(parseCapabilities(windows({ source: "tray", update: { ...failed, path: "/x" } }), "windows").ok).toBe(false);
  });

  // Mutant: accept the Windows block from the iPhone.
  it("is refused on the iPhone", () => {
    expect(parseCapabilities(report({ update: failed }, { app: "child-ios", flavour: "appstore" }), "ios").ok).toBe(false);
  });
});

describe("ADR-0060 decision 7: telemetry refreshes the OS version", () => {
  beforeEach(() => resetPrismaMock());

  async function post(payload: Record<string, unknown>) {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.device.update.mockResolvedValue(DEVICE);
    const res = await app.inject({ method: "POST", url: "/v1/devices/dev-1/telemetry", headers: deviceHeader(app), payload });
    await app.close();
    return res;
  }

  function writtenOsVersion(): unknown {
    const call = prismaMock.device.update.mock.calls.find((c: Array<{ data?: Record<string, unknown> }>) => c[0]?.data?.lastSeen !== undefined);
    return call?.[0]?.data?.osVersion;
  }

  // Mutant: not writing `osVersion` in the telemetry update → this row fails.
  it("writes a reported OS version, cleaned like the claim's, in the write the upload already makes", async () => {
    const res = await post({ batteryPct: 50, osVersion: "  15‮ " });
    expect(res.statusCode).toBe(202);
    expect(writtenOsVersion()).toBe("15");
  });

  // Mutant: putting a strict string schema on `osVersion` → the bad value rejects the whole upload (400).
  it("a missing, empty or malformed OS version leaves the stored one alone and never rejects the upload", async () => {
    for (const osVersion of [undefined, "", "   ", 15, { v: "15" }]) {
      resetPrismaMock();
      const res = await post(osVersion === undefined ? { batteryPct: 50 } : { batteryPct: 50, osVersion });
      expect(res.statusCode).toBe(202);
      expect(writtenOsVersion()).toBeUndefined();
    }
  });
});

describe("ADR-0060 decision 8 groundwork: the parent API returns the build fields", () => {
  // Mutant: strip `clientChangedAt` / `previous*` in `sanitizeDevice` → this row fails.
  it("sanitizeDevice keeps the client fields, change time and previous build, and still drops the secrets", () => {
    const shown = sanitizeDevice({
      id: "dev-1",
      status: "online",
      lastSeen: new Date(),
      clientApp: "child-android",
      clientVersion: "0.2.1",
      clientBuild: 1788,
      clientFlavour: "full",
      clientChangedAt: new Date("2026-12-12T07:00:00Z"),
      previousClientVersion: "0.2.0",
      previousClientBuild: 1719,
      internalSecret: "x",
      pushToken: "y",
      deviceFingerprint: "z",
      updateChannel: "test",
    } as Record<string, unknown>) as Record<string, unknown>;
    expect(shown).toMatchObject({
      clientApp: "child-android",
      clientVersion: "0.2.1",
      clientBuild: 1788,
      clientFlavour: "full",
      clientChangedAt: new Date("2026-12-12T07:00:00Z"),
      previousClientVersion: "0.2.0",
      previousClientBuild: 1719,
    });
    for (const hidden of ["internalSecret", "pushToken", "deviceFingerprint", "updateChannel"]) {
      expect(shown[hidden]).toBeUndefined();
    }
  });
});
