import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } };

/**
 * #1853: POST /v1/devices/:id/activity must refuse (not clamp) `app_usage` rows older than
 * ACTIVITY_MAX_AGE_MS (7 days), returning a counted, content-free refusal reason so no client
 * can shift old usage minutes onto the bound's day. URL/call/SMS events keep their existing
 * #260 handling; in-bound `app_usage` rows still land on their own day.
 *
 * Mutants:
 * - Clamp stale `app_usage` ts to `now - 7d` instead of refusing -> Nov 29 + Nov 30 rows add 27m to Dec 7.
 * - Refuse stale `url` events alongside `app_usage` -> breaks #260 URL handling assertion.
 * - Include app/package name in refusal payload -> breaks content-free response assertion.
 * - Skip stale check in legacy non-calendar branch -> stale `app_usage` lands in AppUsageDaily.
 * - Broadcast refused stale `app_usage` as `live_activity` -> stale row overwrites parent live chip.
 */
describe("POST /v1/devices/:id/activity refuses stale app_usage rows (#1853)", () => {
  const originalSiteNames = process.env.SITE_NAMES_ENABLED;

  beforeEach(() => {
    resetPrismaMock();
    vi.useFakeTimers({ toFake: ["Date"] });
    // 2026-12-14 00:02:00 Asia/Dubai == 2026-12-13 20:02:00Z (Codex #1838 replay instant).
    vi.setSystemTime(new Date("2026-12-13T20:02:00.000Z"));
    process.env.SITE_NAMES_ENABLED = "true";
  });

  afterEach(() => {
    vi.useRealTimers();
    if (originalSiteNames === undefined) delete process.env.SITE_NAMES_ENABLED;
    else process.env.SITE_NAMES_ENABLED = originalSiteNames;
  });

  function mockDubaiCalendar() {
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      usageLocalStartDay: new Date("2026-11-29T00:00:00.000Z"),
      usageCutoverAt: new Date("2026-11-28T20:00:00.000Z"),
      family: { timezone: "Asia/Dubai", timezoneSource: "explicit" },
    });
  }

  it("refuses Nov 29 and Nov 30 app_usage rows older than 7 days with zero writes to Dec 7 or any day", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    mockDubaiCalendar();

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [
          { ts: "2026-11-29T06:00:00.000Z", type: "app_usage", payload: { app: "code", minutes: 14 } },
          { ts: "2026-11-30T06:00:00.000Z", type: "app_usage", payload: { app: "code", minutes: 13 } },
        ],
      },
    });

    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({
      accepted: 0,
      refused: 2,
      refusedReasons: { stale_app_usage_timestamp: 2 },
    });
    // Content-free response: no app names or timestamps leak into the refusal body.
    expect(res.body).not.toContain("code");
    expect(res.body).not.toContain("2026-11-29");
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
    expect(prismaMock.appUsageLocalDaily.upsert).not.toHaveBeenCalled();
    expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
    const redis = getRedis() as unknown as MockRedis;
    expect(redis.publish).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses stale app_usage rows in the legacy non-calendar path too (zero AppUsageDaily writes)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue(null);

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [
          { ts: "2026-11-29T06:00:00.000Z", type: "app_usage", payload: { app: "roblox", minutes: 20 } },
        ],
      },
    });

    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({
      accepted: 0,
      refused: 1,
      refusedReasons: { stale_app_usage_timestamp: 1 },
    });
    expect(res.body).not.toContain("roblox");
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
    expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
    await app.close();
  });

  it("still lands in-bound app_usage rows on their own local calendar days (Dec 13 = 3m, Dec 14 = 2m)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    mockDubaiCalendar();

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [
          { ts: "2026-12-13T19:57:00.000Z", type: "app_usage", payload: { app: "minecraft", minutes: 3 } },
          { ts: "2026-12-13T20:00:00.000Z", type: "app_usage", payload: { app: "minecraft", minutes: 2 } },
        ],
      },
    });

    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({ accepted: 2 });
    expect(prismaMock.activityEvent.createMany).toHaveBeenCalledTimes(1);
    const localUpserts = prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => ({
      day: (arg.create.day as Date).toISOString().slice(0, 10),
      app: arg.create.app,
      minutes: arg.create.activityMinutes,
    }));
    expect(localUpserts).toEqual([
      { day: "2026-12-13", app: "minecraft", minutes: 3 },
      { day: "2026-12-14", app: "minecraft", minutes: 2 },
    ]);
    await app.close();
  });

  it("mixed batch refuses stale app_usage while keeping in-bound app_usage and existing URL clamping", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    mockDubaiCalendar();

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [
          { ts: "2026-11-29T06:00:00.000Z", type: "app_usage", payload: { app: "code", minutes: 14 } },
          { ts: "2026-11-30T06:00:00.000Z", type: "app_usage", payload: { app: "code", minutes: 13 } },
          { ts: "2026-12-13T19:57:00.000Z", type: "app_usage", payload: { app: "minecraft", minutes: 3 } },
          { ts: "2026-12-13T20:01:00.000Z", type: "url", payload: { domain: "library.example", blocked: false } },
          { ts: "2026-11-20T10:00:00.000Z", type: "url", payload: { domain: "older.example", blocked: false } },
        ],
      },
    });

    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({
      accepted: 3,
      refused: 2,
      refusedReasons: { stale_app_usage_timestamp: 2 },
    });

    const rawRows = prismaMock.activityEvent.createMany.mock.calls[0][0].data as Array<{
      type: string;
      ts: Date;
      payload: Record<string, unknown>;
    }>;
    expect(rawRows).toHaveLength(3);
    expect(rawRows.map((r) => r.type)).toEqual(["app_usage", "url", "url"]);
    // Older URL keeps #260 clamping to 7-day floor (not refused).
    expect(rawRows[2].ts.toISOString()).toBe("2026-12-06T20:02:00.000Z");

    // Only Dec 13 minecraft=3m reached AppUsageLocalDaily — zero minutes added to Dec 7!
    const localUpserts = prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => ({
      day: (arg.create.day as Date).toISOString().slice(0, 10),
      app: arg.create.app,
      minutes: arg.create.activityMinutes,
    }));
    expect(localUpserts).toEqual([{ day: "2026-12-13", app: "minecraft", minutes: 3 }]);
    await app.close();
  });

  it("enforces exact 7-day bound: 7d-1s accepted, 7d+1s refused; omitted ts remains accepted", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    mockDubaiCalendar();

    const nowMs = new Date("2026-12-13T20:02:00.000Z").getTime();
    const sevenDaysMs = 7 * 24 * 60 * 60_000;
    const justInside = new Date(nowMs - sevenDaysMs + 1_000).toISOString();
    const justOutside = new Date(nowMs - sevenDaysMs - 1_000).toISOString();

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [
          { ts: justOutside, type: "app_usage", payload: { app: "expired", minutes: 9 } },
          { ts: justInside, type: "app_usage", payload: { app: "inside", minutes: 4 } },
          { type: "app_usage", payload: { app: "legacy", minutes: 1 } },
        ],
      },
    });

    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({
      accepted: 2,
      refused: 1,
      refusedReasons: { stale_app_usage_timestamp: 1 },
    });
    const apps = prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([arg]) => arg.create.app);
    expect(apps).toEqual(["inside", "legacy"]);
    await app.close();
  });
});
