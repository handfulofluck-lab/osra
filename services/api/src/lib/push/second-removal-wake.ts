import { getRedis } from "../../redis.js";

/**
 * The second wake of a removed iPhone. An iPhone lets go of its pairing only after the server has said "removed" twice,
 * at least a minute apart, and in the background it asks only when it is woken. So the removal wake is sent once more,
 * two minutes later (`jobs/secondRemovalWake.ts`). An Android phone and a Mac ask again by themselves.
 *
 * The device row is already gone, so the push token waits here, in its own key with a short life: it disappears by
 * itself even when no job ever runs.
 */
export const SECOND_REMOVAL_WAKE_DUE = "removal-wake:due";
export const secondRemovalWakeKey = (deviceId: string) => `removal-wake:token:${deviceId}`;
export const SECOND_REMOVAL_WAKE_AFTER_MS = 2 * 60_000;
export const SECOND_REMOVAL_WAKE_TTL_SECONDS = 10 * 60;

export async function planSecondRemovalWake(
  target: { id: string; pushToken?: string | null; platform?: string | null },
  now: Date = new Date(),
): Promise<void> {
  if (target.platform !== "ios" || !target.pushToken) return;
  const redis = getRedis();
  await redis.set(secondRemovalWakeKey(target.id), target.pushToken, "EX", SECOND_REMOVAL_WAKE_TTL_SECONDS);
  await redis.zadd(SECOND_REMOVAL_WAKE_DUE, now.getTime() + SECOND_REMOVAL_WAKE_AFTER_MS, target.id);
}
