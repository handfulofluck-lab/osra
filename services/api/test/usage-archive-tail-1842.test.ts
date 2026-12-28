import { beforeEach, describe, expect, it, vi } from "vitest";
import { reportsRoutes } from "../src/routes/reports.js";
import {
  DEVICE_TOTAL_APP,
  usageArchiveTailDay,
  usageSeriesReport,
} from "../src/lib/usageModel.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

type ArchiveRow = { childId: string; deviceId: string; day: Date; app: string; minutes: number };
type LocalRow = {
  childId: string;
  deviceId: string;
  day: Date;
  app: string;
  telemetryMinutes: number;
  activityMinutes: number;
};

function wireUsageReadTables(archiveRows: ArchiveRow[], localRows: LocalRow[]) {
  prismaMock.appUsageDaily.findMany.mockImplementation(async (arg: {
    where: { childId: string; day?: Date | { gte?: Date; lt?: Date; lte?: Date } };
  }) =>
    archiveRows.filter((r) => {
      if (r.childId !== arg.where.childId) return false;
      const d = arg.where.day;
      if (d instanceof Date) return r.day.getTime() === d.getTime();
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
}

describe("#1842 usage report archiveTail (pre-cutover partial UTC day)", () => {
  beforeEach(() => resetPrismaMock());

  it("usageArchiveTailDay identifies the partial UTC day for non-UTC zones and returns null for UTC or unset cutover", () => {
    expect(
      usageArchiveTailDay({ timeZone: "America/Los_Angeles", startDay: new Date("2026-12-13T00:00:00.000Z") })
        ?.toISOString().slice(0, 10),
    ).toBe("2026-12-13");
    expect(
      usageArchiveTailDay({ timeZone: "Asia/Dubai", startDay: new Date("2026-12-14T00:00:00.000Z") })
        ?.toISOString().slice(0, 10),
    ).toBe("2026-12-13");
    expect(
      usageArchiveTailDay({ timeZone: "UTC", startDay: new Date("2026-12-13T00:00:00.000Z") }),
    ).toBeNull();
    expect(
      usageArchiveTailDay({ timeZone: "America/Los_Angeles", startDay: null }),
    ).toBeNull();
    expect(usageArchiveTailDay(null)).toBeNull();
  });

  it("Los Angeles: UTC archive tail shares Dec 13 date label with local day, keeps separate minutes/apps, and never alters days[]", async () => {
    const archiveRows: ArchiveRow[] = [
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-12T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 40 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-12T00:00:00.000Z"), app: "com.youtube", minutes: 40 },
      // Pre-cutover partial UTC day (Dec 13 00:00–08:00 UTC) shares the "2026-12-13" label.
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 25 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.youtube", minutes: 15 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.chrome", minutes: 10 },
    ];
    const localRows: LocalRow[] = [
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 97, activityMinutes: 0 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.roblox", telemetryMinutes: 60, activityMinutes: 0 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.youtube", telemetryMinutes: 37, activityMinutes: 0 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-14T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 50, activityMinutes: 0 },
    ];
    wireUsageReadTables(archiveRows, localRows);

    const app = await buildApp(reportsRoutes, "/v1/reports");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-14T20:00:00.000Z")); // 12:00 Dec 14 LA
    try {
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-la",
        familyId: "fam-1",
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      });

      const res = await app.inject({
        method: "GET",
        url: "/v1/reports/usage?childId=child-la&days=3",
        headers: authHeader(app),
      });
      expect(res.statusCode).toBe(200);
      const body = res.json();
      // Mutant: merging archiveTail into local 2026-12-13 makes series[1].minutes === 122 instead of 97.
      expect(body.series.map((d: { day: string; minutes: number }) => [d.day, d.minutes])).toEqual([
        ["2026-12-12", 40],
        ["2026-12-13", 97],
        ["2026-12-14", 50],
      ]);
      // Option A (Claude 7668189904): totalMinutes sums series (187) + non-included archiveTail (25) = 212.
      expect(body.totalMinutes).toBe(212);
      expect(body.archiveOverlaps).toEqual([]);
      expect(body.archiveTail).toEqual({
        utcDate: "2026-12-13",
        minutes: 25,
        apps: [
          { app: "com.youtube", minutes: 15 },
          { app: "com.chrome", minutes: 10 },
        ],
        basis: "utc",
        includedInSeries: false,
      });
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("Dubai: UTC archive tail has a different date label (Dec 12 UTC) from local cutover day (Dec 13 Dubai), preserves older-client series totals, and sets includedInSeries: true (Codex 7667292939)", async () => {
    const archiveRows: ArchiveRow[] = [
      { childId: "child-dxb", deviceId: "dev-1", day: new Date("2026-12-11T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 30 },
      // Pre-cutover partial UTC day (Dec 12 00:00–20:00 UTC) before Dec 13 00:00 Dubai cutover.
      { childId: "child-dxb", deviceId: "dev-1", day: new Date("2026-12-12T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 25 },
      { childId: "child-dxb", deviceId: "dev-1", day: new Date("2026-12-12T00:00:00.000Z"), app: "com.youtube", minutes: 25 },
    ];
    const localRows: LocalRow[] = [
      { childId: "child-dxb", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 10, activityMinutes: 0 },
      { childId: "child-dxb", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.roblox", telemetryMinutes: 10, activityMinutes: 0 },
    ];
    wireUsageReadTables(archiveRows, localRows);

    const report = await usageSeriesReport(
      "child-dxb",
      3,
      new Date("2026-12-13T10:00:00.000Z"), // 14:00 Dec 13 Dubai
      {
        timeZone: "Asia/Dubai",
        startDay: new Date("2026-12-13T00:00:00.000Z"),
        cutoverAt: new Date("2026-12-12T20:00:00.000Z"),
      },
    );

    // Older clients keep the exact legacy Dec 12 total (25m) in series[] untouched; updated clients
    // read `includedInSeries: true` to relabel Dec 12 in place rather than rendering a duplicate row.
    expect(report.series.map((d) => [d.day, d.minutes])).toEqual([
      ["2026-12-11", 30],
      ["2026-12-12", 25],
      ["2026-12-13", 10],
    ]);
    expect(report.archiveTail).toEqual({
      utcDate: "2026-12-12",
      minutes: 25,
      apps: [{ app: "com.youtube", minutes: 25 }],
      basis: "utc",
      includedInSeries: true,
    });
  });

  it("omits archiveTail when the requested range excludes the tail, when no partial archive exists, or for a sibling child without one", async () => {
    const archiveRows: ArchiveRow[] = [
      // Only child-la has a partial UTC archive row on 2026-12-13; child-sibling has none.
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 25 },
    ];
    const localRows: LocalRow[] = [
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 40, activityMinutes: 0 },
      { childId: "child-la", deviceId: "dev-1", day: new Date("2026-12-20T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 35, activityMinutes: 0 },
      { childId: "child-sibling", deviceId: "dev-2", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 15, activityMinutes: 0 },
    ];
    wireUsageReadTables(archiveRows, localRows);

    const app = await buildApp(reportsRoutes, "/v1/reports");
    vi.useFakeTimers({ toFake: ["Date"] });
    try {
      // 1. Requested 7-day range on Dec 20 LA covers [Dec 14..Dec 20] -> excludes Dec 13 tail.
      vi.setSystemTime(new Date("2026-12-20T20:00:00.000Z"));
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-la",
        familyId: "fam-1",
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      });
      const outOfRange = await app.inject({
        method: "GET",
        url: "/v1/reports/usage?childId=child-la&days=7",
        headers: authHeader(app),
      });
      expect(outOfRange.statusCode).toBe(200);
      expect("archiveTail" in outOfRange.json()).toBe(false);

      // 2. Sibling child in the same family during the same range [Dec 12..Dec 14] has no tail.
      vi.setSystemTime(new Date("2026-12-14T20:00:00.000Z"));
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-sibling",
        familyId: "fam-1",
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        family: { timezone: "America/Los_Angeles", timezoneSource: "parent" },
      });
      const siblingRes = await app.inject({
        method: "GET",
        url: "/v1/reports/usage?childId=child-sibling&days=3",
        headers: authHeader(app),
      });
      expect(siblingRes.statusCode).toBe(200);
      expect("archiveTail" in siblingRes.json()).toBe(false);
      expect(siblingRes.json().series.find((d: { day: string }) => d.day === "2026-12-13").minutes).toBe(15);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("honours immutable usageCutoverAt after a later family timezone edit (LA -> Dubai)", async () => {
    const archiveRows: ArchiveRow[] = [
      { childId: "child-tz-edit", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 30 },
      { childId: "child-tz-edit", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.youtube", minutes: 30 },
    ];
    const localRows: LocalRow[] = [
      { childId: "child-tz-edit", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 10, activityMinutes: 0 },
      { childId: "child-tz-edit", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: "com.roblox", telemetryMinutes: 10, activityMinutes: 0 },
    ];
    wireUsageReadTables(archiveRows, localRows);

    const app = await buildApp(reportsRoutes, "/v1/reports");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-14T10:00:00.000Z")); // 14:00 Dec 14 Dubai
    try {
      // Child established cutover in America/Los_Angeles (2026-12-13T08:00:00Z), then parent edited family timezone to Asia/Dubai.
      // Mutant: ignoring `usageCutoverAt` and recomputing `localMidnightUtc(2026-12-13, "Asia/Dubai")` shifts tailDay to 2026-12-12 and drops the 30m tail.
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-tz-edit",
        familyId: "fam-1",
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        usageCutoverAt: new Date("2026-12-13T08:00:00.000Z"),
        family: { timezone: "Asia/Dubai", timezoneSource: "parent" },
      });

      const res = await app.inject({
        method: "GET",
        url: "/v1/reports/usage?childId=child-tz-edit&days=3",
        headers: authHeader(app),
      });
      expect(res.statusCode).toBe(200);
      const body = res.json();
      expect(body.series.map((d: { day: string; minutes: number }) => [d.day, d.minutes])).toEqual([
        ["2026-12-12", 0],
        ["2026-12-13", 10],
        ["2026-12-14", 0],
      ]);
      expect(body.totalMinutes).toBe(40);
      expect(body.archiveOverlaps).toEqual([]);
      expect(body.archiveTail).toEqual({
        utcDate: "2026-12-13",
        minutes: 30,
        apps: [{ app: "com.youtube", minutes: 30 }],
        basis: "utc",
        includedInSeries: false,
      });
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });

  it("Kiritimati -> UTC-12 full-day overlap via GET /v1/reports/usage (Codex 7668016035 / Claude Option A 7668189904)", async () => {
    const archiveRows: ArchiveRow[] = [
      { childId: "child-kiri", deviceId: "dev-1", day: new Date("2026-12-11T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 20 },
      { childId: "child-kiri", deviceId: "dev-1", day: new Date("2026-12-12T00:00:00.000Z"), app: DEVICE_TOTAL_APP, minutes: 25 },
      { childId: "child-kiri", deviceId: "dev-1", day: new Date("2026-12-12T00:00:00.000Z"), app: "com.youtube", minutes: 25 },
    ];
    const localRows: LocalRow[] = [
      { childId: "child-kiri", deviceId: "dev-1", day: new Date("2026-12-11T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 15, activityMinutes: 0 },
      { childId: "child-kiri", deviceId: "dev-1", day: new Date("2026-12-13T00:00:00.000Z"), app: DEVICE_TOTAL_APP, telemetryMinutes: 10, activityMinutes: 0 },
    ];
    wireUsageReadTables(archiveRows, localRows);

    const app = await buildApp(reportsRoutes, "/v1/reports");
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-14T02:00:00.000Z")); // 14:00 Dec 13 in Etc/GMT+12 (UTC-12)
    try {
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-kiri",
        familyId: "fam-1",
        usageLocalStartDay: new Date("2026-12-13T00:00:00.000Z"),
        usageCutoverAt: new Date("2026-12-12T10:00:00.000Z"),
        family: { timezone: "Etc/GMT+12", timezoneSource: "parent" },
      });
      const res = await app.inject({
        method: "GET",
        url: "/v1/reports/usage?childId=child-kiri&days=3",
        headers: authHeader(app),
      });
      expect(res.statusCode).toBe(200);
      const body = res.json();
      expect(body.series.map((d: { day: string; minutes: number }) => [d.day, d.minutes])).toEqual([
        ["2026-12-11", 15],
        ["2026-12-12", 25],
        ["2026-12-13", 10],
      ]);
      expect(body.archiveOverlaps).toEqual([{ day: "2026-12-11", minutes: 20 }]);
      expect(body.archiveTail).toEqual({
        utcDate: "2026-12-12",
        minutes: 25,
        apps: [{ app: "com.youtube", minutes: 25 }],
        basis: "utc",
        includedInSeries: true,
      });
      expect(body.totalMinutes).toBe(70);
    } finally {
      vi.useRealTimers();
      await app.close();
    }
  });
});
