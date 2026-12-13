import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { blockedHistoryDomainFilter, isAutoBlockedAppDomainHidden } from "./appDomains.js";
import { getRedis, publishJson } from "../redis.js";
import { markDeviceRevoked } from "./deviceRevocation.js";
import { wakeRevokedDeviceDetached } from "./push/notify.js";
import { stripAlertLocation } from "./alertLocation.js";
import { hostOf, isExcludedSiteHost, siteVisitRetentionDays, SUGGESTIVE_SITE_CATEGORY } from "./siteNames.js";
import { isValidTimeZone, localParts } from "./digestSchedule.js";
import {
  allocateMinutesProportionally,
  localMidnightUtc,
  splitIntervalAcrossLocalDays,
  splitWindowAtCutover,
  type ValidatedUsageWindow,
} from "./usageWindows.js";

/**
 * Phase 2c (ADR-0013): the durable usage model.
 *
 *  - `AppUsageDaily` (child × device × UTC day × app → minutes) is written incrementally at ingestion
 *    and reconciled from `ActivityEvent` by the nightly rollup, so a weekly report is correct after a
 *    Redis flush and after raw events age out. `app = "*"` is the device-reported day total.
 *  - `WebVisit` is one row per URL event, so browsing history is a query, not a JSON scan.
 *  - Retention: raw rows (`ActivityEvent`, `WebVisit`, `SocialEvent`) are deleted after `RETENTION_DAYS`
 *    (default 90) and `LocationPing` after `LOCATION_RETENTION_DAYS` (default 30, ADR-0028 decision 5);
 *    rollups after `ROLLUP_RETENTION_DAYS` (default 365).
 *  - Erasure: `eraseChildData()` is the one place that lists every child-scoped table and Redis key,
 *    so a GDPR delete leaves zero rows and no orphaned keys.
 *
 * `AppUsageLocalDaily` stores family calendar date labels. Local activity rollups and their raw source
 * events commit together, so the legacy nightly repair only scans rows without a local date.
 * All instants are bound from JS (never `NOW()` in SQL — issue #53).
 */

/** Device-reported day total (telemetry `totalMinutes`), kept apart from per-app rows. */
export const DEVICE_TOTAL_APP = "*";

/** A phone cannot sensibly report more apps than this in one tick; beyond it the payload is a bug. */
const MAX_APP_USAGE_ENTRIES = 300;

/** Every minute of one day: a larger per-app figure is a broken counter, not a longer day. */
const MAX_MINUTES_PER_DAY = 1440;

const MS_PER_DAY = 86_400_000;

export function retentionDays(env: NodeJS.ProcessEnv = process.env): number {
  const n = Number(env.RETENTION_DAYS ?? 90);
  return Number.isInteger(n) && n >= 7 ? n : 90;
}

/**
 * Location history has its own, shorter window (ADR-0028 decision 5, Karim 2026-10-20): 30 days over
 * the 90-day default for the other raw tables. `LOCATION_RETENTION_DAYS` may lower or raise it, but
 * never past `RETENTION_DAYS` — the job must not keep one table longer than the window that governs
 * the rest. An unusable value takes the product default, itself capped by the raw window; the two
 * cases are separate so the fallback does not depend on clamp order.
 */
export function locationRetentionDays(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.LOCATION_RETENTION_DAYS;
  const n = Number(raw);
  if (raw === undefined || String(raw).trim() === "" || !Number.isInteger(n)) return Math.min(30, retentionDays(env));
  return Math.min(Math.max(n, 7), retentionDays(env));
}

/**
 * Alerts have their own window (Play decision 10 B, Karim 2026-11-11): **365 days**, longer than the raw
 * tables because an alert is the record a parent may need months later. `ALERT_RETENTION_DAYS` may lower it
 * but never raise it, the same rule location follows, so a mistyped override cannot make the product keep a
 * child's alerts forever, and the 7-day floor matches the other raw windows: a mistyped `1` must not wipe a
 * parent's alert history every night. An unusable value takes the product default.
 */
export function alertRetentionDays(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.ALERT_RETENTION_DAYS;
  const n = Number(raw);
  if (raw === undefined || String(raw).trim() === "" || !Number.isInteger(n)) return 365;
  return Math.min(Math.max(n, 7), 365);
}

export function rollupRetentionDays(env: NodeJS.ProcessEnv = process.env): number {
  const n = Number(env.ROLLUP_RETENTION_DAYS ?? 365);
  return Number.isInteger(n) && n >= retentionDays(env) ? n : 365;
}

/** UTC calendar day of an instant, as a Date at 00:00:00Z (what a `@db.Date` column stores). */
export function utcDay(at: Date = new Date()): Date {
  return new Date(Date.UTC(at.getUTCFullYear(), at.getUTCMonth(), at.getUTCDate()));
}

/** The date label stored in PostgreSQL for the family's calendar. */
export function usageDay(at: Date, timeZone?: string | null): Date {
  if (!timeZone || timeZone === "UTC") return utcDay(at);
  try {
    return new Date(`${localParts(at, timeZone).date}T00:00:00.000Z`);
  } catch {
    return utcDay(at);
  }
}

export function dayKey(day: Date): string {
  return day.toISOString().slice(0, 10);
}

type IncomingEvent = { ts?: string; type: string; payload: Record<string, unknown> };

