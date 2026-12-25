import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { familyRoutes } from "../src/routes/family.js";
import { reportsRoutes } from "../src/routes/reports.js";
import { getRedis } from "../src/redis.js";
import {
  CHILD_SCOPED_DELETE_ORDER,
  DEVICE_TOTAL_APP,
  applyRetention,
  bucketEvents,
  locationRetentionDays,
  alertRetentionDays,
  recordActivityUsage,
  rollupDay,
  screenTimeTodayFromDb,
  usageSeries,
  utcDay,
} from "../src/lib/usageModel.js";
import { runUsageRollupDue, rollupHourUtc } from "../src/jobs/usageRollup.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DAY = new Date("2026-10-15T00:00:00.000Z");

describe("usage model — bucketing (Phase 2c, ADR-0013)", () => {
  it("sums app_usage minutes per UTC day and app, skipping live heartbeats and zero minutes", () => {
    const { usage, visits } = bucketEvents([
      { ts: "2026-10-15T10:00:00Z", type: "app_usage", payload: { app: "YouTube", minutes: 12 } },
      { ts: "2026-10-15T23:59:00Z", type: "app_usage", payload: { app: "YouTube", minutes: 3 } },
      { ts: "2026-10-16T00:01:00Z", type: "app_usage", payload: { app: "YouTube", minutes: 5 } }, // next UTC day
      { ts: "2026-10-15T10:05:00Z", type: "app_usage", payload: { app: "YouTube", minutes: 99, live: true } },
      { ts: "2026-10-15T10:06:00Z", type: "app_usage", payload: { app: "Roblox", minutes: 0 } },
      { ts: "2026-10-15T10:07:00Z", type: "app_usage", payload: { minutes: 2.6 } },
    ]);
    expect([...usage.values()]).toEqual([
      { day: DAY, app: "YouTube", minutes: 15 },
      { day: new Date("2026-10-16T00:00:00.000Z"), app: "YouTube", minutes: 5 },
      { day: DAY, app: "unknown", minutes: 3 },
    ]);
    expect(visits).toEqual([]);
  });

  it.each([
    ["Asia/Qatar", "2026-12-11T20:59:00Z", "2026-12-11T21:01:00Z"],
    ["Asia/Kuala_Lumpur", "2026-12-11T15:59:00Z", "2026-12-11T16:01:00Z"],
  ])("#1712 uses the family midnight for %s even when both reports share a UTC date", (timeZone, before, after) => {
    const { usage } = bucketEvents([
      { ts: before, type: "app_usage", payload: { app: "example", minutes: 40 } },
      { ts: after, type: "app_usage", payload: { app: "example", minutes: 5 } },
    ], timeZone);
    // Falling back to UTC when a valid family zone is supplied collapses these into one 45-minute row.
    expect([...usage.entries()].map(([key, value]) => [key, value.minutes])).toEqual([
      ["2026-12-11|example", 40],
      ["2026-12-12|example", 5],
    ]);
  });

  it("#1712 keeps both occurrences of a repeated local hour on the same day", () => {
    const { usage } = bucketEvents([
      { ts: "2026-11-01T05:10:00Z", type: "app_usage", payload: { app: "example", minutes: 8 } },
      { ts: "2026-11-01T06:10:00Z", type: "app_usage", payload: { app: "example", minutes: 6 } },
    ], "America/New_York");
    expect([...usage.entries()].map(([key, value]) => [key, value.minutes])).toEqual([["2026-11-01|example", 14]]);
  });

  it("turns url events into host-only WebVisit rows and drops values with no host", () => {
    const { visits } = bucketEvents([
      { ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "https://Example.COM/a?b=1", blocked: true, category: "games" } },
      { ts: "2026-10-15T10:01:00Z", type: "url", payload: { domain: "News.Site" } },
      { ts: "2026-10-15T10:02:00Z", type: "url", payload: { url: "not a url" } },
      { ts: "garbage", type: "url", payload: { domain: "dropped.invalid-ts" } },
    ]);
    // #841: the path and query are never stored, and a value with no host is not a visit.
    expect(visits.map((v) => [v.domain, v.blocked, v.category, v.url])).toEqual([
      ["example.com", true, "games", "example.com"],
      ["news.site", false, "", "news.site"],
    ]);
  });

  it("utcDay is the UTC calendar day regardless of the process time zone", () => {
    expect(utcDay(new Date("2026-10-15T23:30:00+04:00")).toISOString()).toBe("2026-10-15T00:00:00.000Z");
    expect(utcDay(new Date("2026-10-15T20:30:00Z")).toISOString()).toBe("2026-10-15T00:00:00.000Z");
  });
});

