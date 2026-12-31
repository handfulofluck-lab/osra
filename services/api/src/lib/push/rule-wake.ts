import { prisma } from "../../db.js";
import { getRedis } from "../../redis.js";

/**
 * Several rule changes within a few seconds cost an iPhone one silent push instead of one each. Apple holds silent
 * pushes back when an app gets many, and then a Lock or Pause waits too.
 *
 * The first change opens a window and one push goes out when it ends. The phone then fetches everything that is waiting,
 * so a change inside the window needs no push of its own. The window is not extended by later changes.
 * Only `rules_updated` on an iPhone is collected; every other command and every other platform is woken at once.
 */
export const RULE_WAKE_DELAY_MS = 3_000;
/**
 * Shorter than the delay on purpose: a change that finds the claim was saved before the push leaves, so the push covers
 * it. Were it longer, a change saved just after the push would find the claim and get no push at all.
 */
export const RULE_WAKE_CLAIM_MS = 2_500;

export const ruleWakeKey = (deviceId: string): string => `push:rule-wake:${deviceId}`;

/** True when the wake is taken care of here; false when the caller has to send it now. Never throws. */
export async function collectRuleWake(deviceId: string, send: () => Promise<unknown>): Promise<boolean> {
  try {
    const device = await prisma.device.findUnique({ where: { id: deviceId }, select: { platform: true, pushToken: true } });
    if (device?.platform !== "ios" || !device.pushToken) return false;
    // Another API server may get the next change, so the claim is in Redis. Without Redis the push goes out at once.
    if ((await getRedis().set(ruleWakeKey(deviceId), "1", "PX", RULE_WAKE_CLAIM_MS, "NX")) !== "OK") return true;
  } catch {
    return false;
  }
  // If this server stops before the push, the change still waits in the queue for the phone's next fetch.
  setTimeout(() => void send().catch(() => undefined), RULE_WAKE_DELAY_MS).unref();
  return true;
}
