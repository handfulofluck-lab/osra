import { cleanTrainingSets } from "../lib/trainingRetention.js";

/**
 * #1373, ADR-0050: deletes training sets whose time is over, and takes the messages of families who withdrew out of the
 * sets that stay. Every half hour, once at start, and at once when a parent withdraws.
 *
 * It does not look at `TRAINING_BATCH_ENABLED`: switching the export off must not keep old sets alive. Every server
 * runs it; a repeat is harmless. Each run writes one JSON line with counts or a short error code, never a path, a
 * family or an error text:
 *
 * - `training_data_expiry_completed`: nothing is left to do.
 * - `training_data_expiry_waiting`: the votes are done, but a set lies where this server can't reach it. The server or
 *   task that holds it must finish.
 * - `training_data_expiry_failed`: something that should have worked didn't.
 *
 * `infra/terraform/env/training_data_alarms.tf` alarms on the first failed run, and on an hour in which nobody completed one.
 */
const TICK_MS = 30 * 60_000;

/** The database's or file system's short code (`P2024`, `EACCES`), never its text. */
function errorCode(err: unknown): string {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(code) ? code : "unknown";
}

/** True when nothing is left to do. Never throws. */
export async function runTrainingDataExpiry(now: Date = new Date()): Promise<boolean> {
  try {
    const result = await cleanTrainingSets(now);
    if (result.failed > 0) {
      console.error(JSON.stringify({ event: "training_data_expiry_failed", reason: "set_failed", ...result }));
      return false;
    }
    const state = result.waiting > 0 ? "waiting" : "completed";
    console.log(JSON.stringify({ event: `training_data_expiry_${state}`, ...result }));
    return state === "completed";
  } catch (err) {
    console.error(JSON.stringify({ event: "training_data_expiry_failed", reason: errorCode(err) }));
    return false;
  }
}

let timer: NodeJS.Timeout | null = null;

export function startTrainingDataExpiryScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  timer = setInterval(() => void runTrainingDataExpiry(), TICK_MS);
  timer.unref();
  void runTrainingDataExpiry();
}

export function stopTrainingDataExpiryScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