describe("usage model — reads and rollup", () => {
  beforeEach(() => resetPrismaMock());

  it("screenTimeTodayFromDb prefers device totals (*) over the per-app sum", async () => {
    prismaMock.appUsageDaily.findMany.mockResolvedValue([
      { app: "YouTube", minutes: 40 },
      { app: DEVICE_TOTAL_APP, minutes: 55 },
      { app: "Roblox", minutes: 30 },
    ]);
    expect(await screenTimeTodayFromDb("child-1")).toBe(55);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([{ app: "YouTube", minutes: 40 }, { app: "Roblox", minutes: 30 }]);
    expect(await screenTimeTodayFromDb("child-1")).toBe(70);
    prismaMock.appUsageDaily.findMany.mockResolvedValue([]);
    expect(await screenTimeTodayFromDb("child-1")).toBe(0);
  });

  it("usageSeries returns one entry per day, zeros for empty days, per-app split sorted desc", async () => {
    const at = new Date("2026-10-16T12:00:00Z");
    prismaMock.appUsageDaily.findMany.mockResolvedValue([
      { day: new Date("2026-10-16T00:00:00Z"), app: "YouTube", minutes: 20, deviceId: "d1" },
      { day: new Date("2026-10-16T00:00:00Z"), app: "Roblox", minutes: 35, deviceId: "d1" },
      { day: new Date("2026-10-16T00:00:00Z"), app: "YouTube", minutes: 5, deviceId: "d2" },
      { day: new Date("2026-10-14T00:00:00Z"), app: DEVICE_TOTAL_APP, minutes: 90, deviceId: "d1" },
      { day: new Date("2026-10-14T00:00:00Z"), app: "YouTube", minutes: 10, deviceId: "d1" },
    ]);
    const series = await usageSeries("child-1", 3, at);
    expect(series.map((d) => d.day)).toEqual(["2026-10-14", "2026-10-15", "2026-10-16"]);
    expect(series[0]).toEqual({ day: "2026-10-14", minutes: 90, apps: [{ app: "YouTube", minutes: 10 }] });
    expect(series[1]).toEqual({ day: "2026-10-15", minutes: 0, apps: [] });
    expect(series[2]).toEqual({ day: "2026-10-16", minutes: 60, apps: [{ app: "Roblox", minutes: 35 }, { app: "YouTube", minutes: 25 }] });
    const where = prismaMock.appUsageDaily.findMany.mock.calls[0][0].where;
    expect(where.day).toEqual({ gte: new Date("2026-10-14T00:00:00Z"), lte: new Date("2026-10-16T00:00:00Z") });
  });

  it("rollupDay recomputes a day's per-app rows from ActivityEvent and OVERWRITES (idempotent)", async () => {
    prismaMock.activityEvent.findMany.mockResolvedValue([
      { childId: "c1", deviceId: "d1", ts: new Date("2026-10-15T09:00:00Z"), type: "app_usage", payload: { app: "YouTube", minutes: 10 } },
      { childId: "c1", deviceId: "d1", ts: new Date("2026-10-15T10:00:00Z"), type: "app_usage", payload: { app: "YouTube", minutes: 7 } },
      { childId: "c1", deviceId: null, ts: new Date("2026-10-15T10:00:00Z"), type: "app_usage", payload: { app: "Roblox", minutes: 4 } },
    ]);
    prismaMock.appUsageDaily.upsert.mockResolvedValue({});
    const written = await rollupDay(DAY);
    expect(written).toBe(2);
    const where = prismaMock.activityEvent.findMany.mock.calls[0][0].where;
    expect(where).toEqual({ type: "app_usage", usageLocalDay: null, ts: { gte: DAY, lt: new Date("2026-10-16T00:00:00.000Z") } });
    const calls = prismaMock.appUsageDaily.upsert.mock.calls.map((c) => c[0]);
    expect(calls).toContainEqual({
      where: { childId_deviceId_day_app: { childId: "c1", deviceId: "d1", day: DAY, app: "YouTube" } },
      create: { childId: "c1", deviceId: "d1", day: DAY, app: "YouTube", minutes: 17 },
      update: { minutes: 17 }, // set, not increment
    });
    expect(calls).toContainEqual(expect.objectContaining({ where: { childId_deviceId_day_app: { childId: "c1", deviceId: "", day: DAY, app: "Roblox" } } }));
  });

  it("applyRetention deletes raw rows older than RETENTION_DAYS, location pings at the 30-day default of #238, and rollups older than ROLLUP_RETENTION_DAYS, binding the instant from JS", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 2 });
    }
    const now = new Date("2026-10-16T02:00:00Z");
    const out = await applyRetention(now, { RETENTION_DAYS: "90", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);
    // #841: the url rows are deleted a second time against the 90-day site-name window; both counts
    // add into `activityEvents`, so the mock's 2 + 2 is reported as 4.
    expect(out).toEqual({
      activityEvents: 4,
      webVisits: 2,
      socialEvents: 2,
      locationPings: 2,
      usageDays: 4,
      usageTelemetryWindows: 2,
      alerts: 2,
      alertLocations: expect.any(Number),
      alertSiteNames: expect.any(Number),
    });
    const rawCutoff = new Date(now.getTime() - 90 * 86_400_000);
    // ADR-0028 decision 5 (#238): location history stops at 30 days even when the raw window is 90.
    // This assertion used to expect `rawCutoff` for locationPing; that was the old decision, so the
    // change is the product decision being implemented, not a weakened check.
    const locationCutoff = new Date(now.getTime() - 30 * 86_400_000);
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: rawCutoff } } });
    expect(prismaMock.webVisit.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: rawCutoff } } });
    expect(prismaMock.socialEvent.deleteMany).toHaveBeenCalledWith({ where: { createdAt: { lt: rawCutoff } } });
    expect(prismaMock.locationPing.deleteMany).toHaveBeenCalledWith({ where: { timestamp: { lt: locationCutoff } } });
    expect(prismaMock.appUsageDaily.deleteMany).toHaveBeenCalledWith({ where: { day: { lt: new Date("2025-10-16T00:00:00.000Z") } } });
    expect(prismaMock.appUsageLocalDaily.deleteMany).toHaveBeenCalledWith({ where: { day: { lt: new Date("2025-10-16T00:00:00.000Z") } } });
    expect(prismaMock.usageTelemetryWindow.deleteMany).toHaveBeenCalledWith({ where: { createdAt: { lt: rawCutoff } } });
    // A too-short window is refused (never below 7 days), and rollups never outlive-less than raw.
    const guard = await applyRetention(now, { RETENTION_DAYS: "1", ROLLUP_RETENTION_DAYS: "3" } as NodeJS.ProcessEnv);
    expect(guard.activityEvents).toBe(4);
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: rawCutoff } } });
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({ where: { type: "url", ts: { lt: rawCutoff } } });
  });

  it("applyRetention keeps site names to 90 days even when RETENTION_DAYS is raised (#830, Fable B1)", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-11-12T02:00:00Z");
    await applyRetention(now, { RETENTION_DAYS: "365", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);
    const day = 86_400_000;
    const siteCutoff = new Date(now.getTime() - 90 * day);
    expect(prismaMock.webVisit.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: siteCutoff } } });
    // The other raw rows keep the configured year, so the two windows are not interchangeable.
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({
      where: { ts: { lt: new Date(now.getTime() - 365 * day) } },
    });
    // #841: url rows in the raw log are site names too, so they follow the 90-day window.
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({
      where: { type: "url", ts: { lt: siteCutoff } },
    });
  });

  it("applyRetention keeps alerts for 365 days: a 366-day-old alert goes, a 364-day-old one stays (Play decision 10 B)", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-11-12T02:00:00Z");
    await applyRetention(now, { RETENTION_DAYS: "90", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);
    const alertCutoff = new Date(now.getTime() - 365 * 86_400_000);
    // Mutant: applying the ordinary alert retention to domain-bearing alerts leaks the site name
    // beyond the existing browsing-history policy.
    expect(prismaMock.alert.deleteMany).toHaveBeenCalledWith({
      where: {
        OR: [
          { createdAt: { lt: alertCutoff } },
          { category: "suggestive_site", createdAt: { lt: new Date(now.getTime() - 90 * 86_400_000) } },
        ],
      },
    });
    // Stated as the boundary the row exists for: one day older is deleted, one day younger is kept.
    const day = 86_400_000;
    expect(new Date(now.getTime() - 366 * day) < alertCutoff).toBe(true);
    expect(new Date(now.getTime() - 364 * day) < alertCutoff).toBe(false);
  });

  /**
   * Issue #672 review (Fable B2, ADR-0028 decision 5): coordinates must not outlive the 30-day location
   * window inside an alert kept for up to a year. The alert stays — a parent must not lose the record of an
   * SOS — and only the five location keys go.
   */
  it("applyRetention removes the location keys from an alert older than the location window and keeps the alert", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-11-12T02:00:00Z");
    prismaMock.alert.findMany.mockResolvedValue([
      { id: "old-with-place", metadata: { deviceId: "dev-1", lat: 25.2769, lng: 51.5211, accuracyM: 12, takenAt: "2026-09-01T10:00:00.000Z", ageSeconds: 60, note: "sos" } },
      { id: "old-without-place", metadata: { deviceId: "dev-1" } },
    ]);
    prismaMock.alert.update.mockResolvedValue({});

    const out = await applyRetention(now, { RETENTION_DAYS: "90", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);

    const locationCutoff = new Date(now.getTime() - 30 * 86_400_000);
    expect(prismaMock.alert.findMany).toHaveBeenCalledWith({
      where: { createdAt: { lt: locationCutoff } },
      select: { id: true, metadata: true },
    });
    // Only the row that had a place is written, and its other keys survive the strip.
    expect(prismaMock.alert.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.update).toHaveBeenCalledWith({
      where: { id: "old-with-place" },
      data: { metadata: { deviceId: "dev-1", note: "sos" } },
    });
    expect(out.alertLocations).toBe(1);
    // The alert itself is not deleted by this step: that stays the 365-day rule's job.
    expect(prismaMock.alert.deleteMany).toHaveBeenCalledTimes(1);
  });

  it("applyRetention strips the blocked site's domain from web_threat alerts older than 90 days (even when RETENTION_DAYS=365) while keeping the hostless alert", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-12-24T02:00:00Z");
    const siteCutoff = new Date(now.getTime() - 90 * 86_400_000);
    prismaMock.alert.findMany
      .mockResolvedValueOnce([]) // alert_locations
      .mockResolvedValueOnce([
        {
          id: "old-web-threat",
          title: "Blocked website: bad.example",
          body: "https://bad.example/secret",
          dedupeKey: "grp:web:bad.example:2026-09-01:1700000000",
          metadata: {
            domain: "bad.example",
            reason: "blocked_domain:bad.example",
            bodyKey: "alertBodyWebThreat",
            bodyParams: {},
            blockGroup: {
              kind: "web",
              day: "2026-09-01",
              firstAt: "2026-09-01T10:00:00.000Z",
              latestAt: "2026-09-01T10:02:00.000Z",
              pushedCount: 1,
              summaryPending: false,
              attempts: [{ at: "2026-09-01T10:00:00.000Z", site: "bad.example" }],
            },
          },
        },
        {
          id: "old-already-hostless",
          title: "Blocked site opened",
          body: "Your child tried to open a blocked site.",
          dedupeKey: null,
          metadata: { reason: "blocked_domain", bodyKey: "alertBodyWebThreat", bodyParams: {} },
        },
      ]);
    prismaMock.alert.update.mockResolvedValue({});

    // Mutant: omitting alert_site_names or using alertCutoff (365d) / rawCutoff (365d) instead of
    // visitCutoff (90d) leaves `bad.example` on the alert row past 90 days.
    const out = await applyRetention(now, { RETENTION_DAYS: "365", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);

    expect(prismaMock.alert.findMany).toHaveBeenNthCalledWith(2, {
      where: { category: "web_threat", createdAt: { lt: siteCutoff } },
      select: { id: true, metadata: true, dedupeKey: true, title: true, body: true, acknowledged: true },
    });
    expect(prismaMock.alert.update).toHaveBeenCalledTimes(1);
    const updateArg = prismaMock.alert.update.mock.calls[0][0] as { where: { id: string }; data: Record<string, unknown> };
    expect(updateArg.where).toEqual({ id: "old-web-threat" });
    expect(JSON.stringify(updateArg.data)).not.toContain("bad.example");
    expect(JSON.stringify(updateArg.data)).not.toContain("secret");
    expect(updateArg.data).toMatchObject({
      dedupeKey: null,
      title: "Blocked site",
      body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
      metadata: {
        reason: "blocked_domain",
        siteNameDeleted: true,
        bodyKey: "alertBodyWebThreat",
        bodyParams: {},
        blockGroup: expect.objectContaining({
          attempts: [{ at: "2026-09-01T10:00:00.000Z" }],
        }),
      },
    });
    expect(out.alertSiteNames).toBe(1);
  });

  it("applyRetention atomically closes open 90-day site requests with requestExpiredAt and still strips site names if a parent answered in the gap", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-12-24T02:00:00Z");
    prismaMock.alert.findMany
      .mockResolvedValueOnce([]) // alert_locations
      .mockResolvedValueOnce([
        {
          id: "open-req-expires",
          title: "Access requested",
          body: "Your child asked to open a blocked site.",
          dedupeKey: "request:child-1:web:bad.example:00000000-0000-4000-8000-000000000001:",
          acknowledged: false,
          metadata: { domain: "bad.example", requestType: "access", requestId: "00000000-0000-4000-8000-000000000001" },
        },
        {
          id: "open-req-answered-in-gap",
          title: "Access requested",
          body: "Your child asked to open a blocked site.",
          dedupeKey: "request:child-1:web:raced.example:time:1700000000",
          acknowledged: false,
          metadata: { domain: "raced.example", requestType: "time" },
        },
      ]);
    // First row closes atomically; second row was answered by a parent between findMany and updateMany (count: 0).
    prismaMock.alert.updateMany
      .mockResolvedValueOnce({ count: 1 })
      .mockResolvedValueOnce({ count: 0 });
    prismaMock.alert.update.mockResolvedValue({});

    // Mutant: using unconditional alert.update for expiry overwrites a parent's concurrent answer with
    // requestExpiredAt, or skipping fallback alert.update on count=0 leaves raced.example past 90 days.
    const out = await applyRetention(now, { RETENTION_DAYS: "365", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv);

    expect(out.alertSiteNames).toBe(2);
    expect(prismaMock.alert.updateMany).toHaveBeenNthCalledWith(1, {
      where: { id: "open-req-expires", acknowledged: false },
      data: {
        dedupeKey: null,
        acknowledged: true,
        metadata: {
          requestType: "access",
          requestId: "00000000-0000-4000-8000-000000000001",
          siteNameDeleted: true,
          requestExpiredAt: now.toISOString(),
        },
      },
    });
    expect(prismaMock.alert.updateMany).toHaveBeenNthCalledWith(2, {
      where: { id: "open-req-answered-in-gap", acknowledged: false },
      data: {
        dedupeKey: null,
        acknowledged: true,
        metadata: {
          requestType: "time",
          siteNameDeleted: true,
          requestExpiredAt: now.toISOString(),
        },
      },
    });
    // Only the raced row falls back to alert.update — stripping its domain without setting requestExpiredAt or acknowledged.
    expect(prismaMock.alert.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.update).toHaveBeenCalledWith({
      where: { id: "open-req-answered-in-gap" },
      data: {
        dedupeKey: null,
        metadata: {
          requestType: "time",
          siteNameDeleted: true,
        },
      },
    });
    expect(prismaMock.accessRequestResolution.create).not.toHaveBeenCalled();
  });

  it("the alert window may be lowered but never raised past 365 (Play decision 10 B)", async () => {
    expect(alertRetentionDays({ ALERT_RETENTION_DAYS: "30" } as NodeJS.ProcessEnv)).toBe(30);
    // The floor matches the other raw windows: a mistyped 1 must not wipe alert history every night.
    expect(alertRetentionDays({ ALERT_RETENTION_DAYS: "1" } as NodeJS.ProcessEnv)).toBe(7);
    // A mistake here would keep a child's alerts for ever, so the cap is the product decision, not a default.
    expect(alertRetentionDays({ ALERT_RETENTION_DAYS: "1000" } as NodeJS.ProcessEnv)).toBe(365);
    expect(alertRetentionDays({ ALERT_RETENTION_DAYS: "abc" } as NodeJS.ProcessEnv)).toBe(365);
    expect(alertRetentionDays({ ALERT_RETENTION_DAYS: "" } as NodeJS.ProcessEnv)).toBe(365);
    expect(alertRetentionDays({} as NodeJS.ProcessEnv)).toBe(365);

    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-11-12T02:00:00Z");
    await applyRetention(now, { RETENTION_DAYS: "90", ALERT_RETENTION_DAYS: "1000" } as NodeJS.ProcessEnv);
    expect(prismaMock.alert.deleteMany).toHaveBeenCalledWith({
      where: {
        OR: [
          { createdAt: { lt: new Date(now.getTime() - 365 * 86_400_000) } },
          { category: "suggestive_site", createdAt: { lt: new Date(now.getTime() - 90 * 86_400_000) } },
        ],
      },
    });
  });

  it("applyRetention caps the location window at RETENTION_DAYS: LOCATION_RETENTION_DAYS=120 with 90 keeps 90, not 120 (#238)", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-10-16T02:00:00Z");
    const env = { RETENTION_DAYS: "90", LOCATION_RETENTION_DAYS: "120" } as NodeJS.ProcessEnv;
    expect(locationRetentionDays(env)).toBe(90);
    await applyRetention(now, env);
    const rawCutoff = new Date(now.getTime() - 90 * 86_400_000);
    expect(prismaMock.locationPing.deleteMany).toHaveBeenCalledWith({ where: { timestamp: { lt: rawCutoff } } });
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({ where: { ts: { lt: rawCutoff } } });
    // The cap also applies to the default: a 20-day raw window shortens unset location history to 20.
    expect(locationRetentionDays({ RETENTION_DAYS: "20" } as NodeJS.ProcessEnv)).toBe(20);
  });

  it("applyRetention floors the location window at 7 days: LOCATION_RETENTION_DAYS=3 keeps 7 (#238)", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-10-16T02:00:00Z");
    const env = { RETENTION_DAYS: "90", LOCATION_RETENTION_DAYS: "3" } as NodeJS.ProcessEnv;
    expect(locationRetentionDays(env)).toBe(7);
    await applyRetention(now, env);
    expect(prismaMock.locationPing.deleteMany).toHaveBeenCalledWith({
      where: { timestamp: { lt: new Date(now.getTime() - 7 * 86_400_000) } },
    });
  });

  it("applyRetention falls back to min(30, RETENTION_DAYS) for an unusable LOCATION_RETENTION_DAYS (#238)", async () => {
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    const now = new Date("2026-10-16T02:00:00Z");
    // 30 when the raw window allows it, the raw window itself when it is shorter (20 here) — the
    // fallback is `min(30, retentionDays(env))`, not a hard-coded 30 and not an accidental clamp.
    expect(locationRetentionDays({ RETENTION_DAYS: "90", LOCATION_RETENTION_DAYS: "abc" } as NodeJS.ProcessEnv)).toBe(30);
    expect(locationRetentionDays({ RETENTION_DAYS: "20", LOCATION_RETENTION_DAYS: "abc" } as NodeJS.ProcessEnv)).toBe(20);
    // An empty value is "unset", not "0 days".
    expect(locationRetentionDays({ RETENTION_DAYS: "90", LOCATION_RETENTION_DAYS: "" } as NodeJS.ProcessEnv)).toBe(30);
    const env = { RETENTION_DAYS: "20", LOCATION_RETENTION_DAYS: "abc" } as NodeJS.ProcessEnv;
    await applyRetention(now, env);
    expect(prismaMock.locationPing.deleteMany).toHaveBeenCalledWith({
      where: { timestamp: { lt: new Date(now.getTime() - 20 * 86_400_000) } },
    });
    expect(prismaMock.activityEvent.deleteMany).toHaveBeenCalledWith({
      where: { ts: { lt: new Date(now.getTime() - 20 * 86_400_000) } },
    });
  });

  it("the erasure list covers every child-scoped model that exists in the schema", () => {
    // If a child-scoped model is added to prisma/schema.prisma this list must grow with it.
    expect([...CHILD_SCOPED_DELETE_ORDER]).toEqual([
      "childInternetOperation", "deviceCommand", "deviceApp", "locationPing", "alert", "helpRequest", "activityEvent", "stagingScanOutcome", "trainingFeedbackSample",
      // #1531: the mute rows are child-scoped and must be erased with the child.
      "socialSenderMute", "socialEvent", "installRequest",
      "webVisit", "appUsageDaily", "appUsageLocalDaily", "usageTelemetryWindow", "device", "ruleSet", "geofence", "consentRecord", "pairingDecision", "childBirthYearChange", "child",
    ]);
  });
});

