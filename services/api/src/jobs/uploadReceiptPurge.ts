import { purgeUploadReceipts } from "../lib/uploadReceipt.js";
import { safeErrorCode } from "../lib/usageModel.js";

/**
 * ADR-0089 (#1603): deletes the receipts of messages and searches after 8 days. Every hour and once at start. Every
 * server runs it: rows another server is deleting are skipped. The log line carries a count or a short error code.
 */
const TICK_MS = 60 * 60_000;

export async function runUploadReceiptPurge(now: Date = new Date()): Promise<void> {
  try {
    const deleted = await purgeUploadReceipts(now);
    console.log(JSON.stringify({ event: "upload_receipt_purge_completed", deleted }));
  } catch (err) {
    console.error(JSON.stringify({ event: "upload_receipt_purge_failed", reason: safeErrorCode(err) }));
  }
}

let timer: NodeJS.Timeout | null = null;

export function startUploadReceiptPurgeScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (timer) return;
  timer = setInterval(() => void runUploadReceiptPurge(), TICK_MS);
  timer.unref();
  void runUploadReceiptPurge();
}
