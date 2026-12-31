import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { ALERT_LOCATION_KEYS, readAlertLocation } from "./alertLocation.js";
import { readSosPressed } from "./sosDelivery.js";

/**
 * Keeps the place on an open SOS current (#2027).
 *
 * The child's phone puts its last known position in the SOS, which can be old, and then sends a fresh one as an
 * ordinary location ping. This copies that newer position onto the alert, so the Parent app and the later
 * emails and texts show it. It needs no change on the phone.
 *
 * It stops with the last scheduled email, 30 minutes after the SOS, or when a parent dismisses the SOS. After
 * that the family map shows where the child is. The place stays under the alert's own rules: a guardian without
 * the location permission never sees it, and the nightly purge removes it.
 */
export const SOS_LOCATION_WINDOW_MS = 30 * 60_000;
/** A position from shortly before the SOS still helps when it is newer than the one the alert has. */
const MAX_BEFORE_SOS_MS = 5 * 60_000;
const MAX_CLOCK_SKEW_MS = 60_000;
const WRITE_TRIES = 3;

export interface SosPing {
  lat: number;
  lng: number;
  accuracyM: number;
  timestamp: Date;
}

/** The alert's metadata with [ping] as its place, or null when the ping is no improvement. */
export function withFresherLocation(
  alert: { createdAt: Date; metadata: unknown },
  ping: SosPing,
  now: Date,
): Record<string, unknown> | null {
  const pingMs = ping.timestamp.getTime();
  const sosMs = alert.createdAt.getTime();
  if (pingMs > now.getTime() + MAX_CLOCK_SKEW_MS || pingMs < sosMs - MAX_BEFORE_SOS_MS) return null;

  const stored = readAlertLocation(alert.metadata, now.getTime());
  // The phone measured the age at the press. Counted from a late arrival, an old place would look newer than it is.
  const pressedAt = readSosPressed(alert.metadata).at;
  const storedMs =
    stored?.takenAt?.getTime() ??
    (stored?.ageSeconds !== undefined && pressedAt !== null ? Date.parse(pressedAt) - stored.ageSeconds * 1000 : null);
  // A place without a known time may be of any age, so any dated position is better.
  if (storedMs !== null && pingMs <= storedMs) return null;

  const base: Record<string, unknown> =
    typeof alert.metadata === "object" && alert.metadata !== null && !Array.isArray(alert.metadata)
      ? { ...(alert.metadata as Record<string, unknown>) }
      : {};
  for (const key of ALERT_LOCATION_KEYS) delete base[key];
  return {
    ...base,
    lat: ping.lat,
    lng: ping.lng,
    accuracyM: ping.accuracyM,
    takenAt: ping.timestamp.toISOString(),
    ageSeconds: Math.max(0, Math.round((sosMs - pingMs) / 1000)),
  };
}

/**
 * The newest of [pings] that isn't ahead of the clock. A phone may correct its clock between two fixes of one upload,
 * and the one from before must not stand in the way of a good one.
 */
export function newestUsablePing(pings: readonly SosPing[], now: Date): SosPing | null {
  const usable = pings.filter((ping) => ping.timestamp.getTime() <= now.getTime() + MAX_CLOCK_SKEW_MS);
  return usable.reduce<SosPing | null>((newest, ping) => (newest && newest.timestamp >= ping.timestamp ? newest : ping), null);
}

/**
 * [pings] is one upload, in any order, without what an ended consent period covers. Never throws: an SOS problem must
 * not make the phone send the upload again.
 */
export async function refreshOpenSosLocation(
  who: { familyId: string; childId: string; deviceId: string },
  pings: readonly SosPing[],
  now: Date = new Date(),
): Promise<void> {
  const ping = newestUsablePing(pings, now);
  if (!ping) return;
  const open = {
    childId: who.childId,
    // Only the phone the SOS came from: a tablet left at home must not move the place.
    deviceId: who.deviceId,
    category: "sos",
    acknowledged: false,
    heldDuringSetup: false,
    createdAt: { gte: new Date(now.getTime() - SOS_LOCATION_WINDOW_MS) },
  };
  try {
    const alerts = await prisma.alert.findMany({ where: open });
    if (!Array.isArray(alerts)) return;
    for (const found of alerts) {
      let alert: typeof found | null = found;
      for (let attempt = 0; alert && attempt < WRITE_TRIES; attempt += 1) {
        const metadata = withFresherLocation(alert, ping, now);
        if (!metadata) break;
        // Written only onto the metadata that was read, so a reminder's new sequence number is never undone.
        const written = await prisma.alert.updateMany({
          where: { id: alert.id, acknowledged: false, metadata: { equals: alert.metadata as Prisma.InputJsonValue } },
          data: { metadata: metadata as Prisma.InputJsonValue },
        });
        if (written.count > 0) {
          await publishFamilyEvent(who.familyId, {
            type: "alert",
            payload: { ...alert, metadata },
            ts: now.toISOString(),
          }).catch(() => undefined);
          break;
        }
        alert = await prisma.alert.findFirst({ where: { ...open, id: alert.id } });
      }
    }
  } catch {
    console.error("[sos] location refresh failed");
  }
}
