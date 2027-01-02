import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { notifyParentsOfAlert } from "../lib/push/notify.js";
import {
  criticalRepeatEnabled,
  endUnreadCritical,
  parentsWhoFetched,
  readUnreadCritical,
  takeDueRepeat,
  UNREAD_CRITICAL_DUE,
} from "../lib/push/unread-critical.js";

/**
 * #2088: a critical alert is pushed again, `CRITICAL_REPEAT_MINUTES` after the first push, to each parent whose phone has
 * not fetched it. One parent's phone never ends the repeats of another's. They end for everybody when a parent marks the
 * alert as seen, or after the last repeat.
 * Every repeat goes through `notifyParentsOfAlert`, so signed-out phones, muted categories and guardians without
 * `alerts` are left out exactly as the first time. Only Android phones get a repeat: they fetch by themselves after a
 * push, so a missing read means that something went wrong. An iPhone shows the push itself and fetches only when the
 * app is opened, so a repeat would ring again for an alert its owner has already been shown. Taking a repeat is one
 * script in Redis, so several API instances never send the same one twice.
 */

const TICK_MS = 30_000;
const BATCH = 200;

export async function runCriticalRepush(now: Date = new Date()): Promise<{ due: number; pushed: string[] }> {
  const redis = getRedis();
  const nowMs = now.getTime();
  const due = await redis.zrangebyscore(UNREAD_CRITICAL_DUE, 0, nowMs, "LIMIT", 0, BATCH);
  const pushed: string[] = [];
  for (const alertId of due) {
    try {
      const plan = await readUnreadCritical(alertId);
      const alert = plan && (await prisma.alert.findUnique({ where: { id: alertId } }));
      if (!plan || !alert || alert.acknowledged || alert.heldDuringSetup) {
        await endUnreadCritical(alertId, plan);
        continue;
      }
      // Only now, after the database: a parent may have fetched the alert meanwhile, or a newer event replaced the plan.
      if (!(await takeDueRepeat(alertId, plan, nowMs))) continue;
      const { recipients } = await notifyParentsOfAlert(plan.familyId, alert, undefined, {
        ...(plan.bypassPrefs ? { bypassPrefs: true } : {}),
        ...(plan.excludeParentId ? { excludeParentId: plan.excludeParentId } : {}),
        ...(plan.onlyParentIds ? { onlyParentIds: plan.onlyParentIds } : {}),
        // Read after the repeat was taken, so a fetch up to this moment counts. Unreadable: one push too many, never one less.
        skipParentIds: await parentsWhoFetched(alertId, plan.version).catch(() => []),
        repeat: true,
      });
      if (recipients > 0) pushed.push(alertId);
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
