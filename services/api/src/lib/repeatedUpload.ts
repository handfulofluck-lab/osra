import { isDeepStrictEqual } from "node:util";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { isTransientDbError } from "./errorHandler.js";

// A phone that never saw the answer sends the same positions, calls, texts and used minutes again. What is stored
// already is left out here, by the time the phone measured and the content, so it counts once.
//
// Limits. An item without a time of its own can't be recognised, and neither can an event whose time was moved to the
// limits of `activityEventTs` (more than seven days old, or more than five minutes ahead).

const LOCK_WAIT_MS = 5_000;

/**
 * One upload of a device at a time: the server can still be working on the first copy when the phone sends the next,
 * and only the look and the write together keep the second copy out. Always taken before the locks of the usage
 * tables. Nothing that waits for the network belongs in `store`.
 *
 * Prisma's `timeout` doesn't stop a statement that waits for a lock, so the database ends the wait. The body is not at
 * fault then: P1008 makes the shared handler answer 503, and the phone keeps what it sent.
 */
export function storeOneUploadAtATime<R>(deviceId: string, store: (tx: Prisma.TransactionClient) => Promise<R>): Promise<R> {
  return prisma.$transaction(async (tx) => {
    await tx.$executeRaw`SELECT set_config('lock_timeout', ${String(LOCK_WAIT_MS)}, true)`;
    try {
      await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`device-upload:${deviceId}`}))`;
    } catch (error) {
      if (isTransientDbError(error)) throw error;
      throw Object.assign(new Error("another upload of this device is still being stored"), { code: "P1008" });
    }
    await tx.$executeRaw`SET LOCAL lock_timeout TO DEFAULT`;
    return store(tx);
  }, { maxWait: LOCK_WAIT_MS, timeout: 2 * LOCK_WAIT_MS });
}

export async function withoutStoredPings<T extends { lat: number; lng: number; timestamp?: string }>(
  tx: Prisma.TransactionClient,
  childId: string,
  deviceId: string,
  pings: T[],
): Promise<T[]> {
  const times = pings.flatMap((p) => (p.timestamp ? [new Date(p.timestamp)] : []));
  if (times.length === 0) return pings;
  const stored = await tx.locationPing.findMany({
    where: { childId, deviceId, timestamp: { in: times } },
    select: { timestamp: true, lat: true, lng: true },
  });
  const key = (at: Date, lat: number, lng: number) => `${at.getTime()} ${lat} ${lng}`;
  const known = new Set(stored.map((p) => key(p.timestamp, p.lat, p.lng)));
  // Also a copy within the same upload: a phone can have kept its last position more than once.
  return pings.filter((p) => {
    if (!p.timestamp) return true;
    const own = key(new Date(p.timestamp), p.lat, p.lng);
    if (known.has(own)) return false;
    known.add(own);
    return true;
  });
}

const REPEATED_KINDS: ReadonlySet<string> = new Set(["call", "sms", "app_usage"]);

export async function withoutStoredEvents<T extends { ts?: string; type: string; payload: Record<string, unknown> }>(
  tx: Prisma.TransactionClient,
  childId: string,
  deviceId: string,
  events: T[],
): Promise<T[]> {
  const timed = events.filter((e) => e.ts && REPEATED_KINDS.has(e.type));
  if (timed.length === 0) return events;
  const stored = await tx.activityEvent.findMany({
    where: { childId, deviceId, type: { in: [...REPEATED_KINDS] }, ts: { in: timed.map((e) => new Date(e.ts!)) } },
    select: { ts: true, type: true, payload: true },
  });
  if (stored.length === 0) return events;
  // As the database returns it: a value JSON can't hold never counts as a difference.
  const plain = (payload: unknown) => JSON.parse(JSON.stringify(payload)) as Prisma.JsonValue;
  return events.filter((e) => !e.ts || !stored.some((s) =>
    s.type === e.type && s.ts.getTime() === new Date(e.ts!).getTime() && isDeepStrictEqual(s.payload, plain(e.payload))));
}
