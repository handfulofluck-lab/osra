import { parseArgs } from "node:util";
import { prisma } from "../db.js";
import { restoreIdFromEnv } from "../lib/restoreRecord.js";
import { releaseGatesEnforced } from "../lib/marketGate.js";
import { SHORT_GAP_MS, acceptNewHome, beginNewRecord, ignoreForeignFiles, readReplayPlan, replayRestoreRecord } from "../lib/restoreReplay.js";
import { restoreRecordBucket, s3RestoreRecordStore } from "../lib/restoreRecordStore.js";
import { getRedis } from "../redis.js";

/**
 * After the database was brought back from a backup and migrated, before the server starts:
 *
 *   node dist/scripts/restore-replay.js check  --lost-at 2026-12-31T08:15:00Z        # reads only
 *   node dist/scripts/restore-replay.js replay --lost-at 2026-12-31T08:15:00Z --acts 12 --by <who>
 *
 * `--lost-at` is the moment the lost database last worked. `--acts` is the number from `check`, after a person compared it
 * and a fresh copy of the restored database exists. `RESTORE_ID` must be the new word for this restore, the same one the
 * servers get. No server may run meanwhile, also none that still talks to the old database. The run can be repeated after
 * any interruption. When the record ends more than two minutes before the loss, `--everybody` is needed: every parent then
 * sets a new password by mail. `--everybody-waits` adds 24 hours before anyone can remove a device, a child or the account.
 *
 * Without a restore, each only by hand:
 *
 *   begin  --by <who>                       every file expired while the server stood still, or a copy gets
 *                                           an empty bucket of its own
 *   moved  --by <who>                       the live database got another address
 *   ignore --from 41 --to 43 --by <who>     a copy wrote these files into the live record by mistake
 */
async function main(args: string[]): Promise<void> {
  const text = { type: "string" } as const;
  const { positionals: [word], values } = parseArgs({
    args, allowPositionals: true,
    options: { "lost-at": text, acts: text, by: text, from: text, to: text, everybody: { type: "boolean" }, "everybody-waits": { type: "boolean" } },
  });
  const number = (value: string | undefined, name: string) => {
    if (!/^\d+$/.test(value ?? "")) throw new Error(`usage: --${name} <number>`);
    return Number(value);
  };
  const bucket = restoreRecordBucket();
  if (!bucket) throw new Error("RESTORE_RECORD_BUCKET isn't set");
  const store = s3RestoreRecordStore(bucket);
  const restoreId = restoreIdFromEnv();
  if (word !== "check") {
    if (!values.by) throw new Error("usage: --by <who runs this>");
    console.log(`[restore-replay] ${new Date().toISOString()} ${word} by ${values.by}`);
  }

  if (word === "begin") return beginNewRecord(store, restoreId);
  if (word === "moved") return acceptNewHome();
  if (word === "ignore") return ignoreForeignFiles(store, number(values.from, "from"), number(values.to, "to"));
  const at = values["lost-at"] ?? "";
  const lostAt = new Date(at);
  if ((word !== "check" && word !== "replay") || Number.isNaN(lostAt.getTime()) || !/(Z|[+-]\d\d:\d\d)$/.test(at)) {
    throw new Error("usage: restore-replay check | replay --lost-at <time with its zone, such as 2026-12-31T08:15:00Z>");
  }
  if (!restoreId) throw new Error("RESTORE_ID isn't set: give this restore a new word, for the servers too");
  // Without them, protection a parent ended can open again. A person reads this line before the replay.
  console.log(`[restore-replay] the age rules ${releaseGatesEnforced() ? "apply here" : "DO NOT apply here: on the live server use its own task settings"}`);
  const plan = word === "check"
    ? await readReplayPlan(store, lostAt)
    : await replayRestoreRecord(store, {
      lostAt, restoreId, acts: number(values.acts, "acts"), everybody: values.everybody, waitForEverybody: values["everybody-waits"],
      log: (line) => console.log(`[restore-replay] ${line}`),
    });
  const kinds: Record<string, number> = {};
  for (const { kind } of plan.acts) kinds[kind] = (kinds[kind] ?? 0) + 1;
  console.log(`[restore-replay] ${word}: ${JSON.stringify({
    after: plan.from, files: plan.files.length, acts: plan.acts.length, kinds, completeTo: plan.completeTo, uncoveredMs: plan.uncoveredMs,
    needsEverybody: plan.uncoveredMs > SHORT_GAP_MS,
  })}`);
}

try {
  await main(process.argv.slice(2));
  console.log("[restore-replay] finished");
} catch (err) {
  console.error("[restore-replay] NOT finished, the server stays closed:", err);
  process.exitCode = 1;
} finally {
  getRedis().disconnect();
  await prisma.$disconnect();
}
process.exit(); // the modules above keep timers and connections of the server open