/** Minutes per (day, app) from app_usage events, ignoring live heartbeats; hosts from url events. */
export function bucketEvents(events: IncomingEvent[], timeZone?: string | null): {
  usage: Map<string, { day: Date; app: string; minutes: number }>;
  visits: Array<{ ts: Date; domain: string; url: string; blocked: boolean; category: string }>;
} {
  const usage = new Map<string, { day: Date; app: string; minutes: number }>();
  const visits: Array<{ ts: Date; domain: string; url: string; blocked: boolean; category: string }> = [];
  for (const e of events) {
    const p = e.payload ?? {};
    const ts = e.ts ? new Date(e.ts) : new Date();
    if (Number.isNaN(ts.getTime())) continue;
    if (e.type === "app_usage") {
      if (p.live === true) continue;
      const minutes = typeof p.minutes === "number" && Number.isFinite(p.minutes) ? Math.max(0, Math.round(p.minutes)) : 0;
      if (minutes === 0) continue;
      const app = typeof p.app === "string" && p.app ? p.app.slice(0, 200) : "unknown";
      const day = usageDay(ts, timeZone);
      const key = `${dayKey(day)}|${app}`;
      const cur = usage.get(key);
      if (cur) cur.minutes += minutes;
      else usage.set(key, { day, app, minutes });
    } else if (e.type === "url") {
      // #841 (Fable B1, Antigravity's direct-call finding): `bucketEvents` is also reached through
      // `recordActivityUsage` without the route's gate, so the reduction has to live here too: the host
      // only, never a path or query, and an address with no host is not a visit at all.
      const rawUrl = typeof p.url === "string" ? p.url : "";
      const rawDomain = typeof p.domain === "string" && p.domain ? p.domain : "";
      const host = hostOf(rawDomain || rawUrl).slice(0, 253);
      if (!host) continue;
      visits.push({
        ts,
        domain: host,
        url: host,
        blocked: p.blocked === true,
        category: typeof p.category === "string" ? p.category.slice(0, 64) : "",
      });
    }
  }
  return { usage, visits };
}

/** Upsert-increment one (child, device, day, app) row. */
async function addMinutes(childId: string, deviceId: string, day: Date, app: string, minutes: number, db: Prisma.TransactionClient = prisma): Promise<void> {
  await db.appUsageDaily.upsert({
    where: { childId_deviceId_day_app: { childId, deviceId, day, app } },
    create: { childId, deviceId, day, app, minutes },
    update: { minutes: { increment: minutes } },
  });
}

type DailyMinutes = { day: Date; app: string; minutes: number };

export interface ResolvedUsageCutover {
  startDay: Date | null;
  cutoverAt: Date | null;
}

