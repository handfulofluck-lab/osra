import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import { recentRestore } from "../lib/restoreRecord.js";
import { nextSosReminderMetadata, readSosDeliveryMetadata } from "../lib/sosDelivery.js";

/**
 * Persistent SOS reminder push scheduler (#1305 Item 10 server).
 *
 * Re-pushes active, unacknowledged SOS alerts (`category: "sos"`, `acknowledged: false`,
 * `heldDuringSetup: false`) on a bounded cadence until any parent acknowledges/dismisses the alert
 * (`POST /v1/alerts/:id/ack`) or the active SOS window / attempt cap expires.
 *
 * Multi-replica safety & outage behavior:
 * - Atomic Redis NX claim `jobs:sos-reminder:<alertId>:<nextSeq>` guarantees at most one push per
 *   reminder step across Fargate replicas. When Redis is unavailable, `redis.set(... "NX")` rejects
 *   and is caught to `null`, so reminders **fail closed** (no sweep push is sent while Redis is down,
 *   preventing multi-replica push storms; the initial SOS push and email already ran on alert creation).
 * - Conditional DB update `updateMany({ where: { id, acknowledged: false } })` plus a pre-push ack
 *   re-check prevents dispatching after a prior dismissal. If a dismissal still races an already
 *   in-flight `sos_reminder` frame, Parent clients enforce the terminal dismissal rule
 *   (`applySosRealtimeEvent` in `lib/sosDelivery.ts`): once `alertId` is dismissed, a delayed
 *   reminder for the same `alertId` never reopens the pop-up.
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
const MIN_INTERVAL_SECONDS = 30;
const MAX_INTERVAL_SECONDS = 900;
const DEFAULT_MAX_WINDOW_MINUTES = 60;
const MIN_MAX_WINDOW_MINUTES = 5;
const MAX_MAX_WINDOW_MINUTES = 240;
const DEFAULT_MAX_ATTEMPTS = 12;
const MIN_MAX_ATTEMPTS = 1;
const MAX_MAX_ATTEMPTS = 60;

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
}

export async function runSosReminderSweep(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): Promise<SosReminderSweepRun> {
  const nowMs = now.getTime();
  const nowIso = now.toISOString();
  const intervalMs = sosReminderIntervalMs(env);
  const maxWindowMs = sosReminderMaxWindowMs(env);
  const maxAttempts = sosReminderMaxAttempts(env);
  // After a restore the time without a server doesn't count: an SOS that was still being repeated goes on.
  const restored = await recentRestore(now);
  const lookback = new Date(restored && nowMs - restored.openedAt.getTime() < maxWindowMs
    ? restored.lostAt.getTime() - maxWindowMs
    : nowMs - maxWindowMs);
  const claimTtlSeconds = Math.ceil(maxWindowMs / 1000);

  const candidates = await prisma.alert.findMany({
    where: {
      category: "sos",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: { gte: lookback },
    },
    include: {
      child: { select: { familyId: true, displayName: true } },
    },
  });

  if (!Array.isArray(candidates) || candidates.length === 0) {
    return { checked: 0, pushed: [] };
  }

  const redis = getRedis();
  const pushed: SosReminderPushedItem[] = [];

  for (const row of candidates) {
    if (row.acknowledged || row.heldDuringSetup) continue;
    const childInfo = (row as { child?: { familyId?: string; displayName?: string | null } | null }).child;
    const familyId = childInfo?.familyId;
    if (!familyId || !row.childId) continue;

    const currentMeta = readSosDeliveryMetadata(row.metadata);
    const currentSeq = currentMeta?.seq ?? 1;
    if (currentSeq >= maxAttempts) continue;

    const lastAnchorIso = currentMeta?.lastRemindedAt ?? (row.createdAt instanceof Date ? row.createdAt.toISOString() : String(row.createdAt ?? ""));
    const lastAnchorMs = Date.parse(lastAnchorIso);
    if (!Number.isFinite(lastAnchorMs)) continue;
    if (nowMs - lastAnchorMs < intervalMs) continue;

    const nextSeq = currentSeq + 1;
    const claimKey = `jobs:sos-reminder:${row.id}:${nextSeq}`;
    const claim = await redis.set(claimKey, nowIso, "EX", claimTtlSeconds, "NX").catch(() => null);
    if (claim !== "OK") continue;

    const nextMetadata = nextSosReminderMetadata(row.metadata, nowIso);
    const updated = await prisma.alert.updateMany({
      where: { id: row.id, acknowledged: false },
      data: { metadata: nextMetadata as Prisma.InputJsonValue },
    });
    if (!updated || updated.count === 0) continue;

    const updatedAlert = {
      ...row,
      metadata: nextMetadata,
    };

    // Minimal typed payload (osra-security#99): never publish full alert rows or coordinates on
    // `sos_reminder`; clients fetch authoritative alert details over authenticated HTTP if needed.
    await publishFamilyEvent(familyId, {
      type: "sos_reminder",
      payload: {
        alertId: row.id,
        childId: row.childId,
        seq: nextSeq,
        sosDeliveryId: String(nextMetadata.sosDeliveryId),
      },
      ts: nowIso,
    }).catch(() => undefined);

    // Narrow the in-flight window if a parent dismissed while the realtime publish was running.
    const latest = await Promise.resolve(
      prisma.alert.findUnique({ where: { id: row.id }, select: { acknowledged: true } }),
    ).catch(() => null);
    if (latest?.acknowledged === true) continue;

    await notifyParentsOfAlert(familyId, updatedAlert, childInfo?.displayName ?? undefined, {
      bypassPrefs: true,
    });

    pushed.push({ alertId: row.id, childId: row.childId, seq: nextSeq });
  }

  return { checked: candidates.length, pushed };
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