/**
 * #841 Fable m11: the route now gates before this hook, so the hook's own filter is a backstop. A direct
 * call with the flag off must still drop an unblocked name — otherwise the backstop is decoration.
 */
describe("#841 the rollup hook is a real backstop", () => {
  beforeEach(() => resetPrismaMock());

  it("drops an unblocked name when the flag is off, called directly", async () => {
    prismaMock.webVisit.createMany.mockResolvedValue({ count: 1 });
    const out = await recordActivityUsage(
      "child-1",
      "dev-1",
      [{ ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "example.com", blocked: false } }],
      { siteNames: false },
    );
    expect(out.visits).toBe(0);
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
  });

  it("stores nothing for a blocked attempt when the flag is off, called directly (finding-5 ruling)", async () => {
    prismaMock.webVisit.createMany.mockResolvedValue({ count: 1 });
    const out = await recordActivityUsage(
      "child-1",
      "dev-1",
      [{ ts: "2026-10-15T10:00:00Z", type: "url", payload: { url: "https://bad.example/secret-path?token=1", blocked: true } }],
      { siteNames: false },
    );
    expect(out.visits).toBe(0);
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
  });

  it("drops an excluded host sent as a URL when called directly, and a value with no host", async () => {
    prismaMock.webVisit.createMany.mockResolvedValue({ count: 0 });
    const out = await recordActivityUsage(
      "child-1",
      "dev-1",
      [
        { ts: "2026-10-15T10:00:00Z", type: "url", payload: { domain: "https://api.osratech.com/v1/me", url: "https://api.osratech.com/v1/me", blocked: true } },
        { ts: "2026-10-15T10:00:01Z", type: "url", payload: { url: "://", blocked: true } },
      ],
      { siteNames: false },
    );
    expect(out.visits).toBe(0);
    expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();
  });
});

