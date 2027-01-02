import { Prisma, PrismaClient } from "@prisma/client";
import { recordDbSuccess } from "./lib/stuckPool.js";

// #1503: `query` is also emitted as an event so every completed query marks the pool as alive (the
// stuck-pool detector acts only when timeouts pile up with NO query completing).
// Prisma stdout bypasses request redaction. Listen on each pool, including job and replacement
// clients, and emit only a fixed line. The exact pool sentence feeds the CloudWatch alarm.
const POOL_TIMEOUT_LINE = "Timed out fetching a new connection from the connection pool";
const logConfig: Prisma.LogDefinition[] = [
  { emit: "event", level: "query" },
  { emit: "event", level: "error" },
  ...(process.env.NODE_ENV === "development"
    ? ([{ emit: "stdout", level: "query" }, { emit: "stdout", level: "warn" }] as Prisma.LogDefinition[])
    : []),
];

/**
 * Ensures every Postgres connection opened by this process runs with session `TimeZone=UTC`, whatever the
 * database's own `timezone` setting says (#2100, 8204376022). Prisma's `$queryRaw`/`$executeRaw` sends JS
 * `Date` parameters as `timestamp with time zone`; against columns without a time zone (`TIMESTAMP(3)`,
 * such as `Device."lastSeen"` and `ParentPushToken."lastSeenAt"`), a non-UTC session strips the zone in the
 * session's local zone on writes (in `Asia/Dubai` UTC+4, `12:00Z` lands four hours ahead as `16:00`) and
 * interprets stored UTC wall-clock digits in the session's zone on comparisons (in `Asia/Dubai`, stored
 * times count as four hours earlier). Opening every connection in `UTC` makes both writes and comparisons
 * agree with UTC.
 *
 * Existing `options` entries (such as `-c lock_timeout=5s` used in the migration step) stay in order ahead of
 * `-c TimeZone=UTC`, and every other query parameter (such as `sslcert=/...`) stays byte-for-byte untouched.
 */
export function withUtcSessionTimeZone(rawUrl: string | undefined): string | undefined {
  if (!rawUrl) return undefined;
  const trimmed = rawUrl.trim();
  if (!trimmed) return undefined;
  let url: URL;
  try {
    url = new URL(trimmed);
  } catch {
    return trimmed;
  }
  if (url.protocol !== "postgres:" && url.protocol !== "postgresql:") return trimmed;

  const existing = url.searchParams
    .getAll("options")
    .map((v) => v.trim())
    .filter(Boolean);
  const joinedExisting = existing.join(" ");
  const optionsValue = /(?:^| )-c TimeZone=UTC$/.test(joinedExisting)
    ? joinedExisting
    : joinedExisting
      ? `${joinedExisting} -c TimeZone=UTC`
      : "-c TimeZone=UTC";

  const hashIdx = trimmed.indexOf("#");
  const withoutHash = hashIdx >= 0 ? trimmed.slice(0, hashIdx) : trimmed;
  const hash = hashIdx >= 0 ? trimmed.slice(hashIdx) : "";
  const queryIdx = withoutHash.indexOf("?");
  const base = queryIdx >= 0 ? withoutHash.slice(0, queryIdx) : withoutHash;
  const rawQuery = queryIdx >= 0 ? withoutHash.slice(queryIdx + 1) : "";
  const keptPairs = rawQuery.split("&").filter((pair) => {
    if (!pair) return false;
    const eqIdx = pair.indexOf("=");
    const rawKey = eqIdx >= 0 ? pair.slice(0, eqIdx) : pair;
    try {
      return decodeURIComponent(rawKey.replace(/\+/g, " ")) !== "options";
    } catch {
      return rawKey !== "options";
    }
  });
  keptPairs.push(`options=${encodeURIComponent(optionsValue)}`);
  return `${base}?${keptPairs.join("&")}${hash}`;
}

function createClient(): PrismaClient {
  const url = withUtcSessionTimeZone(process.env.DATABASE_URL);
  const client = new PrismaClient({
    log: logConfig,
    ...(url ? { datasources: { db: { url } } } : {}),
  } as Prisma.PrismaClientOptions);
  (client as unknown as { $on?: (e: "error", cb: (event: Prisma.LogEvent) => void) => void })
    .$on?.("error", ({ message }) => {
      const line = message.includes(POOL_TIMEOUT_LINE) ? POOL_TIMEOUT_LINE : "database error";
      console.error(line);
    });
  return client;
}

/** The handler ignores the event: query text and parameters are never read. */
function countSuccesses(client: PrismaClient): void {
  (client as unknown as { $on?: (e: "query", cb: () => void) => void }).$on?.("query", () => {
    if (client === current) recordDbSuccess();
  });
}

let current = createClient();
countSuccesses(current);

