import { purgeActivityReceipts } from "../lib/activityV2.js";
import { safeErrorCode } from "../lib/usageModel.js";

/**
 * ADR-0068 §9 (#1912): deletes the receipts of the v2 activity route after 8 days. Every hour and once at start,
 * whatever the feature switch says. Every server runs it: rows another server is deleting are skipped. The log line
 * carries a count or a short error code, never a device.
 */
const TICK_MS = 60 * 60_000;

export async function runActivityReceiptPurge(now: Date = new Date()): Promise<void> {
  try {
    const deleted = await purgeActivityReceipts(now);
    console.log(JSON.stringify({ event: "activity_receipt_purge_completed", deleted }));
  } catch (err) {
    console.error(JSON.stringify({ event: "activity_receipt_purge_failed", reason: safeErrorCode(err) }));
  }
}

let timer: NodeJS.Timeout | null = null;

export function startActivityReceiptPurgeScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  timer = setInterval(() => void runActivityReceiptPurge(), TICK_MS);
  timer.unref();
  void runActivityReceiptPurge();
}

export function stopActivityReceiptPurgeScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
