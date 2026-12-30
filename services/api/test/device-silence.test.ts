import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { getRedis } from "../src/redis.js";
import {
  SILENT_MIN_SAFE_MINUTES,
  STATIONARY_PING_INTERVAL_MINUTES,
  TELEMETRY_INTERVAL_MINUTES,
  isSilent,
  resolveSilenceConfig,
  runDeviceSilenceCheck,
  silenceConfigWarning,
  APPLE_SILENT_DEFAULT_MINUTES,
  APPLE_SILENT_MIN_SAFE_MINUTES,
  silentAfterMinutes,
  silentMinutesForPlatform,
  startDeviceSilenceScheduler,
  stopDeviceSilenceScheduler,
  hasUninstallPrecursor,
  precursorDeviceIds,
  UNINSTALL_PROBE_PRECURSOR_MINUTES,
  uninstallProbeStep,
} from "../src/jobs/deviceSilence.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { RESTART_WARNING_GAP_MINUTES } from "../src/lib/bootReport.js";
import { MockRedis, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";
import { expectKeyedAlertBody } from "./alertBody.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => undefined) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const NOW = new Date("2026-10-17T12:00:00.000Z");

describe("device-silence watch (plan 1.9 finding: a wiped agent cannot alert, the server must)", () => {
  beforeEach(() => resetPrismaMock());

  // #867: two numbers that must move together. At this gap the parent would also have received
  // `device_silent`; if they drift, a restart either claims an alarm that never came or stays quiet on
  // one that did. The restart alert's own rows live in test/boot-report.test.ts.
  it("the restart alert's warning floor is the silence watch's own window (#867)", () => {
    expect(RESTART_WARNING_GAP_MINUTES).toBe(SILENT_MIN_SAFE_MINUTES);
  });

  it("pure rule: online + unseen for longer than the window", () => {
    expect(isSilent("online", new Date(NOW.getTime() - 31 * 60_000), NOW, 30)).toBe(true);
    expect(isSilent("online", new Date(NOW.getTime() - 29 * 60_000), NOW, 30)).toBe(false);
    expect(isSilent("offline", new Date(NOW.getTime() - 3 * 3600_000), NOW, 30)).toBe(false);
    expect(isSilent("locked", new Date(NOW.getTime() - 3 * 3600_000), NOW, 30)).toBe(false);
    // Audit finding 4: `active` is not a value any writer produces. It used to be the rule's only
    // match, which is why the watch could never fire.
    expect(isSilent("active", new Date(NOW.getTime() - 3 * 3600_000), NOW, 30)).toBe(false);
    // Since #166 a 15-minute window is one telemetry interval and therefore too tight: it is raised
    // to the two-interval minimum. The full rule is pinned in the describe block below.
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "15" } as NodeJS.ProcessEnv)).toBe(30);
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "1" } as NodeJS.ProcessEnv)).toBe(30);
    expect(silentAfterMinutes({} as NodeJS.ProcessEnv)).toBe(30);
  });

  it("a phone that reports while the check runs is not marked offline and raises no alert", async () => {
    const lastSeen = new Date(NOW.getTime() - 45 * 60_000);
    prismaMock.device.findMany.mockResolvedValue([
      { id: "dev-1", status: "online", lastSeen, childId: "child-1", model: "SM-F721B", child: { familyId: "fam-1", displayName: "Alex" } },
    ]);
    prismaMock.device.updateMany.mockResolvedValue({ count: 0 }); // the stored lastSeen is newer than the one read
    (getRedis() as unknown as MockRedis).set.mockResolvedValueOnce("OK");
    expect((await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv)).alerted).toEqual([]);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("raises one critical tamper/device_silent alert per episode and flips the device to offline", async () => {
    const lastSeen = new Date(NOW.getTime() - 45 * 60_000);
    prismaMock.device.findMany.mockResolvedValue([
      { id: "dev-1", status: "online", lastSeen, childId: "child-1", model: "SM-F721B", child: { familyId: "fam-1", displayName: "Alex" } },
    ]);
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", ...data }));
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValueOnce("OK");

    const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(run).toEqual({ checked: 1, alerted: ["dev-1"] });
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: "dev-1", status: "online", lastSeen }, data: { status: "offline" },
    });
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({ category: "tamper", severity: "critical", deviceId: "dev-1", metadata: expect.objectContaining({ type: "device_silent" }) }),
      }),
    );
    expectKeyedAlertBody(
      prismaMock.alert.create.mock.calls[0][0].data,
      "alertBodyDeviceSilent",
      { model: "SM-F721B", minutes: 45 },
    );
    expect(redis.set).toHaveBeenCalledWith(`jobs:device-silent:dev-1:${lastSeen.toISOString()}`, expect.any(String), "EX", 7 * 24 * 3600, "NX");

    // a second instance (or the next tick) sees the claim taken: no duplicate
    redis.set.mockResolvedValueOnce(null);
    const again = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(again.alerted).toEqual([]);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
  });

  // Audit finding 4, end to end: the status that a real telemetry POST writes must be the status the
  // job watches. The old test mocked `"active"` directly, so the route↔job vocabulary mismatch was
  // invisible. This one starts at the route, captures what it persisted, and lets the job read it back.
  it("fires for a device whose status was written by a real telemetry POST", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1", childId: "child-1", parentId: undefined, status: "offline",
      child: { id: "child-1", familyId: "fam-1" },
    });
    const written: Record<string, unknown> = { status: "offline" };
    prismaMock.device.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      Object.assign(written, data);
      return { id: "dev-1", ...written };
    });
    prismaMock.device.updateMany.mockImplementation(
      async ({ where, data }: { where?: { protectionRemovedAt?: null }; data: Record<string, unknown> }) => {
        if (where?.protectionRemovedAt === null) {
          Object.assign(written, data);
          return { count: 1 };
        }
        return { count: 0 };
      },
    );

    const posted = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 42 },
    });
    expect(posted.statusCode).toBe(202);
    const writtenStatus = String(written.status);
    expect(writtenStatus).toBe("online");

    // Read back the row the route wrote, honouring the job's `where` exactly as Postgres would: a
    // device is in the result only when its stored status matches the queried status.
    const firstSilence = new Date(NOW.getTime() - 45 * 60_000);
    const row = {
      id: "dev-1", status: writtenStatus, lastSeen: firstSilence,
      childId: "child-1", model: "Pixel 7a", child: { familyId: "fam-1", displayName: "Alex" },
    };
    prismaMock.device.findMany.mockImplementation(async ({ where }: { where: { status: string; lastSeen: { lt: Date } } }) =>
      row.status === where.status && row.lastSeen < where.lastSeen.lt ? [row] : [],
    );
    prismaMock.device.updateMany.mockImplementation(async ({ where }: { where: { status: string; lastSeen: Date } }) =>
      ({ count: where.status === row.status && where.lastSeen === row.lastSeen ? 1 : 0 }));
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: `alert-${prismaMock.alert.create.mock.calls.length}`, ...data }));
    // A real SET NX claim store, not a one-shot stub: the second instance must see the first's claim.
    const claims = new Set<string>();
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockImplementation(async (key: string, _value: unknown, ...args: unknown[]) => {
      if (!args.includes("NX")) return "OK";
      if (claims.has(key)) return null;
      claims.add(key);
      return "OK";
    });

    const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(prismaMock.device.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ where: { status: writtenStatus, lastSeen: { lt: expect.any(Date) } } }),
    );
    expect(run).toEqual({ checked: 1, alerted: ["dev-1"] });
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          childId: "child-1", deviceId: "dev-1", severity: "critical", category: "tamper",
          metadata: expect.objectContaining({ type: "device_silent" }),
        }),
      }),
    );
    const firstClaim = `jobs:device-silent:dev-1:${firstSilence.toISOString()}`;
    expect(claims.has(firstClaim)).toBe(true);

    // Same episode, second instance (row still reads online): the claim suppresses a duplicate.
    const duplicate = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(duplicate.alerted).toEqual([]);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);

    // The watch re-arms: a fresh telemetry POST writes `online` again, time passes, and the next
    // silence episode (new lastSeen) gets its own claim and its own alert.
    const again = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 41 },
    });
    expect(again.statusCode).toBe(202);
    expect(written.status).toBe("online");
    const secondSilence = new Date(NOW.getTime() - 40 * 60_000);
    row.lastSeen = secondSilence;
    row.status = "online";

    const rear = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(rear).toEqual({ checked: 1, alerted: ["dev-1"] });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(2);
    expect(claims.has(`jobs:device-silent:dev-1:${secondSilence.toISOString()}`)).toBe(true);
    expect(claims.size).toBe(2);
    await app.close();
  });
});

