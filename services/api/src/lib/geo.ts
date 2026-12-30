const EARTH_RADIUS_M = 6371000;

/** Great-circle distance in meters between two lat/lng coordinates (haversine formula). */
export function haversineMeters(lat1: number, lng1: number, lat2: number, lng2: number): number {
  const toRad = (deg: number) => (deg * Math.PI) / 180;
  const dLat = toRad(lat2 - lat1);
  const dLng = toRad(lng2 - lng1);
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLng / 2) ** 2;
  return 2 * EARTH_RADIUS_M * Math.asin(Math.sqrt(a));
}

/** Return true when a coordinate lies within a circular geofence. */
export function isInsideFence(
  lat: number,
  lng: number,
  fence: { lat: number; lng: number; radiusM: number },
): boolean {
  return haversineMeters(lat, lng, fence.lat, fence.lng) <= fence.radiusM;
}

/**
 * Quiet period, in minutes, beyond which an enter/exit comparison is described as stale
 * (issue #243). Six hours: longer than a normal evening of the phone being off, so the ordinary
 * overnight case stays silent about the gap; a comparison across it still raises the alert, it
 * just says how old the "before" position was.
 */
const GEOFENCE_STALE_GAP_MINUTES = 360;

/** A ping as far as the transition rule is concerned: where it was, and when it was taken. */
export type GeofencePoint = { lat: number; lng: number; timestamp?: Date | string | null };

/**
 * A ping with the millisecond value the pair was ordered by (issue #247).
 *
 * `pingsInOrder` already resolves a missing `timestamp` to the request's receive time in order
 * to sort, and then threw that value away — so a timestamp-less ping was ordered as "now" but had no
 * `timestamp` for the gap, and a real 14-hour silence went unmentioned. Carrying `ms` makes the gap
 * use the same clock as the ordering, so the note cannot disagree with the comparison.
 */
export type TransitionPoint = GeofencePoint & { ms: number };

export type GeofenceTransition =
  | { kind: "none"; gapMinutes: null }
  | { kind: "entered" | "exited"; gapMinutes: number | null };

/** A ping's time in ms; a ping without one counts as received at `fallback`. */
function timestampMs(point: GeofencePoint, fallback: number): number {
  if (point.timestamp === null || point.timestamp === undefined) return fallback;
  const ms = new Date(point.timestamp).getTime();
  return Number.isFinite(ms) ? ms : fallback;
}

/**
 * The pings a geofence is judged on, oldest first (issue #243 review, F1 + F2; #2325).
 *
 * An upload is not in time order: the Android agent sends fresh in-memory pings first and the older
 * Room-buffered ones after. So it is sorted by `timestamp` — a ping without one counts as received
 * now — and starts at the stored previous ping. What isn't newer than that is left out: a re-sent or
 * delayed batch must not raise an old alert as if it were fresh.
 *
 * One entry means there is nothing to compare: the first ping ever is a baseline (you cannot arrive
 * somewhere we never knew you were), and an upload with nothing new leaves only the previous ping.
 * A previous ping with no usable timestamp counts as older than the upload.
 */
export function pingsInOrder(
  previous: GeofencePoint | null | undefined,
  upload: GeofencePoint[],
  receivedAt: Date | number = Date.now(),
): TransitionPoint[] {
  const receivedMs = typeof receivedAt === "number" ? receivedAt : receivedAt.getTime();
  // A stable sort: the array position breaks ties, so the same upload is always read the same way.
  const fresh = upload.map((point) => ({ ...point, ms: timestampMs(point, receivedMs) })).sort((a, b) => a.ms - b.ms);
  if (!previous) return fresh;
  const start = { ...previous, ms: timestampMs(previous, Number.NEGATIVE_INFINITY) };
  return [start, ...fresh.filter((point) => point.ms > start.ms)];
}

/** An arrival or departure, and whether it is the newest one: then the child is still there, or still away. */
export type PlaceCrossing = { kind: "entered" | "exited"; gapMinutes: number | null; ms: number; newest: boolean };

/** A crossing that was already followed by another one is told for a day. The newest one is always told. */
const PAST_CROSSING_MS = 24 * 60 * 60 * 1000;

