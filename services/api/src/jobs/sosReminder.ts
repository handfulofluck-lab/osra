import type { Alert, Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import { recentRestore } from "../lib/restoreRecord.js";
import {
  dispatchSosOutOfBandChannels,
  hasLongSosPlan,
  nextSosReminderMetadata,
  readSosDeliveryMetadata,
  type SosFollowUp,
} from "../lib/sosDelivery.js";

/**
 * Persistent SOS reminder push scheduler (#1305 Item 10 server).
 *
 * Re-pushes active, unacknowledged SOS alerts (`category: "sos"`, `acknowledged: false`,
 * `heldDuringSetup: false`) on a bounded cadence until any parent acknowledges/dismisses the alert
 * (`POST /v1/alerts/:id/ack`) or the active SOS window / attempt cap expires.
 *
 * Limits approved by Karim on 23 Dec 2026 (#2027): the app alert repeats every 2 minutes for the first hour,
 * then every 15 minutes until 24 hours; each parent gets at most 3 emails over 30 minutes and 2 texts 5
 * minutes apart. All of it stops as soon as one parent dismisses the SOS.
 *
 * Due times count from the SOS itself: 2:00 to 60:00, then 75:00 to 23:45 h. A sweep only picks up what is
 * due, so it never moves the next one. After an outage one app alert covers all the times that were missed.
 * Nothing starts later than 24 hours after the SOS. After a restore from a backup the time without a server is left
 * out of all these times (`recentRestore`), so an open SOS goes on where it stopped and gets no extra repeats.
 *
 * Every repeat, on every channel, starts with a fresh read:
 * - Dismissed, held or gone: nothing more is sent for this SOS.
 * - Read failed: nothing is sent and the attempt is not used up. Each sweep tries again, for at most 10 minutes
 *   after the due time. Then the attempt is dropped and `sos_repeat_missed` alarms the team.
 * - Open: the attempt is claimed in Redis (NX, one server only) right before it is sent, so it never goes out
 *   twice. For the app alert the conditional write that follows is the last check.
 * A call already on its way to a provider when a parent dismisses the SOS cannot be called back. The Parent app
 * then keeps the SOS closed (`applySosRealtimeEvent` in `lib/sosDelivery.ts`).
 *
 * While Redis is down or hangs no repeat is sent, because none can be claimed. `sos_repeat_blocked` then alarms
 * the team, at the first repeat that is held up and at most every 10 minutes per server. The first alert, email and text do not
 * depend on any of this: they go out when the SOS is raised.
 *
 * - `sos_reminder` publishes only minimal typed identifiers `{ alertId, childId, seq, sosDeliveryId }`
 *   (never the full alert row or coordinates) and is gated by `EVENT_PERMISSION.sos_reminder = "alerts"`
 *   in `realtime/gateway.ts` (osra-security#99).
 * - Each reminder mints a fresh opaque v4 UUID `sosDeliveryId` (never `alert.id`), so APNs/FCM
 *   deliver a fresh Time-Sensitive (or Critical once enabled) alert without leaking PII (#410).
 *
 * Honors `JOBS_ENABLED=0` and `NODE_ENV=test`; exports `runSosReminderSweep()` for tests.
 */

export const SOS_REMINDER_TICK_MS = 30_000;
const DEFAULT_INTERVAL_SECONDS = 120;
const MIN_INTERVAL_SECONDS = 120;
const MAX_INTERVAL_SECONDS = 900;
/** After the first hour the app alert repeats every 15 minutes. */
const FAST_PHASE_MS = 60 * 60_000;
const SLOW_INTERVAL_MS = 15 * 60_000;
/** For an SOS raised before #2027 was deployed (`SOS_LONG_PLAN`). */
const OLD_PLAN_WINDOW_MS = 60 * 60_000;
const OLD_PLAN_MAX_ATTEMPTS = 12;
const DEFAULT_MAX_WINDOW_MINUTES = 24 * 60;
const MIN_MAX_WINDOW_MINUTES = 5;
const MAX_MAX_WINDOW_MINUTES = 24 * 60;
/** The first alert, 30 repeats in the first hour and 91 until 23:45 h. */
const DEFAULT_MAX_ATTEMPTS = 122;
const MIN_MAX_ATTEMPTS = 1;
const MAX_MAX_ATTEMPTS = 122;
const WRITE_TRIES = 3;

/** When each later email or text is due, counted from the SOS. */
export const SOS_FOLLOW_UPS: ReadonlyArray<SosFollowUp & { afterMs: number }> = [
  { channel: "sms", attempt: 2, afterMs: 5 * 60_000 },
  { channel: "email", attempt: 2, afterMs: 15 * 60_000 },
  { channel: "email", attempt: 3, afterMs: 30 * 60_000 },
];
/** How long after its due time a repeat may still be tried. */
const RETRY_MS = 10 * 60_000;

/** A CloudWatch alarm matches on this name (`infra/terraform/env/sos_repeat_alarms.tf`). */
export const SOS_REPEAT_MISSED_EVENT = "sos_repeat_missed";
export const SOS_REPEAT_BLOCKED_EVENT = "sos_repeat_blocked";
const BLOCKED_REPORT_EVERY_MS = 10 * 60_000;
/** Redis can hang instead of failing; a sweep must not hang with it. */
const REDIS_WAIT_MS = 3_000;

export function sosReminderIntervalMs(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SOS_REMINDER_INTERVAL_SECONDS);
  const seconds = Number.isFinite(raw)
    ? Math.max(MIN_INTERVAL_SECONDS, Math.min(MAX_INTERVAL_SECONDS, Math.floor(raw)))
    : DEFAULT_INTERVAL_SECONDS;
  return seconds * 1000;
}

