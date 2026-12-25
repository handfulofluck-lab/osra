import { createHash } from "node:crypto";
import { prisma } from "../db.js";
import { trainingRecordId } from "./trainingFeedback.js";
import { trainingSetStore, type TrainingSetStore } from "./trainingSetStore.js";

/**
 * #1373, ADR-0050: what happens to a training set after its export (signed legal text of 24 Dec 2026, Section 3.4,
 * Schedule 5 and Schedule 11.7).
 *
 * - It is deleted within 30 days after its run. Counted from the export, which always comes before the training run, and
 *   one day early, so one lost day never takes a set past 30 days.
 * - A record leaves the set as soon as its vote row is gone. Every way out deletes that row: a withdrawn or changed
 *   vote, a withdrawn consent, a deleted child, parent or family, and an alert past its time. So the rows are the only
 *   list to keep, and no way out can be forgotten here.
 *
 * Raw messages need no deletion here: they are never stored for training (`trainingFeedback.ts`).
 */
export const TRAINING_SET_KEEP_DAYS = 29;
const DAY_MS = 86_400_000;
/** Far longer than the lease of a running export, so a set that is still being written is left alone. */
const STRAY_AFTER_MS = 2 * 60 * 60_000;
const SET_LOCK_TIMEOUT_MS = 120_000;

export interface TrainingCleanupResult {
  /** Vote rows deleted: those of expired sets, and exported ones of a child without consent. */
  samples: number;
  /** Sets whose files are confirmed gone. */
  sets: number;
  /** Records taken out of sets that stay. */
  records: number;
  /** Files that belong to no stored set, deleted. */
  strayFiles: number;
  /** Sets that need work but lie where this server can't reach them. */
  waiting: number;
  /** Sets whose work failed. */
  failed: number;
}

export function trainingSetCutoff(now: Date): Date {
  return new Date(now.getTime() - TRAINING_SET_KEEP_DAYS * DAY_MS);
}

/** Brings every stored set in line with the rules above. Safe to repeat and to run on several servers at once. */
export async function cleanTrainingSets(
  now: Date = new Date(),
  store: TrainingSetStore | null = trainingSetStore(),
): Promise<TrainingCleanupResult> {
  const cutoff = trainingSetCutoff(now);
  const result: TrainingCleanupResult = { samples: 0, sets: 0, records: 0, strayFiles: 0, waiting: 0, failed: 0 };

  // First and on its own: the rows go even when a file can't be reached.
  const expired = { exportedBatch: { status: "exported", completedAt: { lte: cutoff } } };
  result.samples = (await prisma.trainingFeedbackSample.deleteMany({ where: expired })).count;

  // A family can also withdraw the consent for the child. The vote itself stays; only its place in a set goes.
  result.samples += (
    await prisma.trainingFeedbackSample.deleteMany({
      where: {
        exportedBatchId: { not: null },
        child: { consents: { none: { revokedAt: null, OR: [{ expiresAt: null }, { expiresAt: { gt: now } }] } } },
      },
    })
  ).count;

  // Listed before the rows are read: a set exported in between then has its row and is not taken for a stray.
  const files = store ? await store.files() : [];
  const live = await prisma.trainingBatchRun.findMany({
    where: { status: "exported", artifactDeletedAt: null },
    select: { id: true },
  });
  for (const { id } of live) {
    try {
      const done = await cleanSet(id, now, cutoff, store);
      if (done === "waiting") result.waiting += 1;
      else if (done === "deleted") result.sets += 1;
      else result.records += done;
    } catch {
      result.failed += 1;
    }
  }

  const known = new Set(live.map((run) => run.id));
  for (const file of files) {
    if (known.has(file.runId) || now.getTime() - file.modified.getTime() < STRAY_AFTER_MS) continue;
    await store!.removeFile(file.key);
    result.strayFiles += 1;
  }
  return result;
}

/** The number of records taken out, or what else happened to the set. */
async function cleanSet(
  id: string,
  now: Date,
  cutoff: Date,
  store: TrainingSetStore | null,
): Promise<number | "deleted" | "waiting"> {
  return prisma.$transaction(async (tx) => {
    // One server at a time: otherwise a slow one could write back a set, or a record, that another just deleted.
    await tx.$queryRaw`SELECT id FROM "TrainingBatchRun" WHERE id = ${id} FOR UPDATE`;
    const run = await tx.trainingBatchRun.findUniqueOrThrow({ where: { id } });
    if (run.artifactDeletedAt) return 0;
    const due = run.completedAt !== null && run.completedAt <= cutoff;
    const left = await tx.trainingFeedbackSample.findMany({ where: { exportedBatchId: id }, select: { id: true } });
    if (!due && left.length === run.exportedCount) return 0;

    const uri = run.artifactUri;
    if (uri && !(store && (await store.holds(uri)))) return "waiting";
    if (due || left.length === 0 || !uri) {
      if (uri) await store!.cleanup(uri);
      await tx.trainingBatchRun.update({
        where: { id },
        data: { artifactUri: null, artifactDeletedAt: now },
      });
      return "deleted";
    }

    const keep = new Set(left.map((sample) => trainingRecordId(sample.id)));
    const before = (await store!.read(uri)).split("\n").filter(Boolean);
    const lines = before.filter((line) => keep.has((JSON.parse(line) as { id: string }).id));
    if (lines.length !== left.length) throw new Error("training_set_does_not_match_its_votes");
    const jsonl = `${lines.join("\n")}\n`;
    const sha256 = createHash("sha256").update(jsonl, "utf8").digest("hex");
    await store!.replace({
      runId: id,
      monthKey: run.monthKey,
      jsonl,
      sha256,
      exportedCount: lines.length,
      threshold: run.threshold,
      createdAt: run.completedAt ?? now,
    });
    await tx.trainingBatchRun.update({ where: { id }, data: { exportedCount: lines.length, artifactSha256: sha256 } });
    return before.length - lines.length;
  }, { timeout: SET_LOCK_TIMEOUT_MS, maxWait: 10_000 });
}