/**
 * The one database client of this process. It forwards to the client in use, so `replacePrismaPool` can put a
 * fresh one behind it: modules keep importing `prisma` and never hold a client that has been retired.
 */
export const prisma: PrismaClient = new Proxy({} as PrismaClient, {
  get: (_target, prop) => {
    const client = current;
    const value = Reflect.get(client, prop, client);
    // `$transaction` and the other client methods look their engine up through `this`, also at commit. Bound to the
    // client they started on, a transaction begun before a switch commits there and not on the new client.
    return typeof prop === "string" && prop.startsWith("$") && typeof value === "function" ? value.bind(client) : value;
  },
  set: (_target, prop, value) => Reflect.set(current, prop, value, current),
  has: (_target, prop) => Reflect.has(current, prop),
});

/** One try at reaching the database. Longer than Prisma's 5 s connect timeout, so a refused or lost connection ends as an error. */
const PROBE_TIMEOUT_MS = 6_000;
const PROBE_PAUSE_MS = 2_000;
/** The longest transaction timeout in this service (`searchAlertWindow.ts`), so work in progress can finish. */
const RETIRE_AFTER_MS = 60_000;

async function reaches(client: PrismaClient, timeoutMs: number): Promise<"yes" | "no" | "silent"> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      client.$queryRaw`SELECT 1`.then(() => "yes" as const, () => "no" as const),
      new Promise<"silent">((resolve) => { timer = setTimeout(() => resolve("silent"), timeoutMs); }),
    ]);
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Never awaited by a request: `$disconnect()` waits for sockets that may never answer. `closed` runs when it is really
 * done, which with a silent socket is only when the system gives that socket up.
 */
function closeInBackground(client: PrismaClient, closed: () => void): void {
  void Promise.resolve().then(() => client.$disconnect()).catch(() => undefined).then(closed);
}

/** Tries that connected and then got no answer. Each holds one connection until it is closed. */
const MAX_SILENT_TRIES_OPEN = 2;

/** The replacement stopped: this process already holds as many unanswered clients as it may. */
export class PoolReplacementGaveUp extends Error {
  readonly code = "TOO_MANY_OPEN_CLIENTS";
}

export interface ReplaceOptions { probeTimeoutMs?: number; probePauseMs?: number; retireAfterMs?: number }
let replacing: Promise<number> | null = null;
/** The pool before the current one is not closed yet. */
let retiring = false;
let silentTriesOpen = 0;

/**
 * #1503: give the process a new connection pool after the database went away, as in an RDS failover.
 *
 * It must not call `$disconnect()` on the client in use. When a socket to the old primary has gone silent, that
 * call never returns, and every later query of the process waits behind it without an answer, also after the
 * database is back (`test/db-pool-failover-db.test.ts`). So the order is: open a second client, wait until it
 * reaches the database, switch to it, and close the old one later in the background. Until the switch nothing
 * changes for requests, and a transaction still running on the old client can finish.
 *
 * A process never holds more than two pools, plus `MAX_SILENT_TRIES_OPEN` single connections of tries that got no
 * answer. A client counts until its close has finished, not until it was asked to close. So this returns null while a
 * replacement is under way, while the previous pool is still closing, or while too many tries are; and a replacement
 * that reaches the limit rejects with `PoolReplacementGaveUp`. From there the readiness check takes over and has the
 * whole task replaced, as it also does when a second failover comes while sockets of the first are still open.
 * Otherwise the result is the number of tries it took.
 */
export function replacePrismaPool(opts: ReplaceOptions = {}): Promise<number> | null {
  if (replacing || retiring || silentTriesOpen >= MAX_SILENT_TRIES_OPEN) return null;
  replacing = (async () => {
    let next = createClient();
    for (let tries = 1; ; tries++) {
      const answer = await reaches(next, opts.probeTimeoutMs ?? PROBE_TIMEOUT_MS);
      if (answer === "yes") {
        const old = current;
        countSuccesses(next);
        current = next;
        recordDbSuccess();
        retiring = true;
        setTimeout(() => closeInBackground(old, () => { retiring = false; }), opts.retireAfterMs ?? RETIRE_AFTER_MS).unref();
        return tries;
      }
      // The same client tries again after an error: a client costs over 1 MB that is not given back, too much for one
      // per try in a long outage. Only one that got no answer at all may hold a dead socket and is given up.
      if (answer === "silent") {
        silentTriesOpen++;
        closeInBackground(next, () => { silentTriesOpen--; });
        if (silentTriesOpen >= MAX_SILENT_TRIES_OPEN) throw new PoolReplacementGaveUp("no answer from the database");
        next = createClient();
      }
      await new Promise((r) => { setTimeout(r, opts.probePauseMs ?? PROBE_PAUSE_MS).unref(); });
    }
  })().finally(() => { replacing = null; });
  return replacing;
}
