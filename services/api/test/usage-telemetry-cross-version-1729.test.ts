import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { getRedis } from "../src/redis.js";
import {
  DEVICE_TOTAL_APP,
  recordUsageTelemetry,
  resetUsageWindowOverlapRejectedCountForTest,
} from "../src/lib/usageModel.js";
import { MockRedis, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

interface StoredWindow {
  deviceId: string;
  windowId: string;
  childId: string;
  childLocalDate: Date;
  startedAt: Date;
  endedAt: Date;
}

interface TelemetrySnapshotEntry {
  value: string;
  expiresAtMs: number;
}

type ClientPlatformPrefix = "android" | "windows";

/**
 * Derives deterministic window IDs directly from the window ISO timestamps, matching:
 *   - Android `UsageWindowSplitter.kt:216,287` (`android:<startedAtMs>-<endedAtMs>`)
 *   - Windows `UsageWindowSplitter.cs:121` (`windows:<startedAtMs>-<endedAtMs>`)
 */
function deriveWindowId(prefix: ClientPlatformPrefix, startedAt: string, endedAt: string): string {
  const startedAtMs = Date.parse(startedAt);
  const endedAtMs = Date.parse(endedAt);
  if (!Number.isFinite(startedAtMs) || !Number.isFinite(endedAtMs)) {
    throw new Error(`Invalid window timestamps: ${startedAt}..${endedAt}`);
  }
  return `${prefix}:${startedAtMs}-${endedAtMs}`;
}

function makeUsageWindow(
  prefix: ClientPlatformPrefix,
  startedAt: string,
  endedAt: string,
  childLocalDate: string,
  packageId: string,
  minutes: number,
) {
  return {
    windowId: deriveWindowId(prefix, startedAt, endedAt),
    startedAt,
    endedAt,
    childLocalDate,
    totalMinutes: minutes,
    appUsage: [{ packageId, minutes }],
  };
}

/**
 * In-memory stateful simulator for AppUsageLocalDaily + UsageTelemetryWindow + Redis
 * `device:<id>:telemetry` latest-telemetry snapshot (86400s TTL).
 *
 * Scope boundary (Codex #1911#7709377346, Claude #1911#7709702294):
 * This is a single-process mocked-store Vitest fixture that simulates `43c8f21d019c`'s legacy
 * telemetry path (`devices.ts:194` `.passthrough()`, `:740-749` read filter, `:1245-1247` Redis
 * 1-day snapshot BEFORE `:1255-1269` `recordUsageTelemetry`) before posting to the compiled
 * `5de2ef93a6` route. It does NOT replace executing two separately compiled API servers against
 * real PostgreSQL + Redis (handled by the separate `#1905` executable rehearsal).
 */
function wireStatefulUsageStores() {
  const windows: StoredWindow[] = [];
  const localMinutes = new Map<string, number>();
  const redisStore = new Map<string, TelemetrySnapshotEntry>();

  const redis = getRedis() as unknown as MockRedis;
  redis.set.mockImplementation(async (key: string, value: string, mode?: string, ttlSeconds?: number) => {
    const ttlMs = mode === "EX" && typeof ttlSeconds === "number" ? ttlSeconds * 1000 : 86_400_000;
    redisStore.set(key, { value, expiresAtMs: Date.now() + ttlMs });
    return "OK";
  });
  redis.get.mockImplementation(async (key: string) => {
    const entry = redisStore.get(key);
    if (!entry) return null;
    if (Date.now() >= entry.expiresAtMs) {
      redisStore.delete(key);
      return null;
    }
    return entry.value;
  });

  const rowKey = (childId: string, deviceId: string, day: Date, app: string) =>
    `${childId}|${deviceId}|${day.toISOString().slice(0, 10)}|${app}`;

  prismaMock.appUsageLocalDaily.upsert.mockImplementation(
    async ({
      create,
      update,
    }: {
      create: { childId: string; deviceId: string; day: Date; app: string; telemetryMinutes?: number };
      update: { telemetryMinutes?: { increment?: number } };
    }) => {
      const key = rowKey(create.childId, create.deviceId, create.day, create.app);
      const existing = localMinutes.get(key);
      if (existing === undefined) {
        localMinutes.set(key, create.telemetryMinutes ?? 0);
      } else {
        localMinutes.set(key, existing + (update.telemetryMinutes?.increment ?? 0));
      }
      return {};
    },
  );

  prismaMock.usageTelemetryWindow.findUnique.mockImplementation(
    async ({ where }: { where: { deviceId_windowId: { deviceId: string; windowId: string } } }) => {
      const { deviceId, windowId } = where.deviceId_windowId;
      return windows.find((w) => w.deviceId === deviceId && w.windowId === windowId) ?? null;
    },
  );

  prismaMock.usageTelemetryWindow.findFirst.mockImplementation(
    async ({
      where,
    }: {
      where: {
        deviceId: string;
        startedAt?: { lt?: Date; lte?: Date };
        endedAt?: { gt?: Date; gte?: Date };
      };
    }) => {
      return (
        windows.find((w) => {
          if (w.deviceId !== where.deviceId) return false;
          if (where.startedAt?.lt && !(w.startedAt.getTime() < where.startedAt.lt.getTime())) return false;
          if (where.startedAt?.lte && !(w.startedAt.getTime() <= where.startedAt.lte.getTime())) return false;
          if (where.endedAt?.gt && !(w.endedAt.getTime() > where.endedAt.gt.getTime())) return false;
          if (where.endedAt?.gte && !(w.endedAt.getTime() >= where.endedAt.gte.getTime())) return false;
          return true;
        }) ?? null
      );
    },
  );

  prismaMock.usageTelemetryWindow.create.mockImplementation(
    async ({ data }: { data: StoredWindow }) => {
      windows.push(data);
      return data;
    },
  );

  /**
   * Simulates `43c8f21d019c` POST /v1/devices/:id/telemetry (`devices.ts:194, 1245-1273`):
   *   1. `TelemetrySchema.passthrough()` keeps unknown fields such as `usageWindows`.
   *   2. `setJson("device:<id>:telemetry", { ...telemetryFields, receivedAt }, 86400)` writes
   *      the latest-telemetry snapshot BEFORE the rollup write.
   *   3. Best-effort `recordUsageTelemetry(...)` runs inside try/catch; errors are swallowed and
   *      `UsageTelemetryWindow` does not yet exist (empty after migration 0069).
   */
  async function simulatePreUpgrade43c8f21dTelemetry(
    deviceId: string,
    payload: Record<string, unknown> & {
      totalMinutes?: number;
      appUsage?: Array<{ packageId: string; minutes: number }>;
    },
    receivedAt: Date,
    familyCalendar: { timeZone: string; startDay: Date; cutoverAt: Date },
    options: { failRollupWrite?: boolean } = {},
  ) {
    const {
      capabilities: _cap,
      bootedAt: _bootedAt,
      bootCount: _bootCount,
      osVersion: _osVersion,
      ...passthroughFields
    } = payload;
    await redis.set(
      `device:${deviceId}:telemetry`,
      JSON.stringify({ ...passthroughFields, receivedAt: receivedAt.toISOString() }),
      "EX",
      86400,
    );
    if (options.failRollupWrite) {
      // Mirrors `43c8f21d019c` devices.ts:1261-1272: snapshot was already written at :1247,
      // then rollup write fails and is caught/logged without rolling back Redis.
      return;
    }
    const appUsageEntries = payload.appUsage ?? [];
    const totalMinutes = payload.totalMinutes ?? 0;
    if (totalMinutes > 0 || appUsageEntries.length > 0) {
      await recordUsageTelemetry(
        "child-1",
        deviceId,
        totalMinutes,
        appUsageEntries,
        receivedAt,
        familyCalendar,
      );
    }
  }

  return {
    windows,
    simulatePreUpgrade43c8f21dTelemetry,
    minutesFor: (dayIso: string, app: string, deviceId = "dev-1") =>
      localMinutes.get(`child-1|${deviceId}|${dayIso}|${app}`) ?? 0,
    windowsFor: (deviceId = "dev-1") => windows.filter((w) => w.deviceId === deviceId),
    latestSnapshot: async (deviceId = "dev-1") => {
      const raw = await redis.get(`device:${deviceId}:telemetry`);
      return raw ? (JSON.parse(raw) as Record<string, unknown>) : null;
    },
  };
}

/**
 * #1729 cross-version upgrade regression & controls (Codex #1729#7707741200, #1729#7708262338,
 * #1911#7709377346, #1911#7709410921; Claude #1911#7709702294):
 *
 * Models `43c8f21d019c`'s `.passthrough()` + 1-day Redis latest-telemetry snapshot semantics in a
 * simulated legacy store alongside the `5de2ef93a6` window ledger, keeping the original `5 -> 5 -> 5`
 * RED regression assertions intact for both Android (`UsageWindowSplitter.kt:216,287`) and Windows
 * (`UsageWindowSplitter.cs:120-121`, `TelemetryUploader.cs:140-161, 191-215`, `Dtos.cs:286-297`
 * dual-format `totalMinutes` + `appUsage` + `usageWindows` on `/telemetry`, URL activity separate),
 * plus all passing Controls and Redis-snapshot Anti-Heuristics (Codex #1911#7709869795).
 */
describe("#1729 cross-version API upgrade telemetry transition", () => {
  const familyCalendar = {
    timeZone: "Asia/Dubai",
    startDay: new Date("2026-12-10T00:00:00.000Z"),
    cutoverAt: new Date("2026-12-09T20:00:00.000Z"),
  };

  beforeEach(() => {
    resetPrismaMock();
    resetUsageWindowOverlapRejectedCountForTest();
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => ({
      id: where.id,
      childId: "child-1",
      status: "online",
      child: { familyId: "fam-1" },
    }));
    prismaMock.device.update.mockResolvedValue({});
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.child.findUnique.mockResolvedValue({
      usageLocalStartDay: familyCalendar.startDay,
      usageCutoverAt: familyCalendar.cutoverAt,
      family: { timezone: familyCalendar.timeZone, timezoneSource: "parent" },
    });
    prismaMock.child.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.appUsageDaily.upsert.mockResolvedValue({});
  });

  it.each([
    {
      platform: "Android",
      prefix: "android" as const,
      deviceId: "dev-android-1",
      packageId: "com.example.chat",
    },
    {
      platform: "Windows",
      prefix: "windows" as const,
      deviceId: "dev-windows-1",
      packageId: "chrome.exe",
    },
  ])(
    "REGRESSION ($platform, #1729#7707741200): missed-ack retry crossing 43c8f21d -> 5de2ef93 upgrade must stay 5 -> 5 -> 5 (currently fails RED at 5 -> 10 -> 10)",
    async ({ prefix, deviceId, packageId }) => {
      const store = wireStatefulUsageStores();
      const app = await buildApp(deviceRoutes, "/v1/devices");
      vi.useFakeTimers({ toFake: ["Date"] });
      try {
        const startedAt = "2026-12-14T10:00:00.000Z";
        const endedAt = "2026-12-14T10:05:00.000Z";
        const expectedWindowId = deriveWindowId(prefix, startedAt, endedAt);
        const dualFormatBatch = {
          totalMinutes: 5,
          appUsage: [{ packageId, minutes: 5 }],
          childLocalDate: "2026-12-14",
          usageWindows: [makeUsageWindow(prefix, startedAt, endedAt, "2026-12-14", packageId, 5)],
        };

        // 1. Simulated pre-upgrade API (`43c8f21d019c`): `.passthrough()` keeps `usageWindows` in
        //    the 1-day Redis snapshot (:1245-1247), then commits 5m via legacy `recordUsageTelemetry`
        //    (:1255-1269). After migration 0069, `UsageTelemetryWindow` is empty.
        const preUpgradeAt = new Date(endedAt);
        vi.setSystemTime(preUpgradeAt);
        await store.simulatePreUpgrade43c8f21dTelemetry(deviceId, dualFormatBatch, preUpgradeAt, familyCalendar);

        expect(store.minutesFor("2026-12-14", packageId, deviceId)).toBe(5);
        expect(store.minutesFor("2026-12-14", DEVICE_TOTAL_APP, deviceId)).toBe(5);
        expect(store.windowsFor(deviceId)).toHaveLength(0);
        const preUpgradeSnapshotWindows = (await store.latestSnapshot(deviceId))
          ?.usageWindows as Array<{ windowId: string }>;
        expect(preUpgradeSnapshotWindows).toHaveLength(1);
        expect(preUpgradeSnapshotWindows[0]?.windowId).toBe(expectedWindowId);

        // 2. Post-upgrade API (`5de2ef93a6`): client retries the exact sealed batch after the
        //    pre-upgrade HTTP 2xx dropped in flight.
        vi.setSystemTime(new Date("2026-12-14T10:06:00.000Z"));
        const headers = deviceHeader(app, { deviceId, childId: "child-1", familyId: "fam-1" });
        const retry1 = await app.inject({
          method: "POST",
          url: `/v1/devices/${deviceId}/telemetry`,
          headers,
          payload: dualFormatBatch,
        });
        expect(retry1.statusCode).toBe(202);
        const afterFirstPostUpgradeRetry = store.minutesFor("2026-12-14", packageId, deviceId);

        // 3. Second retry on `5de2ef93a6`: same-version `(deviceId, windowId)` dedupe holds steady.
        vi.setSystemTime(new Date("2026-12-14T10:07:00.000Z"));
        const retry2 = await app.inject({
          method: "POST",
          url: `/v1/devices/${deviceId}/telemetry`,
          headers,
          payload: dualFormatBatch,
        });
        expect(retry2.statusCode).toBe(202);
        const afterSecondRetry = store.minutesFor("2026-12-14", packageId, deviceId);

        expect(afterSecondRetry).toBe(afterFirstPostUpgradeRetry);
        // Fails RED on 5de2ef93a6: observed sequence is 5 -> 10 -> 10 instead of 5 -> 5 -> 5.
        // Kept red and held per Codex #1911#7709410921 & Claude #1911#7709702294.
        expect(afterFirstPostUpgradeRetry).toBe(5);
      } finally {
        vi.useRealTimers();
        await app.close();
      }
    },
  );

  it.each([
    {
      platform: "Android",
      prefix: "android" as const,
      deviceId: "dev-android-ctrl",
      packageId: "com.example.chat",
    },
    {
      platform: "Windows",
      prefix: "windows" as const,
      deviceId: "dev-windows-ctrl",
      packageId: "chrome.exe",
    },
  ])(
    "CONTROL 1 + CONTROL 2 ($platform, #1729#7707741200): distinct 5m same-app interval raises 5 -> 10 and older undelivered offline interval raises 10 -> 15 with 2 ledger entries",
    async ({ prefix, deviceId, packageId }) => {
      const store = wireStatefulUsageStores();
      const app = await buildApp(deviceRoutes, "/v1/devices");
      vi.useFakeTimers({ toFake: ["Date"] });
      try {
        // Pre-upgrade baseline: 5m committed by simulated `43c8f21d019c` for [10:00Z, 10:05Z).
        const preUpgradeAt = new Date("2026-12-14T10:05:00.000Z");
        vi.setSystemTime(preUpgradeAt);
        await store.simulatePreUpgrade43c8f21dTelemetry(
          deviceId,
          {
            totalMinutes: 5,
            appUsage: [{ packageId, minutes: 5 }],
            childLocalDate: "2026-12-14",
            usageWindows: [
              makeUsageWindow(prefix, "2026-12-14T10:00:00.000Z", "2026-12-14T10:05:00.000Z", "2026-12-14", packageId, 5),
            ],
          },
          preUpgradeAt,
          familyCalendar,
        );
        expect(store.minutesFor("2026-12-14", packageId, deviceId)).toBe(5);
        expect(store.windowsFor(deviceId)).toHaveLength(0);

        const headers = deviceHeader(app, { deviceId, childId: "child-1", familyId: "fam-1" });

        // Control 1: distinct 5-minute interval [10:10Z, 10:15Z) for the SAME app after upgrade.
        // Mutant: deduplicating on (packageId, minutes) alone would silently drop this and stay at 5.
        vi.setSystemTime(new Date("2026-12-14T10:16:00.000Z"));
        const distinctRes = await app.inject({
          method: "POST",
          url: `/v1/devices/${deviceId}/telemetry`,
          headers,
          payload: {
            totalMinutes: 5,
            appUsage: [{ packageId, minutes: 5 }],
            childLocalDate: "2026-12-14",
            usageWindows: [
              makeUsageWindow(prefix, "2026-12-14T10:10:00.000Z", "2026-12-14T10:15:00.000Z", "2026-12-14", packageId, 5),
            ],
          },
        });
        expect(distinctRes.statusCode).toBe(202);
        expect(store.minutesFor("2026-12-14", packageId, deviceId)).toBe(10);
        expect(store.minutesFor("2026-12-14", DEVICE_TOTAL_APP, deviceId)).toBe(10);
        expect(store.windowsFor(deviceId)).toHaveLength(1);

        // Control 2: older undelivered offline interval [09:00Z, 09:05Z) (predating the upgrade)
        // arrives after the upgrade and MUST be credited (10 -> 15) with 2 ledger entries.
        // Mutant: discarding all windows with endedAt <= upgradeAt would drop this and stay at 10.
        vi.setSystemTime(new Date("2026-12-14T10:17:00.000Z"));
        const olderOfflineRes = await app.inject({
          method: "POST",
          url: `/v1/devices/${deviceId}/telemetry`,
          headers,
          payload: {
            totalMinutes: 5,
            appUsage: [{ packageId, minutes: 5 }],
            childLocalDate: "2026-12-14",
            usageWindows: [
              makeUsageWindow(prefix, "2026-12-14T09:00:00.000Z", "2026-12-14T09:05:00.000Z", "2026-12-14", packageId, 5),
            ],
          },
        });
        expect(olderOfflineRes.statusCode).toBe(202);
        expect(store.minutesFor("2026-12-14", packageId, deviceId)).toBe(15);
        expect(store.minutesFor("2026-12-14", DEVICE_TOTAL_APP, deviceId)).toBe(15);
        expect(store.windowsFor(deviceId)).toHaveLength(2);
      } finally {
        vi.useRealTimers();
        await app.close();
      }
    },
  );

  it("SNAPSHOT ANTI-HEURISTIC A (#1729#7708262338): Redis snapshot with uncommitted pre-upgrade rollup must NOT be treated as a write receipt (0 -> 5 on post-upgrade retry)", async () => {
    const store = wireStatefulUsageStores();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    try {
      const startedAt = "2026-12-14T10:00:00.000Z";
      const endedAt = "2026-12-14T10:05:00.000Z";
      const expectedWindowId = deriveWindowId("android", startedAt, endedAt);
      const batch = {
        totalMinutes: 5,
        appUsage: [{ packageId: "com.example.chat", minutes: 5 }],
        childLocalDate: "2026-12-14",
        usageWindows: [makeUsageWindow("android", startedAt, endedAt, "2026-12-14", "com.example.chat", 5)],
      };

      // Simulated pre-upgrade (`43c8f21d019c`): `setJson` at devices.ts:1247 writes the snapshot
      // (including `usageWindows` via `.passthrough()`), then `recordUsageTelemetry` at :1269 fails
      // inside try/catch, leaving AppUsageLocalDaily at 0.
      const preUpgradeAt = new Date(endedAt);
      vi.setSystemTime(preUpgradeAt);
      await store.simulatePreUpgrade43c8f21dTelemetry("dev-1", batch, preUpgradeAt, familyCalendar, {
        failRollupWrite: true,
      });

      // Redis snapshot holds the exact derived `windowId`, yet 0 minutes were committed.
      const snapshot = await store.latestSnapshot("dev-1");
      expect((snapshot?.usageWindows as Array<{ windowId: string }>)[0]?.windowId).toBe(expectedWindowId);
      expect(store.minutesFor("2026-12-14", "com.example.chat", "dev-1")).toBe(0);
      expect(store.windowsFor("dev-1")).toHaveLength(0);

      // Post-upgrade retry MUST credit the uncommitted 5m (0 -> 5).
      // Mutant: skipping windows found in `device:<id>:telemetry` would silently drop this to 0.
      vi.setSystemTime(new Date("2026-12-14T10:06:00.000Z"));
      const retry = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app, { deviceId: "dev-1", childId: "child-1", familyId: "fam-1" }),
        payload: batch,
      });
      expect(retry.statusCode).toBe(202);
      expect(store.minutesFor("2026-12-14", "com.example.chat", "dev-1")).toBe(5);
      expect(store.minutesFor("2026-12-14", DEVICE_TOTAL_APP, "dev-1")).toBe(5);
      expect(store.windowsFor("dev-1")).toHaveLength(1);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("SNAPSHOT ANTI-HEURISTIC B (#1729#7708262338): committed pre-upgrade rollup survives snapshot replacement and 1-day TTL expiry, proving snapshot absence is not proof of non-commit", async () => {
    const store = wireStatefulUsageStores();
    vi.useFakeTimers({ toFake: ["Date"] });
    try {
      const startedAt = "2026-12-14T10:00:00.000Z";
      const endedAt = "2026-12-14T10:05:00.000Z";
      const expectedWindowId = deriveWindowId("android", startedAt, endedAt);

      // 1. Simulated pre-upgrade (`43c8f21d019c`): 5m committed and snapshot written with 86400s TTL.
      const committedAt = new Date(endedAt);
      vi.setSystemTime(committedAt);
      await store.simulatePreUpgrade43c8f21dTelemetry(
        "dev-1",
        {
          totalMinutes: 5,
          appUsage: [{ packageId: "com.example.chat", minutes: 5 }],
          childLocalDate: "2026-12-14",
          usageWindows: [makeUsageWindow("android", startedAt, endedAt, "2026-12-14", "com.example.chat", 5)],
        },
        committedAt,
        familyCalendar,
      );
      expect(store.minutesFor("2026-12-14", "com.example.chat", "dev-1")).toBe(5);
      const initialWindows = (await store.latestSnapshot("dev-1"))?.usageWindows as Array<{ windowId: string }>;
      expect(initialWindows).toHaveLength(1);
      expect(initialWindows[0]?.windowId).toBe(expectedWindowId);

      // 2. Subsequent idle/battery heartbeat overwrites `device:dev-1:telemetry` before upgrade.
      const heartbeatAt = new Date("2026-12-14T10:10:00.000Z");
      vi.setSystemTime(heartbeatAt);
      await store.simulatePreUpgrade43c8f21dTelemetry(
        "dev-1",
        { batteryPct: 87 },
        heartbeatAt,
        familyCalendar,
      );
      const replacedSnapshot = await store.latestSnapshot("dev-1");
      expect(replacedSnapshot?.usageWindows).toBeUndefined();
      expect(replacedSnapshot?.batteryPct).toBe(87);
      // Rollup is still committed (5m), even though the snapshot no longer mentions the window.
      expect(store.minutesFor("2026-12-14", "com.example.chat", "dev-1")).toBe(5);

      // 3. After 24h TTL expiry, Redis returns null while the committed rollup remains at 5m.
      vi.setSystemTime(new Date("2026-12-15T10:11:00.000Z"));
      expect(await store.latestSnapshot("dev-1")).toBeNull();
      expect(store.minutesFor("2026-12-14", "com.example.chat", "dev-1")).toBe(5);
      expect(store.windowsFor("dev-1")).toHaveLength(0);
    } finally {
      vi.useRealTimers();
    }
  });
});
