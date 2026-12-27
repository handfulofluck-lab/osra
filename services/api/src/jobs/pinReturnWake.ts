import { prisma } from "../db.js";
import { wakeDeviceDetached } from "../lib/push/notify.js";

/**
 * #2248: when the time a parent chose with the PIN is over, the phone locks by itself. This is its second chance: one
 * silent push, so that a phone whose own schedule came late checks the time, locks and reports.
 * The UPDATE is the claim, so several API instances never wake a phone twice.
 */
const TICK_MS = 15_000;
const BATCH = 200;

export async function runPinReturnWake(now: Date = new Date()): Promise<string[]> {
  const due = await prisma.$queryRaw<{ deviceId: string }[]>`
    UPDATE "PinOpening" SET "wokenAt" = ${now}
    WHERE "wokenAt" IS NULL AND "deviceId" IN (
      SELECT "deviceId" FROM "PinOpening"
      WHERE "openUntil" <= ${now} AND "wokenAt" IS NULL AND "lockedAgainAt" IS NULL AND "closedAt" IS NULL
      ORDER BY "openUntil" LIMIT ${BATCH} FOR UPDATE SKIP LOCKED
    )
    RETURNING "deviceId"`;
  for (const { deviceId } of due) wakeDeviceDetached(deviceId);
  return due.map((row) => row.deviceId);
}

let timer: NodeJS.Timeout | null = null;

export function startPinReturnWakeScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || timer) return;
  const tick = () => runPinReturnWake().catch((err) => console.error("[pin-return-wake] tick failed", err instanceof Error ? err.name : "unknown"));
  timer = setInterval(tick, TICK_MS);
  timer.unref();
  console.log(`[pin-return-wake] scheduler started (tick=${TICK_MS / 1000}s)`);
}

export function stopPinReturnWakeScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