export function sosReminderMaxWindowMs(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SOS_REMINDER_MAX_WINDOW_MINUTES);
  const minutes = Number.isFinite(raw)
    ? Math.max(MIN_MAX_WINDOW_MINUTES, Math.min(MAX_MAX_WINDOW_MINUTES, Math.floor(raw)))
    : DEFAULT_MAX_WINDOW_MINUTES;
  return minutes * 60_000;
}

export function sosReminderMaxAttempts(env: NodeJS.ProcessEnv = process.env): number {
  const raw = Number(env.SOS_REMINDER_MAX_ATTEMPTS);
  return Number.isFinite(raw)
    ? Math.max(MIN_MAX_ATTEMPTS, Math.min(MAX_MAX_ATTEMPTS, Math.floor(raw)))
    : DEFAULT_MAX_ATTEMPTS;
}

export interface SosReminderPushedItem {
  alertId: string;
  childId: string;
  seq: number;
}

export interface SosReminderSweepRun {
  checked: number;
  pushed: SosReminderPushedItem[];
  followUps: Array<SosFollowUp & { alertId: string }>;
}

/** The newest app alert that is due at this age, in ms after the SOS; 0 when none is due yet. */
function latestDueMs(ageMs: number, fastIntervalMs: number): number {
  const slowIntervalMs = Math.max(SLOW_INTERVAL_MS, fastIntervalMs);
  if (ageMs >= FAST_PHASE_MS + slowIntervalMs) {
    return FAST_PHASE_MS + Math.floor((ageMs - FAST_PHASE_MS) / slowIntervalMs) * slowIntervalMs;
  }
  return Math.floor(Math.min(ageMs, FAST_PHASE_MS) / fastIntervalMs) * fastIntervalMs;
}

type FreshSos = { state: "open"; row: Alert } | { state: "closed" } | { state: "unknown" };

/** The SOS as it is now. "unknown" means that the read failed, and then nothing may be sent. */
async function readSos(id: string): Promise<FreshSos> {
  try {
    const row = await prisma.alert.findUnique({ where: { id } });
    return row && !row.acknowledged && !row.heldDuringSetup ? { state: "open", row } : { state: "closed" };
  } catch {
    return { state: "unknown" };
  }
}

type RepeatChannel = "app" | "email" | "sms";

function reportMissed(channel: RepeatChannel, dueMs: number): void {
  console.error(JSON.stringify({ event: SOS_REPEAT_MISSED_EVENT, channel, dueMinute: Math.round(dueMs / 60_000) }));
}

class RedisUnavailable extends Error {}

async function redisOrThrow<T>(command: () => Promise<T>): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  try {
    return await Promise.race([
      command(),
      new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new Error("redis_timeout")), REDIS_WAIT_MS);
      }),
    ]);
  } catch {
    throw new RedisUnavailable();
  } finally {
    clearTimeout(timer);
  }
}

/** Kept per server, because the servers cannot agree on anything while Redis is away. */
let lastBlockedReportMs = -Infinity;

export function resetSosReminderStateForTest(): void {
  lastBlockedReportMs = -Infinity;
}

function reportBlocked(nowMs: number, channel: RepeatChannel, dueMs: number): void {
  if (nowMs - lastBlockedReportMs < BLOCKED_REPORT_EVERY_MS) return;
  lastBlockedReportMs = nowMs;
  console.error(JSON.stringify({ event: SOS_REPEAT_BLOCKED_EVENT, channel, dueMinute: Math.round(dueMs / 60_000) }));
}

