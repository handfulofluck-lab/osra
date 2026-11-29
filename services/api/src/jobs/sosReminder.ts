import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import { nextSosReminderMetadata, readSosDeliveryMetadata } from "../lib/sosDelivery.js";

/**
 * Persistent SOS reminder push scheduler (#1305 Item 10 server).
 *
 * Re-pushes active, unacknowledged SOS alerts (`category: "sos"`, `acknowledged: false`,
 * `heldDuringSetup: false`) on a bounded cadence until any parent acknowledges/dismisses the alert
 * (`POST /v1/alerts/:id/ack`) or the active SOS window / attempt cap expires.
 *
 * Multi-replica safety:
 * - Atomic Redis NX claim `jobs:sos-reminder:<alertId>:<nextSeq>` guarantees at most one push per
 *   reminder step across Fargate replicas.
 * - Conditional DB update `updateMany({ where: { id, acknowledged: false } })` ensures a concurrent
 *   parent dismissal stops the reminder before any push is emitted.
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
  const lookback = new Date(nowMs - maxWindowMs);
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
    if (!familyId) continue;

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

    await publishFamilyEvent(familyId, {
      type: "sos_reminder",
      payload: updatedAlert,
      ts: nowIso,
    }).catch(() => undefined);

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
