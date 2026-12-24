import { Prisma, PrismaClient } from "@prisma/client";
import { recordDbSuccess } from "./lib/stuckPool.js";

// #1503: `query` is also emitted as an event so every completed query marks the pool as alive (the
// stuck-pool detector acts only when timeouts pile up with NO query completing).
const logConfig: Prisma.LogDefinition[] = [
  { emit: "event", level: "query" },
  ...(process.env.NODE_ENV === "development"
    ? ([{ emit: "stdout", level: "query" }, { emit: "stdout", level: "warn" }] as Prisma.LogDefinition[])
    : []),
  { emit: "stdout", level: "error" },
];

function createClient(): PrismaClient {
  return new PrismaClient({ log: logConfig } as Prisma.PrismaClientOptions);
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
/** Longer than any transaction this service opens (`timeout` is 20 s at most), so work in progress can finish. */
const RETIRE_AFTER_MS = 30_000;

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

/** Never awaited by a caller: `$disconnect()` waits for sockets that may never answer. */
function closeInBackground(client: PrismaClient): void {
  void Promise.resolve().then(() => client.$disconnect()).catch(() => undefined);
}

export interface ReplaceOptions { probeTimeoutMs?: number; probePauseMs?: number; retireAfterMs?: number }
let replacing: Promise<number> | null = null;
let retiring = false;

/**
 * #1503: give the process a new connection pool after the database went away, as in an RDS failover.
 *
 * It must not call `$disconnect()` on the client in use. When a socket to the old primary has gone silent, that
 * call never returns, and every later query of the process waits behind it without an answer, also after the
 * database is back (`test/db-pool-failover-db.test.ts`). So the order is: open a second client, wait until it
 * reaches the database, switch to it, and close the old one later in the background. Until the switch nothing
 * changes for requests, and a transaction still running on the old client can finish.
 *
 * Returns null when a replacement is already under way or the previous pool is not closed yet, so a process never has
 * more than two pools open. Otherwise the number of tries it took.
 */
export function replacePrismaPool(opts: ReplaceOptions = {}): Promise<number> | null {
  if (replacing || retiring) return null;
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
        setTimeout(() => { retiring = false; closeInBackground(old); }, opts.retireAfterMs ?? RETIRE_AFTER_MS).unref();
        return tries;
      }
      // The same client tries again after an error: a client costs over 1 MB that is not given back, too much for one
      // per try in a long outage. Only one that got no answer at all may hold a dead socket and is given up.
      if (answer === "silent") {
        closeInBackground(next);
        next = createClient();
      }
      await new Promise((r) => { setTimeout(r, opts.probePauseMs ?? PROBE_PAUSE_MS).unref(); });
    }
  })().finally(() => { replacing = null; });
  return replacing;
}
