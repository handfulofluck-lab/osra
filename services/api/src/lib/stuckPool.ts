/**
 * #1503: detect a Prisma pool stuck on dead sockets, as after an RDS failover.
 *
 * 3 Dec 2026 load test: after a forced failover every request waited out the pool timeout (P2024),
 * 73,778 of them in one minute, while not one query completed. #1327 reset the pool only on
 * broken-connection codes (P1001/P1002/P1017), which never appeared, so recovery waited ~3 min for
 * the #1404 readiness check to replace tasks.
 *
 * A busy but healthy database also produces P2024s, but some queries keep completing. So the pool is
 * declared stuck only when, since the last completed query, at least `minTimeouts` pool/transaction
 * timeouts arrived AND no query has completed for `quietMs`. Codex's healthy-pool control on #1327
 * (never abort valid transactions on a busy DB) still holds: one success clears the streak.
 */
export type StuckPoolOptions = { minTimeouts: number; quietMs: number };
export const DEFAULT_STUCK_POOL: StuckPoolOptions = { minTimeouts: 20, quietMs: 10_000 };

let lastSuccessAt = Date.now();
let timeoutsSinceSuccess = 0;

/** Called for every completed query (Prisma `query` event). */
export function recordDbSuccess(now = Date.now()): void {
  lastSuccessAt = now;
  timeoutsSinceSuccess = 0;
}

/** Called for every P2024/P2028 the API answers. True when the pool looks stuck and should be reset. */
export function recordPoolTimeout(now = Date.now(), opts: StuckPoolOptions = DEFAULT_STUCK_POOL): boolean {
  timeoutsSinceSuccess += 1;
  return timeoutsSinceSuccess >= opts.minTimeouts && now - lastSuccessAt >= opts.quietMs;
}

/** Tests only. */
export function _resetStuckPoolForTests(now = Date.now()): void {
  lastSuccessAt = now;
  timeoutsSinceSuccess = 0;
}
