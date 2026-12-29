import { prisma } from "../db.js";
import { overdue, tellUpdateNotConfirmed } from "../lib/computerUpdate.js";
import { lastRestoreOpening } from "../lib/restoreRecord.js";

/**
 * #624: once a minute, tells the parents about every computer whose update wasn't confirmed within ten minutes
 * (`lib/computerUpdate.ts`). The lock and `alertedAt` in the row keep several servers from telling them twice.
 */
const TICK_MS = 60_000;

/** One sweep. Returns how many alerts were written. */
export async function runUnconfirmedUpdateCheck(now: Date = new Date()): Promise<number> {
  const rows = await prisma.computerUpdate.findMany({ where: overdue(now), select: { deviceId: true, startedAt: true } });
  if (rows.length === 0) return 0;
  // A database from a backup doesn't know what was confirmed after it. An update from before the restore tells nothing,
  // also not when this check comes days after the restore.
  const openedAt = await lastRestoreOpening();
  let told = 0;
  for (const { deviceId, startedAt } of rows) {
    try {
      if (openedAt && startedAt < openedAt) {
        await prisma.computerUpdate.deleteMany({ where: { deviceId, startedAt, confirmedAt: null } });
        continue;
      }
      if (await tellUpdateNotConfirmed(deviceId, now)) told += 1;
    } catch (err) {
      // One computer must not keep the others' parents from hearing.
      console.error(`[unconfirmed-update] device=${deviceId} errorKind=${err instanceof Error ? err.name : "Error"}`);
    }
  }
  return told;
}

let timer: NodeJS.Timeout | null = null;

export function startUnconfirmedUpdateScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test" || timer) return;
  timer = setInterval(() => {
    runUnconfirmedUpdateCheck().catch((err) => console.error(`[unconfirmed-update] tick failed errorKind=${err instanceof Error ? err.name : "Error"}`));
  }, TICK_MS);
  timer.unref();
}
