import { getRedis } from "../../redis.js";

/**
 * #2088: critical alerts that were pushed and that no parent phone has fetched yet. `jobs/criticalRepush.ts`
 * pushes them again on `CRITICAL_REPEAT_MINUTES`.
 *
 * Redis only: `unread-critical:due` is a sorted set of alert ids by the time of the next push, and
 * `unread-critical:{alertId}` holds who was sent to. Without Redis there is no repeat; the first push never depends
 * on this file. An SOS is not kept here, it has its own reminders (`jobs/sosReminder.ts`).
 *
 * A successful `GET /v1/alerts` proves that a phone fetched the alert, not that anybody saw it.
 */

/** Off until the repeats are agreed. */
export function criticalRepeatEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.CRITICAL_REPEAT_ENABLED === "1";
}

/** Minutes after the first push. Four repeats, then the alert only stays in the list. */
export const CRITICAL_REPEAT_MINUTES = [3, 10, 30, 60] as const;

export interface UnreadCritical {
  familyId: string;
  firstPushedAt: number;
  /** Repeats sent so far. */
  sent: number;
  bypassPrefs?: boolean;
  excludeParentId?: string;
  onlyParentIds?: readonly string[];
}

export const UNREAD_CRITICAL_DUE = "unread-critical:due";
export const unreadCriticalKey = (alertId: string) => `unread-critical:${alertId}`;
/** The `lastActivityAt` of the alert as a parent phone last fetched it. */
export const fetchedCriticalKey = (alertId: string) => `unread-critical:fetched:${alertId}`;
const TTL_SECONDS = (CRITICAL_REPEAT_MINUTES[CRITICAL_REPEAT_MINUTES.length - 1] + 30) * 60;

interface AlertRow {
  id: string;
  severity: string;
  category: string;
  lastActivityAt?: Date;
}

const repeats = (alert: AlertRow) => alert.severity === "critical" && alert.category !== "sos";

/** Plan the next repeat, or forget the alert when all of them are sent. */
export async function planNextRepeat(alertId: string, record: UnreadCritical): Promise<void> {
  const minutes = CRITICAL_REPEAT_MINUTES[record.sent];
  if (minutes === undefined) return forgetUnreadCritical([alertId]);
  const redis = getRedis();
  await redis.set(unreadCriticalKey(alertId), JSON.stringify(record), "EX", TTL_SECONDS);
  await redis.zadd(UNREAD_CRITICAL_DUE, record.firstPushedAt + minutes * 60_000, alertId);
}

/**
 * Called just before a critical alert is pushed. An open app hears of the alert over the socket and can fetch it even
 * before this runs, so the fetch is looked up after the plan is stored: whichever comes second ends the repeats.
 */
export async function rememberUnreadCritical(
  alert: AlertRow,
  to: Pick<UnreadCritical, "familyId" | "bypassPrefs" | "excludeParentId" | "onlyParentIds">,
  now = Date.now(),
): Promise<void> {
  if (!criticalRepeatEnabled() || !repeats(alert)) return;
  try {
    await planNextRepeat(alert.id, { ...to, firstPushedAt: now, sent: 0 });
    const fetched = await getRedis().get(fetchedCriticalKey(alert.id));
    if (fetched && alert.lastActivityAt && Number(fetched) >= alert.lastActivityAt.getTime()) await forgetUnreadCritical([alert.id]);
  } catch {
    // No Redis, no repeat. The first push goes out.
  }
}

export async function forgetUnreadCritical(alertIds: readonly string[]): Promise<void> {
  if (alertIds.length === 0) return;
  const redis = getRedis();
  // The record goes first: without it a due id is dropped, so a failure in between can never cause a push.
  await redis.del(...alertIds.map(unreadCriticalKey));
  await redis.zrem(UNREAD_CRITICAL_DUE, ...alertIds);
}

/** A parent phone has just been given these alerts. Never delays or fails the read. */
export function alertsFetchedByParent(alerts: ReadonlyArray<AlertRow & { lastActivityAt: Date }>, now = Date.now()): void {
  if (!criticalRepeatEnabled()) return;
  const recent = alerts.filter((a) => repeats(a) && now - a.lastActivityAt.getTime() < TTL_SECONDS * 1000);
  if (recent.length === 0) return;
  void (async () => {
    const redis = getRedis();
    for (const a of recent) await redis.set(fetchedCriticalKey(a.id), String(a.lastActivityAt.getTime()), "EX", TTL_SECONDS);
    await forgetUnreadCritical(recent.map((a) => a.id));
  })().catch(() => undefined);
}
