import { isDeepStrictEqual } from "node:util";
import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";

/**
 * A phone that never saw the answer sends the same positions, calls and texts again. What is stored already is left
 * out here, by the time the phone measured and the content, so it counts once.
 *
 * Limits. An item without a time of its own can't be recognised. Two requests that overlap don't see each other; a
 * phone sends the next one only after it gave up on the first.
 */
export async function withoutStoredPings<T extends { lat: number; lng: number; timestamp?: string }>(
  childId: string,
  deviceId: string,
  pings: T[],
): Promise<T[]> {
  const times = pings.flatMap((p) => (p.timestamp ? [new Date(p.timestamp)] : []));
  if (times.length === 0) return pings;
  const stored = await prisma.locationPing.findMany({
    where: { childId, deviceId, timestamp: { in: times } },
    select: { timestamp: true, lat: true, lng: true },
  });
  if (stored.length === 0) return pings;
  const key = (at: Date, lat: number, lng: number) => `${at.getTime()} ${lat} ${lng}`;
  const known = new Set(stored.map((p) => key(p.timestamp, p.lat, p.lng)));
  return pings.filter((p) => !p.timestamp || !known.has(key(new Date(p.timestamp), p.lat, p.lng)));
}

const REPEATED_KINDS: ReadonlySet<string> = new Set(["call", "sms"]);

export async function withoutStoredCallsAndTexts<T extends { ts?: string; type: string; payload: Record<string, unknown> }>(
  childId: string,
  deviceId: string,
  events: T[],
): Promise<T[]> {
  const timed = events.filter((e) => e.ts && REPEATED_KINDS.has(e.type));
  if (timed.length === 0) return events;
  const stored = await prisma.activityEvent.findMany({
    where: { childId, deviceId, type: { in: [...REPEATED_KINDS] }, ts: { in: timed.map((e) => new Date(e.ts!)) } },
    select: { ts: true, type: true, payload: true },
  });
  if (stored.length === 0) return events;
  // As the database returns it: a value JSON can't hold never counts as a difference.
  const plain = (payload: unknown) => JSON.parse(JSON.stringify(payload)) as Prisma.JsonValue;
  return events.filter((e) => !e.ts || !stored.some((s) =>
    s.type === e.type && s.ts.getTime() === new Date(e.ts!).getTime() && isDeepStrictEqual(s.payload, plain(e.payload))));
}
