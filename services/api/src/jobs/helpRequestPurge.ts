import { purgeExpiredHelpRequests } from "../lib/helpRequests.js";

/**
 * #2031, ADR-0081: deletes "Ask for help" messages whose time is over. No child's message may be kept longer than
 * 30 days (Karim, 23 Dec 2026), so this does not wait for the nightly retention job.
 *
 * - Every half hour and once at start, whatever the feature switch says. Every server runs it: a repeat is harmless.
 * - A row expires two hours early (`helpRequestCutoff`), so one lost run never takes it past 30 days.
 * - Each run writes one JSON line. `infra/terraform/env/help_request_alarms.tf` alarms on the first failed run, and on
 *   an hour in which no server completed one. The lines carry a count or a short error code, never a child, a family
 *   or an error text.
 */
const TICK_MS = 30 * 60_000;

/** The database's short code (`P2024`), never its text, which can carry query values. */
function errorCode(err: unknown): string {
  const code = (err as { code?: unknown } | null)?.code;
  return typeof code === "string" && /^[A-Z][A-Z0-9_]{1,40}$/.test(code) ? code : "unknown";
}

export async function runHelpRequestPurge(now: Date = new Date()): Promise<void> {
  try {
    const deleted = await purgeExpiredHelpRequests(now);
    console.log(JSON.stringify({ event: "help_request_purge_completed", deleted }));
  } catch (err) {
    console.error(JSON.stringify({ event: "help_request_purge_failed", reason: errorCode(err) }));
  }
}

let timer: NodeJS.Timeout | null = null;

export function startHelpRequestPurgeScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  timer = setInterval(() => void runHelpRequestPurge(), TICK_MS);
  timer.unref();
  void runHelpRequestPurge();
}

export function stopHelpRequestPurgeScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
