import { prisma } from "../db.js";
import { restoreIdFromEnv } from "../lib/restoreRecord.js";
import { beginNewRecord, readReplayPlan, replayRestoreRecord } from "../lib/restoreReplay.js";
import { restoreRecordBucket, s3RestoreRecordStore } from "../lib/restoreRecordStore.js";
import { getRedis } from "../redis.js";

/**
 * After the database was brought back from a backup and migrated, before the server starts:
 *
 *   node dist/scripts/restore-replay.js check  --lost-at 2026-12-31T08:15:00Z   # reads only
 *   node dist/scripts/restore-replay.js replay --lost-at 2026-12-31T08:15:00Z
 *
 * `--lost-at` is the moment the lost database last worked. The run stops when the record ends earlier than that.
 * `RESTORE_ID` must be the new word for this restore, the same one the servers get. The last line says how many
 * milliseconds before the loss the record doesn't cover. The run can be repeated after any interruption. No server may run
 * on this database meanwhile.
 *
 *   node dist/scripts/restore-replay.js begin   # no restore: every file expired while the server stood still
 */
const USAGE = "usage: restore-replay begin | check --lost-at <time> | replay --lost-at <time with its zone, such as 2026-12-31T08:15:00Z>";

async function main([word, flag, value = ""]: string[]): Promise<void> {
  const bucket = restoreRecordBucket();
  if (!bucket) throw new Error("RESTORE_RECORD_BUCKET isn't set");
  const store = s3RestoreRecordStore(bucket);
  const restoreId = restoreIdFromEnv();
  if (word === "begin" && flag === undefined) {
    await beginNewRecord(store, restoreId);
    console.log("[restore-replay] a new record begins with the next start of the server");
    return;
  }
  const lostAt = new Date(value);
  if ((word !== "check" && word !== "replay") || flag !== "--lost-at" || Number.isNaN(lostAt.getTime()) || !/(Z|[+-]\d\d:\d\d)$/.test(value)) throw new Error(USAGE);
  if (!restoreId) throw new Error("RESTORE_ID isn't set: give this restore a new word, for the servers too");
  const plan = word === "check"
    ? await readReplayPlan(store, lostAt)
    : await replayRestoreRecord(store, { lostAt, restoreId, log: (line) => console.log(`[restore-replay] ${line}`) });
  const kinds: Record<string, number> = {};
  for (const { kind } of plan.acts) kinds[kind] = (kinds[kind] ?? 0) + 1;
  console.log(`[restore-replay] ${word} finished: ${JSON.stringify({
    after: plan.from, files: plan.files.length, acts: plan.acts.length, recordEnds: plan.sealedAt, uncoveredMs: plan.uncoveredMs, kinds,
  })}`);
}

try {
  await main(process.argv.slice(2));
} catch (err) {
  console.error("[restore-replay] NOT finished, the server stays closed:", err);
  process.exitCode = 1;
} finally {
  getRedis().disconnect();
  await prisma.$disconnect();
}
process.exit(); // the modules above keep timers and connections of the server open
