import { getRedis } from "../redis.js";
import { RetentionError, applyRetention, dayKey, rollupDay, safeErrorCode, utcDay, type RetentionResult } from "../lib/usageModel.js";

/**
 * Nightly usage rollup + retention (Phase 2c, ADR-0013). Same shape as the digest scheduler: an
 * hourly tick, a Redis `SET NX` claim per (job, day) so several API instances do not double-run, and
 * `JOBS_ENABLED=0` for deployments that call `runUsageRollupDue()` from an external cron.
 *
 * At `ROLLUP_HOUR_UTC` (default 02:00 UTC) it reconciles *yesterday's* `AppUsageDaily` rows from the
 * raw `ActivityEvent` log (idempotent — the rollup overwrites, ingestion-time increments are the
 * fast path) and then applies retention. Yesterday rather than today so a day is rolled up once its
 * agents have had time to upload the last batch.
 *
 * #1377 (legal pack Schedule 5.3: deletion-job logs and failed-job alerts). Each run writes one JSON line,
 * `retention_run_completed` or `retention_run_failed`; `infra/terraform/env/retention_alarms.tf` alarms on a
 * failure and on a day with no completed run. The lines carry the day, counts, category names and short error
 * codes, never a child, a family or an error text. A failed run gives its claim back and leaves a retry mark, so the next
 * hourly tick repeats it instead of losing the day. Every step is safe to repeat.
 */

const TICK_MS = 60 * 60_000;
const CLAIM_TTL_SECONDS = 36 * 3600;
const MS_PER_DAY = 86_400_000;

export function rollupHourUtc(env: NodeJS.ProcessEnv = process.env): number {
  const h = Number(env.ROLLUP_HOUR_UTC ?? 2);
  return Number.isInteger(h) && h >= 0 && h <= 23 ? h : 2;
}

export interface RollupRun {
  day: string;
  rowsWritten: number;
  retention: RetentionResult;
}

/**
 * Roll up one day and apply retention, unconditionally (used by tests and external cron). Retention runs even
 * when the rollup failed: a reporting problem must not keep expired rows. The failure is thrown afterwards.
 */
export async function runUsageRollup(day: Date, now: Date = new Date()): Promise<RollupRun> {
  const label = dayKey(utcDay(day));
  const failed: string[] = [];
  const reasons: string[] = [];
  let rowsWritten = 0;
  let retention: RetentionResult | undefined;
  try {
    rowsWritten = await rollupDay(day);
  } catch (err) {
    failed.push("usage_rollup");
    reasons.push(safeErrorCode(err));
  }
  try {
    retention = await applyRetention(now);
  } catch (err) {
    failed.push(...(err instanceof RetentionError ? err.failed : ["retention"]));
    reasons.push(...(err instanceof RetentionError ? err.reasons : [safeErrorCode(err)]));
  }
  if (failed.length > 0 || !retention) {
    console.error(JSON.stringify({ event: "retention_run_failed", day: label, failed, reasons: [...new Set(reasons)] }));
    throw new Error(`usage rollup failed for ${failed.join(", ")}`);
  }
  console.log(JSON.stringify({ event: "retention_run_completed", day: label, rowsWritten, retention }));
  return { day: label, rowsWritten, retention };
}

/**
 * The scheduler's tick: run once per UTC day, at the configured hour, claimed through Redis. Outside that hour
 * it runs only to repeat a day whose run failed.
 */
export async function runUsageRollupDue(now: Date = new Date(), env: NodeJS.ProcessEnv = process.env): Promise<RollupRun | null> {
  const redis = getRedis();
  const yesterday = new Date(utcDay(now).getTime() - MS_PER_DAY);
  const claimKey = `jobs:usage-rollup:${dayKey(yesterday)}`;
  const retryKey = `jobs:usage-rollup-retry:${dayKey(yesterday)}`;
  if (now.getUTCHours() !== rollupHourUtc(env)) {
    const retry = await redis.get(retryKey).catch(() => null);
    if (retry === null) return null;
  }
  const claim = await redis.set(claimKey, now.toISOString(), "EX", CLAIM_TTL_SECONDS, "NX").catch(() => null);
  if (claim !== "OK") return null;
  try {
    const run = await runUsageRollup(yesterday, now);
    await redis.del(retryKey).catch(() => 0);
    return run;
  } catch (err) {
    // The mark is written before the claim is given back, so a tick never finds the day free but unmarked.
    await redis.set(retryKey, "1", "EX", CLAIM_TTL_SECONDS).catch(() => null);
    await redis.del(claimKey).catch(() => 0);
    throw err;
  }
}

let timer: NodeJS.Timeout | null = null;

export function startUsageRollupScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  const tick = () => runUsageRollupDue(new Date(), env).catch((err) => console.error(`[usage-rollup] tick failed: ${err instanceof Error ? err.message : "unknown"}`));
  timer = setInterval(tick, TICK_MS);
  timer.unref();
  console.log(`[usage-rollup] scheduler started (hour=${rollupHourUtc(env)}:00 UTC, tick=${TICK_MS / 60000}m)`);
}

export function stopUsageRollupScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