/**
 * The arrivals and departures at one place that a parent is told, oldest first (#2325).
 *
 * Every step is judged, not only the last one: a phone that was offline during the arrival sends
 * [outside, inside, inside]. Told are the last arrival and the last departure, so at most two for one
 * upload, however often the positions jump at the edge of the place.
 */
export function crossingsToTell(
  pings: TransitionPoint[],
  fence: { lat: number; lng: number; radiusM: number },
  receivedAt: Date,
): PlaceCrossing[] {
  const last = new Map<PlaceCrossing["kind"], PlaceCrossing>();
  for (let i = 1; i < pings.length; i++) {
    const { kind, gapMinutes } = geofenceTransition(pings[i - 1], pings[i], fence);
    if (kind !== "none") last.set(kind, { kind, gapMinutes, ms: pings[i].ms, newest: false });
  }
  const told = [...last.values()].sort((a, b) => a.ms - b.ms);
  if (told.length > 0) told[told.length - 1].newest = true;
  return told.filter((crossing) => crossing.newest || receivedAt.getTime() - crossing.ms <= PAST_CROSSING_MS);
}

/**
 * Decide a geofence enter/exit between two pings of `pingsInOrder` (issue #243).
 *
 * A previous position at any age is compared normally: suppressing the alert on age would drop the
 * ordinary case where a phone is off at home overnight and on at school in the morning. Only when
 * the gap between them is over `GEOFENCE_STALE_GAP_MINUTES` does the transition say so via
 * `gapMinutes`, and the caller puts it in the alert. A `before` with no usable timestamp gives
 * `gapMinutes: null` — unknown age, so no claim either way.
 *
 * The returned `kind` is the transition only; the caller applies `notifyOnEnter`/`notifyOnExit`.
 */
export function geofenceTransition(
  before: GeofencePoint,
  now: GeofencePoint,
  fence: { lat: number; lng: number; radiusM: number },
): GeofenceTransition {
  const insideNow = isInsideFence(now.lat, now.lng, fence);
  const insideBefore = isInsideFence(before.lat, before.lng, fence);
  if (insideNow === insideBefore) return { kind: "none", gapMinutes: null };
  return {
    kind: insideNow ? "entered" : "exited",
    gapMinutes: pairGapMinutes(before, now),
  };
}

/**
 * Gap in whole minutes for a pair, or null when the age of "before" is unknown.
 *
 * Prefers the `ms` the pair was ordered by (issue #247): a ping without a `timestamp` still has a
 * real receive time, and the note must agree with the ordering rather than fall silent. Plain
 * `GeofencePoint` callers keep the timestamp-only behaviour. A `before` with no usable time at all
 * (ordered as `-Infinity`) gives null — the age is not claimed either way.
 */
function pairGapMinutes(before: TransitionPoint | GeofencePoint, now: TransitionPoint | GeofencePoint): number | null {
  const beforeMs = typeof (before as TransitionPoint).ms === "number" ? (before as TransitionPoint).ms : null;
  const nowMs = typeof (now as TransitionPoint).ms === "number" ? (now as TransitionPoint).ms : null;
  if (beforeMs !== null && nowMs !== null) {
    if (!Number.isFinite(beforeMs) || !Number.isFinite(nowMs)) return null;
    const minutes = Math.floor((nowMs - beforeMs) / 60000);
    return minutes > GEOFENCE_STALE_GAP_MINUTES ? minutes : null;
  }
  return staleGapMinutes(before.timestamp, now.timestamp);
}

/** Gap in whole minutes when it exceeds the stale threshold, otherwise null. */
function staleGapMinutes(
  beforeTs: Date | string | null | undefined,
  nowTs: Date | string | null | undefined,
): number | null {
  if (!beforeTs || !nowTs) return null;
  const from = new Date(beforeTs).getTime();
  const to = new Date(nowTs).getTime();
  if (!Number.isFinite(from) || !Number.isFinite(to)) return null;
  const gap = Math.floor((to - from) / 60000);
  return gap > GEOFENCE_STALE_GAP_MINUTES ? gap : null;
}