// Issue #166: at the 5-minute floor the silence window equalled the app's stationary location ping
// (LocationService.kt:430) and was shorter than one telemetry interval (WorkScheduler.kt:48), so a
// healthy phone could be flagged between two reports. The window is now validated against the
// cadence the server mirrors, and the hardware row uses an explicit test-only override.
describe("the window is per platform (#681: an iPhone is suspended by Apple, not by us)", () => {
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    // Protection has been on for a long time for every child these rows use. Without consent the watch says nothing.
    prismaMock.consentRecord.findMany.mockResolvedValue(
      ["c1", "c2", "c3"].map((childId) => ({ childId, grantedAt: new Date("2026-01-01T00:00:00.000Z"), expiresAt: null, revokedAt: null })),
    );
  });

  it("gives Android the scheduling window and Apple six hours", () => {
    // Android reports on a cadence we control, so 30 minutes of silence is news — the `pm clear` case.
    expect(silentMinutesForPlatform("android", 30, {} as NodeJS.ProcessEnv)).toBe(30);
    expect(silentMinutesForPlatform(null, 30, {} as NodeJS.ProcessEnv)).toBe(30);
    // The OS suspends the iPhone between wakes; a healthy phone in a school bag must not read as removed.
    expect(silentMinutesForPlatform("ios", 30, {} as NodeJS.ProcessEnv)).toBe(APPLE_SILENT_DEFAULT_MINUTES);
    expect(silentMinutesForPlatform("macos", 30, {} as NodeJS.ProcessEnv)).toBe(APPLE_SILENT_DEFAULT_MINUTES);
    expect(APPLE_SILENT_DEFAULT_MINUTES).toBe(360);
  });

  it("raises a too-small Apple window instead of trusting it", () => {
    // A false "the phone may have been removed" is worse than a late true one, so the same clamp
    // discipline the Android window has applies here.
    expect(silentMinutesForPlatform("ios", 30, { DEVICE_SILENT_MINUTES_APPLE: "30" } as NodeJS.ProcessEnv)).toBe(APPLE_SILENT_MIN_SAFE_MINUTES);
    expect(silentMinutesForPlatform("ios", 30, { DEVICE_SILENT_MINUTES_APPLE: "480" } as NodeJS.ProcessEnv)).toBe(480);
    expect(silentMinutesForPlatform("ios", 30, { DEVICE_SILENT_MINUTES_APPLE: "not a number" } as NodeJS.ProcessEnv)).toBe(APPLE_SILENT_DEFAULT_MINUTES);
    // Never shorter than the Android window: raising DEVICE_SILENT_MINUTES to 180 must not make an iPhone
    // the first phone declared removed (Claude on #705).
    // With the Apple value unset the default (360) already exceeds any plausible Android window, so the
    // clamp only bites when someone SETS the Apple value low — which is the case below.
    expect(silentMinutesForPlatform("ios", 180, {} as NodeJS.ProcessEnv)).toBe(APPLE_SILENT_DEFAULT_MINUTES);
    expect(silentMinutesForPlatform("ios", 180, { DEVICE_SILENT_MINUTES_APPLE: "120" } as NodeJS.ProcessEnv)).toBe(180);
    expect(silentMinutesForPlatform("ios", 240, { DEVICE_SILENT_MINUTES_APPLE: "120" } as NodeJS.ProcessEnv)).toBe(240);
  });

  it("leaves a five-hour-old iPhone alone, and alerts on the same device at seven hours", async () => {
    const redis = getRedis() as unknown as MockRedis;
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", ...data }));

    // Five hours: inside Apple's window, so no alert and no status change.
    prismaMock.device.findMany.mockResolvedValue([
      { id: "ios-1", status: "online", lastSeen: new Date(NOW.getTime() - 5 * 3600_000), childId: "c1", model: "iPhone 13", platform: "ios", child: { familyId: "f1", displayName: "Sam" } },
    ]);
    const early = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(early).toEqual({ checked: 1, alerted: [] });
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();

    // Seven hours: past it. The alert names the window that actually applied, not the Android one.
    prismaMock.device.findMany.mockResolvedValue([
      { id: "ios-1", status: "online", lastSeen: new Date(NOW.getTime() - 7 * 3600_000), childId: "c1", model: "iPhone 13", platform: "ios", child: { familyId: "f1", displayName: "Sam" } },
    ]);
    redis.set.mockResolvedValueOnce("OK");
    const late = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(late).toEqual({ checked: 1, alerted: ["ios-1"] });
    const iosAlert = prismaMock.alert.create.mock.calls[0][0].data as { severity: string; metadata: { window: string } };
    expect(iosAlert.severity).toBe("warning");
    expect(iosAlert.metadata.window).toBe("apple");
    const body = String(prismaMock.alert.create.mock.calls[0][0].data.body);
    expect(body).toContain("420 minutes");
    expect(body).not.toContain("30 minutes");
  });

  it("gives a Mac the Apple window and the warning severity, not Android's", async () => {
    // The platform set is one helper now; this row is what catches it drifting, because a Mac getting
    // `critical` would flag a sleeping laptop as a removed device (Claude's surviving fault on #705).
    const redis = getRedis() as unknown as MockRedis;
    prismaMock.device.findMany.mockResolvedValue([
      { id: "mac-1", status: "online", lastSeen: new Date(NOW.getTime() - 7 * 3600_000), childId: "c3", model: "MacBook Pro", platform: "macos", child: { familyId: "f3", displayName: "Sam" } },
    ]);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-3", ...data }));
    redis.set.mockResolvedValueOnce("OK");

    const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(run.alerted).toEqual(["mac-1"]);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { severity: string; metadata: { window: string; silentMinutes: number } };
    expect(data.severity).toBe("warning");
    expect(data.metadata.window).toBe("apple");
    expect(data.metadata.silentMinutes).toBe(360);
  });

  it.each(["granted", "missing"])(
    "tells the parent about a Xiaomi phone that goes quiet, whatever it last said about its battery setting (%s, #1636)",
    async (battery) => {
      // On a Xiaomi phone with a confirmed battery page the app no longer warns when Android's battery list says no,
      // so this alert is the only sign left that the system has stopped OSRA. It must never look at that grant.
      const redis = getRedis() as unknown as MockRedis;
      prismaMock.device.findMany.mockResolvedValue([
        {
          id: "xiaomi-1", status: "online", lastSeen: new Date(NOW.getTime() - 45 * 60_000), childId: "c3", model: "M2101K7BG",
          platform: "android", capabilities: { grants: { battery } }, child: { familyId: "f3", displayName: "Alex" },
        },
      ]);
      prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-3", ...data }));
      redis.set.mockResolvedValueOnce("OK");

      const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
      expect(run.alerted).toEqual(["xiaomi-1"]);
      expect(prismaMock.device.findMany).toHaveBeenCalledWith(
        expect.objectContaining({ where: { status: "online", lastSeen: { lt: expect.any(Date) } } }),
      );
      const data = prismaMock.alert.create.mock.calls[0][0].data as { severity: string; metadata: { type: string } };
      expect(data.severity).toBe("critical");
      expect(data.metadata.type).toBe("device_silent");
    },
  );

  it("still alerts on an Android phone at 45 minutes, which is the regression this change must not cause", async () => {
    // The candidate query uses the SHORTEST window so Android is not judged by Apple's six hours. If that
    // were wrong, `pm clear` on Android would go silent for six hours — the bypass this job exists to catch.
    const redis = getRedis() as unknown as MockRedis;
    prismaMock.device.findMany.mockResolvedValue([
      { id: "droid-1", status: "online", lastSeen: new Date(NOW.getTime() - 45 * 60_000), childId: "c2", model: "SM-F721B", platform: "android", child: { familyId: "f2", displayName: "Alex" } },
    ]);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-2", ...data }));
    redis.set.mockResolvedValueOnce("OK");

    const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(run.alerted).toEqual(["droid-1"]);
    // The body names the elapsed 45 minutes and the metadata the 30-minute window: two different facts,
    // and the parent's sentence needs the first one.
    const data = prismaMock.alert.create.mock.calls[0][0].data as { body: string; severity: string; metadata: { silentMinutes: number; window: string } };
    expect(String(data.body)).toContain("45 minutes");
    expect(data.metadata.silentMinutes).toBe(30);
    // Android stays critical: the `pm clear` silence is the one that must not be ignored.
    expect(data.severity).toBe("critical");
    expect((data.metadata as { window: string }).window).toBe("android");
  });
});

