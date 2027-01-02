import { createHash } from "node:crypto";
import { setTimeout as sleep } from "node:timers/promises";
import type { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { RecordIsBroken, restoreRecordBucket, s3RestoreRecordStore, type RestoreRecordStore } from "./restoreRecordStore.js";

/**
 * The record of what families ended, kept outside the database, so that a restore from a backup can't bring it back.
 *
 * The triggers of migration 0107 write a `RestoreAct` in the transaction of every deletion, withdrawal and ended access.
 * `sealNextFile` copies these rows into numbered files outside. Each file carries the hash of the one before, and an empty
 * one is written every minute, so a missing file and a record that ends too early can both be seen.
 *
 * A database that was brought back knows an older number than the files outside. `openRestoreRecord` finds that at the
 * start of the server, before it answers anybody or starts a job, and `sealNextFile` finds it in a running one, because
 * the next number is taken by a file whose acts this database doesn't have. Both throw `DatabaseWasRestored`, and only
 * `replayRestoreRecord` (`restoreReplay.ts`) opens the way again. An act of the last seconds that was never copied leaves
 * no such trace. So whoever restores also gives the servers a new `RESTORE_ID`: they stay closed until the replay has
 * written that word into the database, and a later restore brings back a database without it.
 *
 * A copy of the live database, as in a rehearsal, must not write into the live record: the live servers would find its acts
 * and close. The database knows its own address (`home`) and its record (`bucket`). A copy has another address, so it stays
 * closed, and with a bucket of its own it stays closed until `begin`.
 *
 * When the store is away, a crashed server must still be replaced, or SOS would be gone with the last one. So a running
 * server writes the time into the database every minute (`aliveAt`). A server that can't compare starts only when that time
 * is less than ten minutes old: bringing a database back takes longer. It compares as soon as the store answers.
 *
 * A running server is closed only by acts it doesn't know. When the store is away or a file can't be read, it goes on, the
 * acts wait in the database, and `restore_record_late` in the log is the word for the alarm. Every message about a closed
 * server or a broken file contains `restore record:`, the word for the other alarm.
 */

export const HEARTBEAT_MS = 60_000;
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
  /**
   * Every act committed before this moment is in this file or an earlier one. When more acts wait than fit, the file
   * keeps the moment of the one before, or null when there was none: its own time would hide the acts still waiting.
   */
  completeTo: z.string().datetime().nullable(),
  /** The `home` of the database that wrote it. */
  writer: z.string().min(1),
  /** Files that another database wrote here by mistake. Their acts are never done again. */
  ignores: z.object({ from: z.number().int().positive(), to: z.number().int().positive() }).optional(),
  acts: z.array(ActSchema),
});
export type RecordedAct = z.infer<typeof ActSchema>;
export type RecordFile = z.infer<typeof FileSchema>;

export class DatabaseWasRestored extends Error {}
export { RecordIsBroken };

const RUN_REPLAY = "run dist/scripts/restore-replay.js before the server starts";
export const hashOf = (body: string): string => createHash("sha256").update(body).digest("hex");

/** Where this database lives, without its user and password. A failover keeps the address, a restored copy has another. */
export function databaseHome(env: NodeJS.ProcessEnv = process.env): string {
  const { hostname, port, pathname } = new URL(env.DATABASE_URL ?? "postgresql://unknown/unknown");
  return hashOf(`${hostname}:${port || "5432"}${pathname}`).slice(0, 12);
}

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

interface State { lastFile: number; lastHash: string; sealedAt: Date | null; completeTo: Date | null; bucket: string; home: string; restoreId: string; lostAt: Date | null; openedAt: Date | null }

export async function lockState(tx: Prisma.TransactionClient): Promise<State> {
  const [state] = await tx.$queryRaw<State[]>`SELECT * FROM "RestoreRecordState" WHERE "id" = 1 FOR UPDATE`;
  if (!state) throw new RecordIsBroken("restore record: the database has no state row");
  return state;
}

/** A database belongs to one record. Only `begin` gives it another one. */
export function requireOwnRecord(state: Pick<State, "bucket">, store: RestoreRecordStore): void {
  if (state.bucket !== "" && state.bucket !== store.name) {
    throw new DatabaseWasRestored("restore record: this database belongs to another record (RESTORE_RECORD_BUCKET names a different bucket). A copy with an empty bucket of its own needs \"begin\" in dist/scripts/restore-replay.js");
  }
}

