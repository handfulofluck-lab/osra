import { getRedis } from "../../redis.js";

/**
 * #2088: critical alerts that were pushed and that no parent phone has fetched yet. `jobs/criticalRepush.ts`
 * pushes them again on `CRITICAL_REPEAT_MINUTES`.
 *
 * Redis only: `unread-critical:due` is a sorted set of alert ids by the time of the next push, and the hash
 * `unread-critical:{alertId}` holds the plan and, per parent, the newest version of the alert that parent's phone has
 * fetched. Without Redis there is no repeat; the first push never depends on this file. An SOS is not kept here, it
 * has its own reminders (`jobs/sosReminder.ts`).
 *
 * The version is `Alert.lastActivityAt`: a new event on the same alert is a new version. Every change is one script
 * that names the version it is about. So a fetch ends the plan only for what was fetched, and a job that has waited
 * for the database cannot bring back a plan that ended, or touch the one that replaced it.
 *
 * A successful `GET /v1/alerts` proves that a phone fetched the alert, not that anybody saw it.
 */

/** Off until it is switched on after a test with a real phone. */
export function criticalRepeatEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.CRITICAL_REPEAT_ENABLED === "1";
}

/** Minutes after the first push. Four repeats, then the alert only stays in the list. */
export const CRITICAL_REPEAT_MINUTES = [3, 10, 30, 60] as const;

export interface UnreadCritical {
  familyId: string;
  version: string;
  firstPushedAt: string;
  /** Repeats sent so far. */
  sent: string;
  bypassPrefs: boolean;
  excludeParentId?: string;
  onlyParentIds?: string[];
}

export const UNREAD_CRITICAL_DUE = "unread-critical:due";
export const unreadCriticalKey = (alertId: string) => `unread-critical:${alertId}`;
const TTL_SECONDS = (CRITICAL_REPEAT_MINUTES[CRITICAL_REPEAT_MINUTES.length - 1] + 30) * 60;

const STOP =
  "local function stop() " +
  "redis.call('HDEL', KEYS[1], 'version', 'first', 'sent', 'family', 'bypass', 'exclude', 'only'); " +
  "redis.call('ZREM', KEYS[2], ARGV[1]) end; ";
/** Does a fetch by this parent count? Not when the push left them out. */
const COUNTS =
  "local function counts(parent) " +
  "local only = redis.call('HGET', KEYS[1], 'only') or ''; " +
  "return redis.call('HGET', KEYS[1], 'exclude') ~= parent and " +
  "(only == '' or string.find(only, ',' .. parent .. ',', 1, true) ~= nil) end; ";

/** KEYS: the alert's hash, the due set. ARGV[1]: the alert id. */
export const UNREAD_CRITICAL_SCRIPTS = {
  /** ARGV: id, version, first push, due, TTL, family, bypass, exclude, only. Nothing if a newer version is planned or a parent has fetched this one. */
  plan:
    STOP + COUNTS +
    "local current = redis.call('HGET', KEYS[1], 'version'); " +
    "if current and tonumber(current) > tonumber(ARGV[2]) then return 0 end; " +
    "redis.call('HSET', KEYS[1], 'version', ARGV[2], 'first', ARGV[3], 'sent', '0', 'family', ARGV[6], 'bypass', ARGV[7], 'exclude', ARGV[8], 'only', ARGV[9]); " +
    "redis.call('EXPIRE', KEYS[1], ARGV[5]); " +
    "local all = redis.call('HGETALL', KEYS[1]); " +
    "for i = 1, #all, 2 do " +
    "if string.sub(all[i], 1, 8) == 'fetched:' and tonumber(all[i + 1]) >= tonumber(ARGV[2]) and counts(string.sub(all[i], 9)) then stop(); return 0 end " +
    "end; " +
    "redis.call('ZADD', KEYS[2], ARGV[4], ARGV[1]); return 1",
  /** ARGV: id, parent, version, TTL. Remembers the newest version this parent fetched and ends a plan it covers. */
  fetched:
    STOP + COUNTS +
    "local field = 'fetched:' .. ARGV[2]; local newest = redis.call('HGET', KEYS[1], field); " +
    "if not newest or tonumber(newest) < tonumber(ARGV[3]) then newest = ARGV[3]; redis.call('HSET', KEYS[1], field, newest) end; " +
    "redis.call('EXPIRE', KEYS[1], ARGV[4]); " +
    "local current = redis.call('HGET', KEYS[1], 'version'); " +
    "if current and tonumber(current) <= tonumber(newest) and counts(ARGV[2]) then stop() end; return 1",
  /** ARGV: id, version, first push, sent, new sent, next due or "". 1 only for the one job that still found this exact plan. */
  advance:
    STOP +
    "local p = redis.call('HMGET', KEYS[1], 'version', 'first', 'sent'); " +
    "if p[1] ~= ARGV[2] or p[2] ~= ARGV[3] or p[3] ~= ARGV[4] then return 0 end; " +
    "if ARGV[6] == '' then stop() else redis.call('HSET', KEYS[1], 'sent', ARGV[5]); redis.call('ZADD', KEYS[2], ARGV[6], ARGV[1]) end; return 1",
  /** ARGV: id, version, first push; both "" for a due id without a plan. Ends exactly that plan. */
  end:
    STOP +
    "local p = redis.call('HMGET', KEYS[1], 'version', 'first'); " +
    "if (p[1] or '') == ARGV[2] and (p[2] or '') == ARGV[3] then stop(); return 1 end; return 0",
} as const;

