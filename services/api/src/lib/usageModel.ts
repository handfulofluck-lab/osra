import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { SEEN_LINES_RETENTION_MS } from "./seenLines.js";
import { blockedHistoryDomainFilter, isAutoBlockedAppDomainHidden } from "./appDomains.js";
import { getRedis, publishJson } from "../redis.js";
import { markDeviceRevoked } from "./deviceRevocation.js";
import { wakeRevokedDeviceDetached } from "./push/notify.js";
import { ALERT_LOCATION_KEYS } from "./alertLocation.js";
import { alertsNamingAHelpline, removeHelplineName } from "./alertHelplineNames.js";
import { alertsNamingTheSender, MESSAGE_RETENTION_DAYS, removeSenderName } from "./alertSenderNames.js";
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

/** ADR-0097: a message and the name of who wrote it go after 90 days, whatever RETENTION_DAYS was raised to. */
export function messageRetentionDays(env: NodeJS.ProcessEnv = process.env): number {
  return Math.min(MESSAGE_RETENTION_DAYS, retentionDays(env));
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
export interface RecordedUsageInputRow {
  app: string;
  minutes?: number;
  telemetryMinutes?: number;
  activityMinutes?: number;
  deviceId?: string | null;
}

export interface RecordedUsageInputEvent {
  app: string;
  minutes: number;
  deviceId?: string | null;
}

export interface RecordedUsageMarkers {
  minutes: number;
  estimate: boolean;
  mixedIdentity: boolean;
}

export interface RecordedUsageDayDetail extends RecordedUsageMarkers {
  appMinutes: Map<string, number>;
}

function inputRowMinutes(row: RecordedUsageInputRow): number {
  if (typeof row.minutes === "number" && Number.isFinite(row.minutes)) return row.minutes;
  const telemetry = typeof row.telemetryMinutes === "number" && Number.isFinite(row.telemetryMinutes) ? row.telemetryMinutes : 0;
  const activity = typeof row.activityMinutes === "number" && Number.isFinite(row.activityMinutes) ? row.activityMinutes : 0;
  return Math.max(telemetry, activity);
}

function identityBucket(deviceId?: string | null): string {
  return typeof deviceId === "string" && deviceId.trim() !== "" ? deviceId : "";
}

/**
 * ADR-0074: recorded usage for one child and date from stored rows and eligible app_usage events.
 * R1: each device uses its own `*` total, else its attributed app minutes (an estimate).
 * R1a: events reconcile per device; a second identified device's event counts on its own bucket.
 * R1b: the unidentified bucket counted as a device when it has a total; without one its app minutes
 * count only as the excess over identified buckets for that app and only when no bucket has a total.
 * R2: the day is the sum over devices, with no maximum over attributed sums.
 * Markers are returned separately: estimate for a contributing fallback bucket; mixed identity when
 * the unidentified bucket has a total and an identified device contributes minutes on the date.
 */
export function recordedUsageDayDetail(
  rows: ReadonlyArray<RecordedUsageInputRow>,
  events: ReadonlyArray<RecordedUsageInputEvent> = [],
): RecordedUsageDayDetail {
  type Bucket = { hasTotal: boolean; totalMinutes: number; storedApps: Map<string, number>; eventApps: Map<string, number> };
  const buckets = new Map<string, Bucket>();
  const bucketFor = (deviceId?: string | null): Bucket => {
    const id = identityBucket(deviceId);
    let bucket = buckets.get(id);
    if (!bucket) {
      bucket = { hasTotal: false, totalMinutes: 0, storedApps: new Map(), eventApps: new Map() };
      buckets.set(id, bucket);
    }
    return bucket;
  };

  for (const row of rows) {
    const minutes = inputRowMinutes(row);
    if (!Number.isFinite(minutes)) continue;
    const bucket = bucketFor(row.deviceId);
    const app = typeof row.app === "string" && row.app ? row.app : "unknown";
    if (app === DEVICE_TOTAL_APP) {
      bucket.hasTotal = true;
      bucket.totalMinutes += minutes;
    } else if (minutes > 0) {
      bucket.storedApps.set(app, (bucket.storedApps.get(app) ?? 0) + minutes);
    }
  }
  for (const event of events) {
    const minutes = typeof event.minutes === "number" && Number.isFinite(event.minutes) ? event.minutes : 0;
    if (minutes <= 0) continue;
    const bucket = bucketFor(event.deviceId);
    const app = typeof event.app === "string" && event.app ? event.app : "unknown";
    bucket.eventApps.set(app, (bucket.eventApps.get(app) ?? 0) + minutes);
  }

  type BucketDetail = { minutes: number; estimate: boolean; apps: Map<string, number> };
  const details = new Map<string, BucketDetail>();
  for (const [id, bucket] of buckets) {
    const apps = new Map<string, number>();
    for (const app of new Set([...bucket.storedApps.keys(), ...bucket.eventApps.keys()])) {
      const minutes = Math.max(bucket.storedApps.get(app) ?? 0, bucket.eventApps.get(app) ?? 0);
      if (minutes > 0) apps.set(app, minutes);
    }
    const attributedSum = [...apps.values()].reduce((sum, m) => sum + m, 0);
    details.set(id, {
      minutes: bucket.hasTotal ? bucket.totalMinutes : attributedSum,
      estimate: !bucket.hasTotal && attributedSum > 0,
      apps,
    });
  }

  const allApps = new Map<string, number>();
  for (const detail of details.values()) {
    for (const [app, minutes] of detail.apps) {
      allApps.set(app, (allApps.get(app) ?? 0) + minutes);
    }
  }

  const identifiedIds = [...buckets.keys()].filter((id) => id !== "");
  let minutes = 0;
  let estimate = false;
  const identifiedAppTotals = new Map<string, number>();
  let anyIdentifiedTotal = false;
  for (const id of identifiedIds) {
    const bucket = buckets.get(id)!;
    const detail = details.get(id)!;
    minutes += detail.minutes;
    if (detail.estimate) estimate = true;
    if (bucket.hasTotal) anyIdentifiedTotal = true;
    for (const [app, m] of detail.apps) {
      identifiedAppTotals.set(app, (identifiedAppTotals.get(app) ?? 0) + m);
    }
  }
  const identifiedContributing = minutes;
  let mixedIdentity = false;

  const unidentified = buckets.get("");
  const unidentifiedDetail = details.get("");
  if (unidentified?.hasTotal && unidentifiedDetail) {
    minutes += unidentifiedDetail.minutes;
    if (identifiedContributing > 0) mixedIdentity = true;
  } else if (unidentifiedDetail && !unidentified?.hasTotal && !anyIdentifiedTotal) {
    let excess = 0;
    for (const [app, appMinutes] of unidentifiedDetail.apps) {
      excess += Math.max(0, appMinutes - (identifiedAppTotals.get(app) ?? 0));
    }
    if (excess > 0) {
      minutes += excess;
      estimate = true;
    }
  }

  return { minutes, estimate, mixedIdentity, appMinutes: allApps };
}

export function recordedUsageDay(
  rows: ReadonlyArray<RecordedUsageInputRow>,
  events: ReadonlyArray<RecordedUsageInputEvent> = [],
): RecordedUsageMarkers {
  const { minutes, estimate, mixedIdentity } = recordedUsageDayDetail(rows, events);
  return { minutes, estimate, mixedIdentity };
}

export interface RecordedUsageWindow {
  minutes: number;
  average: number;
  estimate: boolean;
  mixedIdentity: boolean;
}

/** ADR-0074: a window sums its dates; total and average inherit a marker present on any date. */
export function recordedUsageWindow(days: ReadonlyArray<RecordedUsageMarkers>): RecordedUsageWindow {
  const minutes = days.reduce((sum, day) => sum + day.minutes, 0);
  return {
    minutes,
    average: days.length > 0 ? minutes / days.length : 0,
    estimate: days.some((day) => day.estimate),
    mixedIdentity: days.some((day) => day.mixedIdentity),
  };
}

/**
 * Today's screen time for a child from the durable table under ADR-0074 (per device then summed;
 * unidentified excess rules as in `recordedUsageDay`). Used when the Redis cache is missing.
 */
export async function screenTimeTodayFromDb(
  childId: string, at: Date = new Date(), calendar?: FamilyUsageCalendar | null,
): Promise<number> {
  const day = usageDay(at, calendar?.timeZone);
  const rows = calendar
    ? await localUsageRows(childId, day, day)
    : ((await prisma.appUsageDaily.findMany({ where: { childId, day }, select: { app: true, minutes: true, deviceId: true } })) ?? []);
  return recordedUsageDay(rows.map((r) => ({ app: r.app, minutes: r.minutes, deviceId: (r as { deviceId?: string }).deviceId }))).minutes;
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

export interface StoredUsageRow {
  day: Date;
  app: string;
  minutes: number;
  deviceId: string;
}

async function localUsageRows(
  childId: string, from: Date, to: Date, withIdentity = true,
): Promise<StoredUsageRow[]> {
  const select = withIdentity
    ? { day: true, app: true, telemetryMinutes: true, activityMinutes: true, deviceId: true }
    : { day: true, app: true, telemetryMinutes: true, activityMinutes: true };
  const rows = ((await prisma.appUsageLocalDaily.findMany({
    where: { childId, day: { gte: from, lte: to } },
    select,
  })) ?? []) as Array<{ day: Date; app: string; telemetryMinutes: number; activityMinutes: number; deviceId?: string }>;
  return rows.map((row) => ({
    day: row.day,
    app: row.app,
    // A device may report the same activity through telemetry and timestamped events.
    minutes: Math.max(row.telemetryMinutes, row.activityMinutes),
    deviceId: typeof row.deviceId === "string" ? row.deviceId : "",
  }));
}

/** Frozen child-wide aggregation kept only for `usageSeries` (summary, wellbeing, digest inputs). */
function aggregateUsageRowsChildWide(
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

function aggregateRecordedRows(
  rows: ReadonlyArray<{ app: string; minutes: number; deviceId?: string | null }>,
): { minutes: number; apps: Array<{ app: string; minutes: number }> } {
  const detail = recordedUsageDayDetail(rows);
  const apps = [...detail.appMinutes.entries()]
    .sort((a, b) => b[1] - a[1])
    .map(([app, minutes]) => ({ app, minutes }));
  return { minutes: detail.minutes, apps };
}

function groupUsageByDay(
  rows: ReadonlyArray<StoredUsageRow>,
  aggregate: (rows: ReadonlyArray<StoredUsageRow>) => { minutes: number; apps: Array<{ app: string; minutes: number }> },
): Map<string, { minutes: number; apps: Array<{ app: string; minutes: number }> }> {
  const grouped = new Map<string, StoredUsageRow[]>();
  for (const r of rows) {
    const d = dayKey(r.day);
    const list = grouped.get(d);
    if (list) list.push(r);
    else grouped.set(d, [r]);
  }
  const out = new Map<string, { minutes: number; apps: Array<{ app: string; minutes: number }> }>();
  for (const [d, dayRows] of grouped) {
    out.set(d, aggregate(dayRows));
  }
  return out;
}

function groupStoredRowsByDay(rows: ReadonlyArray<StoredUsageRow>): Map<string, StoredUsageRow[]> {
  const out = new Map<string, StoredUsageRow[]>();
  for (const r of rows) {
    const d = dayKey(r.day);
    const list = out.get(d);
    if (list) list.push(r);
    else out.set(d, [r]);
  }
  return out;
}

interface SeriesFetch {
  from: Date;
  today: Date;
  localFrom: Date;
  tailDay: Date | null;
  tailDayKey: string | null;
  tailFetchedByLegacy: boolean;
  legacy: StoredUsageRow[];
  local: StoredUsageRow[];
  fetchedTailRows: StoredUsageRow[];
}

async function fetchUsageSeriesRows(
  childId: string, days: number, at: Date, calendar: FamilyUsageCalendar | null | undefined, withIdentity: boolean,
): Promise<SeriesFetch> {
  const today = usageDay(at, calendar?.timeZone);
  const from = new Date(today.getTime() - (days - 1) * MS_PER_DAY);
  const localFrom = calendar?.startDay ?? today;
  const tailDay = usageArchiveTailDay(calendar);
  const tailInRange = tailDay !== null && tailDay >= from && tailDay <= today;
  const tailDayKey = tailDay ? dayKey(tailDay) : null;
  const tailFetchedByLegacy = tailInRange && tailDay < localFrom;
  const legacySelect = withIdentity
    ? { day: true, app: true, minutes: true, deviceId: true }
    : { day: true, app: true, minutes: true };
  const tailSelect = withIdentity
    ? { day: true, app: true, minutes: true, deviceId: true }
    : { day: true, app: true, minutes: true };
  const normalize = (rows: Array<{ day: Date; app: string; minutes: number; deviceId?: string }> | null | undefined): StoredUsageRow[] =>
    (rows ?? []).map((r) => ({
      day: r.day,
      app: r.app,
      minutes: r.minutes,
      deviceId: typeof r.deviceId === "string" ? r.deviceId : "",
    }));

  const legacyDayFilter =
    !calendar || localFrom > today
      ? { gte: from, lte: today }
      : { gte: from, lt: localFrom };
  const legacyPromise: Promise<StoredUsageRow[]> =
    !calendar || localFrom > from
      ? (async () => normalize(await prisma.appUsageDaily.findMany({
          where: { childId, day: legacyDayFilter },
          select: legacySelect,
        }) as Array<{ day: Date; app: string; minutes: number; deviceId?: string }>))()
      : Promise.resolve([]);
  const localPromise: Promise<StoredUsageRow[]> = calendar
    ? localUsageRows(childId, from, today, withIdentity)
    : Promise.resolve([]);
  const tailPromise: Promise<StoredUsageRow[]> =
    tailInRange && !tailFetchedByLegacy
      ? (async () => normalize(await prisma.appUsageDaily.findMany({
          where: { childId, day: { gte: tailDay, lte: tailDay } },
          select: tailSelect,
        }) as Array<{ day: Date; app: string; minutes: number; deviceId?: string }>))()
      : Promise.resolve([]);

  const [legacy, local, fetchedTailRows] = await Promise.all([legacyPromise, localPromise, tailPromise]);
  return { from, today, localFrom, tailDay, tailDayKey, tailFetchedByLegacy, legacy, local, fetchedTailRows };
}

function buildUsageSeriesReport(
  data: SeriesFetch,
  days: number,
  aggregate: (rows: ReadonlyArray<StoredUsageRow>) => { minutes: number; apps: Array<{ app: string; minutes: number }> },
): UsageSeriesReport {
  const utcByDay = groupUsageByDay(data.legacy, aggregate);
  const localByDay = groupUsageByDay(data.local, aggregate);
  const series: UsageDay[] = [];
  const archiveOverlaps: UsageArchiveOverlap[] = [];
  for (let i = 0; i < days; i += 1) {
    const d = dayKey(new Date(data.from.getTime() + i * MS_PER_DAY));
    const localEntry = localByDay.get(d);
    const utcEntry = utcByDay.get(d);
    if (localEntry) {
      series.push({ day: d, minutes: localEntry.minutes, apps: localEntry.apps });
      if (utcEntry && d !== data.tailDayKey && (utcEntry.minutes > 0 || utcEntry.apps.length > 0)) {
        archiveOverlaps.push({ day: d, minutes: utcEntry.minutes });
      }
    } else if (utcEntry) {
      series.push({ day: d, minutes: utcEntry.minutes, apps: utcEntry.apps });
    } else {
      series.push({ day: d, minutes: 0, apps: [] });
    }
  }

  const { tailDay, tailDayKey, tailFetchedByLegacy } = data;
  const tailRows = tailFetchedByLegacy
    ? data.legacy.filter((r) => r.day.getTime() === tailDay!.getTime())
    : data.fetchedTailRows;
  let archiveTail: UsageArchiveTail | null = null;
  if (tailDay && tailDayKey && tailRows.length > 0) {
    const agg = aggregate(tailRows);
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

/**
 * Stored rows for the trailing `days` days (today included), with each date's selected source
 * (local over legacy when a local row exists) and identity retained for Insights event reconciliation.
 */
export async function readStoredUsageRowsForSeries(
  childId: string,
  days: number,
  at: Date = new Date(),
  calendar?: FamilyUsageCalendar | null,
): Promise<{ dates: string[]; rowsByDay: Map<string, StoredUsageRow[]> }> {
  const data = await fetchUsageSeriesRows(childId, days, at, calendar, true);
  const localByDay = groupStoredRowsByDay(data.local);
  const legacyByDay = groupStoredRowsByDay(data.legacy);
  const dates: string[] = [];
  const rowsByDay = new Map<string, StoredUsageRow[]>();
  for (let i = 0; i < days; i += 1) {
    const d = dayKey(new Date(data.from.getTime() + i * MS_PER_DAY));
    dates.push(d);
    if (localByDay.has(d)) rowsByDay.set(d, localByDay.get(d)!);
    else rowsByDay.set(d, legacyByDay.get(d) ?? []);
  }
  return { dates, rowsByDay };
}

/** Start (UTC instant) of a stored calendar date in the family timezone. */
export function usageCalendarDayStartUtc(day: Date, timeZone?: string | null): Date {
  return localMidnightUtc(day, timeZone && isValidTimeZone(timeZone) ? timeZone : "UTC");
}

/**
 * Per-day series for the trailing `days` days (today included), oldest first, under ADR-0074's
 * recorded-usage rule for the stored rows. Archive tail/overlap inclusion rules are unchanged.
 */
export async function usageSeriesReport(
  childId: string,
  days: number,
  at: Date = new Date(),
  calendar?: FamilyUsageCalendar | null,
): Promise<UsageSeriesReport> {
  const data = await fetchUsageSeriesRows(childId, days, at, calendar, true);
  return buildUsageSeriesReport(data, days, aggregateRecordedRows);
}

/**
 * Frozen child-wide stored series used by summary, wellbeing and digest inputs until a separate
 * score decision (ADR-0074 consequences). Do not switch Insights through this export.
 */
export async function usageSeries(
  childId: string,
  days: number,
  at: Date = new Date(),
  calendar?: FamilyUsageCalendar | null,
): Promise<UsageDay[]> {
  const data = await fetchUsageSeriesRows(childId, days, at, calendar, false);
  const { series } = buildUsageSeriesReport(data, days, aggregateUsageRowsChildWide);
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
 *
 * #2297: child by child, on the index over child and time, so the job never holds the day of every family
 * at once. A child that fails doesn't stop the others; the first error is thrown at the end.
 */
export async function rollupDay(day: Date): Promise<number> {
  const from = utcDay(day);
  return cleanInPages(
    (after) => prisma.child.findMany({
      where: { id: { gt: after } }, select: { id: true }, orderBy: { id: "asc" }, take: RETENTION_PAGE_SIZE,
    }),
    ({ id }) => rollupChildDay(id, from),
  );
}

/** One child's day, `RETENTION_PAGE_SIZE` events at a time: only the minutes per device and app are kept. */
async function rollupChildDay(childId: string, from: Date): Promise<number> {
  const to = new Date(from.getTime() + MS_PER_DAY);
  const totals = new Map<string, Map<string, number>>();
  let last: { ts: Date; id: string } | undefined;
  for (;;) {
    const events = await prisma.activityEvent.findMany({
      where: {
        childId, type: "app_usage", usageLocalDay: null, ts: { gte: from, lt: to },
        ...(last ? { OR: [{ ts: { gt: last.ts } }, { ts: last.ts, id: { gt: last.id } }] } : {}),
      },
      select: { id: true, deviceId: true, ts: true, type: true, payload: true },
      orderBy: [{ ts: "asc" }, { id: "asc" }],
      take: RETENTION_PAGE_SIZE,
    });
    for (const e of events) {
      const deviceId = e.deviceId ?? "";
      const { usage } = bucketEvents([{ ts: e.ts.toISOString(), type: e.type, payload: (e.payload ?? {}) as Record<string, unknown> }]);
      for (const { app, minutes } of usage.values()) {
        const apps = totals.get(deviceId) ?? new Map<string, number>();
        apps.set(app, (apps.get(app) ?? 0) + minutes);
        totals.set(deviceId, apps);
      }
    }
    if (events.length < RETENTION_PAGE_SIZE) break;
    last = events[events.length - 1];
  }
  let written = 0;
  for (const [deviceId, apps] of totals) {
    for (const [app, minutes] of apps) {
      await prisma.appUsageDaily.upsert({
        where: { childId_deviceId_day_app: { childId, deviceId, day: from, app } },
        create: { childId, deviceId, day: from, app, minutes },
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
  /** ADR-0097: alerts whose sender name or number was removed. The rows stay. */
  alertSenderNames: number;
  /** ADR-0097: "Not concerning" entries whose time is over. */
  expiredSenderMutes: number;
  /** Older search alerts whose `url` was removed. The rows stay. */
  alertSearchUrls: number;
  /** Alerts of any age whose `windowTitle` was removed. The rows stay. */
  alertWindowTitles: number;
  /** ADR-0097: alerts that no longer say which help or crisis service it was. The rows stay. */
  alertHelplineNames: number;
}

export type RetentionCategory =
  | "activity_events"
  | "activity_urls"
  | "activity_messages"
  | "web_visits"
  | "social_events"
  | "social_lines_seen"
  | "location_pings"
  | "usage_days"
  | "usage_local_days"
  | "usage_windows"
  | "alerts"
  | "alert_locations"
  | "alert_sender_names"
  | "expired_sender_mutes"
  | "alert_search_urls"
  | "alert_window_titles"
  | "alert_helpline_names";

/** The database error's short code (`P2024`, `ECONNRESET`), never its text, which can carry query values. */
export function safeErrorCode(err: unknown): string {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(code) ? code : "unknown";
}

/**
 * #1377: names the categories whose deletion failed, and the database's short error codes. The error itself
 * is deliberately not attached: its text can carry query values, and this one is written to the server log.
 */
export class RetentionError extends Error {
  constructor(
    readonly failed: readonly RetentionCategory[],
    readonly reasons: readonly string[] = [],
  ) {
    super(`retention failed for ${failed.join(", ")}`);
    this.name = "RetentionError";
  }
}

/** How many rows the nightly job reads at once (#2297). */
export const RETENTION_PAGE_SIZE = 500;

/**
 * Cleans rows page by page, in the order of `id`, so the job's memory does not grow with the number of
 * families (#2297). `read` returns at most `RETENTION_PAGE_SIZE` rows after the given id that still need
 * work; `clean` returns how many rows it changed. A row that fails is passed over, the others are cleaned,
 * and the first error is thrown at the end, so the run counts as failed and is repeated.
 */
async function cleanInPages<T extends { id: string }>(
  read: (after: string) => PromiseLike<T[]>,
  clean: (row: T) => PromiseLike<number>,
): Promise<number> {
  let cleaned = 0;
  const errors: unknown[] = [];
  let after = "";
  for (;;) {
    const page = await read(after);
    for (const row of page) {
      try {
        cleaned += await clean(row);
      } catch (err) {
        if (errors.length === 0) errors.push(err);
      }
    }
    if (page.length < RETENTION_PAGE_SIZE) break;
    after = page[page.length - 1].id;
  }
  if (errors.length > 0) throw errors[0];
  return cleaned;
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
  const messageCutoff = new Date(at.getTime() - messageRetentionDays(env) * MS_PER_DAY);
  const locationCutoff = new Date(at.getTime() - locationRetentionDays(env) * MS_PER_DAY);
  const rollupCutoff = utcDay(new Date(at.getTime() - rollupRetentionDays(env) * MS_PER_DAY));
  const alertCutoff = new Date(at.getTime() - alertRetentionDays(env) * MS_PER_DAY);
  // #1729 (Ahmed 7666150601): keep at least 30 days matching MAX_WINDOW_AGE_MS so replay protection
  // never expires while older windows are still accepted.
  const usageWindowCutoff = new Date(at.getTime() - Math.max(retentionDays(env), 30) * MS_PER_DAY);
  // #1377: every category is attempted even when another one fails, so one broken table cannot keep a
  // child's other expired rows. The failures are thrown together at the end, by category name.
  const failed: RetentionCategory[] = [];
  const reasons: string[] = [];
  const attempt = async <T>(category: RetentionCategory, work: PromiseLike<T>): Promise<T | undefined> => {
    try {
      return await work;
    } catch (err) {
      failed.push(category);
      reasons.push(safeErrorCode(err));
      return undefined;
    }
  };
  const [a, url, messages, w, s, , mutes, l, u, localUsage, tw, al] = await Promise.all([
    attempt("activity_events", prisma.activityEvent.deleteMany({ where: { ts: { lt: rawCutoff } } })),
    // #830: `url` rows in the raw log are site names too, so they leave at the 90-day window rather
    // than the raw one. Gating at ingestion stops new ones; this removes the older rows.
    attempt("activity_urls", prisma.activityEvent.deleteMany({ where: { type: "url", ts: { lt: visitCutoff } } })),
    // ADR-0097: a call or text message in the activity log holds the number, a text message also its beginning.
    attempt("activity_messages", prisma.activityEvent.deleteMany({ where: { type: { in: ["call", "sms"] }, ts: { lt: messageCutoff } } })),
    attempt("web_visits", prisma.webVisit.deleteMany({ where: { ts: { lt: visitCutoff } } })),
    attempt("social_events", prisma.socialEvent.deleteMany({ where: { createdAt: { lt: messageCutoff } } })),
    // ADR-0088: only the ten-minute summary reads these marks, for alerts of the last day.
    attempt("social_lines_seen", prisma.socialLineSeen.deleteMany({ where: { createdAt: { lt: new Date(at.getTime() - SEEN_LINES_RETENTION_MS) } } })),
    // ADR-0097: `findActiveMute` no longer matches these. One without an end stays until the parent undoes it.
    attempt("expired_sender_mutes", prisma.socialSenderMute.deleteMany({ where: { expiresAt: { lte: at } } })),
    attempt("location_pings", prisma.locationPing.deleteMany({ where: { timestamp: { lt: locationCutoff } } })),
    attempt("usage_days", prisma.appUsageDaily.deleteMany({ where: { day: { lt: rollupCutoff } } })),
    attempt("usage_local_days", prisma.appUsageLocalDaily.deleteMany({ where: { day: { lt: rollupCutoff } } })),
    // #1729: telemetry window dedupe rows follow `max(RETENTION_DAYS, 30 days)`.
    attempt("usage_windows", prisma.usageTelemetryWindow.deleteMany({ where: { createdAt: { lt: usageWindowCutoff } } })),
    // Play decision 10 B: alerts stop being kept forever. Before this they went only when the child was
    // erased, which is not a retention policy a data-safety form can describe.
    attempt("alerts", prisma.alert.deleteMany({
      where: {
        OR: [
          { createdAt: { lt: alertCutoff } },
          { category: SUGGESTIVE_SITE_CATEGORY, createdAt: { lt: visitCutoff } },
        ],
      },
    })),
  ]);
  // Issue #672 review (Fable B2, ADR-0028 decision 5): a child's coordinates must not outlive the 30-day
  // location window by riding inside an alert kept for up to a year — the privacy notice and the store
  // data-safety answers both say 30 days. The alert stays (a parent must not lose the record of an SOS);
  // the five keys come off. #2297: the database picks the rows that still have one of them and removes the
  // keys itself, so no metadata is read here and a change made meanwhile to another key is kept.
  const locationKeys = [...ALERT_LOCATION_KEYS];
  const alertLocations = await attempt("alert_locations", cleanInPages(
    (after) => prisma.$queryRaw<{ id: string }[]>`
      SELECT id FROM "Alert"
      WHERE id > ${after}
        AND "createdAt" < (${locationCutoff}::timestamptz AT TIME ZONE 'UTC')
        AND jsonb_typeof(metadata) = 'object' AND metadata ?| ${locationKeys}::text[]
      ORDER BY id LIMIT ${RETENTION_PAGE_SIZE}`,
    ({ id }) => prisma.$executeRaw`
      UPDATE "Alert" SET metadata = metadata - ${locationKeys}::text[]
      WHERE id = ${id} AND jsonb_typeof(metadata) = 'object' AND metadata ?| ${locationKeys}::text[]`,
  ));
  const alertSenderNames = await attempt("alert_sender_names", cleanInPages(
    (after) => alertsNamingTheSender(messageCutoff, after, RETENTION_PAGE_SIZE),
    (alert) => removeSenderName(messageCutoff, alert),
  ));
  // Search alerts have not stored `url` since osra-security#123, and no answer shows it (`withoutSearchUrl`, same rule
  // for what a search alert is). This takes it out of the older rows, when the stored searches go.
  const alertSearchUrls = await attempt("alert_search_urls", cleanInPages(
    (after) => prisma.$queryRaw<{ id: string }[]>`
      SELECT id FROM "Alert"
      WHERE id > ${after}
        AND "lastActivityAt" < (${messageCutoff}::timestamptz AT TIME ZONE 'UTC')
        AND jsonb_typeof(metadata) = 'object' AND metadata ? 'url'
        AND (metadata->>'bodyKey' = 'alertBodySearchFlagged' OR jsonb_typeof(metadata->'engine') = 'string')
      ORDER BY id LIMIT ${RETENTION_PAGE_SIZE}`,
    ({ id }) => prisma.$executeRaw`
      UPDATE "Alert" SET metadata = metadata - 'url'
      WHERE id = ${id}
        AND "lastActivityAt" < (${messageCutoff}::timestamptz AT TIME ZONE 'UTC')
        AND jsonb_typeof(metadata) = 'object' AND metadata ? 'url'
        AND (metadata->>'bodyKey' = 'alertBodySearchFlagged' OR jsonb_typeof(metadata->'engine') = 'string')`,
  ));
  // `routes/alerts.ts` drops this field on arrival, so a row that still has it loses it at any age.
  const alertWindowTitles = await attempt("alert_window_titles", cleanInPages(
    (after) => prisma.$queryRaw<{ id: string }[]>`
      SELECT id FROM "Alert"
      WHERE id > ${after} AND jsonb_typeof(metadata) = 'object' AND metadata ? 'windowTitle'
      ORDER BY id LIMIT ${RETENTION_PAGE_SIZE}`,
    ({ id }) => prisma.$executeRaw`
      UPDATE "Alert" SET metadata = metadata - 'windowTitle'
      WHERE id = ${id} AND jsonb_typeof(metadata) = 'object' AND metadata ? 'windowTitle'`,
  ));
  const alertHelplineNames = await attempt("alert_helpline_names", cleanInPages(
    (after) => alertsNamingAHelpline(messageCutoff, after, RETENTION_PAGE_SIZE),
    ({ id }) => removeHelplineName(messageCutoff, id),
  ));
  if (failed.length > 0) throw new RetentionError(failed, reasons);
  return {
    activityEvents: (a?.count ?? 0) + (url?.count ?? 0) + (messages?.count ?? 0),
    webVisits: w?.count ?? 0,
    socialEvents: s?.count ?? 0,
    locationPings: l?.count ?? 0,
    usageDays: (u?.count ?? 0) + (localUsage?.count ?? 0),
    usageTelemetryWindows: tw?.count ?? 0,
    alerts: al?.count ?? 0,
    alertLocations: alertLocations ?? 0,
    alertSenderNames: alertSenderNames ?? 0,
    expiredSenderMutes: mutes?.count ?? 0,
    alertSearchUrls: alertSearchUrls ?? 0,
    alertWindowTitles: alertWindowTitles ?? 0,
    alertHelplineNames: alertHelplineNames ?? 0,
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
  // #2031: what the child wrote to the parents.
  "helpRequest",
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
  // #1372: who corrected this child's birth year.
  "childBirthYearChange",
  "child",
] as const;

export interface EraseResult {
  erased: true;
  childId: string;
  deletedDevices: string[];
  rows: Record<string, number>;
}

/** #1372: the kind of the message before a child without consent is deleted, for the alert and the record of the email. */
export const CONSENT_WAIT_NOTICE = "consent_wait";
/** The records of that email. They carry the child's id, so they go with the child. */
export const consentWaitNoticesAbout = (childId: string) => ({ kind: CONSENT_WAIT_NOTICE, period: { startsWith: `${childId}:` } });

/**
 * GDPR erasure cascade (ADR-0013 §erasure): every child-scoped row in one transaction, then the
 * Redis state that belongs to the child and its devices. Each deleted device's token is revoked the
 * same way an unpair does (#56, ADR-0032): its `Device` row is gone, so the row's absence is the
 * record and `markDeviceRevoked` publishes that verdict to the cache. It fails closed — a failure to
 * write the cache after the rows are gone rejects the request rather than reporting an erasure whose
 * revocation nobody can see.
 */
export async function eraseChildData(childId: string, deviceTokenTtlSeconds: number): Promise<EraseResult> {
  const devices = await prisma.device.findMany({ where: { childId }, select: { id: true, pushToken: true, platform: true, pairedAt: true, child: { select: { familyId: true } } } });
  const deviceIds = devices.map((d) => d.id);
  const leftFamily = devices.find((d) => d.pairedAt)?.child?.familyId;
  const [, ...results] = await prisma.$transaction([
    // Serialize against child-wide internet requests before deleting their rows or device commands.
    prisma.$queryRaw`SELECT id FROM "Child" WHERE id = ${childId} FOR UPDATE`,
    prisma.childInternetOperation.deleteMany({ where: { childId } }),
    prisma.deviceCommand.deleteMany({ where: { deviceId: { in: deviceIds } } }),
    prisma.deviceApp.deleteMany({ where: { deviceId: { in: deviceIds } } }),
    prisma.locationPing.deleteMany({ where: { childId } }),
    prisma.alert.deleteMany({ where: { childId } }),
    prisma.helpRequest.deleteMany({ where: { childId } }),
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
    prisma.childBirthYearChange.deleteMany({ where: { childId } }),
    prisma.child.delete({ where: { id: childId } }),
    prisma.digestSend.deleteMany({ where: consentWaitNoticesAbout(childId) }),
    ...(leftFamily ? [prisma.family.updateMany({ where: { id: leftFamily }, data: { membersChangedAt: new Date() } })] : []),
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
