import { overdueChildren, settleOverdueChild, usConsentDeletionEnabled } from "../lib/unconfirmedChild.js";

/**
 * #1372: deletes US children under 13 whose parent did not consent in time (`lib/unconfirmedChild.ts`).
 *
 * Every hour and once at start, on every server: each child is decided under a lock, so a repeat is harmless. One
 * child's failure does not stop the others, and the next run tries it again. The one log line a run
 * writes carries counts and a short error code; never a child, a family, a date or an error text.
 */
const TICK_MS = 60 * 60_000;
const BATCH = 200;

/** The database's short code (`P2024`), never its text, which can carry query values. */
function errorCode(err: unknown): string {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(code) ? code : "unknown";
}

export async function runUnconfirmedChildDeletion(now: Date = new Date()): Promise<void> {
  if (!usConsentDeletionEnabled()) return;
  const counts = { deleted: 0, kept: 0, waiting: 0 };
  let failed = 0;
  let reason: string | undefined;
  try {
    for (const child of await overdueChildren(now, BATCH)) {
      try {
        counts[await settleOverdueChild(child, now)] += 1;
      } catch (err) {
        failed += 1;
        reason ??= errorCode(err);
      }
    }
  } catch (err) {
    failed += 1;
    reason = errorCode(err);
  }
  if (failed > 0) console.error(JSON.stringify({ event: "unconfirmed_child_deletion_failed", ...counts, failed, reason }));
  else console.log(JSON.stringify({ event: "unconfirmed_child_deletion_completed", ...counts }));
}

let timer: NodeJS.Timeout | null = null;

export function startUnconfirmedChildDeletionScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || !usConsentDeletionEnabled(env)) return;
  if (timer) return;
  timer = setInterval(() => void runUnconfirmedChildDeletion(), TICK_MS);
  timer.unref();
  void runUnconfirmedChildDeletion();
}

export function stopUnconfirmedChildDeletionScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