export async function resolveUsageCutoverInTx(
  tx: Prisma.TransactionClient,
  childId: string,
  calendar: FamilyUsageCalendar,
): Promise<ResolvedUsageCutover> {
  if (calendar.startDay) {
    return {
      startDay: calendar.startDay,
      cutoverAt: calendar.cutoverAt ?? localMidnightUtc(calendar.startDay, calendar.timeZone),
    };
  }
  // Serialize first-time cutover establishment per child across all usage writers
  // (`recordActivityUsage`, `recordUsageTelemetry`, `recordUsageTelemetryWindows`).
  // Callers that also acquire a per-device lock (`usage-telemetry:${deviceId}`) MUST
  // call this helper BEFORE acquiring the device lock (strict child -> device order).
  await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`usage-cutover:${childId}`}))`;
  const freshChild = await tx.child.findUnique({
    where: { id: childId },
    select: { usageLocalStartDay: true, usageCutoverAt: true },
  });
  const startDay = freshChild?.usageLocalStartDay ?? null;
  const cutoverAt = freshChild?.usageCutoverAt ?? (startDay ? localMidnightUtc(startDay, calendar.timeZone) : null);
  return { startDay, cutoverAt };
}

async function addLocalMinutes(
  db: Prisma.TransactionClient,
  childId: string,
  deviceId: string,
  day: Date,
  rows: Iterable<DailyMinutes>,
  column: "telemetryMinutes" | "activityMinutes",
  cutoverAt?: Date | null,
): Promise<void> {
  await db.child.updateMany({
    where: { id: childId, usageLocalStartDay: null, usageCutoverAt: null },
    data: {
      usageLocalStartDay: day,
      ...(cutoverAt ? { usageCutoverAt: cutoverAt } : {}),
    },
  });
  for (const { day: rowDay, app, minutes } of rows) {
    await db.appUsageLocalDaily.upsert({
      where: { childId_deviceId_day_app: { childId, deviceId, day: rowDay, app } },
      create: { childId, deviceId, day: rowDay, app, [column]: minutes },
      update: { [column]: { increment: minutes } },
    });
  }
}

/**
 * #830 gating for the raw log: the same rule the `WebVisit` write uses, applied before
 * `ActivityEvent` stores anything. Returns the events that may be kept, with a `url` event's payload
 * reduced to the host — so a full address with a path or query never lands in the table a parent reads
 * through `GET /v1/reports/activity?type=url`. While the flag is off an unblocked name is dropped
 * here, not only at the rollup; a blocked attempt stays because it is the parent's rule reporting
 * itself. Excluded hosts are dropped in both states.
 */
export function gateActivityEvents<T extends { type: string; payload: Record<string, unknown> }>(events: T[], siteNames: boolean): T[] {
  const kept: T[] = [];
  for (const event of events) {
    if (event.type !== "url") {
      kept.push(event);
      continue;
    }
    const p = event.payload ?? {};
    const raw = typeof p.url === "string" && p.url ? p.url : typeof p.domain === "string" ? p.domain : "";
    const host = hostOf(raw).slice(0, 253);
    if (!host || isExcludedSiteHost(host)) continue;
    // Claude's ruling on #841 finding 5: with the flag off, no host is stored anywhere — a blocked
    // attempt included. Its count reaches the parent through the alert, which is gated separately below.
    if (!siteNames) continue;
    const blocked = p.blocked === true;
    const payload: Record<string, unknown> = { url: host, domain: host, blocked };
    if (typeof p.category === "string" && p.category) payload.category = p.category.slice(0, 64);
    kept.push({ ...event, payload });
  }
  return kept;
}

/** Ingestion hook: fold a device's activity batch into the rollup tables. Best-effort per row. */
export async function recordActivityUsage(
  childId: string,
  deviceId: string,
  events: IncomingEvent[],
  options: {
    siteNames?: boolean;
    calendar?: FamilyUsageCalendar | null;
    at?: Date;
    tx?: Prisma.TransactionClient;
    cutoverResolved?: boolean;
  } = {},
): Promise<{ usageRows: number; visits: number }> {
  const { calendar } = options;
  const at = options.at ?? new Date();
  const dated = events.map((event) => ({ ...event, ts: event.ts ?? at.toISOString() }));
  const { usage, visits } = bucketEvents(dated, calendar?.timeZone);
  if (calendar && usage.size) {
    const applyActivityCalendar = async (tx: Prisma.TransactionClient) => {
      const resolved = options.cutoverResolved
        ? {
            startDay: calendar.startDay,
            cutoverAt:
              calendar.cutoverAt ??
              (calendar.startDay ? localMidnightUtc(calendar.startDay, calendar.timeZone) : null),
          }
        : await resolveUsageCutoverInTx(tx, childId, calendar);
      const startDay = resolved.startDay ?? usageDay(at, calendar.timeZone);
      const cutoverAt = resolved.cutoverAt ?? localMidnightUtc(startDay, calendar.timeZone);
      const postCutoverEvents = dated.filter((e) => new Date(e.ts).getTime() >= cutoverAt.getTime());
      const preCutoverEvents = dated.filter((e) => new Date(e.ts).getTime() < cutoverAt.getTime());
      const local = [...bucketEvents(postCutoverEvents, calendar.timeZone).usage.values()];
      if (local.length) {
        await addLocalMinutes(tx, childId, deviceId, startDay, local, "activityMinutes", cutoverAt);
      }
      for (const { day, app, minutes } of bucketEvents(preCutoverEvents).usage.values()) {
        await addMinutes(childId, deviceId, day, app, minutes, tx);
      }
    };
    if (options.tx) await applyActivityCalendar(options.tx);
    else await prisma.$transaction((tx) => applyActivityCalendar(tx));
  } else {
    for (const { day, app, minutes } of usage.values()) await addMinutes(childId, deviceId, day, app, minutes, options.tx);
  }
  // #830 gating (Fable B1, Claude's conditions): with the flag off, a name that was not blocked never
  // becomes a row — the server drops it even if a phone sends it. A blocked attempt is not browsing
  // history (it is the parent's own rule reporting itself), so it stays. The exclusion list applies in
  // both states: our API, the enforcement hosts and the OS connectivity checks are not sites the child
  // visited.
  // Claude's ruling on #841 finding 5: while the flag is off, **no host** is stored — visited or blocked.
  // The blocked attempt still reaches the parent as a count (the alert row), with no name attached.
  const keep = options.siteNames === true
    ? visits.filter((v) => v.domain !== "unknown" && !isExcludedSiteHost(v.domain))
    : [];
  if (keep.length > 0) {
    await (options.tx ?? prisma).webVisit.createMany({ data: keep.map((v) => ({ childId, deviceId, ...v })) });
  }
  return { usageRows: usage.size, visits: keep.length };
}

/**
 * Ingestion hook (#830/S1): the per-app minutes a phone reports in telemetry, folded into the same
 * `AppUsageDaily` rows the activity path writes.
 *
 * Until this existed the *only* per-app writer was [recordActivityUsage], which is fed by **persistent**
 * activity events — and the child's only event producer marks its `app_usage` events `live`, which
 * `routes/devices.ts` filters out of the persistent path on purpose (BUG-002). So `apps` was empty for
 * every family on every device, while the day total (from `totalMinutes`) was right. That is exactly the
 * "22 minutes, no breakdown" a parent saw on the Flip4.
 *
 * The total has its own `*` row. Entries are bounded and a malformed item does not reject the report.
 */
export async function recordUsageTelemetry(
  childId: string,
  deviceId: string,
  totalMinutes: number,
  entries: ReadonlyArray<{ packageId: string; minutes: number }>,
  at: Date,
  calendar: FamilyUsageCalendar | null,
): Promise<void> {
  const day = usageDay(at, calendar?.timeZone);
  const rows: DailyMinutes[] = [];
  if (totalMinutes > 0) rows.push({ day, app: DEVICE_TOTAL_APP, minutes: Math.round(totalMinutes) });
  for (const entry of entries.slice(0, MAX_APP_USAGE_ENTRIES)) {
    // N1 (Antigravity's review of #901): the same bounds `bucketEvents` applies — a 200-character package id
    // and a 1440-minute ceiling, which is every minute of one day. Without them an oversized float reaches an
    // `Int` column and a long id reaches a `text` one; neither should be able to fail the heartbeat.
    const app = typeof entry?.packageId === "string" ? entry.packageId.trim().slice(0, 200) : "";
    const raw = typeof entry?.minutes === "number" && Number.isFinite(entry.minutes) ? Math.round(entry.minutes) : 0;
    const minutes = Math.min(raw, MAX_MINUTES_PER_DAY);
    if (!app || app === DEVICE_TOTAL_APP || !(minutes > 0)) continue;
    rows.push({ day, app, minutes });
  }
  if (!rows.length) return;
  if (calendar) {
    await prisma.$transaction(async (tx) => {
      const resolved = await resolveUsageCutoverInTx(tx, childId, calendar);
      const startDay = resolved.startDay ?? day;
      const cutoverAt = resolved.cutoverAt ?? localMidnightUtc(startDay, calendar.timeZone);
      if (at.getTime() >= cutoverAt.getTime()) {
        await addLocalMinutes(tx, childId, deviceId, startDay, rows, "telemetryMinutes", cutoverAt);
      } else {
        const archiveDay = utcDay(at);
        for (const row of rows) {
          await addMinutes(childId, deviceId, archiveDay, row.app, row.minutes, tx);
        }
      }
    });
  } else {
    for (const row of rows) await addMinutes(childId, deviceId, row.day, row.app, row.minutes);
  }
}

/** Process counter for #1729 overlapping-window refusals (counter-only observability, zero content). */
let usageWindowOverlapRejectedCount = 0;

export function getUsageWindowOverlapRejectedCount(): number {
  return usageWindowOverlapRejectedCount;
}

export function resetUsageWindowOverlapRejectedCountForTest(): void {
  usageWindowOverlapRejectedCount = 0;
}

export interface UsageWindowsIngestResult {
  accepted: number;
  duplicate: number;
  overlapRejected: number;
  acceptedTodayUtcMinutes: number;
}

function buildWindowDailyRows(
  window: ValidatedUsageWindow,
  timeZone?: string | null,
): DailyMinutes[] {
  const segments = splitIntervalAcrossLocalDays(window.startedAt, window.endedAt, timeZone);
  const aggregated = new Map<string, DailyMinutes>();
  const add = (day: Date, app: string, minutes: number) => {
    if (minutes <= 0) return;
    const key = `${dayKey(day)}|${app}`;
    const existing = aggregated.get(key);
    if (existing) existing.minutes += minutes;
    else aggregated.set(key, { day, app, minutes });
  };

  if (window.totalMinutes > 0) {
    const splitTotal = allocateMinutesProportionally(Math.min(Math.round(window.totalMinutes), MAX_MINUTES_PER_DAY), segments);
    for (let i = 0; i < segments.length; i += 1) {
      add(segments[i].day, DEVICE_TOTAL_APP, splitTotal[i]);
    }
  }

  for (const entry of window.appUsage.slice(0, MAX_APP_USAGE_ENTRIES)) {
    const app = typeof entry?.packageId === "string" ? entry.packageId.trim().slice(0, 200) : "";
    const raw = typeof entry?.minutes === "number" && Number.isFinite(entry.minutes) ? Math.round(entry.minutes) : 0;
    const minutes = Math.min(raw, MAX_MINUTES_PER_DAY);
    if (!app || app === DEVICE_TOTAL_APP || !(minutes > 0)) continue;
    const splitApp = allocateMinutesProportionally(minutes, segments);
    for (let i = 0; i < segments.length; i += 1) {
      add(segments[i].day, app, splitApp[i]);
    }
  }

  return [...aggregated.values()];
}

/**
 * #1729: ingests dated telemetry windows inside one transaction per batch with two server-side guards:
 *  1. Exact `(deviceId, windowId)` idempotence (replays after dropped HTTP responses add 0 minutes).
 *  2. Per-device overlap refusal (a window whose `[startedAt, endedAt)` overlaps an already-accepted
 *     window for the same device is refused, adding 0 minutes and incrementing only a counter).
 *
 * Each accepted window is proportionally split across `calendar.timeZone` (or UTC when `calendar == null`)
 * using millisecond overlap and largest-remainder rounding, then written in the same transaction as its
 * `UsageTelemetryWindow` row.
 */
export async function recordUsageTelemetryWindows(
  childId: string,
  deviceId: string,
  windows: ReadonlyArray<ValidatedUsageWindow>,
  at: Date,
  calendar: FamilyUsageCalendar | null,
): Promise<UsageWindowsIngestResult> {
  if (windows.length === 0) {
    return { accepted: 0, duplicate: 0, overlapRejected: 0, acceptedTodayUtcMinutes: 0 };
  }
  const todayUtcKey = dayKey(utcDay(at));

  return prisma.$transaction(async (tx) => {
    // Serialize cross-device and mixed-writer cutover establishment per child before acquiring
    // the per-device lock (strict child -> device lock order, deadlock-free) so concurrent
    // writers reading `usageLocalStartDay = null` cannot move the cutover backward (Codex #1837).
    const initialCutover = calendar
      ? await resolveUsageCutoverInTx(tx, childId, calendar)
      : { startDay: null, cutoverAt: null };
    let activeStartDay = initialCutover.startDay;
    let activeCutoverAt = initialCutover.cutoverAt;
    // Serialize concurrent uploads from the same device so two parallel retries cannot race the overlap check.
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`usage-telemetry:${deviceId}`}))`;

    let accepted = 0;
    let duplicate = 0;
    let overlapRejected = 0;
    let acceptedTodayUtcMinutes = 0;

    for (const w of windows) {
      const existingById = await tx.usageTelemetryWindow.findUnique({
        where: { deviceId_windowId: { deviceId, windowId: w.windowId } },
        select: { windowId: true },
      });
      if (existingById) {
        duplicate += 1;
        continue;
      }

      const overlapWhere =
        w.startedAt.getTime() < w.endedAt.getTime()
          ? { deviceId, startedAt: { lt: w.endedAt }, endedAt: { gt: w.startedAt } }
          : { deviceId, startedAt: { lte: w.startedAt }, endedAt: { gte: w.startedAt } };
      const overlapping = await tx.usageTelemetryWindow.findFirst({
        where: overlapWhere,
        select: { windowId: true },
      });
      if (overlapping) {
        overlapRejected += 1;
        usageWindowOverlapRejectedCount += 1;
        continue;
      }

      await tx.usageTelemetryWindow.create({
        data: {
          deviceId,
          windowId: w.windowId,
          childId,
          childLocalDate: w.childLocalDate,
          startedAt: w.startedAt,
          endedAt: w.endedAt,
        },
      });
      accepted += 1;

      if (calendar) {
        if (activeStartDay && activeCutoverAt) {
          // Claude ADR-0061 cutover rulings (7666042652 / 7667329465): split strictly against the
          // stored immutable UTC cutover instant (never recompute from startDay + current zone).
          // Pre-cutover goes to legacy `AppUsageDaily` split at UTC midnight (keyed by UTC date);
          // at/after cutover goes to `AppUsageLocalDaily` split at family midnight in the current zone.
          const { archive, local } = splitWindowAtCutover(w, activeCutoverAt);
          if (archive) {
            const archiveRows = buildWindowDailyRows(archive, "UTC");
            for (const row of archiveRows) {
              await addMinutes(childId, deviceId, row.day, row.app, row.minutes, tx);
            }
          }
          if (local) {
            const localRows = buildWindowDailyRows(local, calendar.timeZone);
            if (localRows.length > 0) {
              await addLocalMinutes(tx, childId, deviceId, activeStartDay, localRows, "telemetryMinutes", activeCutoverAt);
            }
          }
        } else {
          const localRows = buildWindowDailyRows(w, calendar.timeZone);
          if (localRows.length > 0) {
            let earliestDay = localRows[0].day;
            for (const row of localRows) {
              if (row.day < earliestDay) earliestDay = row.day;
            }
            const establishedCutoverAt = localMidnightUtc(earliestDay, calendar.timeZone);
            await addLocalMinutes(tx, childId, deviceId, earliestDay, localRows, "telemetryMinutes", establishedCutoverAt);
            activeStartDay = earliestDay;
            activeCutoverAt = establishedCutoverAt;
          }
        }
      } else {
        const rows = buildWindowDailyRows(w, "UTC");
        for (const row of rows) {
          await addMinutes(childId, deviceId, row.day, row.app, row.minutes, tx);
          if (row.app === DEVICE_TOTAL_APP && dayKey(row.day) === todayUtcKey) {
            acceptedTodayUtcMinutes += row.minutes;
          }
        }
      }
    }

    return { accepted, duplicate, overlapRejected, acceptedTodayUtcMinutes };
  });
}

