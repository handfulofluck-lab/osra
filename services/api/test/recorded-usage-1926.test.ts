import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildChildInsights } from "../src/lib/insightsV2.js";
import { computeWellbeingScore, summarizeChildActivity } from "../src/lib/activitySummary.js";
import {
  readFamilyUsageCalendar,
  screenTimeTodayFromDb,
  usageSeriesReport,
} from "../src/lib/usageModel.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD = "child-1";
const TODAY = "2026-12-16";
const YESTERDAY = "2026-12-15";
const NOW = new Date(`${TODAY}T12:00:00.000Z`);

type Bucket = "A" | "B" | "" | "U";
type Stored = { device: Bucket; app: string; minutes: number; day?: string };
type Ev = { device: Bucket; app: string; minutes: number; ts: Date; usageLocalDay?: string };
type Expected = {
  home?: number | null;
  series: number;
  seriesDays?: Record<string, number>;
  ring?: number | null;
  trend: Record<string, number>;
  total: number;
  avg?: number;
  appsTotal?: number;
  apps?: Record<string, number>;
  timelineAppEvents?: number;
};
type Fixture = {
  name: string;
  summer: "legacy" | "family";
  rows: Stored[];
  events?: Ev[];
  now?: Date;
  startDay?: string;
  timezone?: string;
  windowDays?: string[];
  local?: Stored[];
  dailyLimitMinutes?: number;
  expect: Expected;
};

const dayOf = (s: string) => new Date(`${s}T00:00:00.000Z`);
const R = (device: Bucket, app: string, minutes: number, day = TODAY): Stored => ({ device, app, minutes, day });
const EV = (device: Bucket, app: string, minutes: number, day = TODAY, usageLocalDay?: string): Ev => ({
  device,
  app,
  minutes,
  ts: new Date(`${day}T10:00:00.000Z`),
  usageLocalDay,
});
const exp = (value: number, extra: Partial<Expected> = {}): Expected => ({
  home: value,
  series: value,
  ring: value,
  trend: { [TODAY]: value },
  total: value,
  ...extra,
});

function matchesDay(day: Date, where: unknown): boolean {
  if (!where) return true;
  if (where instanceof Date) return day.getTime() === where.getTime();
  const w = where as { gte?: Date; lte?: Date; lt?: Date };
  if (w.gte && day.getTime() < w.gte.getTime()) return false;
  if (w.lte && day.getTime() > w.lte.getTime()) return false;
  if (w.lt && day.getTime() >= w.lt.getTime()) return false;
  return true;
}

function project<T extends Record<string, unknown>>(row: T, select?: Record<string, boolean>): Record<string, unknown> {
  if (!select) return { ...row };
  const out: Record<string, unknown> = {};
  for (const key of Object.keys(select)) {
    if (select[key] && key in row) out[key] = row[key];
  }
  return out;
}

async function setup(f: Fixture) {
  resetPrismaMock();
  const now = f.now ?? NOW;
  const family = f.summer === "family";
  prismaMock.child.findUnique.mockResolvedValue({
    id: CHILD,
    family: { timezone: f.timezone ?? "UTC", timezoneSource: family ? "parent" : "default" },
    usageLocalStartDay: family ? dayOf(f.startDay ?? "2026-12-10") : null,
    usageCutoverAt: null,
    ruleSet: f.dailyLimitMinutes ? { dailyLimitMinutes: f.dailyLimitMinutes } : null,
    devices: [],
  });
  prismaMock.deviceCommand.findMany.mockResolvedValue([]);
  prismaMock.deviceApp.findMany.mockResolvedValue([]);
  prismaMock.ruleSet.findUnique.mockResolvedValue(null);
  prismaMock.socialEvent.findMany.mockResolvedValue([]);
  prismaMock.socialEvent.count.mockResolvedValue(0);
  prismaMock.webVisit.findMany.mockResolvedValue([]);

  const legacyRows = f.rows.map((r) => ({
    day: dayOf(r.day ?? TODAY),
    app: r.app,
    minutes: r.minutes,
    deviceId: r.device === "" || r.device === "U" ? "" : `dev-${r.device}`,
  }));
  const localRows = (f.local ?? f.rows).map((r) => ({
    day: dayOf(r.day ?? TODAY),
    app: r.app,
    telemetryMinutes: r.minutes,
    activityMinutes: 0,
    deviceId: r.device === "" || r.device === "U" ? "" : `dev-${r.device}`,
  }));
  prismaMock.appUsageDaily.findMany.mockImplementation(async (arg: { where?: { day?: unknown }; select?: Record<string, boolean> }) =>
    legacyRows
      .filter((r) => matchesDay(r.day, arg?.where?.day))
      .map((r) => project(r, arg?.select)),
  );
  prismaMock.appUsageLocalDaily.findMany.mockImplementation(async (arg: { where?: { day?: unknown }; select?: Record<string, boolean> }) =>
    localRows
      .filter((r) => matchesDay(r.day, arg?.where?.day))
      .map((r) => project(r, arg?.select)),
  );
  const events = (f.events ?? []).map((e, idx) => ({
    id: `evt-${idx}`,
    childId: CHILD,
    deviceId: e.device === "" || e.device === "U" ? null : `dev-${e.device}`,
    ts: e.ts,
    type: "app_usage",
    payload: { app: e.app, minutes: e.minutes },
    usageLocalDay: e.usageLocalDay ? dayOf(e.usageLocalDay) : null,
  }));
  prismaMock.activityEvent.findMany.mockImplementation(async (arg: {
    where?: { childId?: string; type?: string; ts?: { gte?: Date; lte?: Date; lt?: Date } };
    select?: Record<string, boolean>;
  }) =>
    events
      .filter((e) => {
        const where = arg?.where;
        if (!where) return true;
        if (where.childId && e.childId !== where.childId) return false;
        if (where.type && e.type !== where.type) return false;
        const ts = where.ts;
        if (ts?.gte && e.ts.getTime() < ts.gte.getTime()) return false;
        if (ts?.lte && e.ts.getTime() > ts.lte.getTime()) return false;
        if (ts?.lt && e.ts.getTime() >= ts.lt.getTime()) return false;
        return true;
      })
      .map((e) => project(e, arg?.select)),
  );
  const calendar = family ? await readFamilyUsageCalendar(CHILD) : null;
  return { now, calendar };
}

