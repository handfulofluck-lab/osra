import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { getRevokedDeviceWakeSender } from "../lib/push/notify.js";
import { SECOND_REMOVAL_WAKE_DUE, secondRemovalWakeKey } from "../lib/push/second-removal-wake.js";

/**
 * Sends the second wake of a removed iPhone when its two minutes are over (`lib/push/second-removal-wake.ts`), once.
 * Not when the iPhone was paired again in between: its push token then belongs to a device row again.
 * Deleting the stored token is the claim, so several API instances never send the same wake twice.
 */
const TICK_MS = 30_000;
const BATCH = 200;

export async function runSecondRemovalWake(now: Date = new Date()): Promise<{ due: number; woken: string[] }> {
  const redis = getRedis();
  const due = await redis.zrangebyscore(SECOND_REMOVAL_WAKE_DUE, 0, now.getTime(), "LIMIT", 0, BATCH);
  const woken: string[] = [];
  for (const deviceId of due) {
    try {
      const key = secondRemovalWakeKey(deviceId);
      const pushToken = await redis.get(key);
      // Asked before the claim: when the database is away, the next tick tries again.
      const pairedAgain = pushToken !== null && (await prisma.device.findFirst({ where: { pushToken }, select: { id: true } })) !== null;
      const claimed = (await redis.del(key)) === 1;
      await redis.zrem(SECOND_REMOVAL_WAKE_DUE, deviceId);
      if (!claimed || !pushToken || pairedAgain) continue;
      await getRevokedDeviceWakeSender()({ id: deviceId, pushToken, platform: "ios" });
      woken.push(deviceId);
    } catch (err) {
      console.error("[second-removal-wake] one wake failed", err instanceof Error ? err.name : "unknown");
    }
  }
  return { due: due.length, woken };
}

let timer: NodeJS.Timeout | null = null;

export function startSecondRemovalWakeScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || timer) return;
  const tick = () => runSecondRemovalWake().catch((err) => console.error("[second-removal-wake] tick failed", err instanceof Error ? err.name : "unknown"));
  timer = setInterval(tick, TICK_MS);
  timer.unref();
  console.log(`[second-removal-wake] scheduler started (tick=${TICK_MS / 1000}s)`);
}

export function stopSecondRemovalWakeScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