/**
 * Today's screen time for a child from the durable table: the device totals when any device reported
 * one, else the per-app sum. Used when the Redis `usage:child:<id>:<day>` cache is missing (flushed,
 * restarted, or expired) — the number must not drop to 0 because a cache did.
 */
export async function screenTimeTodayFromDb(
  childId: string, at: Date = new Date(), calendar?: FamilyUsageCalendar | null,
): Promise<number> {
  const day = usageDay(at, calendar?.timeZone);
  const rows = calendar
    ? await localUsageRows(childId, day, day)
    : await prisma.appUsageDaily.findMany({ where: { childId, day }, select: { app: true, minutes: true } });
  const totals = rows.filter((r) => r.app === DEVICE_TOTAL_APP);
  const pick = totals.length > 0 ? totals : rows;
  return pick.reduce((n, r) => n + r.minutes, 0);
}

export interface UsageDay {
  day: string;
  minutes: number;
  apps: Array<{ app: string; minutes: number }>;
}

export interface UsageArchiveTail {
  utcDate: string;
  minutes: number;
  apps: Array<{ app: string; minutes: number }>;
  basis: "utc";
  /** True when `utcDate` is already the `series[]` entry (no local row took that date). */
  includedInSeries: boolean;
}

export interface UsageArchiveOverlap {
  day: string;
  minutes: number;
}