export async function runSosReminderSweep(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): Promise<SosReminderSweepRun> {
  const startedAt = Date.now();
  /** Moves on during a long sweep, so that nothing starts after the last minute. */
  const clockMs = () => now.getTime() + (Date.now() - startedAt);
  const nowIso = now.toISOString();
  const fastIntervalMs = sosReminderIntervalMs(env);
  const maxWindowMs = sosReminderMaxWindowMs(env);
  const maxAttempts = sosReminderMaxAttempts(env);
  // After a restore the time without a server doesn't count: an SOS that was still being repeated goes on.
  const restored = await recentRestore(now);
  const lostMs = restored?.lostAt.getTime() ?? -Infinity;
  const awayMs = restored ? Math.max(0, restored.openedAt.getTime() - lostMs) : 0;
  /** How old an SOS is at this moment, without the time the server was away. */
  const ageAt = (createdMs: number, atMs: number) =>
    createdMs >= lostMs || atMs <= lostMs ? atMs - createdMs : Math.max(lostMs, atMs - awayMs) - createdMs;
  const claimTtlSeconds = Math.ceil(maxWindowMs / 1000);

  const candidates = await prisma.alert.findMany({
    where: {
      category: "sos",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: { gte: new Date(now.getTime() - maxWindowMs - awayMs) },
    },
    include: {
      child: { select: { familyId: true, displayName: true } },
    },
  });

  if (!Array.isArray(candidates) || candidates.length === 0) {
    return { checked: 0, pushed: [], followUps: [] };
  }

  const redis = getRedis();
  const pushed: SosReminderPushedItem[] = [];
  const followUps: SosReminderSweepRun["followUps"] = [];
  const claim = async (key: string) =>
    (await redisOrThrow(() => redis.set(key, nowIso, "EX", claimTtlSeconds, "NX"))) === "OK";
  const release = (key: string) => redisOrThrow(() => redis.del(key)).catch(() => 0);

  /** The due time of the app alert this SOS still has to get now, or null. */
  const pendingDueMs = (row: Pick<Alert, "createdAt" | "metadata">): number | null => {
    const createdMs = new Date(row.createdAt).getTime();
    const ageMs = ageAt(createdMs, clockMs());
    const dueMs = latestDueMs(ageMs, fastIntervalMs);
    if (!(dueMs > 0) || dueMs >= maxWindowMs || ageMs > maxWindowMs) return null;
    const meta = readSosDeliveryMetadata(row.metadata);
    const seq = meta?.seq ?? 1;
    if (seq >= maxAttempts) return null;
    if (!hasLongSosPlan(row.metadata) && (ageMs > OLD_PLAN_WINDOW_MS || seq >= OLD_PLAN_MAX_ATTEMPTS)) return null;
    const lastMs = Date.parse(meta?.lastRemindedAt ?? "");
    return Number.isFinite(lastMs) && ageAt(createdMs, lastMs) >= dueMs ? null : dueMs;
  };

  /** The repeat being worked on, for the report when Redis does not answer. */
  let current: { channel: RepeatChannel; dueMs: number } = { channel: "app", dueMs: 0 };
  try {
    for (const candidate of candidates) {
      const child = candidate.child;
      const dueMs = pendingDueMs(candidate);
      if (!child?.familyId || !candidate.childId || dueMs === null) continue;
      current = { channel: "app", dueMs };
      const claimKey = `jobs:sos-reminder:${candidate.id}:${dueMs}`;
      // Holds the due time of the first repeat that could not be checked, until one is sent.
      const failedKey = `jobs:sos-reminder-failed:${candidate.id}`;
      const ageMs = ageAt(new Date(candidate.createdAt).getTime(), clockMs());

      const failedRaw = await redisOrThrow(() => redis.get(failedKey));
      if (failedRaw !== null && ageMs >= Number(failedRaw) + RETRY_MS) {
        const expired = ageMs >= dueMs + RETRY_MS;
        if (expired) await claim(claimKey);
        if ((await release(failedKey)) === 1) reportMissed("app", Number(failedRaw));
        if (expired) continue;
      }

      let claimed = false;
      let sent: { row: Alert; metadata: Record<string, unknown> } | null = null;
      let retry = true;
      for (let attempt = 0; attempt < WRITE_TRIES && !sent; attempt += 1) {
        const fresh = await readSos(candidate.id);
        if (fresh.state === "unknown") break;
        if (fresh.state === "closed" || pendingDueMs(fresh.row) !== dueMs) {
          retry = false;
          break;
        }
        if (!claimed && !(await claim(claimKey))) {
          retry = false;
          break;
        }
        claimed = true;
        // Written only onto the metadata just read, so a repeat and a fresh position that arrive together never
        // undo each other (#2027).
        const base = fresh.row.metadata;
        const metadata = nextSosReminderMetadata(base, nowIso);
        try {
          const { count } = await prisma.alert.updateMany({
            where: {
              id: candidate.id,
              acknowledged: false,
              heldDuringSetup: false,
              ...(base === null ? {} : { metadata: { equals: base as Prisma.InputJsonValue } }),
            },
            data: { metadata: metadata as Prisma.InputJsonValue },
          });
          if (count > 0) sent = { row: fresh.row, metadata };
        } catch {
          break;
        }
      }
      if (!sent) {
        if (retry && ageMs >= dueMs + RETRY_MS) {
          // Already too late to try again; the claim makes one server report it, once.
          if (claimed || (await claim(claimKey))) reportMissed("app", dueMs);
        } else if (retry) {
          if (claimed) await release(claimKey);
          const marked = await redisOrThrow(() => redis.set(failedKey, String(dueMs), "EX", claimTtlSeconds, "NX"));
          // Another server may have sent it while this one could not read it. Then nothing is missing.
          if (marked === "OK" && (await redisOrThrow(() => redis.get(claimKey))) !== null) await release(failedKey);
        }
        continue;
      }

      const { row, metadata } = sent;
      const seq = Number(metadata.sosDeliverySeq);
      // Both start right after the write that confirmed the SOS is open; neither waits for the other.
      await Promise.all([
        // Minimal typed payload (osra-security#99): never publish full alert rows or coordinates on
        // `sos_reminder`; clients fetch authoritative alert details over authenticated HTTP if needed.
        publishFamilyEvent(child.familyId, {
          type: "sos_reminder",
          payload: { alertId: row.id, childId: candidate.childId, seq, sosDeliveryId: String(metadata.sosDeliveryId) },
          ts: nowIso,
        }).catch(() => undefined),
        notifyParentsOfAlert(child.familyId, { ...row, metadata: metadata as Prisma.JsonObject }, child.displayName ?? undefined, {
          bypassPrefs: true,
        }),
      ]);
      // Always, because another server may have set it after this one looked.
      await release(failedKey);
      pushed.push({ alertId: row.id, childId: candidate.childId, seq });
    }

    // After every push, so a slow email or text provider never holds back an app alert.
    for (const candidate of candidates) {
      const child = candidate.child;
      if (!child?.familyId || !hasLongSosPlan(candidate.metadata)) continue;
      for (const { channel, attempt, afterMs } of SOS_FOLLOW_UPS) {
        const createdMs = new Date(candidate.createdAt).getTime();
        const ageMs = ageAt(createdMs, clockMs());
        if (ageMs < afterMs || ageMs > maxWindowMs) continue;
        // Settled before the server was lost. Its claim may be gone by now, and that is not a missed repeat.
        if (createdMs + afterMs + RETRY_MS <= lostMs) continue;
        current = { channel, dueMs: afterMs };
        const claimKey = `jobs:sos-follow-up:${candidate.id}:${channel}:${attempt}`;
        if ((await redisOrThrow(() => redis.get(claimKey))) !== null) continue;
        const fresh = await readSos(candidate.id);
        if (fresh.state === "closed") break;
        if (ageMs >= afterMs + RETRY_MS) {
          // Too late to send. The claim makes one server report it, once.
          if (await claim(claimKey)) reportMissed(channel, afterMs);
          continue;
        }
        if (fresh.state === "unknown" || !(await claim(claimKey))) continue;
        await dispatchSosOutOfBandChannels(child.familyId, fresh.row, child.displayName ?? undefined, env, {
          channel,
          attempt,
        });
        followUps.push({ alertId: candidate.id, channel, attempt });
      }
    }
  } catch (err) {
    if (!(err instanceof RedisUnavailable)) throw err;
    // Nothing can be claimed, so the rest of the sweep would only wait. The next one tries again.
    reportBlocked(now.getTime(), current.channel, current.dueMs);
  }

  return { checked: candidates.length, pushed, followUps };
}

export function startSosReminderScheduler(intervalMs: number = SOS_REMINDER_TICK_MS): { stop(): void } {
  if (process.env.JOBS_ENABLED === "0" || process.env.NODE_ENV === "test") {
    return { stop() {} };
  }
  const tick = () => {
    void runSosReminderSweep().catch((err) => {
      console.error("[jobs:sos-reminder] sweep failed", err instanceof Error ? err.message : "unknown_error");
    });
  };
  const timer = setInterval(tick, intervalMs);
  timer.unref();
  return {
    stop() {
      clearInterval(timer);
    },
  };
}