/** This database knows the file now, so its acts needn't wait any longer. */
export async function advance(tx: Prisma.TransactionClient, file: RecordFile, body: string): Promise<void> {
  await tx.restoreAct.deleteMany({ where: { id: { in: file.acts.map((a) => a.id) } } });
  await tx.restoreRecordState.update({
    where: { id: 1 },
    data: { lastFile: file.file, lastHash: hashOf(body), sealedAt: new Date(file.sealedAt), completeTo: file.completeTo ? new Date(file.completeTo) : null },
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
  if (file.previousHash !== state.lastHash || known !== ids.length) {
    throw new DatabaseWasRestored(file.writer === state.home
      ? `restore record: file ${number} outside holds acts this database doesn't know. It was brought back from a backup: ${RUN_REPLAY}`
      : `restore record: file ${number} outside was written by ANOTHER database (${file.writer}, this one is ${state.home}). Either this is the old database after a restore, then it must stay off, or a copy wrote into this record by mistake, then see "ignore" in dist/scripts/restore-replay.js`);
  }
  await advance(tx, file, body!);
}

/** Writes the next file. "exists" when its number is taken. `more` says when nothing was left waiting. */
export async function writeFile(
  tx: Prisma.TransactionClient, store: RestoreRecordStore, state: State, now: Date, acts: RecordedAct[], more: Partial<Pick<RecordFile, "ignores" | "completeTo">> = {},
): Promise<"stored" | "exists"> {
  const file: RecordFile = {
    version: 1, file: state.lastFile + 1, previousHash: state.lastHash, sealedAt: now.toISOString(), completeTo: state.completeTo?.toISOString() ?? null, writer: state.home, ...more, acts,
  };
  const body = JSON.stringify(file);
  if ((await store.putOnce(file.file, body)) === "exists") return "exists";
  await advance(tx, file, body);
  return "stored";
}

/**
 * Copies the waiting acts into the next file. Returns how many it copied, or null when there was nothing to write or
 * another server is writing. It picks the rows that are there, never "all after the last number": an act whose transaction
 * commits late has a small number and still goes into a later file.
 */
export async function sealNextFile(store: RestoreRecordStore, now: () => Date = () => new Date()): Promise<number | null> {
  return prisma.$transaction(async (tx) => {
    const [state] = await tx.$queryRaw<State[]>`SELECT * FROM "RestoreRecordState" WHERE "id" = 1 FOR UPDATE SKIP LOCKED`;
    if (!state) return null;
    requireOwnRecord(state, store);
    const before = now(); // the question sees every act committed until here
    const waiting = await tx.restoreAct.findMany({ orderBy: { seq: "asc" }, take: ACTS_PER_FILE + 1 });
    const rows = waiting.slice(0, ACTS_PER_FILE);
    if (rows.length === 0 && state.sealedAt && now().getTime() - state.sealedAt.getTime() < HEARTBEAT_MS) return null;
    const acts = rows.map((r) => ({ id: r.id, kind: r.kind, subjectId: r.subjectId, detail: r.detail as Record<string, unknown>, at: r.at.toISOString() }));
    if ((await writeFile(tx, store, state, now(), acts, waiting.length > rows.length ? {} : { completeTo: before.toISOString() })) === "stored") return rows.length;
    await adopt(tx, state, state.lastFile + 1, await store.get(state.lastFile + 1));
    return 0;
  }, { timeout: SEAL_TIMEOUT_MS, maxWait: 10_000 });
}

/**
 * Before the server answers anybody: throws when the database is older than the record or a copy of another one, when the
 * newest file it knows is gone, or when the store doesn't answer. An empty store is accepted only by a database that has
 * never written to it.
 */
export async function openRestoreRecord(store: RestoreRecordStore, env: NodeJS.ProcessEnv = process.env): Promise<void> {
  const home = databaseHome(env);
  await prisma.$transaction(async (tx) => {
    const state = await lockState(tx);
    if (state.restoreId !== restoreIdFromEnv(env)) {
      throw new DatabaseWasRestored(`restore record: RESTORE_ID names a restore this database wasn't repaired for. It was brought back from a backup: ${RUN_REPLAY}`);
    }
    requireOwnRecord(state, store);
    if (state.home !== "" && state.home !== home) {
      throw new DatabaseWasRestored(`restore record: this database is a copy, or it has moved: it knows itself as ${state.home}, and its address is ${home}. A copy needs a bucket of its own. After a restore ${RUN_REPLAY}`);
    }
    if (state.lastFile > 0) {
      const body = await store.get(state.lastFile);
      if (body === null || hashOf(body) !== state.lastHash) {
        throw new RecordIsBroken(`restore record: file ${state.lastFile}, the newest this database knows, is missing or different outside`);
      }
    }
    let current = { ...state, home };
    for (const number of await store.listAfter(state.lastFile)) {
      if (number !== current.lastFile + 1) throw new RecordIsBroken(`restore record: file ${current.lastFile + 1} is missing`);
      await adopt(tx, current, number, await store.get(number));
      current = { ...(await lockState(tx)), home };
    }
    await tx.restoreRecordState.update({ where: { id: 1 }, data: { home, bucket: store.name, ...(state.lostAt && !state.openedAt ? { openedAt: new Date() } : {}) } });
  }, { timeout: SEAL_TIMEOUT_MS, maxWait: 10_000 });
}

/** The word for the last restore, from whoever did it (any text, new each time). Unset: never restored. */
export const restoreIdFromEnv = (env: NodeJS.ProcessEnv = process.env): string => env.RESTORE_ID?.trim() ?? "";

/** Every minute from every server, by the database's own clock. Never for a database this server wasn't started for. */
async function noteAlive(env: NodeJS.ProcessEnv): Promise<void> {
  await prisma.$executeRaw`
    UPDATE "RestoreRecordState" SET "aliveAt" = clock_timestamp()
    WHERE "id" = 1 AND "home" = ${databaseHome(env)} AND "restoreId" = ${restoreIdFromEnv(env)}`;
}

/** Without the store: was this database in use a moment ago, by servers with the same settings? */
async function wasJustAlive(store: RestoreRecordStore, env: NodeJS.ProcessEnv): Promise<boolean> {
  const [{ alive }] = await prisma.$queryRaw<[{ alive: boolean }]>`
    SELECT EXISTS (
      SELECT 1 FROM "RestoreRecordState"
      WHERE "id" = 1 AND "bucket" = ${store.name} AND "home" = ${databaseHome(env)} AND "restoreId" = ${restoreIdFromEnv(env)}
        AND "aliveAt" > clock_timestamp() - ${ALIVE_FOR_MINUTES} * interval '1 minute'
    ) AS "alive"`;
  return alive;
}

/** For a program that isn't the server but works on the same data. Does nothing without `RESTORE_RECORD_BUCKET`. */
export async function requireOpenRestoreRecord(env: NodeJS.ProcessEnv = process.env): Promise<void> {
  const bucket = restoreRecordBucket(env);
  if (bucket) await openRestoreRecord(s3RestoreRecordStore(bucket), env);
}

/**
 * When a server first opened after the last restore, however long ago. For what is written in the database itself: a row from
 * before that moment may have changed since, and it doesn't become true again after a day. A failure here is the caller's.
 */
export async function lastRestoreOpening(): Promise<Date | null> {
  const state = await prisma.restoreRecordState.findUnique({ where: { id: 1 }, select: { lostAt: true, openedAt: true } });
  return state?.lostAt ? state.openedAt : null;
}

const DAY_MS = 24 * 60 * 60_000;
/**
 * The last restore, for a day after a server first opened again. Jobs that count minutes ask it, because while the database
 * was away no time passed for them. A failure here must never stop such a job, so it reads as "no restore".
 */
export async function recentRestore(now: Date = new Date()): Promise<{ lostAt: Date; openedAt: Date } | null> {
  try {
    const state = await prisma.restoreRecordState.findUnique({ where: { id: 1 }, select: { lostAt: true, openedAt: true } });
    if (!state?.lostAt || !state.openedAt || now.getTime() - state.openedAt.getTime() > DAY_MS) return null;
    return { lostAt: state.lostAt, openedAt: state.openedAt };
  } catch {
    return null;
  }
}

const TICK_MS = 2_000;
const LATE_MS = 5 * 60_000;
const ALIVE_MS = 60_000;
const ALIVE_FOR_MINUTES = 10;
const CONFIRM_MS = 3_000;
let timer: NodeJS.Timeout | null = null;
let aliveTimer: NodeJS.Timeout | null = null;
let openStore: RestoreRecordStore | null = null;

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
    timer = setInterval(prune, DAY_MS);
    timer.unref();
    return;
  }
  let compared = false;
  try {
    await openRestoreRecord(store, env);
    compared = true;
  } catch (err) {
    const known = err instanceof DatabaseWasRestored || err instanceof RecordIsBroken;
    if (!known && (await wasJustAlive(store, env).catch(() => false))) {
      console.error("[restore-record] restore_record_late: the files can't be reached. This database was in use a moment ago, so the server starts and compares later", err);
    } else {
      console.error(known ? `[restore-record] closed: ${err.message}` : "[restore-record] restore_record_late, restore record: can't be compared, so this server doesn't start");
      throw err;
    }
  }
  openStore = store;
  const alive = () => noteAlive(env).catch((err) => console.error("[restore-record] the time wasn't noted", err));
  await alive();
  aliveTimer = setInterval(alive, ALIVE_MS);
  aliveTimer.unref();
  const closed = opts.closed ?? ((err: Error) => { console.error(`[restore-record] closed: ${err.message}`); process.exit(1); });
  let busy = false;
  let lastGood = Date.now();
  timer = setInterval(async () => {
    if (busy) return;
    busy = true;
    try {
      if (!compared) {
        await openRestoreRecord(store, env);
        compared = true;
      }
      while ((await sealNextFile(store)) === ACTS_PER_FILE);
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
  if (aliveTimer) clearInterval(aliveTimer);
  timer = aliveTimer = null;
  openStore = null;
}

/**
 * For the acts whose "done" waits for the copy outside: a deleted family, account or child, and a withdrawn consent. The
 * act itself has counted since its commit. `confirmed: true`: the act is outside. `false`: it is on its way, the bucket didn't
 * answer within three seconds. Nothing: no record is kept on this server.
 */
export async function confirmedOutside(subjectId: string): Promise<{ confirmed?: boolean }> {
  const store = openStore;
  if (!store) return {};
  const copy = async () => {
    for (const until = Date.now() + CONFIRM_MS; Date.now() < until; await sleep(100)) {
      await sealNextFile(store);
      if ((await prisma.restoreAct.count({ where: { subjectId } })) === 0) return true;
    }
    return false;
  };
  return { confirmed: await Promise.race([copy().catch(() => false), sleep(CONFIRM_MS, false, { ref: false })]) };
}
