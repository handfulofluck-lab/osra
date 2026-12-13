import { isValidTimeZone, localParts } from "./digestSchedule.js";

/**
 * Pure calendar-day splitting and proportional minute allocation for dated telemetry windows (#1729).
 *
 * Kept free of database or HTTP imports so exact-midnight boundaries, DST days (23h / 25h),
 * cross-timezone proportional splits, and largest-remainder rounding are unit-tested directly.
 */

export const MAX_USAGE_WINDOWS_PER_BATCH = 14;
export const MAX_WINDOW_FUTURE_SKEW_MS = 15 * 60_000;
export const MAX_WINDOW_AGE_MS = 30 * 86_400_000;
export const ISO_LOCAL_DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

export interface LocalDaySegment {
  /** Calendar date at 00:00:00.000Z (what a PostgreSQL `@db.Date` column stores). */
  day: Date;
  /** Overlap duration in milliseconds (> 0). */
  durationMs: number;
}

export interface ValidatedUsageWindow {
  windowId: string;
  startedAt: Date;
  endedAt: Date;
  childLocalDate: Date;
  totalMinutes: number;
  appUsage: ReadonlyArray<{ packageId: string; minutes: number }>;
}

/**
 * Parses a strict `YYYY-MM-DD` calendar date into a UTC midnight `Date`, returning `null` for
 * impossible dates such as `2026-02-31` or malformed strings.
 */
export function parseValidIsoDate(raw: string): Date | null {
  if (!ISO_LOCAL_DATE_RE.test(raw)) return null;
  const [yStr, mStr, dStr] = raw.split("-");
  const y = Number(yStr);
  const m = Number(mStr);
  const d = Number(dStr);
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== m - 1 || dt.getUTCDate() !== d) {
    return null;
  }
  return dt;
}

function localDateKey(ms: number, timeZone: string): string {
  if (timeZone === "UTC") return new Date(ms).toISOString().slice(0, 10);
  return localParts(new Date(ms), timeZone).date;
}

function utcDateFromKey(dateKey: string): Date {
  return new Date(`${dateKey}T00:00:00.000Z`);
}

/**
 * Exact UTC epoch millisecond of the first instant strictly after `atMs` whose local calendar date
 * in `timeZone` differs from `atMs`'s local calendar date.
 *
 * Uses a 1-hour step bracket followed by millisecond binary search (~22 iterations), so 23h
 * spring-forward days, 25h fall-back days, half-hour offsets, and midnight DST transitions are
 * all handled without fixed 24-hour assumptions.
 */