function windowDates(now: Date): string[] {
  const today = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate()));
  return Array.from({ length: 7 }, (_, i) => {
    const d = new Date(today.getTime() - (6 - i) * 86_400_000);
    return d.toISOString().slice(0, 10);
  });
}

async function collectFixture(f: Fixture): Promise<string[]> {
  const { now, calendar } = await setup(f);
  const expected = f.expect;
  const failures: string[] = [];
  const check = (surface: string, expectedValue: number, actual: number) => {
    if (actual !== expectedValue) failures.push(`${surface}: expected ${expectedValue}, got ${actual}`);
  };

  if (expected.home !== null && expected.home !== undefined) {
    check("Home", expected.home, await screenTimeTodayFromDb(CHILD, now, calendar));
  }
  const report = await usageSeriesReport(CHILD, 7, now, calendar);
  check("stored series total", expected.series, report.totalMinutes);
  const expectedDates = f.windowDays ?? windowDates(now);
  const actualDates = report.series.map((d) => d.day);
  if (actualDates.join(",") !== expectedDates.join(",")) {
    failures.push(`stored series dates: expected ${expectedDates.join(",")}, got ${actualDates.join(",")}`);
  }
  const seriesDays = expected.seriesDays ?? { [expectedDates[expectedDates.length - 1]]: expected.series };
  for (const entry of report.series) {
    check(`stored series ${entry.day}`, seriesDays[entry.day] ?? 0, entry.minutes);
  }
  const insights = await buildChildInsights(CHILD, 7, { now });
  if (expected.ring !== null && expected.ring !== undefined) {
    check("ring", expected.ring, insights.limitRings.daily.usedMinutes);
  }
  const trendByDay = Object.fromEntries(insights.trend.map((t) => [t.day, t.minutes]));
  for (const [day, value] of Object.entries(expected.trend)) {
    check(`trend ${day}`, value, trendByDay[day]);
  }
  check("7-day total", expected.total, insights.totalAppMinutes);
  check("average", expected.avg ?? Math.round(expected.total / 7), insights.avgDailyMinutes);
  if (expected.appsTotal !== undefined) {
    check("app list total", expected.appsTotal, insights.apps.reduce((n, a) => n + a.minutes, 0));
  }
  if (expected.apps !== undefined) {
    for (const [name, minutes] of Object.entries(expected.apps)) {
      const entry = insights.apps.find((a) => a.packageId === name || a.name === name);
      check(`app ${name}`, minutes, entry?.minutes ?? 0);
    }
  }
  if (expected.timelineAppEvents !== undefined) {
    const count = insights.timeline.filter((t) => t.kind === "app_usage").length;
    check("timeline app_usage count", expected.timelineAppEvents, count);
  }
  return failures;
}

function assertNoMismatches(label: string, failures: string[]) {
  if (failures.length > 0) {
    throw new Error(`${label} mismatches (${failures.length}):\n${failures.join("\n")}`);
  }
}

async function assertFixture(f: Fixture) {
  assertNoMismatches(f.name, await collectFixture(f));
}