export interface UsageSeriesReport {
  series: UsageDay[];
  archiveTail: UsageArchiveTail | null;
  archiveOverlaps: UsageArchiveOverlap[];
  totalMinutes: number;
}

export interface FamilyUsageCalendar {
  timeZone: string;
  startDay: Date | null;
  cutoverAt?: Date | null;
}

/**
 * Returns the UTC calendar day of the single pre-cutover partial UTC day
 * (`[00:00Z, cutoverAt)`) whenever a family's local cutover midnight does not fall
 * on UTC midnight. Returns `null` when no cutover exists or cutover is UTC midnight.
 */
export function usageArchiveTailDay(calendar?: FamilyUsageCalendar | null): Date | null {
  if (!calendar?.startDay) return null;
  const cutoverAt = calendar.cutoverAt ?? localMidnightUtc(calendar.startDay, calendar.timeZone);
  const cutoverUtcDay = utcDay(cutoverAt);
  return cutoverAt.getTime() > cutoverUtcDay.getTime() ? cutoverUtcDay : null;
}

export async function readFamilyUsageCalendar(childId: string): Promise<FamilyUsageCalendar | null> {
  const child = await prisma.child.findUnique({
    where: { id: childId },
    select: {
      usageLocalStartDay: true,
      usageCutoverAt: true,
      family: { select: { timezone: true, timezoneSource: true } },
    },
  });
  return familyUsageCalendar(
    child?.family?.timezone,
    child?.usageLocalStartDay,
    child?.family?.timezoneSource,
    child?.usageCutoverAt,
  );
}

export function familyUsageCalendar(
  timeZone?: string | null,
  startDay?: Date | null,
  timezoneSource?: string,
  cutoverAt?: Date | null,
): FamilyUsageCalendar | null {
  if (!startDay && timezoneSource === "default") return null;
  const zone = timeZone && isValidTimeZone(timeZone) ? timeZone : "UTC";
  if (zone === "UTC" && !startDay && timezoneSource !== "parent" && timezoneSource !== "device") return null;
  const resolvedStart = startDay ?? null;
  const resolvedCutover = cutoverAt ?? (resolvedStart ? localMidnightUtc(resolvedStart, zone) : null);
  return resolvedCutover
    ? { timeZone: zone, startDay: resolvedStart, cutoverAt: resolvedCutover }
    : { timeZone: zone, startDay: resolvedStart };
}

export function activityUsageDay(at: Date, calendar: FamilyUsageCalendar, receivedAt: Date): Date | null {
  const cutoverAt =
    calendar.cutoverAt ??
    localMidnightUtc(calendar.startDay ?? usageDay(receivedAt, calendar.timeZone), calendar.timeZone);
  return at.getTime() >= cutoverAt.getTime() ? usageDay(at, calendar.timeZone) : null;
}

async function localUsageRows(childId: string, from: Date, to: Date) {
  const rows = await prisma.appUsageLocalDaily.findMany({
    where: { childId, day: { gte: from, lte: to } },
    select: { day: true, app: true, telemetryMinutes: true, activityMinutes: true },
  });
  return rows.map(({ day, app, telemetryMinutes, activityMinutes }) => ({
    day,
    app,
    // A device may report the same activity through telemetry and timestamped events.
    minutes: Math.max(telemetryMinutes, activityMinutes),
  }));
}

function aggregateUsageRows(
  rows: ReadonlyArray<{ app: string; minutes: number }>,
): { minutes: number; apps: Array<{ app: string; minutes: number }> } {
  const appTotals = new Map<string, number>();
  let deviceTotal: number | null = null;
  for (const r of rows) {
    if (r.app === DEVICE_TOTAL_APP) {
      deviceTotal = (deviceTotal ?? 0) + r.minutes;
      continue;
    }
    if (r.minutes > 0) {
      appTotals.set(r.app, (appTotals.get(r.app) ?? 0) + r.minutes);
    }
  }
  const apps = [...appTotals.entries()]
    .sort((a, b) => b[1] - a[1])
    .map(([app, minutes]) => ({ app, minutes }));
  const perAppSum = apps.reduce((n, a) => n + a.minutes, 0);
  return { minutes: deviceTotal !== null ? deviceTotal : perAppSum, apps };
}

function groupUsageByDay(
  rows: ReadonlyArray<{ day: Date; app: string; minutes: number }>,
): Map<string, { minutes: number; apps: Array<{ app: string; minutes: number }> }> {
  const grouped = new Map<string, Array<{ app: string; minutes: number }>>();
  for (const r of rows) {
    const d = dayKey(r.day);
    const list = grouped.get(d);
    if (list) list.push(r);
    else grouped.set(d, [r]);
  }
  const out = new Map<string, { minutes: number; apps: Array<{ app: string; minutes: number }> }>();
  for (const [d, dayRows] of grouped) {
    out.set(d, aggregateUsageRows(dayRows));
  }
  return out;
}