const run = (script: keyof typeof UNREAD_CRITICAL_SCRIPTS, alertId: string, ...args: (string | number)[]) =>
  getRedis().eval(UNREAD_CRITICAL_SCRIPTS[script], 2, unreadCriticalKey(alertId), UNREAD_CRITICAL_DUE, alertId, ...args);

interface AlertRow {
  id: string;
  severity: string;
  category: string;
  createdAt?: Date | string;
  lastActivityAt?: Date;
}

const repeats = (alert: AlertRow) => alert.severity === "critical" && alert.category !== "sos";
const dueAt = (firstPushedAt: number, sent: number): number | "" => {
  const minutes = CRITICAL_REPEAT_MINUTES[sent];
  return minutes === undefined ? "" : firstPushedAt + minutes * 60_000;
};

/**
 * Called just before a critical alert is pushed. An open app hears of the alert over the socket and can fetch it even
 * before this runs; then nothing is planned.
 */
export async function rememberUnreadCritical(
  alert: AlertRow,
  to: { familyId: string; bypassPrefs?: boolean; excludeParentId?: string; onlyParentIds?: readonly string[] },
  now = Date.now(),
): Promise<void> {
  if (!criticalRepeatEnabled() || !repeats(alert)) return;
  const version = new Date(alert.lastActivityAt ?? alert.createdAt ?? now).getTime();
  const only = to.onlyParentIds ? `,${to.onlyParentIds.join(",")},` : "";
  // No Redis, no repeat. The first push goes out.
  await run("plan", alert.id, version, now, dueAt(now, 0), TTL_SECONDS, to.familyId, to.bypassPrefs ? "1" : "", to.excludeParentId ?? "", only).catch(() => undefined);
}

export async function readUnreadCritical(alertId: string): Promise<UnreadCritical | null> {
  const h = await getRedis().hgetall(unreadCriticalKey(alertId));
  if (!h.version) return null;
  return {
    familyId: h.family,
    version: h.version,
    firstPushedAt: h.first,
    sent: h.sent,
    bypassPrefs: h.bypass === "1",
    ...(h.exclude ? { excludeParentId: h.exclude } : {}),
    ...(h.only ? { onlyParentIds: h.only.split(",").filter(Boolean) } : {}),
  };
}

/** Take the repeat that is due and plan the one after it. False when it is not due, or when the plan ended, was replaced or was taken. */
export async function takeDueRepeat(alertId: string, plan: UnreadCritical, now: number): Promise<boolean> {
  const first = Number(plan.firstPushedAt);
  // Repeats that came due while no instance was running are one push now, not several.
  const passed = CRITICAL_REPEAT_MINUTES.filter((minutes) => first + minutes * 60_000 <= now).length;
  // The due list was read before the plan: meanwhile another job may have taken this repeat, or a newer event started again.
  if (passed <= Number(plan.sent)) return false;
  return (await run("advance", alertId, plan.version, plan.firstPushedAt, plan.sent, passed, dueAt(first, passed))) === 1;
}

export async function endUnreadCritical(alertId: string, plan: UnreadCritical | null): Promise<void> {
  await run("end", alertId, plan?.version ?? "", plan?.firstPushedAt ?? "");
}

/** This parent's phone has just been given these alerts. Never delays or fails the read. */
export function alertsFetchedByParent(
  parentId: string,
  alerts: ReadonlyArray<AlertRow & { lastActivityAt: Date }>,
  now = Date.now(),
): void {
  if (!criticalRepeatEnabled()) return;
  for (const alert of alerts) {
    const version = alert.lastActivityAt.getTime();
    if (!repeats(alert) || now - version > TTL_SECONDS * 1000) continue;
    void run("fetched", alert.id, parentId, version, TTL_SECONDS).catch(() => undefined);
  }
}