describe("usage rollup scheduler", () => {
  beforeEach(() => resetPrismaMock());

  it("runs only at the configured UTC hour, claims the day once via SET NX, rolls up YESTERDAY", async () => {
    const redis = getRedis() as unknown as MockRedis;
    prismaMock.activityEvent.findMany.mockResolvedValue([]);
    for (const m of ["activityEvent", "webVisit", "socialEvent", "locationPing", "appUsageDaily", "appUsageLocalDaily", "alert"] as const) {
      prismaMock[m].deleteMany.mockResolvedValue({ count: 0 });
    }
    expect(rollupHourUtc({ ROLLUP_HOUR_UTC: "2" } as NodeJS.ProcessEnv)).toBe(2);
    expect(rollupHourUtc({ ROLLUP_HOUR_UTC: "99" } as NodeJS.ProcessEnv)).toBe(2);

    expect(await runUsageRollupDue(new Date("2026-10-16T03:10:00Z"), { ROLLUP_HOUR_UTC: "2" } as NodeJS.ProcessEnv)).toEqual([]);

    redis.set.mockResolvedValueOnce("OK");
    const [run] = await runUsageRollupDue(new Date("2026-10-16T02:10:00Z"), { ROLLUP_HOUR_UTC: "2" } as NodeJS.ProcessEnv);
    expect(run?.day).toBe("2026-10-15");
    expect(redis.set).toHaveBeenCalledWith("jobs:usage-rollup:2026-10-15", expect.any(String), "EX", 36 * 3600, "NX");

    redis.set.mockResolvedValueOnce(null); // another instance already claimed it
    expect(await runUsageRollupDue(new Date("2026-10-16T02:20:00Z"), { ROLLUP_HOUR_UTC: "2" } as NodeJS.ProcessEnv)).toEqual([]);
  });
});