/**
 * Per-day series for the trailing `days` days (today included), oldest first, following
 * Option A (Claude ruling 7668189904):
 *  - `series[]` ALWAYS has exactly one entry per calendar date (safe for installed Parent
 *    clients that key rows/bars by date). When both a post-cutover local row and a pre-cutover
 *    UTC archive row share a date, the local row takes the `series[]` slot.
 *  - Every row in `AppUsageLocalDaily` was written strictly after `usageCutoverAt`, so local
 *    rows are queried over `[from, today]` with NO `>= usageLocalStartDay` lower bound.
 *  - `archiveTail` describes the partial cutover UTC day when present inside `[from, today]`,
 *    with `includedInSeries: false` whenever a local row took that date (or `tailDay >= localFrom`).
 *  - `archiveOverlaps` lists every full UTC archive day displaced from `series[]` by a local row
 *    of the same date, oldest first (empty array when none).
 *  - `totalMinutes` sums everything stored: `series` + non-included `archiveTail` + `archiveOverlaps`.
 */
export async function usageSeriesReport(
  childId: string,
  days: number,
  at: Date = new Date(),
  calendar?: FamilyUsageCalendar | null,
): Promise<UsageSeriesReport> {
  const today = usageDay(at, calendar?.timeZone);
  const from = new Date(today.getTime() - (days - 1) * MS_PER_DAY);
  const localFrom = calendar?.startDay ?? today;
  const tailDay = usageArchiveTailDay(calendar);
  const tailInRange = tailDay !== null && tailDay >= from && tailDay <= today;
  const tailDayKey = tailDay ? dayKey(tailDay) : null;
  const tailFetchedByLegacy = tailInRange && tailDay < localFrom;

  type UsageRowLite = { day: Date; app: string; minutes: number };
  const legacyDayFilter =
    !calendar || localFrom > today
      ? { gte: from, lte: today }
      : { gte: from, lt: localFrom };
  const legacyPromise: Promise<UsageRowLite[]> =
    !calendar || localFrom > from
      ? prisma.appUsageDaily.findMany({
          where: { childId, day: legacyDayFilter },
          select: { day: true, app: true, minutes: true },
        })
      : Promise.resolve([]);
  const localPromise: Promise<UsageRowLite[]> = calendar
    ? localUsageRows(childId, from, today)
    : Promise.resolve([]);
  const tailPromise: Promise<UsageRowLite[]> =
    tailInRange && !tailFetchedByLegacy
      ? prisma.appUsageDaily.findMany({
          where: { childId, day: { gte: tailDay, lte: tailDay } },
          select: { day: true, app: true, minutes: true },
        })
      : Promise.resolve([]);

  const [legacy, local, fetchedTailRows] = await Promise.all([legacyPromise, localPromise, tailPromise]);
  const utcByDay = groupUsageByDay(legacy ?? []);
  const localByDay = groupUsageByDay(local ?? []);

  const series: UsageDay[] = [];
  const archiveOverlaps: UsageArchiveOverlap[] = [];
  for (let i = 0; i < days; i += 1) {
    const d = dayKey(new Date(from.getTime() + i * MS_PER_DAY));
    const localEntry = localByDay.get(d);
    const utcEntry = utcByDay.get(d);
    if (localEntry) {
      series.push({ day: d, minutes: localEntry.minutes, apps: localEntry.apps });
      if (utcEntry && d !== tailDayKey && (utcEntry.minutes > 0 || utcEntry.apps.length > 0)) {
        archiveOverlaps.push({ day: d, minutes: utcEntry.minutes });
      }
    } else if (utcEntry) {
      series.push({ day: d, minutes: utcEntry.minutes, apps: utcEntry.apps });
    } else {
      series.push({ day: d, minutes: 0, apps: [] });
    }
  }

  const tailRows = tailFetchedByLegacy
    ? (legacy ?? []).filter((r) => r.day.getTime() === tailDay.getTime())
    : fetchedTailRows;
  let archiveTail: UsageArchiveTail | null = null;
  if (tailDay && tailDayKey && tailRows && tailRows.length > 0) {
    const agg = aggregateUsageRows(tailRows);
    if (agg.minutes > 0 || agg.apps.length > 0) {
      archiveTail = {
        utcDate: tailDayKey,
        minutes: agg.minutes,
        apps: agg.apps,
        basis: "utc",
        includedInSeries: tailFetchedByLegacy && !localByDay.has(tailDayKey),
      };
    }
  }

  const totalMinutes =
    series.reduce((n, d) => n + d.minutes, 0) +
    (archiveTail && !archiveTail.includedInSeries ? archiveTail.minutes : 0) +
    archiveOverlaps.reduce((n, o) => n + o.minutes, 0);

  return { series, archiveTail, archiveOverlaps, totalMinutes };
}

/** Per-day series for the trailing `days` days (today included), oldest first; days with no data are 0. */
export async function usageSeries(
  childId: string,
  days: number,
  at: Date = new Date(),
  calendar?: FamilyUsageCalendar | null,
): Promise<UsageDay[]> {
  const { series } = await usageSeriesReport(childId, days, at, calendar);
  return series;
}

/** Browsing history, newest first. */
export async function webHistory(childId: string, days: number, limit: number, opts: { blockedOnly?: boolean; domain?: string } = {}, at: Date = new Date()) {
  const since = new Date(at.getTime() - days * MS_PER_DAY);
  if (!opts.blockedOnly) {
    return prisma.webVisit.findMany({
      where: {
        childId,
        ts: { gte: since },
        ...(opts.domain ? { domain: opts.domain.toLowerCase() } : {}),
      },
      orderBy: [{ ts: "desc" }, { id: "desc" }],
      take: limit,
    });
  }
  const ruleSet = await prisma.ruleSet.findUnique({
    where: { childId },
    select: { appRules: true, blockedDomains: true, blockedCategories: true },
  });
  const { hiddenAppDomains, manualExceptions } = blockedHistoryDomainFilter(ruleSet);
  const domainMatchesAny = (domains: string[]): Prisma.WebVisitWhereInput[] =>
    domains.flatMap((d) => [
      { domain: { equals: d, mode: "insensitive" as const } },
      { domain: { endsWith: `.${d}`, mode: "insensitive" as const } },
    ]);
  // #1439 (Codex 7365273013): express both the hidden app-domain exclusion AND any manual subdomain
  // exception directly in the DB predicate: visible <=> (NOT under hiddenAppDomains) OR (matches manualExceptions).
  // That way any number of hidden rows (even 501+ ahead of an older manual block or manual subdomain)
  // are filtered in PostgreSQL before `take: limit` is applied.
  const visibilityPredicate: Prisma.WebVisitWhereInput =
    hiddenAppDomains.length === 0
      ? {}
      : manualExceptions.length === 0
        ? { NOT: { OR: domainMatchesAny(hiddenAppDomains) } }
        : {
            OR: [
              { NOT: { OR: domainMatchesAny(hiddenAppDomains) } },
              ...domainMatchesAny(manualExceptions),
            ],
          };
  const where: Prisma.WebVisitWhereInput = {
    childId,
    ts: { gte: since },
    blocked: true,
    ...(opts.domain ? { domain: opts.domain.toLowerCase() } : {}),
    ...visibilityPredicate,
  };
  const rows = await prisma.webVisit.findMany({
    where,
    orderBy: [{ ts: "desc" }, { id: "desc" }],
    take: limit,
  });
  if (!ruleSet) return rows;
  return rows.filter((row) => !isAutoBlockedAppDomainHidden(row.domain, ruleSet));
}

