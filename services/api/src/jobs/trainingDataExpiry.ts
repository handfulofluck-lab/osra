import { expireTrainingSets } from "../lib/trainingRetention.js";

/**
 * #1373, ADR-0050: deletes training sets whose time is over, hourly and once at start.
 *
 * It does not look at `TRAINING_BATCH_ENABLED`: switching the export off must not keep old sets alive. Every server
 * runs it; a repeat is harmless. Each run writes one JSON line with counts or a short error code, never a path, a
 * family or an error text. A set that this server can't delete counts as a failed run.
 */
const TICK_MS = 60 * 60_000;

/** The database's or file system's short code (`P2024`, `EACCES`), never its text. */
function errorCode(err: unknown): string {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(code) ? code : "unknown";
}

export async function runTrainingDataExpiry(now: Date = new Date()): Promise<void> {
  try {
    const result = await expireTrainingSets(now);
    if (result.notDeleted > 0) {
      console.error(JSON.stringify({ event: "training_data_expiry_failed", reason: "set_not_deleted", ...result }));
    } else {
      console.log(JSON.stringify({ event: "training_data_expiry_completed", ...result }));
    }
  } catch (err) {
    console.error(JSON.stringify({ event: "training_data_expiry_failed", reason: errorCode(err) }));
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
