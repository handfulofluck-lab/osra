import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { getRedis } from "../src/redis.js";
import {
  CHILD_SCOPED_DELETE_ORDER,
  DEVICE_TOTAL_APP,
  applyRetention,
  eraseChildData,
  getUsageWindowOverlapRejectedCount,
  readFamilyUsageCalendar,
  recordActivityUsage,
  recordUsageTelemetry,
  recordUsageTelemetryWindows,
  resetUsageWindowOverlapRejectedCountForTest,
  usageSeries,
  usageSeriesReport,
} from "../src/lib/usageModel.js";
import {
  allocateMinutesProportionally,
  splitIntervalAcrossLocalDays,
} from "../src/lib/usageWindows.js";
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

function wireInMemoryWindowStore() {
  const stored: StoredWindow[] = [];
  prismaMock.usageTelemetryWindow.findUnique.mockImplementation(
    async ({ where }: { where: { deviceId_windowId: { deviceId: string; windowId: string } } }) => {
      const { deviceId, windowId } = where.deviceId_windowId;
      return stored.find((w) => w.deviceId === deviceId && w.windowId === windowId) ?? null;
    },
  );
  prismaMock.usageTelemetryWindow.findFirst.mockImplementation(
    async ({ where }: { where: { deviceId: string; startedAt?: { lt?: Date; lte?: Date }; endedAt?: { gt?: Date; gte?: Date } } }) => {
      return (
        stored.find((w) => {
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
      stored.push(data);
      return data;
    },
  );
  return stored;
}

describe("#1729 pure family-calendar window splitting and proportional rounding", () => {
  it("splits an interval ending at exact local midnight onto day D only (0 ms on day D+1)", () => {
    // Asia/Dubai is UTC+4: 2026-12-12 23:30..24:00 local == 2026-12-12T19:30:00Z..20:00:00Z
    const segs = splitIntervalAcrossLocalDays(
      new Date("2026-12-12T19:30:00.000Z"),
      new Date("2026-12-12T20:00:00.000Z"),
      "Asia/Dubai",
    );
    // Mutant: using inclusive end-day check leaks a 0-ms or non-zero slice onto 2026-12-13.
    expect(segs).toEqual([{ day: new Date("2026-12-12T00:00:00.000Z"), durationMs: 30 * 60_000 }]);
  });

  it("splits across DST spring-forward (23h) and fall-back (25h) midnights in America/New_York", () => {
    // 2026-03-08 is US spring-forward (EST UTC-5 -> EDT UTC-4 at 02:00 local).
    // Midnight between Mar 8 and Mar 9 is 2026-03-09T04:00:00Z (23h after 2026-03-08T05:00:00Z).
    const springSegs = splitIntervalAcrossLocalDays(
      new Date("2026-03-09T03:45:00.000Z"), // 23:45 EDT on Mar 8
      new Date("2026-03-09T04:15:00.000Z"), // 00:15 EDT on Mar 9
      "America/New_York",
    );
    expect(springSegs).toEqual([
      { day: new Date("2026-03-08T00:00:00.000Z"), durationMs: 15 * 60_000 },
      { day: new Date("2026-03-09T00:00:00.000Z"), durationMs: 15 * 60_000 },
    ]);

    // 2026-11-01 is US fall-back (EDT UTC-4 -> EST UTC-5 at 02:00 local).
    // Midnight between Nov 1 and Nov 2 is 2026-11-02T05:00:00Z (25h after 2026-11-01T04:00:00Z).
    const fallSegs = splitIntervalAcrossLocalDays(
      new Date("2026-11-02T04:40:00.000Z"), // 23:40 EST on Nov 1
      new Date("2026-11-02T05:20:00.000Z"), // 00:20 EST on Nov 2
      "America/New_York",
    );
    // Mutant: adding a naive 24h offset from midnight shifts the split to 04:00Z and misattributes all 40m to Nov 2.
    expect(fallSegs).toEqual([
      { day: new Date("2026-11-01T00:00:00.000Z"), durationMs: 20 * 60_000 },
      { day: new Date("2026-11-02T00:00:00.000Z"), durationMs: 20 * 60_000 },
    ]);
  });

  it("allocates minutes proportionally with largest-remainder rounding and preserves exact sums", () => {
    const twoEqual = [
      { day: new Date("2026-12-12T00:00:00.000Z"), durationMs: 20 * 60_000 },
      { day: new Date("2026-12-13T00:00:00.000Z"), durationMs: 20 * 60_000 },
    ];
    expect(allocateMinutesProportionally(11, twoEqual)).toEqual([6, 5]);
    expect(allocateMinutesProportionally(7, twoEqual)).toEqual([4, 3]);
    expect(allocateMinutesProportionally(4, twoEqual)).toEqual([2, 2]);

    const oneThirdTwoThirds = [
      { day: new Date("2026-12-12T00:00:00.000Z"), durationMs: 10 * 60_000 },
      { day: new Date("2026-12-13T00:00:00.000Z"), durationMs: 20 * 60_000 },
    ];
    // 10 * 1/3 = 3.333, 10 * 2/3 = 6.667 -> largest remainder goes to second segment: [3, 7] (sum = 10).
    // Mutant: Math.floor loses 1 minute (sum = 9); Math.round on 50/50 invents 1 minute (sum = 12).
    expect(allocateMinutesProportionally(10, oneThirdTwoThirds)).toEqual([3, 7]);
  });
});

describe("#1729 POST /v1/devices/:id/telemetry dated usageWindows", () => {
  beforeEach(() => {
    resetPrismaMock();
    resetUsageWindowOverlapRejectedCountForTest();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockResolvedValue(null);
    redis.set.mockResolvedValue("OK");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "online",
      child: { familyId: "fam-1" },
    });
    prismaMock.device.update.mockResolvedValue({});
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.child.findUnique.mockResolvedValue({
      usageLocalStartDay: new Date("2026-12-10T00:00:00.000Z"),
      family: { timezone: "Asia/Dubai", timezoneSource: "parent" },
    });
    prismaMock.child.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.appUsageLocalDaily.upsert.mockResolvedValue({});
    prismaMock.appUsageDaily.upsert.mockResolvedValue({});
  });

  it("isolates two dated windows across midnight instead of crediting both to receipt date, and ignores dual-sent legacy fields", async () => {
    wireInMemoryWindowStore();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T20:35:00.000Z")); // 2026-12-13 00:35 Asia/Dubai
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          // Transitional dual-send: legacy fields present alongside usageWindows must be ignored.
          totalMinutes: 50,
          appUsage: [{ packageId: "com.google.android.youtube", minutes: 50 }],
          childLocalDate: "2026-12-13",
          usageWindows: [
            {
              windowId: "android:1765567800000-1765569600000",
              startedAt: "2026-12-12T19:30:00.000Z", // 23:30 Dubai (Dec 12)
              endedAt: "2026-12-12T20:00:00.000Z",   // 00:00 Dubai (Dec 13 exclusive)
              childLocalDate: "2026-12-12",
              totalMinutes: 30,
              appUsage: [{ packageId: "com.google.android.youtube", minutes: 30 }],
            },
            {
              windowId: "android:1765569600000-1765570800000",
              startedAt: "2026-12-12T20:00:00.000Z", // 00:00 Dubai (Dec 13)
              endedAt: "2026-12-12T20:20:00.000Z",   // 00:20 Dubai (Dec 13)
              childLocalDate: "2026-12-13",
              totalMinutes: 20,
              appUsage: [{ packageId: "com.google.android.youtube", minutes: 20 }],
            },
          ],
        },
      });
      expect(res.statusCode).toBe(202);
      // Mutant: crediting at receipt date writes all 50m to 2026-12-13; dual-counting writes 100m.
      const writes = prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
        arg.create.day.toISOString().slice(0, 10),
        arg.create.app,
        arg.create.telemetryMinutes,
      ]);
      expect(writes).toEqual([
        ["2026-12-12", DEVICE_TOTAL_APP, 30],
        ["2026-12-12", "com.google.android.youtube", 30],
        ["2026-12-13", DEVICE_TOTAL_APP, 20],
        ["2026-12-13", "com.google.android.youtube", 20],
      ]);
      // Redis snapshot strips usageWindows while keeping childLocalDate.
      const redis = getRedis() as unknown as MockRedis;
      const cachedCall = redis.set.mock.calls.find(([k]) => k === "device:dev-1:telemetry");
      expect(cachedCall).toBeDefined();
      const cachedBlob = JSON.parse(String(cachedCall![1]));
      expect(cachedBlob.childLocalDate).toBe("2026-12-13");
      expect(cachedBlob.usageWindows).toBeUndefined();
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("proportionally splits a cross-TZ child window that straddles family midnight without losing or inventing minutes", async () => {
    wireInMemoryWindowStore();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T20:25:00.000Z"));
    try {
      // Child in America/New_York (14:40-15:20 EST on Dec 12) -> single child day,
      // but crosses Asia/Dubai midnight (23:40 Dec 12 .. 00:20 Dec 13, 50/50 overlap).
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          childLocalDate: "2026-12-12",
          usageWindows: [
            {
              windowId: "android:ny-cross-dubai-midnight",
              startedAt: "2026-12-12T19:40:00.000Z",
              endedAt: "2026-12-12T20:20:00.000Z",
              childLocalDate: "2026-12-12",
              totalMinutes: 11,
              appUsage: [{ packageId: "com.example.game", minutes: 7 }],
            },
          ],
        },
      });
      expect(res.statusCode).toBe(202);
      const writes = prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
        arg.create.day.toISOString().slice(0, 10),
        arg.create.app,
        arg.create.telemetryMinutes,
      ]);
      expect(writes).toEqual([
        ["2026-12-12", DEVICE_TOTAL_APP, 6],
        ["2026-12-13", DEVICE_TOTAL_APP, 5],
        ["2026-12-12", "com.example.game", 4],
        ["2026-12-13", "com.example.game", 3],
      ]);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("retry after dropped response with a later now adds 0 minutes for exact replayed windowId", async () => {
    wireInMemoryWindowStore();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T10:15:00.000Z"));
    try {
      const payload = {
        childLocalDate: "2026-12-12",
        usageWindows: [
          {
            windowId: "android:1765533600000-1765534500000",
            startedAt: "2026-12-12T10:00:00.000Z",
            endedAt: "2026-12-12T10:15:00.000Z",
            childLocalDate: "2026-12-12",
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.read", minutes: 15 }],
          },
        ],
      };
      const first = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload,
      });
      expect(first.statusCode).toBe(202);
      expect(prismaMock.appUsageLocalDaily.upsert).toHaveBeenCalledTimes(2);

      // Response dropped; 10 minutes pass ("new now") and phone replays the exact sealed batch.
      vi.setSystemTime(new Date("2026-12-12T10:25:00.000Z"));
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      const replay = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload,
      });
      expect(replay.statusCode).toBe(202);
      // Mutant: missing UsageTelemetryWindow dedupe double-counts 15m on replay.
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("second guard refuses an overlapping window with a different windowId (adds 0 minutes, counter-only log) while allowing adjacent windows and other devices", async () => {
    const stored = wireInMemoryWindowStore();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T10:30:00.000Z"));
    try {
      // Accept [10:00, 10:15) on dev-1.
      const r1 = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [
            {
              windowId: "android:1000-1015",
              startedAt: "2026-12-12T10:00:00.000Z",
              endedAt: "2026-12-12T10:15:00.000Z",
              childLocalDate: "2026-12-12",
              totalMinutes: 15,
              appUsage: [{ packageId: "com.example.vid", minutes: 15 }],
            },
          ],
        },
      });
      expect(r1.statusCode).toBe(202);
      expect(prismaMock.appUsageLocalDaily.upsert).toHaveBeenCalledTimes(2);

      // Recomputed retry with a wider end time [10:00, 10:25) and a NEW windowId -> must be refused!
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      const rOverlap = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [
            {
              windowId: "android:1000-1025-recomputed",
              startedAt: "2026-12-12T10:00:00.000Z",
              endedAt: "2026-12-12T10:25:00.000Z",
              childLocalDate: "2026-12-12",
              totalMinutes: 25,
              appUsage: [{ packageId: "com.example.vid", minutes: 25 }],
            },
          ],
        },
      });
      expect(rOverlap.statusCode).toBe(202);
      // Mutant: skipping overlap check credits 25m on top of 15m (40m total).
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
      expect(stored.map((w) => w.windowId)).toEqual(["android:1000-1015"]);
      expect(getUsageWindowOverlapRejectedCount()).toBe(1);
      // Advisory xact lock serializes concurrent uploads per device before checking overlaps.
      expect(prismaMock.$executeRaw).toHaveBeenCalledWith(
        expect.anything(),
        "usage-telemetry:dev-1",
      );

      // Adjacent non-overlapping window [10:15, 10:25) on dev-1 MUST succeed!
      const rAdj = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [
            {
              windowId: "android:1015-1025",
              startedAt: "2026-12-12T10:15:00.000Z",
              endedAt: "2026-12-12T10:25:00.000Z",
              childLocalDate: "2026-12-12",
              totalMinutes: 10,
              appUsage: [{ packageId: "com.example.vid", minutes: 10 }],
            },
          ],
        },
      });
      expect(rAdj.statusCode).toBe(202);
      expect(prismaMock.appUsageLocalDaily.upsert).toHaveBeenCalledTimes(2);

      // Same interval [10:00, 10:15) on a DIFFERENT device dev-2 MUST succeed!
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      prismaMock.device.findUnique.mockResolvedValueOnce({
        id: "dev-2",
        childId: "child-1",
        status: "online",
        child: { familyId: "fam-1" },
      });
      const rOtherDev = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-2/telemetry",
        headers: deviceHeader(app, { deviceId: "dev-2", childId: "child-1", familyId: "fam-1" }),
        payload: {
          usageWindows: [
            {
              windowId: "android:1000-1015",
              startedAt: "2026-12-12T10:00:00.000Z",
              endedAt: "2026-12-12T10:15:00.000Z",
              childLocalDate: "2026-12-12",
              totalMinutes: 15,
              appUsage: [{ packageId: "com.example.vid", minutes: 15 }],
            },
          ],
        },
      });
      expect(rOtherDev.statusCode).toBe(202);
      expect(prismaMock.appUsageLocalDaily.upsert).toHaveBeenCalledTimes(2);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("keeps the legacy upload path working when usageWindows is omitted", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T20:35:00.000Z")); // 2026-12-13 00:35 Dubai
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          totalMinutes: 12,
          appUsage: [{ packageId: "com.example.legacy", minutes: 12 }],
        },
      });
      expect(res.statusCode).toBe(202);
      expect(prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
        arg.create.day.toISOString().slice(0, 10),
        arg.create.app,
        arg.create.telemetryMinutes,
      ])).toEqual([
        ["2026-12-13", DEVICE_TOTAL_APP, 12],
        ["2026-12-13", "com.example.legacy", 12],
      ]);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("returns retryable 503 when dated-window DB persistence fails before commit, and counts once when the exact sealed payload is retried after recovery (Codex #1837)", async () => {
    const stored = wireInMemoryWindowStore();
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T10:15:00.000Z"));
    try {
      const sealedPayload = {
        childLocalDate: "2026-12-12",
        totalMinutes: 15,
        appUsage: [{ packageId: "com.example.study", minutes: 15 }],
        usageWindows: [
          {
            windowId: "android:1765533600000-1765534500000",
            startedAt: "2026-12-12T10:00:00.000Z",
            endedAt: "2026-12-12T10:15:00.000Z",
            childLocalDate: "2026-12-12",
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.study", minutes: 15 }],
          },
        ],
      };

      // Synthetic DB failure inside the dated-window transaction before commit.
      prismaMock.$transaction.mockRejectedValueOnce(new Error("simulated postgres transient outage"));
      const failed = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: sealedPayload,
      });
      // Mutant: swallowing the error and returning 202 causes Android to clear its sealed batch and lose 15m.
      expect(failed.statusCode).toBe(503);
      expect(stored).toHaveLength(0);
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();

      // Store recovers; Android replays the exact same sealed payload -> 202 and adds 15m ONCE.
      const recovered = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: sealedPayload,
      });
      expect(recovered.statusCode).toBe(202);
      expect(stored).toHaveLength(1);
      expect(prismaMock.appUsageLocalDaily.upsert).toHaveBeenCalledTimes(2);

      // A further replay after recovery adds 0 minutes.
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      const duplicate = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: sealedPayload,
      });
      expect(duplicate.statusCode).toBe(202);
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();

      // Legacy path (without usageWindows) stays best-effort and still returns 202 on rollup error.
      prismaMock.$transaction.mockRejectedValueOnce(new Error("simulated legacy rollup error"));
      const legacy = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: { totalMinutes: 5, appUsage: [{ packageId: "com.example.legacy", minutes: 5 }] },
      });
      expect(legacy.statusCode).toBe(202);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("rejects out-of-bounds usageWindows (>14 windows, reversed bounds, future, stale, invalid calendar date)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-12T12:00:00.000Z"));
    try {
      const makeWin = (i: number) => ({
        windowId: `w-${i}`,
        startedAt: "2026-12-12T10:00:00.000Z",
        endedAt: "2026-12-12T10:05:00.000Z",
        childLocalDate: "2026-12-12",
        totalMinutes: 5,
        appUsage: [],
      });
      // >14 windows
      const r15 = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: { usageWindows: Array.from({ length: 15 }, (_, i) => makeWin(i)) },
      });
      expect(r15.statusCode).toBe(400);

      // Reversed timestamps
      const rRev = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [{
            ...makeWin(1),
            startedAt: "2026-12-12T11:00:00.000Z",
            endedAt: "2026-12-12T10:00:00.000Z",
          }],
        },
      });
      expect(rRev.statusCode).toBe(400);

      // Future > 15m
      const rFut = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [{
            ...makeWin(2),
            startedAt: "2026-12-12T12:10:00.000Z",
            endedAt: "2026-12-12T12:30:00.000Z",
          }],
        },
      });
      expect(rFut.statusCode).toBe(400);

      // Older than 30 days
      const rOld = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [{
            ...makeWin(3),
            startedAt: "2026-11-01T10:00:00.000Z",
            endedAt: "2026-11-01T10:05:00.000Z",
            childLocalDate: "2026-11-01",
          }],
        },
      });
      expect(rOld.statusCode).toBe(400);

      // Impossible calendar date
      const rBadDate = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: {
          usageWindows: [{ ...makeWin(4), childLocalDate: "2026-02-31" }],
        },
      });
      expect(rBadDate.statusCode).toBe(400);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("prunes UsageTelemetryWindow under RETENTION_DAYS and erases it in eraseChildData", async () => {
    expect(CHILD_SCOPED_DELETE_ORDER).toContain("usageTelemetryWindow");

    for (const m of [
      "activityEvent", "webVisit", "socialEvent", "locationPing",
      "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert",
    ] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 1 });
    }
    const now = new Date("2026-12-13T02:00:00.000Z");
    const out = await applyRetention(now, { RETENTION_DAYS: "90", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);
    const rawCutoff = new Date(now.getTime() - 90 * 86_400_000);
    expect(prismaMock.usageTelemetryWindow.deleteMany).toHaveBeenCalledWith({
      where: { createdAt: { lt: rawCutoff } },
    });
    expect(out.usageTelemetryWindows).toBe(1);

    // GDPR erasure includes usageTelemetryWindow.
    prismaMock.device.findMany.mockResolvedValue([]);
    for (const model of CHILD_SCOPED_DELETE_ORDER) {
      if (model === "child") prismaMock.child.delete.mockResolvedValue({ id: "child-1" });
      else prismaMock[model].deleteMany.mockResolvedValue({ count: 1 });
    }
    const erased = await eraseChildData("child-1", 60);
    expect(prismaMock.usageTelemetryWindow.deleteMany).toHaveBeenCalledWith({ where: { childId: "child-1" } });
    expect(erased.rows.usageTelemetryWindow).toBe(1);
  });

  describe("ADR-0061 cutover edge cases (Claude ruling 7666042652 / Codex 7665066068)", () => {
    it("(a) Los Angeles pre-cutover window Dec 13 01:00–01:15 UTC lands in archive Dec 13 UTC only (never Dec 12 and never AppUsageLocalDaily)", async () => {
      wireInMemoryWindowStore();
      // Family in America/Los_Angeles (UTC-8), usageLocalStartDay = 2026-12-13 -> cutoverAt = 2026-12-13T08:00:00.000Z.
      prismaMock.child.findUnique.mockResolvedValue({
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      });
      const app = await buildApp(deviceRoutes, "/v1/devices");
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(new Date("2026-12-13T09:00:00.000Z"));
      try {
        const res = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload: {
            childLocalDate: "2026-12-13",
            usageWindows: [
              {
                windowId: "android:la-pre-cutover",
                startedAt: "2026-12-13T01:00:00.000Z",
                endedAt: "2026-12-13T01:15:00.000Z",
                childLocalDate: "2026-12-12",
                totalMinutes: 15,
                appUsage: [{ packageId: "com.example.late", minutes: 15 }],
              },
            ],
          },
        });
        expect(res.statusCode).toBe(202);
        // Mutant: keying archive by family date writes 2026-12-12 instead of 2026-12-13 UTC.
        expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
        expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.minutes,
        ])).toEqual([
          ["2026-12-13", DEVICE_TOTAL_APP, 15],
          ["2026-12-13", "com.example.late", 15],
        ]);

        // Also verify a pre-cutover window spanning UTC midnight splits at UTC midnight (Dec 12 UTC + Dec 13 UTC).
        prismaMock.appUsageDaily.upsert.mockClear();
        const resUtcSpan = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload: {
            childLocalDate: "2026-12-12",
            usageWindows: [
              {
                windowId: "android:la-pre-cutover-utc-midnight",
                startedAt: "2026-12-12T23:30:00.000Z",
                endedAt: "2026-12-13T00:30:00.000Z",
                childLocalDate: "2026-12-12",
                totalMinutes: 60,
                appUsage: [{ packageId: "com.example.late", minutes: 60 }],
              },
            ],
          },
        });
        expect(resUtcSpan.statusCode).toBe(202);
        expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
        expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.minutes,
        ])).toEqual([
          ["2026-12-12", DEVICE_TOTAL_APP, 30],
          ["2026-12-13", DEVICE_TOTAL_APP, 30],
          ["2026-12-12", "com.example.late", 30],
          ["2026-12-13", "com.example.late", 30],
        ]);
      } finally {
        vi.useRealTimers();
        await app.close();
      }
    });

    it("(b) + (e) window spanning Los Angeles cutoverAt splits archive UTC + local family day (exact minute sum) and overlapping/exact replays add 0 minutes", async () => {
      wireInMemoryWindowStore();
      prismaMock.child.findUnique.mockResolvedValue({
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      });
      const app = await buildApp(deviceRoutes, "/v1/devices");
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(new Date("2026-12-13T09:00:00.000Z"));
      try {
        // [07:30Z, 08:30Z) spans LA cutoverAt (08:00Z): 30m before -> archive Dec 13 UTC, 30m at/after -> local Dec 13 LA.
        const payload = {
          childLocalDate: "2026-12-13",
          usageWindows: [
            {
              windowId: "android:la-span-cutover",
              startedAt: "2026-12-13T07:30:00.000Z",
              endedAt: "2026-12-13T08:30:00.000Z",
              childLocalDate: "2026-12-13",
              totalMinutes: 60,
              appUsage: [{ packageId: "com.example.span", minutes: 60 }],
            },
          ],
        };
        const first = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload,
        });
        expect(first.statusCode).toBe(202);
        expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.minutes,
        ])).toEqual([
          ["2026-12-13", DEVICE_TOTAL_APP, 30],
          ["2026-12-13", "com.example.span", 30],
        ]);
        expect(prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.telemetryMinutes,
        ])).toEqual([
          ["2026-12-13", DEVICE_TOTAL_APP, 30],
          ["2026-12-13", "com.example.span", 30],
        ]);

        // (e1) Exact windowId replay adds 0 minutes to both stores.
        prismaMock.appUsageDaily.upsert.mockClear();
        prismaMock.appUsageLocalDaily.upsert.mockClear();
        const exactReplay = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload,
        });
        expect(exactReplay.statusCode).toBe(202);
        expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
        expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();

        // (e2) Overlapping replay with a different windowId is refused as overlap and adds 0 minutes to both stores.
        const overlapBefore = getUsageWindowOverlapRejectedCount();
        const overlapReplay = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload: {
            childLocalDate: "2026-12-13",
            usageWindows: [
              {
                windowId: "android:la-span-cutover-recomputed",
                startedAt: "2026-12-13T07:30:00.000Z",
                endedAt: "2026-12-13T08:30:00.000Z",
                childLocalDate: "2026-12-13",
                totalMinutes: 60,
                appUsage: [{ packageId: "com.example.span", minutes: 60 }],
              },
            ],
          },
        });
        expect(overlapReplay.statusCode).toBe(202);
        expect(getUsageWindowOverlapRejectedCount()).toBe(overlapBefore + 1);
        expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
        expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
      } finally {
        vi.useRealTimers();
        await app.close();
      }
    });

    it("(c) east-of-UTC (Dubai, cutoverAt = Dec 12 20:00Z) mirror cases: pre-cutover -> archive Dec 12 UTC, post-cutover Dec 12 21:00Z -> local Dec 13 Dubai, spanning -> exact split", async () => {
      wireInMemoryWindowStore();
      prismaMock.child.findUnique.mockResolvedValue({
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "Asia/Dubai", timezoneSource: "parent" },
      });
      const app = await buildApp(deviceRoutes, "/v1/devices");
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(new Date("2026-12-13T01:00:00.000Z"));
      try {
        // 1. Spanning window [19:45Z, 20:15Z) (30m) across Dubai cutoverAt (20:00Z) -> 15m archive Dec 12 UTC + 15m local Dec 13 Dubai.
        const rSpan = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload: {
            childLocalDate: "2026-12-13",
            usageWindows: [
              {
                windowId: "android:dubai-span-cutover",
                startedAt: "2026-12-12T19:45:00.000Z",
                endedAt: "2026-12-12T20:15:00.000Z",
                childLocalDate: "2026-12-13",
                totalMinutes: 30,
                appUsage: [{ packageId: "com.example.dubai", minutes: 30 }],
              },
            ],
          },
        });
        expect(rSpan.statusCode).toBe(202);
        expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.minutes,
        ])).toEqual([
          ["2026-12-12", DEVICE_TOTAL_APP, 15],
          ["2026-12-12", "com.example.dubai", 15],
        ]);
        expect(prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.telemetryMinutes,
        ])).toEqual([
          ["2026-12-13", DEVICE_TOTAL_APP, 15],
          ["2026-12-13", "com.example.dubai", 15],
        ]);

        // 2. Post-cutover window still on Dec 12 UTC (21:00–21:15Z = Dec 13 01:00–01:15 Dubai) -> local Dec 13 Dubai only, 0 archive writes.
        prismaMock.appUsageDaily.upsert.mockClear();
        prismaMock.appUsageLocalDaily.upsert.mockClear();
        const rPost = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload: {
            childLocalDate: "2026-12-13",
            usageWindows: [
              {
                windowId: "android:dubai-post-cutover-utc-prev",
                startedAt: "2026-12-12T21:00:00.000Z",
                endedAt: "2026-12-12T21:15:00.000Z",
                childLocalDate: "2026-12-13",
                totalMinutes: 15,
                appUsage: [{ packageId: "com.example.dubai", minutes: 15 }],
              },
            ],
          },
        });
        expect(rPost.statusCode).toBe(202);
        expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
        expect(prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.telemetryMinutes,
        ])).toEqual([
          ["2026-12-13", DEVICE_TOTAL_APP, 15],
          ["2026-12-13", "com.example.dubai", 15],
        ]);
      } finally {
        vi.useRealTimers();
        await app.close();
      }
    });

    it("(d) post-cutover window spanning both UTC midnight and family midnight splits ONLY at family midnight", async () => {
      wireInMemoryWindowStore();
      // Dubai (UTC+4), cutoverAt = Dec 12 20:00Z.
      // Window Dec 13 19:00Z .. Dec 14 01:00Z (6h = 60m active) crosses Dubai midnight (Dec 13 20:00Z: 1h/5h -> 10m/50m)
      // AND UTC midnight (Dec 14 00:00Z: 5h/1h). Must split ONLY at Dubai midnight (10m Dec 13, 50m Dec 14).
      prismaMock.child.findUnique.mockResolvedValue({
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "Asia/Dubai", timezoneSource: "parent" },
      });
      const app = await buildApp(deviceRoutes, "/v1/devices");
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(new Date("2026-12-14T02:00:00.000Z"));
      try {
        const res = await app.inject({
          method: "POST",
          url: "/v1/devices/dev-1/telemetry",
          headers: deviceHeader(app),
          payload: {
            childLocalDate: "2026-12-14",
            usageWindows: [
              {
                windowId: "android:dubai-both-midnights",
                startedAt: "2026-12-13T19:00:00.000Z",
                endedAt: "2026-12-14T01:00:00.000Z",
                childLocalDate: "2026-12-14",
                totalMinutes: 60,
                appUsage: [{ packageId: "com.example.night", minutes: 60 }],
              },
            ],
          },
        });
        expect(res.statusCode).toBe(202);
        expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
        expect(prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => [
          arg.create.day.toISOString().slice(0, 10),
          arg.create.app,
          arg.create.telemetryMinutes,
        ])).toEqual([
          ["2026-12-13", DEVICE_TOTAL_APP, 10],
          ["2026-12-14", DEVICE_TOTAL_APP, 50],
          ["2026-12-13", "com.example.night", 10],
          ["2026-12-14", "com.example.night", 50],
        ]);
      } finally {
        vi.useRealTimers();
        await app.close();
      }
    });

    it("(f) cross-device stale null-cutover race: Device A establishes Dec 13, Device B with stale null snapshot lands late Dec 12 LA window in archive Dec 13 UTC without moving cutover back (Codex 7666172778)", async () => {
      wireInMemoryWindowStore();
      let persistedStartDay: Date | null = null;
      prismaMock.child.findUnique.mockImplementation(async () => ({
        usageLocalStartDay: persistedStartDay,
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      }));
      prismaMock.child.updateMany.mockImplementation(async (arg: {
        where?: { OR?: Array<{ usageLocalStartDay?: null | { gt?: Date } }> };
        data?: { usageLocalStartDay?: Date };
      }) => {
        const next = arg.data?.usageLocalStartDay ?? null;
        if (next && (persistedStartDay === null || persistedStartDay > next)) {
          persistedStartDay = next;
          return { count: 1 };
        }
        return { count: 0 };
      });

      // Both Device A and Device B capture the same pre-transaction null cutover snapshot.
      const snapshotA = await readFamilyUsageCalendar("child-1");
      const snapshotB = await readFamilyUsageCalendar("child-1");
      expect(snapshotA).toEqual({ timeZone: "America/Los_Angeles", startDay: null });
      expect(snapshotB).toEqual({ timeZone: "America/Los_Angeles", startDay: null });

      const now = new Date("2026-12-13T10:00:00.000Z");
      // Device A commits a post-cutover LA Dec 13 window -> establishes usageLocalStartDay = 2026-12-13.
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:dev1-dec13",
            startedAt: new Date("2026-12-13T09:00:00.000Z"),
            endedAt: new Date("2026-12-13T09:10:00.000Z"),
            childLocalDate: new Date("2026-12-13T00:00:00.000Z"),
            totalMinutes: 10,
            appUsage: [{ packageId: "com.example.a", minutes: 10 }],
          },
        ],
        now,
        snapshotA,
      );
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");

      // Now Device B runs using its stale pre-transaction snapshotB (startDay = null) with a late Dec 12 LA window (Dec 13 01:00–01:15 UTC).
      prismaMock.appUsageDaily.upsert.mockClear();
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-2",
        [
          {
            windowId: "android:dev2-late-dec12",
            startedAt: new Date("2026-12-13T01:00:00.000Z"),
            endedAt: new Date("2026-12-13T01:15:00.000Z"),
            childLocalDate: new Date("2026-12-12T00:00:00.000Z"),
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.b", minutes: 15 }],
          },
        ],
        now,
        snapshotB,
      );

      // Mutant: trusting stale snapshotB.startDay === null moves persistedStartDay back to 2026-12-12
      // and writes 15m to AppUsageLocalDaily instead of AppUsageDaily 2026-12-13 UTC.
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
      expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
        arg.create.day.toISOString().slice(0, 10),
        arg.create.app,
        arg.create.minutes,
      ])).toEqual([
        ["2026-12-13", DEVICE_TOTAL_APP, 15],
        ["2026-12-13", "com.example.b", 15],
      ]);
      // Cross-device cutover lock was acquired for child-1 before dev-2's device lock.
      expect(prismaMock.$executeRaw).toHaveBeenCalledWith(expect.anything(), "usage-cutover:child-1");
    });

    it("(g) UsageTelemetryWindow retention keeps at least 30 days even when RETENTION_DAYS < 30 (Ahmed 7666150601)", async () => {
      for (const m of [
        "activityEvent", "webVisit", "socialEvent", "locationPing",
        "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert",
      ] as const) {
        prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
      }
      const now = new Date("2026-12-13T02:00:00.000Z");
      await applyRetention(now, { RETENTION_DAYS: "7", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);
      const expectedFloorCutoff = new Date(now.getTime() - 30 * 86_400_000);
      expect(prismaMock.usageTelemetryWindow.deleteMany).toHaveBeenCalledWith({
        where: { createdAt: { lt: expectedFloorCutoff } },
      });
    });

    it("(h) mixed-writer cutover race: activity writer + legacy telemetry share usage-cutover lock with dated windows and never move established cutover back (Codex 7666278211)", async () => {
      wireInMemoryWindowStore();
      let persistedStartDay: Date | null = null;
      prismaMock.child.findUnique.mockImplementation(async () => ({
        usageLocalStartDay: persistedStartDay,
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      }));
      prismaMock.child.updateMany.mockImplementation(async (arg: {
        where?: { usageLocalStartDay?: null; OR?: Array<{ usageLocalStartDay?: null | { gt?: Date } }> };
        data?: { usageLocalStartDay?: Date };
      }) => {
        const next = arg.data?.usageLocalStartDay ?? null;
        if (!next) return { count: 0 };
        if (arg.where?.OR) {
          if (persistedStartDay === null || persistedStartDay > next) {
            persistedStartDay = next;
            return { count: 1 };
          }
          return { count: 0 };
        }
        if (persistedStartDay === null) {
          persistedStartDay = next;
          return { count: 1 };
        }
        return { count: 0 };
      });

      // Both the activity writer and a dated-window upload capture null cutover before writing.
      const actSnapshot = await readFamilyUsageCalendar("child-1");
      const datedSnapshot = await readFamilyUsageCalendar("child-1");
      expect(actSnapshot).toEqual({ timeZone: "America/Los_Angeles", startDay: null });
      expect(datedSnapshot).toEqual({ timeZone: "America/Los_Angeles", startDay: null });

      // 1. Existing activity writer establishes Dec 13 LA first (acquiring shared usage-cutover:child-1).
      prismaMock.$executeRaw.mockClear();
      await recordActivityUsage(
        "child-1",
        "dev-1",
        [
          {
            type: "app_usage",
            ts: "2026-12-13T09:00:00.000Z",
            payload: { app: "com.example.act", minutes: 5 },
          },
        ],
        { calendar: actSnapshot, at: new Date("2026-12-13T09:05:00.000Z") },
      );
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");
      expect(prismaMock.$executeRaw).toHaveBeenCalledWith(expect.anything(), "usage-cutover:child-1");

      // 2. Dated-window batch resumes with its stale null snapshot and a late Dec 12 LA window (Dec 13 01:00–01:15 UTC).
      prismaMock.appUsageDaily.upsert.mockClear();
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-2",
        [
          {
            windowId: "android:mixed-late-dec12",
            startedAt: new Date("2026-12-13T01:00:00.000Z"),
            endedAt: new Date("2026-12-13T01:15:00.000Z"),
            childLocalDate: new Date("2026-12-12T00:00:00.000Z"),
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.late", minutes: 15 }],
          },
        ],
        new Date("2026-12-13T09:10:00.000Z"),
        datedSnapshot,
      );
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
      expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
        arg.create.day.toISOString().slice(0, 10),
        arg.create.app,
        arg.create.minutes,
      ])).toEqual([
        ["2026-12-13", DEVICE_TOTAL_APP, 15],
        ["2026-12-13", "com.example.late", 15],
      ]);

      // 3. Legacy telemetry writer with stale null snapshot also acquires usage-cutover:child-1 and adopts Dec 13.
      prismaMock.$executeRaw.mockClear();
      prismaMock.appUsageDaily.upsert.mockClear();
      prismaMock.appUsageLocalDaily.upsert.mockClear();
      await recordUsageTelemetry(
        "child-1",
        "dev-3",
        8,
        [{ packageId: "com.example.legacy", minutes: 8 }],
        new Date("2026-12-13T02:00:00.000Z"), // Dec 12 LA (< Dec 13 established cutover)
        datedSnapshot,
      );
      expect(prismaMock.$executeRaw).toHaveBeenCalledWith(expect.anything(), "usage-cutover:child-1");
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");
      expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
      expect(prismaMock.appUsageDaily.upsert.mock.calls.map(([arg]) => [
        arg.create.day.toISOString().slice(0, 10),
        arg.create.app,
        arg.create.minutes,
      ])).toEqual([
        ["2026-12-13", DEVICE_TOTAL_APP, 8],
        ["2026-12-13", "com.example.legacy", 8],
      ]);
    });

    it("(i) partial UTC archive day is preserved durably and never counted into the local day with the same date label (Claude ruling 7666708536 / #1842)", async () => {
      wireInMemoryWindowStore();
      const archiveRows: Array<{ childId: string; deviceId: string; day: Date; app: string; minutes: number }> = [];
      const localRows: Array<{
        childId: string;
        deviceId: string;
        day: Date;
        app: string;
        telemetryMinutes: number;
        activityMinutes: number;
      }> = [];

      prismaMock.appUsageDaily.upsert.mockImplementation(async (arg: {
        create: { childId: string; deviceId: string; day: Date; app: string; minutes: number };
        update: { minutes: { increment: number } };
      }) => {
        const hit = archiveRows.find(
          (r) =>
            r.childId === arg.create.childId &&
            r.deviceId === arg.create.deviceId &&
            r.day.getTime() === arg.create.day.getTime() &&
            r.app === arg.create.app,
        );
        if (hit) hit.minutes += arg.update.minutes.increment;
        else archiveRows.push({ ...arg.create });
        return {};
      });
      prismaMock.appUsageLocalDaily.upsert.mockImplementation(async (arg: {
        create: {
          childId: string;
          deviceId: string;
          day: Date;
          app: string;
          telemetryMinutes?: number;
          activityMinutes?: number;
        };
        update: {
          telemetryMinutes?: { increment: number };
          activityMinutes?: { increment: number };
        };
      }) => {
        const hit = localRows.find(
          (r) =>
            r.childId === arg.create.childId &&
            r.deviceId === arg.create.deviceId &&
            r.day.getTime() === arg.create.day.getTime() &&
            r.app === arg.create.app,
        );
        if (hit) {
          hit.telemetryMinutes += arg.update.telemetryMinutes?.increment ?? 0;
          hit.activityMinutes += arg.update.activityMinutes?.increment ?? 0;
        } else {
          localRows.push({
            childId: arg.create.childId,
            deviceId: arg.create.deviceId,
            day: arg.create.day,
            app: arg.create.app,
            telemetryMinutes: arg.create.telemetryMinutes ?? 0,
            activityMinutes: arg.create.activityMinutes ?? 0,
          });
        }
        return {};
      });

      prismaMock.appUsageDaily.findMany.mockImplementation(async (arg: {
        where: { childId: string; day?: { gte?: Date; lt?: Date; lte?: Date } };
      }) =>
        archiveRows.filter((r) => {
          if (r.childId !== arg.where.childId) return false;
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lt && !(r.day < d.lt)) return false;
          if (d?.lte && !(r.day <= d.lte)) return false;
          return true;
        }),
      );
      prismaMock.appUsageLocalDaily.findMany.mockImplementation(async (arg: {
        where: { childId: string; day?: { gte?: Date; lte?: Date } };
      }) =>
        localRows.filter((r) => {
          if (r.childId !== arg.where.childId) return false;
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lte && r.day > d.lte) return false;
          return true;
        }),
      );

      // LA family with established cutover 2026-12-13 (08:00:00Z).
      const calendar = { timeZone: "America/Los_Angeles", startDay: new Date("2026-12-13T00:00:00.000Z") };
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:la-cutover-archive-tail",
            startedAt: new Date("2026-12-13T07:30:00.000Z"), // 23:30 Dec 12 LA (pre-cutover, Dec 13 UTC)
            endedAt: new Date("2026-12-13T08:30:00.000Z"), // 00:30 Dec 13 LA (post-cutover)
            childLocalDate: new Date("2026-12-13T00:00:00.000Z"),
            totalMinutes: 60,
            appUsage: [{ packageId: "com.example.cross", minutes: 60 }],
          },
        ],
        new Date("2026-12-13T09:00:00.000Z"),
        calendar,
      );

      // 1. Partial pre-cutover UTC day (Dec 13 00:00–08:00 UTC) is preserved durably in AppUsageDaily.
      expect(archiveRows.map((r) => [r.day.toISOString().slice(0, 10), r.app, r.minutes])).toEqual([
        ["2026-12-13", DEVICE_TOTAL_APP, 30],
        ["2026-12-13", "com.example.cross", 30],
      ]);

      // 2. usageSeries keeps the public days[] shape unchanged and NEVER counts the Dec 13 UTC archive row
      //    into the local Dec 13 day (follow-up #1842 exposes the archive tail separately).
      // Mutant: changing `lt: localFrom` to `lte: localFrom` in `usageSeries` double-counts the Dec 13 UTC
      // archive row into local 2026-12-13 (minutes becomes 60 instead of 30).
      const series = await usageSeries("child-1", 3, new Date("2026-12-13T18:00:00.000Z"), calendar);
      const dec13 = series.find((d) => d.day === "2026-12-13");
      expect(dec13).toEqual({
        day: "2026-12-13",
        minutes: 30,
        apps: [{ app: "com.example.cross", minutes: 30 }],
      });
    });

    it("(j) timezone edit AFTER cutover keeps the stored UTC cutover instant immutable (Claude ruling 7667329465 / Codex 7667319069: 30 archive / 10 local)", async () => {
      wireInMemoryWindowStore();
      let persistedStartDay: Date | null = null;
      let persistedCutoverAt: Date | null = null;
      let familyTimeZone = "America/Los_Angeles";
      const archiveRows: Array<{ day: string; app: string; minutes: number }> = [];
      const localRows: Array<{ day: string; app: string; minutes: number }> = [];

      prismaMock.child.findUnique.mockImplementation(async () => ({
        usageLocalStartDay: persistedStartDay,
        usageCutoverAt: persistedCutoverAt,
        family: { timezone: familyTimeZone, timezoneSource: "parent" },
      }));
      prismaMock.child.updateMany.mockImplementation(async (arg: {
        where?: { usageLocalStartDay?: null; usageCutoverAt?: null };
        data?: { usageLocalStartDay?: Date; usageCutoverAt?: Date };
      }) => {
        if (persistedStartDay === null && arg.data?.usageLocalStartDay) {
          persistedStartDay = arg.data.usageLocalStartDay;
          if (arg.data.usageCutoverAt) persistedCutoverAt = arg.data.usageCutoverAt;
          return { count: 1 };
        }
        return { count: 0 };
      });
      prismaMock.appUsageDaily.upsert.mockImplementation(async (arg: {
        create: { day: Date; app: string; minutes: number };
        update: { minutes: { increment: number } };
      }) => {
        const d = arg.create.day.toISOString().slice(0, 10);
        const hit = archiveRows.find((r) => r.day === d && r.app === arg.create.app);
        if (hit) hit.minutes += arg.update.minutes.increment;
        else archiveRows.push({ day: d, app: arg.create.app, minutes: arg.create.minutes });
        return {};
      });
      prismaMock.appUsageLocalDaily.upsert.mockImplementation(async (arg: {
        create: { day: Date; app: string; telemetryMinutes?: number };
        update: { telemetryMinutes?: { increment: number } };
      }) => {
        const d = arg.create.day.toISOString().slice(0, 10);
        const mins = arg.create.telemetryMinutes ?? 0;
        const hit = localRows.find((r) => r.day === d && r.app === arg.create.app);
        if (hit) hit.minutes += arg.update.telemetryMinutes?.increment ?? 0;
        else localRows.push({ day: d, app: arg.create.app, minutes: mins });
        return {};
      });

      // 1. First local window in America/Los_Angeles (09:00–09:10Z = 01:00–01:10 Dec 13 LA)
      //    establishes usageLocalStartDay = 2026-12-13 and usageCutoverAt = 2026-12-13T08:00:00Z.
      const calBeforeEdit = await readFamilyUsageCalendar("child-1");
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:la-first-local",
            startedAt: new Date("2026-12-13T09:00:00.000Z"),
            endedAt: new Date("2026-12-13T09:10:00.000Z"),
            childLocalDate: new Date("2026-12-13T00:00:00.000Z"),
            totalMinutes: 10,
            appUsage: [{ packageId: "com.example.local", minutes: 10 }],
          },
        ],
        new Date("2026-12-13T09:15:00.000Z"),
        calBeforeEdit,
      );
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");
      expect(persistedCutoverAt?.toISOString()).toBe("2026-12-13T08:00:00.000Z");

      // 2. Late pre-cutover window (01:00–01:15Z, 15m) archives to Dec 13 UTC.
      const calLa = await readFamilyUsageCalendar("child-1");
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:la-late-1",
            startedAt: new Date("2026-12-13T01:00:00.000Z"),
            endedAt: new Date("2026-12-13T01:15:00.000Z"),
            childLocalDate: new Date("2026-12-12T00:00:00.000Z"),
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.pre1", minutes: 15 }],
          },
        ],
        new Date("2026-12-13T09:20:00.000Z"),
        calLa,
      );

      // 3. Owner edits family timezone from America/Los_Angeles to Asia/Dubai.
      familyTimeZone = "Asia/Dubai";
      const calAfterEdit = await readFamilyUsageCalendar("child-1");

      // 4. Another late pre-cutover window (02:00–02:15Z, 15m) arrives AFTER the timezone edit.
      //    It still predates the immutable 08:00Z cutover -> MUST archive to Dec 13 UTC (30 archive / 10 local).
      // Mutant: recomputing cutover from usageLocalStartDay + Asia/Dubai shifts cutover to Dec 12 20:00Z,
      // misrouting 02:00Z into local (archive 15 / local 25).
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:la-late-2-after-tz-edit",
            startedAt: new Date("2026-12-13T02:00:00.000Z"),
            endedAt: new Date("2026-12-13T02:15:00.000Z"),
            childLocalDate: new Date("2026-12-12T00:00:00.000Z"),
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.pre2", minutes: 15 }],
          },
        ],
        new Date("2026-12-13T09:30:00.000Z"),
        calAfterEdit,
      );

      expect(archiveRows.find((r) => r.day === "2026-12-13" && r.app === DEVICE_TOTAL_APP)?.minutes).toBe(30);
      expect(localRows.find((r) => r.day === "2026-12-13" && r.app === DEVICE_TOTAL_APP)?.minutes).toBe(10);

      // 5. A new post-cutover window (21:00–21:05Z = 01:00 Dec 14 Dubai) is dated in the NEW zone (Dec 14).
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:dubai-post-edit",
            startedAt: new Date("2026-12-13T21:00:00.000Z"),
            endedAt: new Date("2026-12-13T21:05:00.000Z"),
            childLocalDate: new Date("2026-12-14T00:00:00.000Z"),
            totalMinutes: 5,
            appUsage: [{ packageId: "com.example.dxb", minutes: 5 }],
          },
        ],
        new Date("2026-12-13T21:10:00.000Z"),
        calAfterEdit,
      );
      expect(localRows.find((r) => r.day === "2026-12-14" && r.app === DEVICE_TOTAL_APP)?.minutes).toBe(5);
    });

    it("(k) timezone edit BEFORE any local window establishes the cutover with the new zone (Claude ruling 7667329465)", async () => {
      wireInMemoryWindowStore();
      let persistedStartDay: Date | null = null;
      let persistedCutoverAt: Date | null = null;
      let familyTimeZone = "America/Los_Angeles";

      prismaMock.child.findUnique.mockImplementation(async () => ({
        usageLocalStartDay: persistedStartDay,
        usageCutoverAt: persistedCutoverAt,
        family: { timezone: familyTimeZone, timezoneSource: "parent" },
      }));
      prismaMock.child.updateMany.mockImplementation(async (arg: {
        data?: { usageLocalStartDay?: Date; usageCutoverAt?: Date };
      }) => {
        if (persistedStartDay === null && arg.data?.usageLocalStartDay) {
          persistedStartDay = arg.data.usageLocalStartDay;
          if (arg.data.usageCutoverAt) persistedCutoverAt = arg.data.usageCutoverAt;
          return { count: 1 };
        }
        return { count: 0 };
      });

      // Owner changes timezone to Asia/Dubai BEFORE any local window has ever arrived.
      familyTimeZone = "Asia/Dubai";
      const cal = await readFamilyUsageCalendar("child-1");
      expect(cal).toEqual({ timeZone: "Asia/Dubai", startDay: null });

      // First window at 2026-12-13T21:00Z (01:00 Dec 14 Dubai) establishes cutover in Asia/Dubai.
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:first-after-pre-cutover-tz-edit",
            startedAt: new Date("2026-12-13T21:00:00.000Z"),
            endedAt: new Date("2026-12-13T21:10:00.000Z"),
            childLocalDate: new Date("2026-12-14T00:00:00.000Z"),
            totalMinutes: 10,
            appUsage: [{ packageId: "com.example.first", minutes: 10 }],
          },
        ],
        new Date("2026-12-13T21:15:00.000Z"),
        cal,
      );
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-14");
      expect(persistedCutoverAt?.toISOString()).toBe("2026-12-13T20:00:00.000Z");
    });

    it("(l1 / test e) inverse timezone edit (Dubai -> LA): usageSeries drops usageLocalStartDay lower bound and returns local Dec 12 (15) + Dec 13 (10) = 25 (Codex 7667863195 / Claude 7667873403)", async () => {
      wireInMemoryWindowStore();
      let persistedStartDay: Date | null = null;
      let persistedCutoverAt: Date | null = null;
      let familyTimeZone = "Asia/Dubai";
      const archiveRows: Array<{ day: Date; app: string; minutes: number }> = [];
      const localRows: Array<{ day: Date; app: string; telemetryMinutes: number; activityMinutes: number }> = [];

      prismaMock.child.findUnique.mockImplementation(async () => ({
        usageLocalStartDay: persistedStartDay,
        usageCutoverAt: persistedCutoverAt,
        family: { timezone: familyTimeZone, timezoneSource: "parent" },
      }));
      prismaMock.child.updateMany.mockImplementation(async (arg: {
        data?: { usageLocalStartDay?: Date; usageCutoverAt?: Date };
      }) => {
        if (persistedStartDay === null && arg.data?.usageLocalStartDay) {
          persistedStartDay = arg.data.usageLocalStartDay;
          if (arg.data.usageCutoverAt) persistedCutoverAt = arg.data.usageCutoverAt;
          return { count: 1 };
        }
        return { count: 0 };
      });
      prismaMock.appUsageDaily.upsert.mockImplementation(async (arg: {
        create: { day: Date; app: string; minutes: number };
      }) => {
        const existing = archiveRows.find(
          (r) => r.day.getTime() === arg.create.day.getTime() && r.app === arg.create.app,
        );
        if (existing) existing.minutes += arg.create.minutes;
        else archiveRows.push({ day: arg.create.day, app: arg.create.app, minutes: arg.create.minutes });
        return {};
      });
      prismaMock.appUsageLocalDaily.upsert.mockImplementation(async (arg: {
        create: { day: Date; app: string; telemetryMinutes?: number; activityMinutes?: number };
      }) => {
        const tm = arg.create.telemetryMinutes ?? 0;
        const am = arg.create.activityMinutes ?? 0;
        const existing = localRows.find(
          (r) => r.day.getTime() === arg.create.day.getTime() && r.app === arg.create.app,
        );
        if (existing) {
          existing.telemetryMinutes += tm;
          existing.activityMinutes += am;
        } else {
          localRows.push({ day: arg.create.day, app: arg.create.app, telemetryMinutes: tm, activityMinutes: am });
        }
        return {};
      });
      prismaMock.appUsageDaily.findMany.mockImplementation(async (arg: {
        where: { day?: { gte?: Date; lt?: Date; lte?: Date } };
      }) =>
        archiveRows.filter((r) => {
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lt && !(r.day < d.lt)) return false;
          if (d?.lte && !(r.day <= d.lte)) return false;
          return true;
        }),
      );
      prismaMock.appUsageLocalDaily.findMany.mockImplementation(async (arg: {
        where: { day?: { gte?: Date; lte?: Date } };
      }) =>
        localRows.filter((r) => {
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lte && r.day > d.lte) return false;
          return true;
        }),
      );

      // 1. Establish local Dec 13 in Asia/Dubai -> usageCutoverAt fixed at 2026-12-12T20:00:00.000Z.
      const calDubai = await readFamilyUsageCalendar("child-1");
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:dubai-dec13-initial",
            startedAt: new Date("2026-12-12T20:10:00.000Z"), // 00:10 Dec 13 Dubai
            endedAt: new Date("2026-12-12T20:20:00.000Z"),
            childLocalDate: new Date("2026-12-13T00:00:00.000Z"),
            totalMinutes: 10,
            appUsage: [{ packageId: "com.example.dubai", minutes: 10 }],
          },
        ],
        new Date("2026-12-12T20:25:00.000Z"),
        calDubai,
      );
      expect(persistedStartDay?.toISOString().slice(0, 10)).toBe("2026-12-13");
      expect(persistedCutoverAt?.toISOString()).toBe("2026-12-12T20:00:00.000Z");

      // 2. Owner switches family timezone from Asia/Dubai to America/Los_Angeles.
      familyTimeZone = "America/Los_Angeles";
      const calAfterEdit = await readFamilyUsageCalendar("child-1");
      expect(calAfterEdit?.cutoverAt?.toISOString()).toBe("2026-12-12T20:00:00.000Z");

      // 3. Post-cutover window at 2026-12-12T21:00Z..21:15Z (13:00..13:15 Dec 12 LA) stores 15m on local Dec 12.
      await recordUsageTelemetryWindows(
        "child-1",
        "dev-1",
        [
          {
            windowId: "android:la-dec12-post-cutover",
            startedAt: new Date("2026-12-12T21:00:00.000Z"),
            endedAt: new Date("2026-12-12T21:15:00.000Z"),
            childLocalDate: new Date("2026-12-12T00:00:00.000Z"),
            totalMinutes: 15,
            appUsage: [{ packageId: "com.example.la", minutes: 15 }],
          },
        ],
        new Date("2026-12-12T21:20:00.000Z"),
        calAfterEdit,
      );
      expect(persistedCutoverAt?.toISOString()).toBe("2026-12-12T20:00:00.000Z");

      // Mutant: keeping `localFrom > from ? localFrom : from` in `usageSeriesReport` hides local Dec 12
      // and returns total 10 instead of 25.
      const report = await usageSeriesReport(
        "child-1",
        3,
        new Date("2026-12-13T18:00:00.000Z"), // 10:00 Dec 13 LA -> window [Dec 11, Dec 12, Dec 13]
        calAfterEdit,
      );
      expect(report.series.map(({ day, minutes }) => [day, minutes])).toEqual([
        ["2026-12-11", 0],
        ["2026-12-12", 15],
        ["2026-12-13", 10],
      ]);
      expect(report.archiveOverlaps).toEqual([]);
      expect(report.archiveTail).toBeNull();
      expect(report.totalMinutes).toBe(25);
    });

    it("(l2) Kiritimati -> UTC-12 full-day overlap (Codex 7668016035 / Claude Option A 7668189904): series stays 1-per-date (15, 25, 10), archiveOverlaps holds [Dec 11: 20], totalMinutes = 70", async () => {
      wireInMemoryWindowStore();
      const archiveRows: Array<{ day: Date; app: string; minutes: number }> = [
        // Full pre-cutover UTC day Dec 11 = 20m
        { day: new Date("2026-12-11T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 20 },
        { day: new Date("2026-12-11T00:00:00.000Z"), app: "com.archive.dec11", minutes: 20 },
        // Partial cutover UTC day Dec 12 (00:00Z..10:00Z before Kiritimati Dec 13 midnight) = 25m
        { day: new Date("2026-12-12T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 25 },
        { day: new Date("2026-12-12T00:00:00.000Z"), app: "com.archive.dec12", minutes: 25 },
      ];
      const localRows: Array<{ day: Date; app: string; telemetryMinutes: number; activityMinutes: number }> = [
        // Post-cutover report after switching to Etc/GMT+12 (UTC-12): local Dec 11 = 15m
        { day: new Date("2026-12-11T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 15, activityMinutes: 0 },
        { day: new Date("2026-12-11T00:00:00.000Z"), app: "com.local.utcminus12", telemetryMinutes: 15, activityMinutes: 0 },
        // Earlier Kiritimati post-cutover report: local Dec 13 = 10m
        { day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 10, activityMinutes: 0 },
        { day: new Date("2026-12-13T00:00:00.000Z"), app: "com.local.kiritimati", telemetryMinutes: 10, activityMinutes: 0 },
      ];
      prismaMock.appUsageDaily.findMany.mockImplementation(async (arg: {
        where: { day?: { gte?: Date; lt?: Date; lte?: Date } };
      }) =>
        archiveRows.filter((r) => {
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lt && !(r.day < d.lt)) return false;
          if (d?.lte && !(r.day <= d.lte)) return false;
          return true;
        }),
      );
      prismaMock.appUsageLocalDaily.findMany.mockImplementation(async (arg: {
        where: { day?: { gte?: Date; lte?: Date } };
      }) =>
        localRows.filter((r) => {
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lte && r.day > d.lte) return false;
          return true;
        }),
      );

      // Kiritimati cutover (2026-12-12T10:00Z = Dec 13 00:00 UTC+14), later switched to Etc/GMT+12 (UTC-12).
      const cal = {
        timeZone: "Etc/GMT+12",
        startDay: new Date("2026-12-13T00:00:00.000Z"),
        cutoverAt: new Date("2026-12-12T10:00:00.000Z"),
      };
      // Mutant: omitting archiveOverlaps or dropping local Dec 11 returns totalMinutes 50 or 55 instead of 70;
      // emitting two Dec 11 entries inside series[] breaks the 1-entry-per-date invariant for older Parent builds.
      const report = await usageSeriesReport("child-1", 3, new Date("2026-12-14T02:00:00.000Z"), cal);
      expect(report.series.map(({ day, minutes }) => [day, minutes])).toEqual([
        ["2026-12-11", 15],
        ["2026-12-12", 25],
        ["2026-12-13", 10],
      ]);
      expect(new Set(report.series.map((d) => d.day)).size).toBe(report.series.length);
      expect(report.archiveOverlaps).toEqual([{ day: "2026-12-11", minutes: 20 }]);
      expect(report.archiveTail).toEqual({
        utcDate: "2026-12-12",
        minutes: 25,
        apps: [{ app: "com.archive.dec12", minutes: 25 }],
        basis: "utc",
        includedInSeries: true,
      });
      expect(report.totalMinutes).toBe(70);
    });

    it("(l3) Dubai -> LA with pre-cutover Dec 12 UTC archive tail: local Dec 12 takes series slot, archiveTail marks includedInSeries: false, archiveOverlaps stays empty, totalMinutes = 50", async () => {
      wireInMemoryWindowStore();
      const archiveRows: Array<{ day: Date; app: string; minutes: number }> = [
        { day: new Date("2026-12-12T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 25 },
        { day: new Date("2026-12-12T00:00:00.000Z"), app: "com.youtube", minutes: 25 },
      ];
      const localRows: Array<{ day: Date; app: string; telemetryMinutes: number; activityMinutes: number }> = [
        { day: new Date("2026-12-12T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 15, activityMinutes: 0 },
        { day: new Date("2026-12-12T00:00:00.000Z"), app: "com.example.la", telemetryMinutes: 15, activityMinutes: 0 },
        { day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 10, activityMinutes: 0 },
        { day: new Date("2026-12-13T00:00:00.000Z"), app: "com.example.dubai", telemetryMinutes: 10, activityMinutes: 0 },
      ];
      prismaMock.appUsageDaily.findMany.mockImplementation(async (arg: {
        where: { day?: { gte?: Date; lt?: Date; lte?: Date } };
      }) =>
        archiveRows.filter((r) => {
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lt && !(r.day < d.lt)) return false;
          if (d?.lte && !(r.day <= d.lte)) return false;
          return true;
        }),
      );
      prismaMock.appUsageLocalDaily.findMany.mockImplementation(async (arg: {
        where: { day?: { gte?: Date; lte?: Date } };
      }) =>
        localRows.filter((r) => {
          const d = arg.where.day;
          if (d?.gte && r.day < d.gte) return false;
          if (d?.lte && r.day > d.lte) return false;
          return true;
        }),
      );

      const cal = {
        timeZone: "America/Los_Angeles",
        startDay: new Date("2026-12-13T00:00:00.000Z"),
        cutoverAt: new Date("2026-12-12T20:00:00.000Z"),
      };
      // Mutant: setting includedInSeries: true when local Dec 12 took the slot drops 25m from totalMinutes (25 instead of 50);
      // putting the partial tail into archiveOverlaps as well double-counts it (total 75 instead of 50).
      const report = await usageSeriesReport("child-1", 3, new Date("2026-12-13T18:00:00.000Z"), cal);
      expect(report.series.map(({ day, minutes }) => [day, minutes])).toEqual([
        ["2026-12-11", 0],
        ["2026-12-12", 15],
        ["2026-12-13", 10],
      ]);
      expect(report.archiveTail).toEqual({
        utcDate: "2026-12-12",
        minutes: 25,
        apps: [{ app: "com.youtube", minutes: 25 }],
        basis: "utc",
        includedInSeries: false,
      });
      expect(report.archiveOverlaps).toEqual([]);
      expect(report.totalMinutes).toBe(50);
    });
  });
});