describe("silence window vs the agent's reporting cadence (issue #166)", () => {
  const read = (relative: string) => readFileSync(new URL(relative, import.meta.url), "utf8");

  it("pins the cadence the server mirrors from the app source", () => {
    const workScheduler = read("../../../apps/child-android/app/src/main/java/com/familyshield/agent/data/WorkScheduler.kt");
    expect(workScheduler).toMatch(/PeriodicWorkRequestBuilder<TelemetryWorker>\(15, TimeUnit\.MINUTES\)/);
    const locationService = read("../../../apps/child-android/app/src/main/java/com/familyshield/agent/services/LocationService.kt");
    expect(locationService).toMatch(/STATIONARY_INTERVAL_MS = 5L \* 60L \* 1000L/);

    expect(TELEMETRY_INTERVAL_MINUTES).toBe(15);
    expect(STATIONARY_PING_INTERVAL_MINUTES).toBe(5);
    // The relationship the issue asks for: two telemetry intervals of headroom, and therefore also
    // more than one stationary ping.
    expect(SILENT_MIN_SAFE_MINUTES).toBe(2 * TELEMETRY_INTERVAL_MINUTES);
    expect(SILENT_MIN_SAFE_MINUTES).toBeGreaterThan(STATIONARY_PING_INTERVAL_MINUTES);
  });

  it("accepts a window with two telemetry intervals of headroom and leaves the default alone", () => {
    expect(resolveSilenceConfig({} as NodeJS.ProcessEnv)).toMatchObject({ minutes: 30, configured: 30, clamped: false, invalid: false });
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv)).toBe(30);
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "45" } as NodeJS.ProcessEnv)).toBe(45);
    expect(silenceConfigWarning(resolveSilenceConfig({} as NodeJS.ProcessEnv))).toBeNull();
    expect(silenceConfigWarning(resolveSilenceConfig({ DEVICE_SILENT_MINUTES: "45" } as NodeJS.ProcessEnv))).toBeNull();
  });

  it("clamps the tight 5-minute window instead of accepting it", () => {
    const config = resolveSilenceConfig({ DEVICE_SILENT_MINUTES: "5" } as NodeJS.ProcessEnv);
    expect(config).toMatchObject({ minutes: 30, configured: 5, clamped: true, tightOverride: false, invalid: false });
    const warning = silenceConfigWarning(config) ?? "";
    expect(warning).toContain("DEVICE_SILENT_MINUTES=5");
    expect(warning).toContain("15-minute telemetry cadence");
    expect(warning).toContain("clamped to 30");
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "5" } as NodeJS.ProcessEnv)).toBe(30);
  });

  it("falls back to the default for a value below the old floor or not a number", () => {
    expect(resolveSilenceConfig({ DEVICE_SILENT_MINUTES: "1" } as NodeJS.ProcessEnv)).toMatchObject({ minutes: 30, invalid: true });
    expect(resolveSilenceConfig({ DEVICE_SILENT_MINUTES: "five" } as NodeJS.ProcessEnv)).toMatchObject({ minutes: 30, invalid: true });
    expect(silenceConfigWarning(resolveSilenceConfig({ DEVICE_SILENT_MINUTES: "1" } as NodeJS.ProcessEnv))).toContain("not an integer");
  });

  it("honours the test-only override with a loud warning", () => {
    const config = resolveSilenceConfig({ DEVICE_SILENT_MINUTES: "5", DEVICE_SILENT_ALLOW_TIGHT: "1" } as NodeJS.ProcessEnv);
    expect(config).toMatchObject({ minutes: 5, configured: 5, tightOverride: true, clamped: false });
    const warning = silenceConfigWarning(config) ?? "";
    expect(warning).toContain("TEST ONLY");
    expect(warning).toContain("DEVICE_SILENT_MINUTES=5");
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "5", DEVICE_SILENT_ALLOW_TIGHT: "1" } as NodeJS.ProcessEnv)).toBe(5);
    // The override cannot go below the historic floor, and does not change a safe value.
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "1", DEVICE_SILENT_ALLOW_TIGHT: "1" } as NodeJS.ProcessEnv)).toBe(30);
    expect(silentAfterMinutes({ DEVICE_SILENT_MINUTES: "30", DEVICE_SILENT_ALLOW_TIGHT: "1" } as NodeJS.ProcessEnv)).toBe(30);
  });

  it("warns at startup and starts with the effective window, not the configured one", () => {
    const warn = vi.spyOn(console, "warn").mockImplementation(() => {});
    const log = vi.spyOn(console, "log").mockImplementation(() => {});
    try {
      startDeviceSilenceScheduler({ DEVICE_SILENT_MINUTES: "5" } as NodeJS.ProcessEnv);
      expect(warn).toHaveBeenCalledTimes(1);
      expect(String(warn.mock.calls[0]?.[0])).toContain("clamped to 30");
      expect(String(log.mock.calls[0]?.[0])).toContain("after=30m");
    } finally {
      stopDeviceSilenceScheduler();
      warn.mockRestore();
      log.mockRestore();
    }
  });
});