describe("ADR-0074 legacy UTC verification table (#1926)", () => {
  beforeEach(() => resetPrismaMock());
  const fixtures: Fixture[] = [
    {
      name: "one device *55 apps40+30",
      summer: "legacy",
      rows: [R("A", "*", 55), R("A", "x", 40), R("A", "y", 30)],
      expect: exp(55),
    },
    {
      name: "same with deviceId empty",
      summer: "legacy",
      rows: [R("U", "*", 55), R("U", "x", 40), R("U", "y", 30)],
      expect: exp(55),
    },
    { name: "empty-ID *55 only", summer: "legacy", rows: [R("U", "*", 55)], expect: exp(55) },
    { name: "empty-ID *55 + identified *20", summer: "legacy", rows: [R("U", "*", 55), R("A", "*", 20)], expect: exp(75) },
    {
      name: "empty-ID *15 + identified A apps40",
      summer: "legacy",
      rows: [R("U", "*", 15), R("A", "x", 40)],
      expect: exp(55, { appsTotal: 40 }),
    },
    {
      name: "identified A *15 + unidentified apps40",
      summer: "legacy",
      rows: [R("A", "*", 15), R("U", "x", 40)],
      expect: exp(15, { appsTotal: 40 }),
    },
    { name: "same device apps70 then *15", summer: "legacy", rows: [R("A", "x", 70), R("A", "*", 15)], expect: exp(15) },
    {
      name: "A apps70, B *15",
      summer: "legacy",
      rows: [R("A", "x", 70), R("B", "*", 15)],
      expect: exp(85, { appsTotal: 70 }),
    },
    {
      name: "A *50+app50, B app30",
      summer: "legacy",
      rows: [R("A", "*", 50), R("A", "x", 50), R("B", "y", 30)],
      expect: exp(80, { appsTotal: 80 }),
    },
    {
      name: "both complete A50/50 B30/30",
      summer: "legacy",
      rows: [R("A", "*", 50), R("A", "x", 50), R("B", "*", 30), R("B", "x", 30)],
      expect: exp(80, { appsTotal: 80 }),
    },
    { name: "concurrent A/B *60", summer: "legacy", rows: [R("A", "*", 60), R("B", "*", 60)], expect: exp(120, { appsTotal: 0 }) },
    {
      name: "rollup40 today, unidentified event30 yesterday",
      summer: "legacy",
      rows: [R("A", "x", 40)],
      events: [EV("U", "x", 30, YESTERDAY)],
      expect: { home: 40, series: 40, ring: 40, trend: { [YESTERDAY]: 30, [TODAY]: 40 }, total: 70, appsTotal: 70 },
    },
    {
      name: "two unidentified 15-minute events past day, no rollup",
      summer: "legacy",
      rows: [],
      events: [EV("U", "x", 15, YESTERDAY), EV("U", "x", 15, YESTERDAY)],
      expect: { home: 0, series: 0, ring: 0, trend: { [YESTERDAY]: 30, [TODAY]: 0 }, total: 30, appsTotal: 30 },
    },
    {
      name: "same device rollup40 + event30",
      summer: "legacy",
      rows: [R("A", "x", 40)],
      events: [EV("A", "x", 30)],
      expect: exp(40, { appsTotal: 40 }),
    },
    {
      name: "rollup40 on A, event30 from B same app",
      summer: "legacy",
      rows: [R("A", "x", 40)],
      events: [EV("B", "x", 30)],
      expect: { home: 40, series: 40, ring: 70, trend: { [TODAY]: 70 }, total: 70, appsTotal: 40 },
    },
    {
      name: "A *50 no app rows, unidentified event30 another app",
      summer: "legacy",
      rows: [R("A", "*", 50)],
      events: [EV("U", "y", 30)],
      expect: exp(50, { appsTotal: 30 }),
    },
    {
      name: "control A *50+app50, unidentified event30 another app",
      summer: "legacy",
      rows: [R("A", "*", 50), R("A", "x", 50)],
      events: [EV("U", "y", 30)],
      expect: exp(50, { appsTotal: 80 }),
    },
    {
      name: "A apps40, unidentified event30 another app",
      summer: "legacy",
      rows: [R("A", "x", 40)],
      events: [EV("U", "y", 30)],
      expect: { home: 40, series: 40, ring: 70, trend: { [TODAY]: 70 }, total: 70, appsTotal: 70 },
    },
  ];
  it.each(fixtures)("$name", async (f) => {
    await assertFixture(f);
  });
});