describe("usage model — ingestion hooks and routes", () => {
  beforeEach(() => {
    resetPrismaMock();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockResolvedValue(null);
  });

  it("keeps the two local dates in one activity upload out of the UTC rollup (#1712)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-11T21:03:00Z"));
    try {
      const previous = new Date("2026-12-11T00:00:00Z");
      const current = new Date("2026-12-12T00:00:00Z");
      prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
      prismaMock.child.findUnique.mockResolvedValue({ usageLocalStartDay: previous, family: { timezone: "Asia/Qatar" } });
      const response = await app.inject({
        method: "POST", url: "/v1/devices/dev-1/activity", headers: deviceHeader(app),
        payload: { events: [
          { ts: "2026-12-11T20:59:00Z", type: "app_usage", payload: { app: "example", minutes: 9 } },
          { ts: "2026-12-11T21:01:00Z", type: "app_usage", payload: { app: "example", minutes: 5 } },
        ] },
      });
      expect(response.statusCode).toBe(202);
      // Mutants: bucket both events at receipt, omit the raw-event marker, or also increment the UTC table.
      expect(prismaMock.activityEvent.createMany.mock.calls[0][0].data.map((row: { usageLocalDay: Date }) => row.usageLocalDay))
        .toEqual([previous, current]);
      expect(prismaMock.appUsageLocalDaily.upsert.mock.calls.map(([upsert]) => [upsert.create.day, upsert.create.activityMinutes]))
        .toEqual([[previous, 9], [current, 5]]);
      expect(prismaMock.appUsageDaily.upsert).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("POST /devices/:id/activity folds the batch into AppUsageDaily and WebVisit; a rollup failure does not reject the batch", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    // Pin clock to the fixture's day so #1853's 7-day app_usage freshness bound treats the
    // 2026-10-15T10:00:00Z fixture event as in-bound rather than stale.
    vi.setSystemTime(new Date("2026-10-15T12:00:00Z"));
    const app = await buildApp(deviceRoutes, "/v1/devices");
    try {
      prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
      prismaMock.activityEvent.createMany.mockResolvedValue({ count: 2 });
      prismaMock.appUsageDaily.upsert.mockResolvedValue({});
      prismaMock.webVisit.createMany.mockResolvedValue({ count: 1 });
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/activity",
        headers: deviceHeader(app),
        payload: { events: [
          { ts: "2026-10-15T10:00:00Z", type: "app_usage", payload: { app: "YouTube", minutes: 12 } },
          { ts: "2026-10-15T10:01:00Z", type: "url", payload: { url: "https://example.com/x", blocked: true } },
          { ts: "2026-10-15T10:02:00Z", type: "app_usage", payload: { app: "YouTube", minutes: 1, live: true } },
        ] },
      });
      expect(res.statusCode).toBe(202);
      expect(prismaMock.appUsageDaily.upsert).toHaveBeenCalledWith({
        where: { childId_deviceId_day_app: { childId: "child-1", deviceId: "dev-1", day: DAY, app: "YouTube" } },
        create: { childId: "child-1", deviceId: "dev-1", day: DAY, app: "YouTube", minutes: 12 },
        update: { minutes: { increment: 12 } },
      });
      // #841 + Claude's finding-5 ruling: with the flag off no host is stored, so the blocked url in this
      // batch produces no WebVisit row; the app_usage row above is still folded.
      expect(prismaMock.webVisit.createMany).not.toHaveBeenCalled();

      prismaMock.appUsageDaily.upsert.mockRejectedValueOnce(new Error("db down"));
      const again = await app.inject({ method: "POST", url: "/v1/devices/dev-1/activity", headers: deviceHeader(app), payload: { events: [{ type: "app_usage", payload: { app: "X", minutes: 1 } }] } });
      expect(again.statusCode).toBe(202);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("POST /devices/:id/telemetry writes the device day total (*) alongside the Redis counter", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
    prismaMock.device.update.mockResolvedValue({});
    prismaMock.appUsageDaily.upsert.mockResolvedValue({});
    const res = await app.inject({ method: "POST", url: "/v1/devices/dev-1/telemetry", headers: deviceHeader(app), payload: { totalMinutes: 25, batteryPct: 50 } });
    expect(res.statusCode).toBe(202);
    expect(prismaMock.appUsageDaily.upsert).toHaveBeenCalledWith(expect.objectContaining({
      where: { childId_deviceId_day_app: { childId: "child-1", deviceId: "dev-1", day: utcDay(), app: DEVICE_TOTAL_APP } },
      update: { minutes: { increment: 25 } },
    }));
    await app.close();
  });

  it("GET /family/me falls back to the durable day total when the Redis usage key is gone", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1", name: "F", region: "US",
      parents: [{ id: "parent-1", email: "p@x", displayName: "P", role: "owner", passwordHash: "h" }],
      children: [{ id: "child-1", familyId: "fam-1", displayName: "C", birthYear: 2015, devices: [] }],
    });
    prismaMock.appUsageDaily.findMany.mockResolvedValue([{ app: DEVICE_TOTAL_APP, minutes: 47 }]);
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().children[0].screenTimeTodayMinutes).toBe(47);
    await app.close();
  });

  it("#66 GET /family/me takes the LARGER of the Redis counter and the durable total (presence is not authority)", async () => {
    const app = await buildApp(familyRoutes, "/v1/family");
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1", name: "F", region: "US",
      parents: [{ id: "parent-1", email: "p@x", displayName: "P", role: "owner", passwordHash: "h" }],
      children: [{ id: "child-1", familyId: "fam-1", displayName: "C", birthYear: 2015, devices: [] }],
    });
    const redis = getRedis() as unknown as MockRedis;
    // After a flush, one +5 delta recreated the counter; the table still holds the day's 19.
    redis.get.mockImplementation(async (k: string) => (k.startsWith("usage:child:") ? "5" : null));
    prismaMock.appUsageDaily.findMany.mockResolvedValue([{ app: DEVICE_TOTAL_APP, minutes: 19 }]);
    let res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.json().children[0].screenTimeTodayMinutes).toBe(19);
    // The other direction: a rollup write failed, so the cache is ahead of the table.
    redis.get.mockImplementation(async (k: string) => (k.startsWith("usage:child:") ? "23" : null));
    res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    expect(res.json().children[0].screenTimeTodayMinutes).toBe(23);
    await app.close();
  });

  it("GET /reports/usage and /reports/web are family-scoped and validated", async () => {
    // This row is about scoping and validation, not the flag: with the flag off the web report is empty
    // by design (Claude's finding-5 ruling), so the read is exercised with site names on.
    process.env.SITE_NAMES_ENABLED = "true";
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
    prismaMock.appUsageDaily.findMany.mockResolvedValue([{ day: utcDay(), app: "YouTube", minutes: 9, deviceId: "d" }]);
    prismaMock.webVisit.findMany.mockResolvedValue([{ id: "w1", domain: "example.com", blocked: true, ts: new Date() }]);

    const usage = await app.inject({ method: "GET", url: "/v1/reports/usage?childId=child-1&days=2", headers: authHeader(app) });
    expect(usage.statusCode).toBe(200);
    expect(usage.json().series).toHaveLength(2);
    expect(usage.json().totalMinutes).toBe(9);

    const web = await app.inject({ method: "GET", url: "/v1/reports/web?childId=child-1&blocked=true&domain=Example.com", headers: authHeader(app) });
    expect(web.statusCode).toBe(200);
    expect(web.json().items).toHaveLength(1);
    expect(prismaMock.webVisit.findMany.mock.calls[0][0].where).toMatchObject({ childId: "child-1", blocked: true, domain: "example.com" });

    // Other family → 403; out-of-range days → 400.
    const other = await app.inject({ method: "GET", url: "/v1/reports/usage?childId=child-1", headers: authHeader(app, "fam-2") });
    expect(other.statusCode).toBe(403);
    const bad = await app.inject({ method: "GET", url: "/v1/reports/usage?childId=child-1&days=400", headers: authHeader(app) });
    expect(bad.statusCode).toBe(400);
    const badWeb = await app.inject({ method: "GET", url: "/v1/reports/web?childId=child-1&days=91", headers: authHeader(app) });
    expect(badWeb.statusCode).toBe(400);
    delete process.env.SITE_NAMES_ENABLED;
    await app.close();
  });
});