/**
 * Nightly reconciliation of one UTC day: recompute every child's per-app minutes for `day` from
 * `ActivityEvent` and overwrite the rollup rows (idempotent). Device totals (`*`) come from telemetry
 * and are left alone. Returns the number of rows written.
 */
export async function rollupDay(day: Date): Promise<number> {
  const from = utcDay(day);
  const to = new Date(from.getTime() + MS_PER_DAY);
  const events = await prisma.activityEvent.findMany({
    where: { type: "app_usage", usageLocalDay: null, ts: { gte: from, lt: to } },
    select: { childId: true, deviceId: true, ts: true, type: true, payload: true },
  });
  // (child, device) → bucket
  const groups = new Map<string, { childId: string; deviceId: string; events: IncomingEvent[] }>();
  for (const e of events) {
    const deviceId = e.deviceId ?? "";
    const key = `${e.childId}|${deviceId}`;
    const g = groups.get(key) ?? { childId: e.childId, deviceId, events: [] };
    g.events.push({ ts: e.ts.toISOString(), type: e.type, payload: (e.payload ?? {}) as Record<string, unknown> });
    groups.set(key, g);
  }
  let written = 0;
  for (const g of groups.values()) {
    const { usage } = bucketEvents(g.events);
    for (const { app, minutes } of usage.values()) {
      await prisma.appUsageDaily.upsert({
        where: { childId_deviceId_day_app: { childId: g.childId, deviceId: g.deviceId, day: from, app } },
        create: { childId: g.childId, deviceId: g.deviceId, day: from, app, minutes },
        update: { minutes },
      });
      written += 1;
    }
  }
  return written;
}

export interface RetentionResult {
  activityEvents: number;
  webVisits: number;
  socialEvents: number;
  locationPings: number;
  usageDays: number;
  /** #1729: accepted telemetry window dedupe rows pruned under `RETENTION_DAYS`. */
  usageTelemetryWindows: number;
  /** Play decision 10 B: alerts older than `ALERT_RETENTION_DAYS` (365, never raised). */
  alerts: number;
  /**
   * Issue #672 review (Fable B2): alerts still inside the year but past the location window whose five
   * location keys were removed. The rows stay; only the place goes.
   */
  alertLocations: number;
}

/**
 * Delete raw rows older than their retention window and rollups older than theirs.
 *
 * `rawCutoff` governs every raw table except `LocationPing`, which is deleted against its own,
 * shorter `locationCutoff` (ADR-0028 decision 5). A row older than the location window is gone even
 * when it is newer than `rawCutoff`, so the two cutoffs are deliberately not interchangeable.
 */
export async function applyRetention(at: Date = new Date(), env: NodeJS.ProcessEnv = process.env): Promise<RetentionResult> {
  const rawCutoff = new Date(at.getTime() - retentionDays(env) * MS_PER_DAY);
  // #830: site names keep their own, shorter window (90 days, named in the privacy notice and the
  // Play form). A raised RETENTION_DAYS must not extend them silently.
  const visitCutoff = new Date(at.getTime() - siteVisitRetentionDays(retentionDays(env)) * MS_PER_DAY);
  const locationCutoff = new Date(at.getTime() - locationRetentionDays(env) * MS_PER_DAY);
  const rollupCutoff = utcDay(new Date(at.getTime() - rollupRetentionDays(env) * MS_PER_DAY));
  const alertCutoff = new Date(at.getTime() - alertRetentionDays(env) * MS_PER_DAY);
  // #1729 (Ahmed 7666150601): keep at least 30 days matching MAX_WINDOW_AGE_MS so replay protection
  // never expires while older windows are still accepted.
  const usageWindowCutoff = new Date(at.getTime() - Math.max(retentionDays(env), 30) * MS_PER_DAY);
  const [a, url, w, s, l, u, localUsage, tw, al] = await Promise.all([
    prisma.activityEvent.deleteMany({ where: { ts: { lt: rawCutoff } } }),
    // #830: `url` rows in the raw log are site names too, so they leave at the 90-day window rather
    // than the raw one. Gating at ingestion stops new ones; this removes the older rows.
    prisma.activityEvent.deleteMany({ where: { type: "url", ts: { lt: visitCutoff } } }),
    prisma.webVisit.deleteMany({ where: { ts: { lt: visitCutoff } } }),
    prisma.socialEvent.deleteMany({ where: { createdAt: { lt: rawCutoff } } }),
    prisma.locationPing.deleteMany({ where: { timestamp: { lt: locationCutoff } } }),
    prisma.appUsageDaily.deleteMany({ where: { day: { lt: rollupCutoff } } }),
    prisma.appUsageLocalDaily.deleteMany({ where: { day: { lt: rollupCutoff } } }),
    // #1729: telemetry window dedupe rows follow `max(RETENTION_DAYS, 30 days)`.
    prisma.usageTelemetryWindow.deleteMany({ where: { createdAt: { lt: usageWindowCutoff } } }),
    // Play decision 10 B: alerts stop being kept forever. Before this they went only when the child was
    // erased, which is not a retention policy a data-safety form can describe.
    prisma.alert.deleteMany({
      where: {
        OR: [
          { createdAt: { lt: alertCutoff } },
          { category: SUGGESTIVE_SITE_CATEGORY, createdAt: { lt: visitCutoff } },
        ],
      },
    }),
  ]);
  // Issue #672 review (Fable B2, ADR-0028 decision 5): a child's coordinates must not outlive the 30-day
  // location window by riding inside an alert kept for up to a year — the privacy notice and the store
  // data-safety answers both say 30 days. The alert stays (a parent must not lose the record of an SOS);
  // the five keys come off. The scan is bounded by the alert year and costs one read per row that still
  // has a location, on a nightly job.
  const stale = (await prisma.alert.findMany({
    where: { createdAt: { lt: locationCutoff } },
    select: { id: true, metadata: true },
  })) ?? [];
  let alertLocations = 0;
  for (const alert of stale) {
    const stripped = stripAlertLocation((alert as { metadata?: unknown }).metadata);
    if (stripped === null) continue;
    // Prisma types a JSON column as InputJsonValue; the value is the same bag with five keys removed.
    await prisma.alert.update({
      where: { id: (alert as { id: string }).id },
      data: { metadata: stripped as Prisma.InputJsonValue },
    });
    alertLocations += 1;
  }
  return {
    activityEvents: a.count + url.count,
    webVisits: w.count,
    socialEvents: s.count,
    locationPings: l.count,
    usageDays: u.count + localUsage.count,
    usageTelemetryWindows: tw?.count ?? 0,
    alerts: al.count,
    alertLocations,
  };
}

