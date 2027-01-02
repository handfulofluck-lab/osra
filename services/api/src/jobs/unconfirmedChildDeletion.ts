import { announceDeletion, settleOverdueChild, usConsentDeletionEnabled, waitingChildren } from "../lib/unconfirmedChild.js";

/**
 * #1372: tells the parents of US children under 13 who wait for consent, and deletes the child when the consent did not
 * come in time (`lib/unconfirmedChild.ts`).
 *
 * Every hour and once at start, on every server: each child is decided under a lock, so a repeat is harmless. One
 * child's failure does not stop the others, and the next run tries it again. A child whose parents could not be told is
 * not deleted in that run. The one log line a run writes carries counts and a short error code; never a child, a family,
 * a date or an error text. `infra/terraform/env/unconfirmed_child_alarms.tf` alarms on the first failed run, and on two
 * hours in which no server completed one.
 */
const TICK_MS = 60 * 60_000;

/** The database's short code (`P2024`), never its text, which can carry query values. */
function errorCode(err: unknown): string {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(code) ? code : "unknown";
}

export async function runUnconfirmedChildDeletion(now: Date = new Date()): Promise<void> {
  if (!usConsentDeletionEnabled()) return;
  const counts = { told: 0, deleted: 0, kept: 0, waiting: 0 };
  let failed = 0;
  let reason: string | undefined;
  try {
    for await (const child of waitingChildren(now)) {
      try {
        if (await announceDeletion(child, now)) counts.told += 1;
        if (child.consentDueAt && child.consentDueAt <= now) counts[await settleOverdueChild(child, now)] += 1;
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