/** #1487: the fast uninstall path only exists for a phone that reported losing protection. */
describe("uninstall probe fast path (#1487)", () => {
  beforeEach(() => resetPrismaMock());

  const fakeClient = (rows: Array<{ deviceId: string; metadata: unknown }>) =>
    ({ alert: { findMany: vi.fn(async () => rows) } }) as never;

  it("a qualifying precursor takes the device to the one-minute path even when a routine tamper event came later", async () => {
    // Codex's finding: the first version read only the newest tamper event, so this ordering fell back to
    // five minutes. The filter is by type now, not by recency.
    const rows = [
      { deviceId: "dev-1", metadata: { type: "uninstall_suspected" } },
      { deviceId: "dev-1", metadata: { type: "device_admin_removed" } },
    ];
    expect(await hasUninstallPrecursor("dev-1", NOW, fakeClient(rows))).toBe(true);
    expect(uninstallProbeStep(90_000, UNINSTALL_PROBE_PRECURSOR_MINUTES)).toBe(0);
  });

  it("a device whose only tamper events are routine keeps the five-minute window", async () => {
    const rows = [{ deviceId: "dev-1", metadata: { type: "uninstall_suspected" } }];
    expect(await hasUninstallPrecursor("dev-1", NOW, fakeClient(rows))).toBe(false);
    expect(uninstallProbeStep(90_000, 5)).toBe(-1);
  });

  it("the tick looks the precursors up in one batched query", async () => {
    const rows = [
      { deviceId: "dev-1", metadata: { type: "protection_removed_for_uninstall" } },
      { deviceId: "dev-2", metadata: { type: "uninstall_suspected" } },
    ];
    const client = fakeClient(rows);
    const fast = await precursorDeviceIds(["dev-1", "dev-2", "dev-3"], NOW, client);
    expect([...fast]).toEqual(["dev-1"]);
    const calls = (client as unknown as { alert: { findMany: ReturnType<typeof vi.fn> } }).alert.findMany.mock.calls;
    expect(calls).toHaveLength(1);
    expect(calls[0][0].where.deviceId).toEqual({ in: ["dev-1", "dev-2", "dev-3"] });
    expect(calls[0][0].orderBy).toBeUndefined();
  });

  it("a failed lookup fails open to the ordinary window", async () => {
    const broken = { alert: { findMany: vi.fn(async () => { throw new Error("db down"); }) } } as never;
    expect(await hasUninstallPrecursor("dev-1", NOW, broken)).toBe(false);
  });
});
