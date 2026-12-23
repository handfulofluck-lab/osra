import { getRedis } from "../redis.js";

/**
 * Twice a minute every API task writes one short-lived key to the cache and logs the result as one line:
 * `{"event":"cache_check","down":0}`. `infra/terraform/env/cache_alarm.tf` turns the number into a metric and rings when
 * a task reports 1, or when no line arrives. It goes through the same connection as everything else, and it writes,
 * because a full cache or a node that became a replica still answers a PING.
 *
 * It is a measurement, not a job, so `JOBS_ENABLED=0` does not stop it. `/health/ready` ignores the cache on purpose.
 */
export const CACHE_CHECK_EVERY_MS = 30_000;
export const CACHE_CHECK_TIMEOUT_MS = 5_000;
const KEY = "health:cache-check";

type Cache = { set(key: string, value: string, mode: "EX", seconds: number): Promise<unknown> };

export async function checkCache(
  cache: () => Cache = getRedis,
  log: (line: string) => void = (line) => console.log(line),
): Promise<void> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  let down = 0;
  try {
    // A connection that hangs gives no error, so silence counts as down too.
    const silence = new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error("timeout")), CACHE_CHECK_TIMEOUT_MS);
    });
    await Promise.race([cache().set(KEY, "1", "EX", 60), silence]);
  } catch {
    down = 1;
  } finally {
    clearTimeout(timer);
  }
  log(JSON.stringify({ event: "cache_check", down }));
}

export function startCacheCheck(check: () => Promise<void> = checkCache): () => void {
  void check();
  const timer = setInterval(() => void check(), CACHE_CHECK_EVERY_MS);
  timer.unref?.();
  return () => clearInterval(timer);
}
