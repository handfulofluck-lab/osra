import { readdir, rm, stat } from "node:fs/promises";
import { join, resolve, sep } from "node:path";
import { prisma } from "../db.js";

/**
 * #1373, ADR-0050: a pseudonymized training set is deleted within 30 days after its run (signed legal text of
 * 24 Dec 2026, Section 3.4 and Schedule 11.7).
 *
 * Counted from the export, which always comes before the training run, and one day early, so one lost day never
 * takes a set past 30 days. Raw messages need no deletion here: they are never stored for training (`trainingFeedback.ts`).
 */
export const TRAINING_SET_KEEP_DAYS = 29;
const DAY_MS = 86_400_000;
const MONTH_DIR = /^\d{4}-\d{2}$/;
const SET_FILE = /^feedback-batch-[\w-]+\.(?:jsonl|manifest\.json)(?:\.tmp)?$/;

export interface TrainingExpiryResult {
  /** Vote rows of expired sets that were deleted. */
  samples: number;
  /** Expired sets whose files are confirmed gone. */
  sets: number;
  /** Files of runs that never finished, deleted by age. */
  strayFiles: number;
  /** Expired sets whose files this server could not delete. */
  notDeleted: number;
}

export function trainingSetCutoff(now: Date): Date {
  return new Date(now.getTime() - TRAINING_SET_KEEP_DAYS * DAY_MS);
}

/** Deletes every training set that is due, in the output folder and in the database. Safe to repeat. */
export async function expireTrainingSets(
  now: Date = new Date(),
  outputDir: string | undefined = process.env.TRAINING_BATCH_OUTPUT_DIR,
): Promise<TrainingExpiryResult> {
  const cutoff = trainingSetCutoff(now);
  const due = { status: "exported", completedAt: { lte: cutoff } };

  // First and on its own: the rows go even when a file can't be reached.
  const { count: samples } = await prisma.trainingFeedbackSample.deleteMany({ where: { exportedBatch: due } });

  const runs = await prisma.trainingBatchRun.findMany({
    where: { ...due, artifactDeletedAt: null },
    select: { id: true, artifactUri: true },
  });
  const dir = outputDir && (await isDirectory(outputDir)) ? resolve(outputDir) : null;
  let sets = 0;
  let notDeleted = 0;
  for (const run of runs) {
    if (run.artifactUri && !(await deleteSetFiles(run.artifactUri, dir))) {
      notDeleted += 1;
      continue;
    }
    await prisma.trainingBatchRun.update({
      where: { id: run.id },
      data: { artifactUri: null, artifactDeletedAt: now },
    });
    sets += 1;
  }
  return { samples, sets, strayFiles: dir ? await deleteStrayFiles(dir, cutoff) : 0, notDeleted };
}

/** False when the set is not in this server's output folder: "file not found" there would prove nothing. */
async function deleteSetFiles(uri: string, dir: string | null): Promise<boolean> {
  if (!dir || !resolve(uri).startsWith(dir + sep)) return false;
  try {
    await rm(uri, { force: true });
    await rm(uri.replace(/\.jsonl$/, ".manifest.json"), { force: true });
    return true;
  } catch {
    return false;
  }
}

/** A run that was killed between writing its files and saving its row leaves files that no row names. */
async function deleteStrayFiles(dir: string, cutoff: Date): Promise<number> {
  let deleted = 0;
  for (const month of (await readdir(dir)).filter((name) => MONTH_DIR.test(name))) {
    for (const name of (await readdir(join(dir, month))).filter((file) => SET_FILE.test(file))) {
      const file = join(dir, month, name);
      if ((await stat(file)).mtimeMs > cutoff.getTime()) continue;
      await rm(file, { force: true });
      deleted += 1;
    }
  }
  return deleted;
}

async function isDirectory(path: string): Promise<boolean> {
  return stat(path).then((s) => s.isDirectory(), () => false);
}
