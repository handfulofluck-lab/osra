import { createHash } from "node:crypto";
import type { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { restoreRecordBucket, s3RestoreRecordStore, type RestoreRecordStore } from "./restoreRecordStore.js";

/**
 * The record of what families ended, kept outside the database, so that a restore from a backup can't bring it back.
 *
 * The triggers of migration 0107 write a `RestoreAct` in the transaction of every deletion, withdrawal and ended access.
 * `sealNextFile` copies these rows into numbered files outside. Each file carries the hash of the one before, and an empty
 * one is written every five minutes, so a missing file and a record that ends too early can both be seen.
 *
 * A database that was brought back knows an older number than the files outside. `openRestoreRecord` finds that at the
 * start of the server, before it answers anybody or starts a job, and `sealNextFile` finds it in a running one, because
 * the next number is taken by a file whose acts this database doesn't have. Both throw `DatabaseWasRestored`, and only
 * `replayRestoreRecord` (`restoreReplay.ts`) opens the way again. An act of the last seconds that was never copied leaves
 * no such trace. So whoever restores also gives the servers a new `RESTORE_ID`: they stay closed until the replay has
 * written that word into the database, and a later restore brings back a database without it.
 *
 * A running server is closed only by acts it doesn't know. When the store is away or a file can't be read, it goes on, the
 * acts wait in the database, and `restore_record_late` in the log is the word for the alarm.
 */

export const HEARTBEAT_MS = 5 * 60_000;
const ACTS_PER_FILE = 1000;
/** Longer than the store's own timeouts, for up to four calls. */
const SEAL_TIMEOUT_MS = 60_000;
/** Without a bucket nobody copies the rows. They go when no backup is older. */
const KEEP_UNCOPIED_MS = 21 * 24 * 60 * 60_000;

const ActSchema = z.object({
  id: z.string().min(1),
  kind: z.string().min(1),
  subjectId: z.string().min(1),
  detail: z.record(z.unknown()),
  at: z.string().datetime(),
});
const FileSchema = z.object({
  version: z.literal(1),
  file: z.number().int().positive(),
  previousHash: z.string(),
  sealedAt: z.string().datetime(),
  acts: z.array(ActSchema),
});
export type RecordedAct = z.infer<typeof ActSchema>;
export type RecordFile = z.infer<typeof FileSchema>;

export class DatabaseWasRestored extends Error {
  constructor(file: number | null) {
    super(`restore record: ${file === null ? "RESTORE_ID names a restore this database wasn't repaired for" : `file ${file} outside holds acts this database doesn't know`}. It was brought back from a backup: run dist/scripts/restore-replay.js before the server starts`);
  }
}
export class RecordIsBroken extends Error {}

export const hashOf = (body: string): string => createHash("sha256").update(body).digest("hex");

export function parseFile(file: number, body: string | null): RecordFile {
  if (body === null) throw new RecordIsBroken(`restore record: file ${file} is missing`);
  let parsed: unknown;
  try {
    parsed = JSON.parse(body);
  } catch {
    throw new RecordIsBroken(`restore record: file ${file} can't be read`);
  }
  const result = FileSchema.safeParse(parsed);
  if (!result.success || result.data.file !== file) throw new RecordIsBroken(`restore record: file ${file} isn't valid`);
  return result.data;
}

interface State { lastFile: number; lastHash: string; sealedAt: Date | null; restoreId: string }

export async function lockState(tx: Prisma.TransactionClient): Promise<State> {
  const [state] = await tx.$queryRaw<State[]>`
    SELECT "lastFile", "lastHash", "sealedAt", "restoreId" FROM "RestoreRecordState" WHERE "id" = 1 FOR UPDATE`;
  if (!state) throw new RecordIsBroken("restore record: the database has no state row");
  return state;
}

export async function advance(tx: Prisma.TransactionClient, file: RecordFile, body: string): Promise<void> {
  await tx.restoreAct.deleteMany({ where: { id: { in: file.acts.map((a) => a.id) } } });
  await tx.restoreRecordState.update({
    where: { id: 1 },
    data: { lastFile: file.file, lastHash: hashOf(body), sealedAt: new Date(file.sealedAt) },
  });
}

/**
 * Takes over a file that is outside already. That is right only when this database has every act in it: the answer of an
 * earlier try got lost, or the file is an empty one from after the backup.
 */
async function adopt(tx: Prisma.TransactionClient, state: State, number: number, body: string | null): Promise<void> {
  const file = parseFile(number, body);
  const ids = file.acts.map((a) => a.id);
  const known = ids.length === 0 ? 0 : await tx.restoreAct.count({ where: { id: { in: ids } } });
  if (file.previousHash !== state.lastHash || known !== ids.length) throw new DatabaseWasRestored(number);
  await advance(tx, file, body!);
}

/**
 * Copies the waiting acts into the next file. Returns how many it copied, or null when there was nothing to write or
 * another server is writing. It picks the rows that are there, never "all after the last number": an act whose transaction
 * commits late has a small number and still goes into a later file.
 */
export async function sealNextFile(store: RestoreRecordStore, now: () => Date = () => new Date()): Promise<number | null> {
  return prisma.$transaction(async (tx) => {
    const [state] = await tx.$queryRaw<State[]>`
      SELECT "lastFile", "lastHash", "sealedAt", "restoreId" FROM "RestoreRecordState" WHERE "id" = 1 FOR UPDATE SKIP LOCKED`;
    if (!state) return null;
    const rows = await tx.restoreAct.findMany({ orderBy: { seq: "asc" }, take: ACTS_PER_FILE });
    if (rows.length === 0 && state.sealedAt && now().getTime() - state.sealedAt.getTime() < HEARTBEAT_MS) return null;
    const file: RecordFile = {
      version: 1,
      file: state.lastFile + 1,
      previousHash: state.lastHash,
      sealedAt: now().toISOString(),
      acts: rows.map((r) => ({ id: r.id, kind: r.kind, subjectId: r.subjectId, detail: r.detail as Record<string, unknown>, at: r.at.toISOString() })),
    };
    const body = JSON.stringify(file);
    if ((await store.putOnce(file.file, body)) === "exists") {
      await adopt(tx, state, file.file, await store.get(file.file));
      return 0;
    }
    await advance(tx, file, body);
    return rows.length;
  }, { timeout: SEAL_TIMEOUT_MS, maxWait: 10_000 });
}

/**
 * Before the server answers anybody: throws when the database is older than the record, when the newest file it knows is
 * gone, or when the store doesn't answer. An empty store is accepted only by a database that has never written to it.
 */
export async function openRestoreRecord(store: RestoreRecordStore, restoreId = ""): Promise<void> {
  await prisma.$transaction(async (tx) => {
    const state = await lockState(tx);
    if (state.restoreId !== restoreId) throw new DatabaseWasRestored(null);
    if (state.lastFile > 0) {
      const body = await store.get(state.lastFile);
      if (body === null || hashOf(body) !== state.lastHash) {
        throw new RecordIsBroken(`restore record: file ${state.lastFile}, the newest this database knows, is missing or different outside`);
      }
    }
    let current = state;
    for (const number of await store.listAfter(state.lastFile)) {
      if (number !== current.lastFile + 1) throw new RecordIsBroken(`restore record: file ${current.lastFile + 1} is missing`);
      await adopt(tx, current, number, await store.get(number));
      current = await lockState(tx);
    }
  }, { timeout: SEAL_TIMEOUT_MS, maxWait: 10_000 });
}

/** The word for the last restore, from whoever did it (any text, new each time). Unset: never restored. */
export const restoreIdFromEnv = (env: NodeJS.ProcessEnv = process.env): string => env.RESTORE_ID?.trim() ?? "";

/** For a program that isn't the server but works on the same data. Does nothing without `RESTORE_RECORD_BUCKET`. */
export async function requireOpenRestoreRecord(env: NodeJS.ProcessEnv = process.env): Promise<void> {
  const bucket = restoreRecordBucket(env);
  if (bucket) await openRestoreRecord(s3RestoreRecordStore(bucket), restoreIdFromEnv(env));
}

const TICK_MS = 2_000;
const LATE_MS = 5 * 60_000;
let timer: NodeJS.Timeout | null = null;

/**
 * Opens the record and keeps it, or does nothing without `RESTORE_RECORD_BUCKET`. `server.ts` awaits it before it listens
 * and before any job starts. `closed` ends the process when a running server finds that its database was brought back.
 */
export async function startRestoreRecord(
  opts: { store?: RestoreRecordStore; closed?: (err: Error) => void; env?: NodeJS.ProcessEnv } = {},
): Promise<void> {
  const env = opts.env ?? process.env;
  const bucket = restoreRecordBucket(env);
  const store = opts.store ?? (bucket ? s3RestoreRecordStore(bucket) : null);
  if (timer) return;
  if (!store) {
    const prune = () => prisma.restoreAct.deleteMany({ where: { at: { lt: new Date(Date.now() - KEEP_UNCOPIED_MS) } } })
      .catch((err) => console.error("[restore-record] prune failed", err));
    void prune();
    timer = setInterval(prune, 24 * 60 * 60_000);
    timer.unref();
    return;
  }
  await openRestoreRecord(store, restoreIdFromEnv(env));
  const closed = opts.closed ?? ((err: Error) => { console.error(`[restore-record] closed: ${err.message}`); process.exit(1); });
  let busy = false;
  let lastGood = Date.now();
  timer = setInterval(async () => {
    if (busy) return;
    busy = true;
    try {
      await sealNextFile(store);
      lastGood = Date.now();
    } catch (err) {
      if (err instanceof DatabaseWasRestored) return closed(err);
      const late = Date.now() - lastGood > LATE_MS;
      console.error(`[restore-record] ${late ? "restore_record_late" : "not copied, trying again"}`, err);
    } finally {
      busy = false;
    }
  }, TICK_MS);
  timer.unref();
}

export function stopRestoreRecord(): void {
  if (timer) clearInterval(timer);
  timer = null;
}
