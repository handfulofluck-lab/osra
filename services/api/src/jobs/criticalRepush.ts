import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import {
  CRITICAL_REPEAT_MINUTES,
  criticalRepeatEnabled,
  forgetUnreadCritical,
  planNextRepeat,
  UNREAD_CRITICAL_DUE,
  unreadCriticalKey,
  type UnreadCritical,
} from "../lib/push/unread-critical.js";

/**
 * #2088: a critical alert that no parent phone has fetched is pushed again, `CRITICAL_REPEAT_MINUTES` after the first
 * push. It stops when a parent phone reads the alerts, when a parent marks the alert as seen, or after the last repeat.
 * Every repeat goes through `notifyParentsOfAlert`, so signed-out phones, muted categories and guardians without
 * `alerts` are left out exactly as the first time. Only Android phones get a repeat: they fetch by themselves after a
 * push, so a missing read means that something went wrong. An iPhone shows the push itself and fetches only when the
 * app is opened, so a repeat would ring again for an alert its owner has already been shown. A Redis claim per repeat keeps several API instances from sending
 * the same one twice.
 */

const TICK_MS = 30_000;
const BATCH = 200;
const CLAIM_TTL_SECONDS = 60;

export async function runCriticalRepush(now: Date = new Date()): Promise<{ due: number; pushed: string[] }> {
  const redis = getRedis();
  const nowMs = now.getTime();
  const due = await redis.zrangebyscore(UNREAD_CRITICAL_DUE, 0, nowMs, "LIMIT", 0, BATCH);
  const pushed: string[] = [];
  for (const alertId of due) {
    try {
      const raw = await redis.get(unreadCriticalKey(alertId));
      if (!raw) {
        await redis.zrem(UNREAD_CRITICAL_DUE, alertId);
        continue;
      }
      const record = JSON.parse(raw) as UnreadCritical;
      const claim = await redis.set(`jobs:critical-repush:${alertId}:${record.firstPushedAt}:${record.sent}`, "1", "EX", CLAIM_TTL_SECONDS, "NX");
      if (claim !== "OK") continue;
      const alert = await prisma.alert.findUnique({ where: { id: alertId } });
      if (!alert || alert.acknowledged || alert.heldDuringSetup) {
        await forgetUnreadCritical([alertId]);
        continue;
      }
      // Repeats that came due while no instance was running are one push now, not several.
      const minutes = (nowMs - record.firstPushedAt) / 60_000;
      const sent = Math.max(record.sent + 1, CRITICAL_REPEAT_MINUTES.filter((m) => m <= minutes).length);
      // Planned before the push: a phone that reads at once then really ends it.
      await planNextRepeat(alertId, { ...record, sent });
      await notifyParentsOfAlert(record.familyId, alert, undefined, {
        ...(record.bypassPrefs ? { bypassPrefs: true } : {}),
        ...(record.excludeParentId ? { excludeParentId: record.excludeParentId } : {}),
        ...(record.onlyParentIds ? { onlyParentIds: record.onlyParentIds } : {}),
        repeat: true,
      });
      pushed.push(alertId);
    } catch (err) {
      console.error("[critical-repush] one alert failed", err instanceof Error ? err.name : "unknown");
    }
  }
  if (pushed.length > 0 && process.env.NODE_ENV !== "test") console.log(`[critical-repush] pushed=${pushed.length}`);
  return { due: due.length, pushed };
}

let timer: NodeJS.Timeout | null = null;

export function startCriticalRepushScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (!criticalRepeatEnabled(env) || env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || timer) return;
  const tick = () => runCriticalRepush().catch((err) => console.error("[critical-repush] tick failed", err instanceof Error ? err.name : "unknown"));
  timer = setInterval(tick, TICK_MS);
  timer.unref();
  console.log(`[critical-repush] scheduler started (tick=${TICK_MS / 1000}s)`);
}

export function stopCriticalRepushScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