function nextLocalMidnightMs(atMs: number, timeZone: string): number {
  const curDate = localDateKey(atMs, timeZone);
  if (timeZone === "UTC") {
    const d = utcDateFromKey(curDate);
    return d.getTime() + 86_400_000;
  }
  const HOUR_MS = 3_600_000;
  let lo = atMs;
  let hi = atMs + HOUR_MS;
  // A local calendar day is at most ~26 hours even under extreme DST shifts; cap at 36h as a safety bound.
  let steps = 0;
  while (localDateKey(hi, timeZone) === curDate && steps < 36) {
    lo = hi;
    hi += HOUR_MS;
    steps += 1;
  }
  while (lo + 1 < hi) {
    const mid = lo + Math.floor((hi - lo) / 2);
    if (localDateKey(mid, timeZone) === curDate) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return hi;
}

/**
 * Exact UTC instant of local midnight (`00:00:00.000`, or the first local instant on a
 * midnight spring-forward day) at the start of calendar date `day` in `timeZone` (#1729,
 * Claude ADR-0061 cutover ruling 7666042652).
 *
 * Examples:
 * - `2026-12-13` in `America/Los_Angeles` (UTC-8) → `2026-12-13T08:00:00.000Z`
 * - `2026-12-13` in `Asia/Dubai` (UTC+4) → `2026-12-12T20:00:00.000Z`
 */
export function localMidnightUtc(day: Date, timeZone?: string | null): Date {
  const tz = timeZone && timeZone !== "UTC" && isValidTimeZone(timeZone) ? timeZone : "UTC";
  const targetKey = day.toISOString().slice(0, 10);
  if (tz === "UTC") {
    return utcDateFromKey(targetKey);
  }
  const HOUR_MS = 3_600_000;
  // Start 18h before UTC midnight so even UTC+14 is strictly before `targetKey`.
  let lo = utcDateFromKey(targetKey).getTime() - 18 * HOUR_MS;
  let hi = lo + HOUR_MS;
  let steps = 0;
  while (localDateKey(hi, tz) < targetKey && steps < 48) {
    lo = hi;
    hi += HOUR_MS;
    steps += 1;
  }
  while (lo + 1 < hi) {
    const mid = lo + Math.floor((hi - lo) / 2);
    if (localDateKey(mid, tz) < targetKey) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return new Date(hi);
}

/**
 * Splits a validated usage window at the single UTC cutover instant `cutoverAt` BEFORE
 * any midnight splitting (Claude ADR-0061 cutover ruling 7666042652):
 *
 * - Entirely before `cutoverAt` (`endedAt <= cutoverAt`, or zero-length `< cutoverAt`) → `{ archive: window, local: null }`
 * - Entirely at or after `cutoverAt` (`startedAt >= cutoverAt`) → `{ archive: null, local: window }`
 * - Strictly spanning `cutoverAt` → proportional millisecond split with largest-remainder rounding
 *   so `archive.totalMinutes + local.totalMinutes === window.totalMinutes` and per-app totals match.
 */
export function splitWindowAtCutover(
  window: ValidatedUsageWindow,
  cutoverAt: Date,
): { archive: ValidatedUsageWindow | null; local: ValidatedUsageWindow | null } {
  const startMs = window.startedAt.getTime();
  const endMs = window.endedAt.getTime();
  const cutMs = cutoverAt.getTime();

  if (endMs <= cutMs && (startMs < cutMs || endMs < cutMs)) {
    return { archive: window, local: null };
  }
  if (startMs >= cutMs) {
    return { archive: null, local: window };
  }

  const segments: LocalDaySegment[] = [
    { day: new Date(0), durationMs: cutMs - startMs },
    { day: new Date(0), durationMs: endMs - cutMs },
  ];
  const [archiveTotal, localTotal] = allocateMinutesProportionally(window.totalMinutes, segments);
  const archiveApps: Array<{ packageId: string; minutes: number }> = [];
  const localApps: Array<{ packageId: string; minutes: number }> = [];
  for (const app of window.appUsage) {
    const [archMin, locMin] = allocateMinutesProportionally(app.minutes, segments);
    if (archMin > 0) archiveApps.push({ packageId: app.packageId, minutes: archMin });
    if (locMin > 0) localApps.push({ packageId: app.packageId, minutes: locMin });
  }

  return {
    archive: {
      ...window,
      startedAt: window.startedAt,
      endedAt: cutoverAt,
      totalMinutes: archiveTotal,
      appUsage: archiveApps,
    },
    local: {
      ...window,
      startedAt: cutoverAt,
      endedAt: window.endedAt,
      totalMinutes: localTotal,
      appUsage: localApps,
    },
  };
}

/**
 * Splits half-open interval `[startedAt, endedAt)` across local calendar midnight boundaries in
 * `timeZone` (default `"UTC"`).
 *
 * - A window ending at exact `00:00:00.000` local midnight produces a single segment on the earlier
 *   day and zero milliseconds on the new day.
 * - A zero-length window (`startedAt === endedAt`) maps 100% to `startedAt`'s local calendar day.
 */
export function splitIntervalAcrossLocalDays(
  startedAt: Date,
  endedAt: Date,
  timeZone?: string | null,
): LocalDaySegment[] {
  const tz = timeZone && timeZone !== "UTC" && isValidTimeZone(timeZone) ? timeZone : "UTC";
  const startMs = startedAt.getTime();
  const endMs = endedAt.getTime();
  if (endMs <= startMs) {
    return [{ day: utcDateFromKey(localDateKey(startMs, tz)), durationMs: 1 }];
  }
  const startKey = localDateKey(startMs, tz);
  const endKey = localDateKey(endMs, tz);
  if (startKey === endKey) {
    return [{ day: utcDateFromKey(startKey), durationMs: endMs - startMs }];
  }
  const segments: LocalDaySegment[] = [];
  let curMs = startMs;
  // Cap iterations to 32 days (validated windows are <= 30 days old).
  let guard = 0;
  while (curMs < endMs && guard < 35) {
    const curKey = localDateKey(curMs, tz);
    const nextMidnight = nextLocalMidnightMs(curMs, tz);
    const segEnd = Math.min(nextMidnight, endMs);
    if (segEnd > curMs) {
      segments.push({ day: utcDateFromKey(curKey), durationMs: segEnd - curMs });
    }
    curMs = segEnd;
    guard += 1;
  }
  return segments;
}

/**
 * Allocates integer `minutes` across `segments` proportionally to `durationMs` using largest-remainder
 * rounding (Hamilton method), breaking exact ties deterministically in favour of the earlier segment.
 *
 * Invariant: `sum(result) === minutes` for all `minutes >= 0` and non-empty `segments`.
 */
export function allocateMinutesProportionally(
  minutes: number,
  segments: ReadonlyArray<LocalDaySegment>,
): number[] {
  const count = segments.length;
  if (count === 0) return [];
  const total = Math.max(0, Math.round(minutes));
  if (total === 0) return new Array<number>(count).fill(0);
  if (count === 1) return [total];

  const totalMs = segments.reduce((sum, s) => sum + s.durationMs, 0);
  if (totalMs <= 0) {
    const out = new Array<number>(count).fill(0);
    out[0] = total;
    return out;
  }

  const base = new Array<number>(count).fill(0);
  const remainders: Array<{ index: number; rem: number }> = [];
  let allocated = 0;
  for (let i = 0; i < count; i += 1) {
    const exact = (total * segments[i].durationMs) / totalMs;
    const floored = Math.floor(exact);
    base[i] = floored;
    allocated += floored;
    remainders.push({ index: i, rem: exact - floored });
  }
  const leftover = total - allocated;
  if (leftover > 0) {
    remainders.sort((a, b) => (b.rem !== a.rem ? b.rem - a.rem : a.index - b.index));
    for (let i = 0; i < leftover; i += 1) {
      base[remainders[i].index] += 1;
    }
  }
  return base;
}

export interface RawUsageWindowPayload {
  windowId: string;
  startedAt: string;
  endedAt: string;
  childLocalDate: string;
  totalMinutes: number;
  appUsage: ReadonlyArray<{ packageId: string; minutes: number }>;
}

/**
 * Validates window timestamp and calendar-date invariants against server `now`.
 * Returns either `{ ok: true, windows }` or `{ ok: false, reason }`.
 */
export function validateUsageWindows(
  rawWindows: ReadonlyArray<RawUsageWindowPayload>,
  now: Date,
): { ok: true; windows: ValidatedUsageWindow[] } | { ok: false; reason: string } {
  if (rawWindows.length > MAX_USAGE_WINDOWS_PER_BATCH) {
    return { ok: false, reason: "too_many_usage_windows" };
  }
  const nowMs = now.getTime();
  const minMs = nowMs - MAX_WINDOW_AGE_MS;
  const maxMs = nowMs + MAX_WINDOW_FUTURE_SKEW_MS;
  const validated: ValidatedUsageWindow[] = [];

  for (const w of rawWindows) {
    const startedAt = new Date(w.startedAt);
    const endedAt = new Date(w.endedAt);
    if (Number.isNaN(startedAt.getTime()) || Number.isNaN(endedAt.getTime())) {
      return { ok: false, reason: "invalid_window_timestamp" };
    }
    if (startedAt.getTime() > endedAt.getTime()) {
      return { ok: false, reason: "reversed_window_bounds" };
    }
    if (endedAt.getTime() > maxMs) {
      return { ok: false, reason: "future_window_timestamp" };
    }
    if (startedAt.getTime() < minMs) {
      return { ok: false, reason: "stale_window_timestamp" };
    }
    const childLocalDate = parseValidIsoDate(w.childLocalDate);
    if (!childLocalDate) {
      return { ok: false, reason: "invalid_child_local_date" };
    }
    validated.push({
      windowId: w.windowId,
      startedAt,
      endedAt,
      childLocalDate,
      totalMinutes: w.totalMinutes,
      appUsage: w.appUsage,
    });
  }

  return { ok: true, windows: validated };
}