/** Every child-scoped table, in an order that respects the foreign keys. Exported so a test can assert the list. */
export const CHILD_SCOPED_DELETE_ORDER = [
  "childInternetOperation",
  "deviceCommand",
  // Roadmap 3.4: the installed-app inventory is device-scoped but is child data; deleting it
  // explicitly (before the Device rows cascade) makes the GDPR erasure result countable.
  "deviceApp",
  "locationPing",
  "alert",
  "activityEvent",
  "stagingScanOutcome",
  "trainingFeedbackSample",
  // #1531: a mute is derived from this child's events and must not survive the child.
  "socialSenderMute",
  "socialEvent",
  "installRequest",
  "webVisit",
  "appUsageDaily",
  "appUsageLocalDaily",
  "usageTelemetryWindow",
  "device",
  "ruleSet",
  "geofence",
  "consentRecord",
  // Plan 2.7: who allowed or refused which phone for this child.
  "pairingDecision",
  "child",
] as const;

export interface EraseResult {
  erased: true;
  childId: string;
  deletedDevices: string[];
  rows: Record<string, number>;
}

/**
 * GDPR erasure cascade (ADR-0013 §erasure): every child-scoped row in one transaction, then the
 * Redis state that belongs to the child and its devices. Each deleted device's token is revoked the
 * same way an unpair does (#56, ADR-0032): its `Device` row is gone, so the row's absence is the
 * record and `markDeviceRevoked` publishes that verdict to the cache. It fails closed — a failure to
 * write the cache after the rows are gone rejects the request rather than reporting an erasure whose
 * revocation nobody can see.
 */
export async function eraseChildData(childId: string, deviceTokenTtlSeconds: number): Promise<EraseResult> {
  const devices = await prisma.device.findMany({ where: { childId }, select: { id: true, pushToken: true, platform: true } });
  const deviceIds = devices.map((d) => d.id);
  const [, ...results] = await prisma.$transaction([
    // Serialize against child-wide internet requests before deleting their rows or device commands.
    prisma.$queryRaw`SELECT id FROM "Child" WHERE id = ${childId} FOR UPDATE`,
    prisma.childInternetOperation.deleteMany({ where: { childId } }),
    prisma.deviceCommand.deleteMany({ where: { deviceId: { in: deviceIds } } }),
    prisma.deviceApp.deleteMany({ where: { deviceId: { in: deviceIds } } }),
    prisma.locationPing.deleteMany({ where: { childId } }),
    prisma.alert.deleteMany({ where: { childId } }),
    prisma.activityEvent.deleteMany({ where: { childId } }),
    prisma.stagingScanOutcome.deleteMany({ where: { childId } }),
    prisma.trainingFeedbackSample.deleteMany({ where: { childId } }),
    // #1531: mutes are derived from this child's events; they go before the events they were learned from.
    prisma.socialSenderMute.deleteMany({ where: { childId } }),
    prisma.socialEvent.deleteMany({ where: { childId } }),
    prisma.installRequest.deleteMany({ where: { childId } }),
    prisma.webVisit.deleteMany({ where: { childId } }),
    prisma.appUsageDaily.deleteMany({ where: { childId } }),
    prisma.appUsageLocalDaily.deleteMany({ where: { childId } }),
    prisma.usageTelemetryWindow.deleteMany({ where: { childId } }),
    prisma.device.deleteMany({ where: { childId } }),
    prisma.ruleSet.deleteMany({ where: { childId } }),
    prisma.geofence.deleteMany({ where: { childId } }),
    prisma.consentRecord.deleteMany({ where: { childId } }),
    prisma.pairingDecision.deleteMany({ where: { childId } }),
    prisma.child.delete({ where: { id: childId } }),
  ]);
  const rows: Record<string, number> = {};
  CHILD_SCOPED_DELETE_ORDER.forEach((name, i) => {
    const r = results[i] as { count?: number } | undefined;
    rows[name] = typeof r?.count === "number" ? r.count : 1;
  });

  const redis = getRedis();
  const nowIso = new Date().toISOString();
  for (const device of devices) {
    await markDeviceRevoked(device.id, nowIso, deviceTokenTtlSeconds);
    await redis.del(`device:${device.id}:telemetry`, `device:${device.id}:command-queue`).catch(() => {});
    // #1129: wake the revoked phone after revocation is published so it hits `401 device_revoked`
    // and runs its local unlink promptly instead of waiting for the next 15-30 minute poll tick.
    await publishJson(`device:${device.id}:commands`, { type: "device_revoked", deviceId: device.id, ts: nowIso }).catch(() => {});
    wakeRevokedDeviceDetached(device);
  }
  // Today's and yesterday's usage cache (the key carries a 2-day TTL).
  const t = utcDay();
  const y = new Date(t.getTime() - MS_PER_DAY);
  await redis.del(`usage:child:${childId}:${dayKey(t)}`, `usage:child:${childId}:${dayKey(y)}`).catch(() => {});
  return { erased: true, childId, deletedDevices: deviceIds, rows };
}
