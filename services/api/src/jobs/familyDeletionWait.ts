import { runFamilyWaits, type SignFamilyWait } from "../lib/familyDeletionWait.js";

/** #2400: sends the messages of a running wait and deletes the family when it is over (lib/familyDeletionWait.ts). */

const TICK_MS = 5 * 60_000;
let timer: NodeJS.Timeout | null = null;
let running = false;

export function startFamilyDeletionWaitScheduler(sign: SignFamilyWait, env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || timer) return;
  timer = setInterval(() => {
    if (running) return;
    running = true;
    runFamilyWaits(sign)
      .then((run) => {
        if (run.deleted + run.ended + run.failed > 0) console.log(`[family-wait] ${run.deleted} families deleted, ${run.ended} requests ended, ${run.failed} failed`);
      })
      .catch((err) => console.error("[family-wait] tick failed", err))
      .finally(() => { running = false; });
  }, TICK_MS);
  timer.unref();
  console.log(`[family-wait] scheduler started (tick=${TICK_MS / 60000}m)`);
}
