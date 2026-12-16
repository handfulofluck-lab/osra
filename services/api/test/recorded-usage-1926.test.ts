import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildChildInsights } from "../src/lib/insightsV2.js";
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
  ring?: number | null;
  trend: Record<string, number>;
  total: number;
  appsTotal?: number;
};
type Fixture = {
  name: string;
  summer: "legacy" | "family";
  rows: Stored[];
  events?: Ev[];
  now?: Date;
  startDay?: string;
  timezone?: string;
  local?: Stored[];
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
    devices: [],
  });
  prismaMock.deviceCommand.findMany.mockResolvedValue([]);
  prismaMock.deviceApp.findMany.mockResolvedValue([]);
  prismaMock.ruleSet.findUnique.mockResolvedValue(null);
  prismaMock.socialEvent.findMany.mockResolvedValue([]);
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
  prismaMock.activityEvent.findMany.mockImplementation(async (arg: { where?: { ts?: { gte?: Date } } }) =>
    events
      .filter((e) => !arg?.where?.ts?.gte || e.ts.getTime() >= arg.where.ts.gte.getTime())
      .map((e) => ({ ...e })),
  );
  const calendar = family ? await readFamilyUsageCalendar(CHILD) : null;
  return { now, calendar };
}

async function assertFixture(f: Fixture) {
  const { now, calendar } = await setup(f);
  const todayKey = now.toISOString().slice(0, 10);
  const expected = f.expect;

  if (expected.home !== null && expected.home !== undefined) {
    expect(await screenTimeTodayFromDb(CHILD, now, calendar), `${f.name} Home`).toBe(expected.home);
  }
  const report = await usageSeriesReport(CHILD, 7, now, calendar);
  expect(report.totalMinutes, `${f.name} stored series total`).toBe(expected.series);
  const insights = await buildChildInsights(CHILD, 7, { now });
  if (expected.ring !== null && expected.ring !== undefined) {
    expect(insights.limitRings.daily.usedMinutes, `${f.name} ring`).toBe(expected.ring);
  }
  const trendByDay = Object.fromEntries(insights.trend.map((t) => [t.day, t.minutes]));
  for (const [day, value] of Object.entries(expected.trend)) {
    expect(trendByDay[day], `${f.name} trend ${day}`).toBe(value);
  }
  if (todayKey in expected.trend) {
    expect(trendByDay[todayKey], `${f.name} today trend`).toBe(expected.trend[todayKey]);
  }
  expect(insights.totalAppMinutes, `${f.name} 7-day total`).toBe(expected.total);
  if (expected.appsTotal !== undefined) {
    expect(insights.apps.reduce((n, a) => n + a.minutes, 0), `${f.name} app list`).toBe(expected.appsTotal);
  }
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
      expect: { home: 40, series: 40, ring: 70, trend: { [TODAY]: 70 }, total: 70 },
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
      name: "rollover apps4+6 *10 (two past dates)",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [
        R("A", "*", 5, "2026-12-15"),
        R("A", "x", 4, "2026-12-15"),
        R("A", "y", 1, "2026-12-15"),
        R("A", "*", 5, "2026-12-16"),
        R("A", "x", 1, "2026-12-16"),
        R("A", "y", 4, "2026-12-16"),
      ],
      expect: { series: 10, trend: { "2026-12-15": 5, "2026-12-16": 5 }, total: 10, appsTotal: 10 },
    },
    {
      name: "rollover apps5+5 *10",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [
        R("A", "*", 5, "2026-12-15"),
        R("A", "x", 6, "2026-12-15"),
        R("A", "*", 5, "2026-12-16"),
        R("A", "x", 4, "2026-12-16"),
      ],
      expect: { series: 10, trend: { "2026-12-15": 5, "2026-12-16": 5 }, total: 10, appsTotal: 10 },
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
      expect: { series: 10, trend: { "2026-12-15": 5, "2026-12-16": 5 }, total: 10, appsTotal: 10 },
    },
    {
      name: "rollover apps5+5 no *",
      summer: "family",
      now: new Date("2026-12-17T12:00:00.000Z"),
      rows: [R("A", "x", 6, "2026-12-15"), R("A", "x", 4, "2026-12-16")],
      expect: { series: 10, trend: { "2026-12-15": 6, "2026-12-16": 4 }, total: 10, appsTotal: 10 },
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
      expect: { series: 2, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
    },
    {
      name: "midnight 23:57-00:02 apps 2+0 * 1,1",
      summer: "family",
      rows: [R("A", "*", 1, "2026-12-15"), R("A", "*", 1, "2026-12-16")],
      expect: { series: 2, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 0 },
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
      expect: { series: 2, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
    },
    {
      name: "midnight 00:00-00:05 apps 1+1 * 0,2",
      summer: "family",
      rows: [
        R("A", "*", 2, "2026-12-16"),
        R("A", "x", 1, "2026-12-16"),
        R("A", "y", 1, "2026-12-16"),
      ],
      expect: { series: 2, trend: { "2026-12-15": 0, "2026-12-16": 2 }, total: 2, appsTotal: 2 },
    },
  ];
  it.each(midnight)("reads on both child date and next day: $name", async (base) => {
    await assertFixture(base);
    await assertFixture({ ...base, name: `${base.name} (read 17 Dec)`, now: new Date("2026-12-17T12:00:00.000Z") });
  });

  it("rounded-absence control: 1-minute window loads 15 Dec; separate 16 Dec event counts as estimate", async () => {
    const base: Fixture = {
      name: "rounded absence 1 min",
      summer: "family",
      rows: [R("A", "*", 1, "2026-12-15"), R("A", "x", 1, "2026-12-15")],
      events: [EV("A", "x", 1, "2026-12-16")],
      expect: { home: 0, series: 1, ring: 1, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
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
      events: [EV("A", "x", 1, "2026-12-16")],
      expect: { home: 1, series: 2, ring: 1, trend: { "2026-12-15": 1, "2026-12-16": 1 }, total: 2, appsTotal: 2 },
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
  it.each(cases)("legacy and family Home + stored series for app on bucket %s", async (bucket, expected) => {
    for (const summer of ["legacy", "family"] as const) {
      const f: Fixture = {
        name: `${summer} projection ${bucket}`,
        summer,
        rows: [R("A", "*", 15), R(bucket, "x", 40)],
        expect: exp(expected),
      };
      const { now, calendar } = await setup(f);
      expect(await screenTimeTodayFromDb(CHILD, now, calendar), `${summer} Home ${bucket}`).toBe(expected);
      const report = await usageSeriesReport(CHILD, 7, now, calendar);
      expect(report.totalMinutes, `${summer} stored series ${bucket}`).toBe(expected);
    }
  });

  it.each(cases)("separately read UTC archive tail keeps identity for bucket %s", async (bucket, expected) => {
    const f: Fixture = {
      name: `archive tail ${bucket}`,
      summer: "family",
      timezone: "America/Los_Angeles",
      startDay: "2026-12-14",
      rows: [R("A", "*", 15, "2026-12-14"), R(bucket, "x", 40, "2026-12-14")],
      local: [],
      expect: exp(expected),
    };
    const { now, calendar } = await setup(f);
    const report = await usageSeriesReport(CHILD, 7, now, calendar);
    expect(report.archiveTail?.minutes, `archive tail minutes ${bucket}`).toBe(expected);
    expect(report.totalMinutes, `archive tail total ${bucket}`).toBe(expected);
  });
});

describe("ADR-0074 extra controls (#1926)", () => {
  beforeEach(() => resetPrismaMock());

  const eventTimes = [
    ["2026-12-09T10:59:59.000Z", 0, 0],
    ["2026-12-09T11:00:00.000Z", 0, 0],
    ["2026-12-09T23:59:59.000Z", 0, 0],
    ["2026-12-10T00:00:00.000Z", 7, 7],
  ] as const;
  it.each(eventTimes)("legacy UTC seven-day total never counts an eighth date at %s", async (iso, expectedTotal) => {
    const f: Fixture = {
      name: `eighth date legacy ${iso}`,
      summer: "legacy",
      now: new Date("2026-12-16T11:00:00.000Z"),
      rows: [],
      events: [{ device: "A", app: "x", minutes: 7, ts: new Date(iso) }],
      expect: { series: 0, ring: 0, trend: { "2026-12-10": expectedTotal, [TODAY]: 0 }, total: expectedTotal, appsTotal: expectedTotal },
    };
    await assertFixture(f);
  });
  it.each(eventTimes)("family UTC calendar seven-day total at %s", async (iso, expectedTotal) => {
    const f: Fixture = {
      name: `eighth date family ${iso}`,
      summer: "family",
      now: new Date("2026-12-16T11:00:00.000Z"),
      rows: [],
      events: [{ device: "A", app: "x", minutes: 7, ts: new Date(iso), usageLocalDay: iso.slice(0, 10) }],
      expect: { series: 0, ring: 0, trend: { "2026-12-10": expectedTotal, [TODAY]: 0 }, total: expectedTotal, appsTotal: expectedTotal },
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