describe("ADR-0074 family calendar verification table (#1926)", () => {
  beforeEach(() => resetPrismaMock());
  const family = (name: string, rows: Stored[], expect: Expected, events: Ev[] = []): Fixture => ({
    name,
    summer: "family",
    rows,
    events,
    expect,
  });
  const fixtures: Fixture[] = [
    family("one device *55 apps40+30", [R("A", "*", 55), R("A", "x", 40), R("A", "y", 30)], exp(55)),
    family("same device apps70 then *15", [R("A", "x", 70), R("A", "*", 15)], exp(15)),
    family("A apps70, B *15", [R("A", "x", 70), R("B", "*", 15)], exp(85, { appsTotal: 70 })),
    family("A *50+app50, B app30", [R("A", "*", 50), R("A", "x", 50), R("B", "y", 30)], exp(80, { appsTotal: 80 })),
    family("both complete A50/50 B30/30", [R("A", "*", 50), R("A", "x", 50), R("B", "*", 30), R("B", "y", 30)], exp(80, { appsTotal: 80 })),
    family("concurrent A/B *60", [R("A", "*", 60), R("B", "*", 60)], exp(120, { appsTotal: 0 })),
    family("empty-ID *15 + identified A apps40", [R("U", "*", 15), R("A", "x", 40)], exp(55, { appsTotal: 40 })),
    family("identified A *15 + unidentified apps40", [R("A", "*", 15), R("U", "x", 40)], exp(15, { appsTotal: 40 })),
    family(
      "A *50 no app rows, unidentified event30 another app",
      [R("A", "*", 50)],
      exp(50, { appsTotal: 30 }),
      [EV("U", "y", 30, TODAY, TODAY)],
    ),
    family(
      "control A *50+app50, unidentified event30 another app",
      [R("A", "*", 50), R("A", "x", 50)],
      exp(50, { appsTotal: 80 }),
      [EV("U", "y", 30, TODAY, TODAY)],
    ),
    family(
      "rollup40 on A, event30 from B same app: recorded 70, app list 40",
      [R("A", "x", 40)],
      { home: 40, series: 40, ring: 70, trend: { [TODAY]: 70 }, total: 70, appsTotal: 40 },
      [EV("B", "x", 30, TODAY, TODAY)],
    ),
    family(
      "same device rollup40 + event30 same app: recorded and app list 40",
      [R("A", "x", 40)],
      exp(40, { appsTotal: 40 }),
      [EV("A", "x", 30, TODAY, TODAY)],
    ),
  ];
  it.each(fixtures)("$name", async (f) => {
    await assertFixture(f);
  });

  it.each(fixtures)("past day: $name", async (base) => {
    const past = "2026-12-15";
    const shifted: Fixture = {
      ...base,
      name: `past day ${base.name}`,
      rows: base.rows.map((r) => ({ ...r, day: past })),
      events: (base.events ?? []).map((e) => ({ ...e, ts: new Date(`${past}T10:00:00.000Z`), usageLocalDay: past })),
      now: new Date("2026-12-17T12:00:00.000Z"),
      expect: {
        series: base.expect.series,
        seriesDays: { [past]: base.expect.series },
        trend: { [past]: base.expect.trend[TODAY] ?? base.expect.total },
        total: base.expect.total,
        appsTotal: base.expect.appsTotal,
      },
    };
    delete shifted.expect.home;
    delete shifted.expect.ring;
    await assertFixture(shifted);
  });

  const rollover: Fixture[] = [
    {
      name: "rollover apps4+6 *10 (two past dates): x2/y3 per date -> x4/y6",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [
        R("A", "*", 5, "2026-12-15"),
        R("A", "x", 2, "2026-12-15"),
        R("A", "y", 3, "2026-12-15"),
        R("A", "*", 5, "2026-12-16"),
        R("A", "x", 2, "2026-12-16"),
        R("A", "y", 3, "2026-12-16"),
      ],
      expect: { series: 10, seriesDays: { "2026-12-15": 5, "2026-12-16": 5 }, trend: { "2026-12-15": 5, "2026-12-16": 5 }, total: 10, appsTotal: 10, apps: { x: 4, y: 6 } },
    },
    {
      name: "rollover apps5+5 *10: x3/y3 then x2/y2 -> x5/y5",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [
        R("A", "*", 5, "2026-12-15"),
        R("A", "x", 3, "2026-12-15"),
        R("A", "y", 3, "2026-12-15"),
        R("A", "*", 5, "2026-12-16"),
        R("A", "x", 2, "2026-12-16"),
        R("A", "y", 2, "2026-12-16"),
      ],
      expect: { series: 10, seriesDays: { "2026-12-15": 5, "2026-12-16": 5 }, trend: { "2026-12-15": 5, "2026-12-16": 5 }, total: 10, appsTotal: 10, apps: { x: 5, y: 5 } },
    },
    {
      name: "rollover ten apps of 1 minute *10",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [
        R("A", "*", 5, "2026-12-15"),
        ...Array.from({ length: 10 }, (_, i) => R("A", `app${i}`, 1, "2026-12-15")),
        R("A", "*", 5, "2026-12-16"),
      ],
      expect: {
        series: 10,
        seriesDays: { "2026-12-15": 5, "2026-12-16": 5 },
        trend: { "2026-12-15": 5, "2026-12-16": 5 },
        total: 10,
        appsTotal: 10,
        apps: Object.fromEntries(Array.from({ length: 10 }, (_, i) => [`app${i}`, 1])),
      },
    },
    {
      name: "rollover apps5+5 no *: x3/y3 then x2/y2 -> x5/y5",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [
        R("A", "x", 3, "2026-12-15"),
        R("A", "y", 3, "2026-12-15"),
        R("A", "x", 2, "2026-12-16"),
        R("A", "y", 2, "2026-12-16"),
      ],
      expect: { series: 10, seriesDays: { "2026-12-15": 6, "2026-12-16": 4 }, trend: { "2026-12-15": 6, "2026-12-16": 4 }, total: 10, appsTotal: 10, apps: { x: 5, y: 5 } },
    },
  ];
  it.each(rollover)("$name", async (f) => {
    await assertFixture(f);
  });

  const midnight: Fixture[] = [
    {
      name: "midnight 23:57-00:02 apps 1+1 * 1,1",
      summer: "family",
      rows: [
        R("A", "*", 1, "2026-12-15"),
        R("A", "x", 1, "2026-12-15"),
        R("A", "y", 1, "2026-12-15"),
        R("A", "*", 1, "2026-12-16"),
      ],
      expect: { series: 2, seriesDays: { "2026-12-15": 1, "2026-12-16": 1 }, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
    },
    {
      name: "midnight 23:57-00:02 apps 2+0 * 1,1",
      summer: "family",
      rows: [R("A", "*", 1, "2026-12-15"), R("A", "*", 1, "2026-12-16")],
      expect: { series: 2, seriesDays: { "2026-12-15": 1, "2026-12-16": 1 }, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 0 },
    },
    {
      name: "midnight 23:58-00:03 apps 1+1 * 1,1",
      summer: "family",
      rows: [
        R("A", "*", 1, "2026-12-15"),
        R("A", "*", 1, "2026-12-16"),
        R("A", "x", 1, "2026-12-16"),
        R("A", "y", 1, "2026-12-16"),
      ],
      expect: { series: 2, seriesDays: { "2026-12-15": 1, "2026-12-16": 1 }, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
    },
    {
      name: "midnight 00:00-00:05 apps 1+1 * 0,2",
      summer: "family",
      rows: [
        R("A", "*", 2, "2026-12-16"),
        R("A", "x", 1, "2026-12-16"),
        R("A", "y", 1, "2026-12-16"),
      ],
      expect: { series: 2, seriesDays: { "2026-12-15": 0, "2026-12-16": 2 }, trend: { "2026-12-15": 0, "2026-12-16": 2 }, total: 2, appsTotal: 2 },
    },
  ];
  it.each(midnight)("reads on both child date and next day: $name", async (base) => {
    const first = (await collectFixture(base)).map((m) => `read 16 Dec: ${m}`);
    const second = (await collectFixture({ ...base, name: `${base.name} (read 17 Dec)`, now: new Date("2026-12-17T12:00:00.000Z") }))
      .map((m) => `read 17 Dec: ${m}`);
    assertNoMismatches(`${base.name} across both reads`, [...first, ...second]);
  });

  it("rounded-absence control: 1-minute window loads 15 Dec; separate 16 Dec event counts as estimate", async () => {
    const base: Fixture = {
      name: "rounded absence 1 min",
      summer: "family",
      rows: [R("A", "*", 1, "2026-12-15"), R("A", "x", 1, "2026-12-15")],
      events: [EV("A", "x", 1, "2026-12-16", "2026-12-16")],
      expect: { home: 0, series: 1, seriesDays: { "2026-12-15": 1, "2026-12-16": 0 }, ring: 1, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
    };
    await assertFixture(base);
  });

  it("rounded-absence control: untagged post-cutover event is excluded from recorded time and app list, timeline unchanged", async () => {
    const base: Fixture = {
      name: "rounded absence untagged post-cutover",
      summer: "family",
      rows: [R("A", "*", 1, "2026-12-15"), R("A", "x", 1, "2026-12-15")],
      events: [EV("A", "x", 1, "2026-12-16")],
      expect: {
        home: 0,
        series: 1,
        seriesDays: { "2026-12-15": 1, "2026-12-16": 0 },
        ring: 0,
        trend: { "2026-12-15": 1, "2026-12-16": 0 },
        total: 1,
        appsTotal: 1,
        timelineAppEvents: 1,
      },
    };
    await assertFixture(base);
  });

  it("rounded-absence control: stored total on 16 Dec absorbs the event", async () => {
    const base: Fixture = {
      name: "rounded absence 2 min control",
      summer: "family",
      rows: [
        R("A", "*", 1, "2026-12-15"),
        R("A", "x", 1, "2026-12-15"),
        R("A", "*", 1, "2026-12-16"),
        R("A", "x", 1, "2026-12-16"),
      ],
      events: [EV("A", "x", 1, "2026-12-16", "2026-12-16")],
      expect: { home: 1, series: 2, seriesDays: { "2026-12-15": 1, "2026-12-16": 1 }, ring: 1, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
    };
    await assertFixture(base);
  });
});

describe("ADR-0074 stored projections keep device identity (#1926)", () => {
  beforeEach(() => resetPrismaMock());

  const cases: Array<[Bucket, number]> = [
    ["A", 15],
    ["B", 55],
    ["", 15],
  ];
  const surfaces = ["legacy Home", "family Home", "legacy stored series", "family stored series", "archive tail"] as const;
  const rows = cases.flatMap(([bucket, expected]) => surfaces.map((surface) => [bucket, surface, expected] as const));

  it.each(rows)("%s %s preserves device identity", async (bucket, surface, expected) => {
    const tail = surface === "archive tail";
    const f: Fixture = tail
      ? {
          name: `archive tail ${bucket}`,
          summer: "family",
          timezone: "America/Los_Angeles",
          startDay: "2026-12-14",
          rows: [R("A", "*", 15, "2026-12-14"), R(bucket, "x", 40, "2026-12-14")],
          local: [],
          expect: exp(expected),
        }
      : {
          name: `${surface} ${bucket}`,
          summer: surface.startsWith("family") ? "family" : "legacy",
          rows: [R("A", "*", 15), R(bucket, "x", 40)],
          expect: exp(expected),
        };
    const { now, calendar } = await setup(f);
    if (tail) {
      const report = await usageSeriesReport(CHILD, 7, now, calendar);
      expect(report.archiveTail?.minutes, `archive tail minutes ${bucket}`).toBe(expected);
      expect(report.totalMinutes, `archive tail total ${bucket}`).toBe(expected);
    } else if (surface === "legacy Home" || surface === "family Home") {
      expect(await screenTimeTodayFromDb(CHILD, now, calendar), `${surface} ${bucket}`).toBe(expected);
    } else {
      const report = await usageSeriesReport(CHILD, 7, now, calendar);
      expect(report.totalMinutes, `${surface} ${bucket}`).toBe(expected);
    }
  });
});

describe("ADR-0074 extra controls (#1926)", () => {
  beforeEach(() => resetPrismaMock());

  const eventTimes = [
    ["2026-12-09T10:59:59.000Z", 0, 0, 0, 0],
    ["2026-12-09T11:00:00.000Z", 0, 0, 7, 1],
    ["2026-12-09T23:59:59.000Z", 0, 0, 7, 1],
    ["2026-12-10T00:00:00.000Z", 7, 7, 7, 1],
  ] as const;
  it.each(eventTimes)("legacy UTC seven-day total never counts an eighth date at %s", async (iso, expectedTotal, _fam, expectedApps, timelineCount) => {
    const f: Fixture = {
      name: `eighth date legacy ${iso}`,
      summer: "legacy",
      now: new Date("2026-12-16T11:00:00.000Z"),
      rows: [],
      events: [{ device: "A", app: "x", minutes: 7, ts: new Date(iso) }],
      expect: {
        series: 0, ring: 0,
        trend: { "2026-12-10": expectedTotal, [TODAY]: 0 },
        total: expectedTotal,
        appsTotal: expectedApps,
        timelineAppEvents: timelineCount,
      },
    };
    await assertFixture(f);
  });
  it.each(eventTimes)("family UTC calendar seven-day total at %s", async (iso, expectedTotal, _fam, _legacyApps, timelineCount) => {
    const f: Fixture = {
      name: `eighth date family ${iso}`,
      summer: "family",
      now: new Date("2026-12-16T11:00:00.000Z"),
      rows: [],
      events: [{ device: "A", app: "x", minutes: 7, ts: new Date(iso), usageLocalDay: iso.slice(0, 10) }],
      expect: {
        series: 0, ring: 0,
        trend: { "2026-12-10": expectedTotal, [TODAY]: 0 },
        total: expectedTotal,
        appsTotal: expectedTotal,
        timelineAppEvents: timelineCount,
      },
    };
    await assertFixture(f);
  });

  it("family calendar event today at 10:59 with no matching stored row: Insights 7/7, stored Home 0", async () => {
    const f: Fixture = {
      name: "family event today no stored row",
      summer: "family",
      now: new Date("2026-12-16T11:00:00.000Z"),
      rows: [],
      events: [{ device: "A", app: "x", minutes: 7, ts: new Date("2026-12-16T10:59:00.000Z"), usageLocalDay: TODAY }],
      expect: { home: 0, series: 0, ring: 7, trend: { [TODAY]: 7 }, total: 7, appsTotal: 7 },
    };
    await assertFixture(f);
  });
});

describe("ADR-0074 characterization and boundary controls (#1926)", () => {
  beforeEach(() => resetPrismaMock());

  const days = [10, 11, 12, 13, 14, 15, 16].map((d) => `2026-12-${d}`);

  it.each(["A", "B", ""] as Bucket[])(
    "summary and wellbeing stay on the frozen child-wide series when app 40 is on bucket %s",
    async (bucket) => {
      const rows: Stored[] = [];
      for (const day of days) {
        rows.push(R("A", "*", 15, day), R(bucket, "x", 40, day));
      }
      const f: Fixture = {
        name: `summary/wellbeing ${bucket}`,
        summer: "legacy",
        rows,
        dailyLimitMinutes: 60,
        expect: exp(0),
      };
      await setup(f);
      vi.useFakeTimers({ toFake: ["Date"] });
      vi.setSystemTime(NOW);
      try {
        const summary = await summarizeChildActivity(CHILD, 7);
        const wellbeing = await computeWellbeingScore(CHILD, "2026-W51", 7);
        expect(summary.totalAppMinutes, `summary total bucket ${bucket}`).toBe(280);
        expect(wellbeing.score, `wellbeing score bucket ${bucket}`).toBe(100);
      } finally {
        vi.useRealTimers();
      }
    },
  );

  const newYorkEventFixture = (ts: Date): Fixture => ({
    name: "New York boundary",
    summer: "family",
    timezone: "America/New_York",
    startDay: "2026-10-26",
    rows: [],
    local: [],
    events: [{ device: "A", app: "x", minutes: 7, ts, usageLocalDay: "2026-10-26" }],
    expect: exp(0),
  });

  const NEW_YORK_DATES = ["2026-10-26", "2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01"];
  const DUBAI_DATES = ["2026-10-26", "2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01"];

  async function recordedSurface(now: Date, expectedDates: string[]) {
    const insights = await buildChildInsights(CHILD, 7, { now });
    const trendDates = insights.trend.map((t) => t.day);
    return {
      datesOk: trendDates.join(",") === expectedDates.join(","),
      actualDates: trendDates.join(","),
      firstPoint: insights.trend.find((t) => t.day === expectedDates[0])?.minutes ?? -1,
      total: insights.totalAppMinutes,
      average: insights.avgDailyMinutes,
      appsTotal: insights.apps.reduce((sum, a) => sum + a.minutes, 0),
      timelineAppEvents: insights.timeline.filter((t) => t.kind === "app_usage").length,
    };
  }

  it("New York 25-hour window: 26 Oct event is counted in recorded time on both 1 Nov reads", async () => {
    const f = newYorkEventFixture(new Date("2026-10-26T04:10:00.000Z"));
    await setup(f);
    const early = await recordedSurface(new Date("2026-11-02T03:59:59.000Z"), NEW_YORK_DATES);
    const late = await recordedSurface(new Date("2026-11-02T04:30:00.000Z"), NEW_YORK_DATES);
    const failures: string[] = [];
    if (!early.datesOk) failures.push(`early trend dates: expected ${NEW_YORK_DATES.join(",")}, got ${early.actualDates}`);
    if (!late.datesOk) failures.push(`late trend dates: expected ${NEW_YORK_DATES.join(",")}, got ${late.actualDates}`);
    if (early.firstPoint !== 7) failures.push(`early first point: expected 7, got ${early.firstPoint}`);
    if (early.total !== 7) failures.push(`early total: expected 7, got ${early.total}`);
    if (early.average !== 1) failures.push(`early average: expected 1, got ${early.average}`);
    if (early.appsTotal !== 7) failures.push(`early app list: expected 7, got ${early.appsTotal}`);
    if (early.timelineAppEvents !== 1) failures.push(`early timeline app events: expected 1, got ${early.timelineAppEvents}`);
    if (late.firstPoint !== 7) failures.push(`late first point: expected 7, got ${late.firstPoint}`);
    if (late.total !== 7) failures.push(`late total: expected 7, got ${late.total}`);
    if (late.average !== 1) failures.push(`late average: expected 1, got ${late.average}`);
    if (late.appsTotal !== 7) failures.push(`late app list: expected 7, got ${late.appsTotal}`);
    if (late.timelineAppEvents !== 0) failures.push(`late timeline app events: expected 0, got ${late.timelineAppEvents}`);
    assertNoMismatches("New York 25-hour recorded surfaces", failures);
  });

  it("New York event at the 04:30Z cutoff is included exactly once", async () => {
    const f = newYorkEventFixture(new Date("2026-10-26T04:30:00.000Z"));
    await setup(f);
    const late = await recordedSurface(new Date("2026-11-02T04:30:00.000Z"), NEW_YORK_DATES);
    const failures: string[] = [];
    if (!late.datesOk) failures.push(`trend dates: expected ${NEW_YORK_DATES.join(",")}, got ${late.actualDates}`);
    if (late.firstPoint !== 7) failures.push(`first point: expected 7, got ${late.firstPoint}`);
    if (late.total !== 7) failures.push(`total: expected 7, got ${late.total}`);
    if (late.average !== 1) failures.push(`average: expected 1, got ${late.average}`);
    if (late.appsTotal !== 7) failures.push(`app list: expected 7, got ${late.appsTotal}`);
    if (late.timelineAppEvents !== 1) failures.push(`timeline app events: expected 1, got ${late.timelineAppEvents}`);
    assertNoMismatches("New York cutoff event", failures);
  });

  const STORED_DUBAI_DATES = ["2026-10-27", "2026-10-28", "2026-10-29", "2026-10-30", "2026-10-31", "2026-11-01", "2026-11-02"];

  it("New York stored-only local 7-minute row: six zeros then seven, ordered 26 Oct–1 Nov", async () => {
    const f: Fixture = {
      name: "New York stored-only 7-min row",
      summer: "family",
      timezone: "America/New_York",
      startDay: "2026-10-26",
      now: new Date("2026-11-02T03:59:59.000Z"),
      windowDays: NEW_YORK_DATES,
      rows: [R("A", "x", 7, "2026-11-01")],
      expect: {
        home: 7,
        series: 7,
        seriesDays: { "2026-11-01": 7 },
        ring: 7,
        trend: { "2026-10-26": 0, "2026-10-27": 0, "2026-10-28": 0, "2026-10-29": 0, "2026-10-30": 0, "2026-10-31": 0, "2026-11-01": 7 },
        total: 7,
        avg: 1,
        appsTotal: 7,
      },
    };
    await assertFixture(f);
  });

  it("Dubai stored-only local 7-minute row: six zeros then seven, ordered 27 Oct–2 Nov", async () => {
    const f: Fixture = {
      name: "Dubai stored-only 7-min row",
      summer: "family",
      timezone: "Asia/Dubai",
      startDay: "2026-10-27",
      now: new Date("2026-11-02T10:00:00.000Z"),
      windowDays: STORED_DUBAI_DATES,
      rows: [R("A", "x", 7, "2026-11-02")],
      expect: {
        home: 7,
        series: 7,
        seriesDays: { "2026-11-02": 7 },
        ring: 7,
        trend: { "2026-10-27": 0, "2026-10-28": 0, "2026-10-29": 0, "2026-10-30": 0, "2026-10-31": 0, "2026-11-01": 0, "2026-11-02": 7 },
        total: 7,
        avg: 1,
        appsTotal: 7,
      },
    };
    await assertFixture(f);
  });

  it("Dubai same-time control gives 7 / 7", async () => {
    const f: Fixture = {
      name: "Dubai control",
      summer: "family",
      timezone: "Asia/Dubai",
      startDay: "2026-10-26",
      rows: [],
      local: [],
      events: [{ device: "A", app: "x", minutes: 7, ts: new Date("2026-10-26T04:10:00.000Z"), usageLocalDay: "2026-10-26" }],
      expect: exp(0),
    };
    await setup(f);
    const control = await recordedSurface(new Date("2026-11-01T16:00:00.000Z"), DUBAI_DATES);
    const failures: string[] = [];
    if (!control.datesOk) failures.push(`trend dates: expected ${DUBAI_DATES.join(",")}, got ${control.actualDates}`);
    if (control.firstPoint !== 7) failures.push(`first point: expected 7, got ${control.firstPoint}`);
    if (control.total !== 7) failures.push(`total: expected 7, got ${control.total}`);
    if (control.average !== 1) failures.push(`average: expected 1, got ${control.average}`);
    if (control.appsTotal !== 7) failures.push(`app list: expected 7, got ${control.appsTotal}`);
    if (control.timelineAppEvents !== 1) failures.push(`timeline app events: expected 1, got ${control.timelineAppEvents}`);
    assertNoMismatches("Dubai control surfaces", failures);
  });
});
