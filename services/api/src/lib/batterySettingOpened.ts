import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { getRedis } from "../redis.js";

/**
 * ADR-0098: on a phone where Android greyed the battery setting out, a parent opens it with the parent PIN: Device
 * admin off, battery setting on, Device admin on again. Each use of the PIN sends its own alert of this type.
 */
export const BATTERY_SETTING_OPENED = "battery_setting_opened";

/** From the moment the PIN was accepted, "A permission is missing" leaves Device admin out for this long. */
export const ADMIN_PAUSE_MS = 10 * 60_000;
/** At most one pause per phone in this time. */
export const ADMIN_PAUSE_EVERY_SECONDS = 60 * 60;
/** The PIN opens step 1 for 2 minutes. A phone that has Device admin after that has either not begun or is done. */
export const STEP_ONE_ALLOWED_MS = 2 * 60_000;
/** The phone keeps an alert it could not send for 7 days, so an older time is not believed. */
const OLDEST_OPENING_MS = 7 * 24 * 60 * 60_000;
/** How far back an alert is still marked when Device admin is on again. */
const MARK_LOOKBACK_MS = 30 * 24 * 60 * 60_000;

export const adminPauseKey = (deviceId: string) => `admin_pause:${deviceId}`;
export const adminPauseHourKey = (deviceId: string) => `admin_pause_hour:${deviceId}`;

/** A time span in milliseconds from the phone, which sends its details as text. Null when it is missing or not believable. */
export function openedAgo(raw: unknown): number | null {
  if (typeof raw !== "string" || !/^\d{1,9}$/.test(raw)) return null;
  const agoMs = Number(raw);
  return agoMs <= OLDEST_OPENING_MS ? agoMs : null;
}

/**
 * Starts the pause. It ends 10 minutes after the event, not after its arrival. A phone that doesn't know how long ago
 * that was, a late alert, a second one within the hour and a Redis that can't be reached all mean no pause: the parent
 * is then told about the missing Device admin as usual.
 */
export async function startAdminPause(deviceId: string, agoMs: number | null): Promise<boolean> {
  if (agoMs === null) return false;
  const leftMs = ADMIN_PAUSE_MS - agoMs;
  if (leftMs <= 0) return false;
  try {
    const redis = getRedis();
    const first = await redis.set(adminPauseHourKey(deviceId), "1", "EX", ADMIN_PAUSE_EVERY_SECONDS, "NX");
    if (first !== "OK") return false;
    return (await redis.set(adminPauseKey(deviceId), "1", "PX", leftMs)) === "OK";
  } catch {
    return false;
  }
}

export async function adminPaused(deviceId: string): Promise<boolean> {
  try {
    return (await getRedis().get(adminPauseKey(deviceId))) !== null;
  } catch {
    return false;
  }
}

/** Leaves Device admin out while the pause runs. Every other missing permission is told at once. */
export async function withoutPausedAdmin<T extends string>(deviceId: string, missing: T[]): Promise<T[]> {
  if (!missing.some((grant) => grant === "device_admin")) return missing;
  return (await adminPaused(deviceId)) ? missing.filter((grant) => grant !== "device_admin") : missing;
}

function metadataRecord(raw: unknown): Record<string, unknown> {
  return raw && typeof raw === "object" && !Array.isArray(raw) ? (raw as Record<string, unknown>) : {};
}

/** Adds one detail and leaves the others as they are now, also when somebody changed the alert a moment ago. */
async function addToOpenAlert(id: string, detail: Record<string, unknown>): Promise<number> {
  return prisma.$executeRaw`
    UPDATE "Alert" SET "metadata" = "metadata" || ${JSON.stringify(detail)}::jsonb
    WHERE "id" = ${id} AND "metadata"->>'adminOnAgainAt' IS NULL`;
}

/**
 * The phone's own report about Device admin. Off: noted on the alert, so the next "on" is known to be the end of the
 * steps. On: the alert says so and the pause ends. Right after the PIN Device admin is still on because step 1 hasn't
 * been done, so without an "off" in between, "on" counts only once step 1 can't be opened any more.
 */
export async function noteAdminAfterBatterySetting(input: {
  deviceId: string;
  familyId: string;
  admin: "granted" | "missing";
  now: Date;
}): Promise<number> {
  const { deviceId, familyId, admin, now } = input;
  const rows = await prisma.alert.findMany({
    where: {
      deviceId,
      category: "tamper",
      createdAt: { gte: new Date(now.getTime() - MARK_LOOKBACK_MS) },
      metadata: { path: ["type"], equals: BATTERY_SETTING_OPENED },
    },
    select: { id: true, createdAt: true, metadata: true },
  });
  let ended = 0;
  for (const row of rows ?? []) {
    const metadata = metadataRecord(row.metadata);
    if (metadata.type !== BATTERY_SETTING_OPENED || metadata.adminOnAgainAt) continue;
    if (admin === "missing") {
      if (metadata.adminOff === true) continue;
      await addToOpenAlert(row.id, { adminOff: true });
      continue;
    }
    if (metadata.adminOff !== true && now.getTime() - row.createdAt.getTime() <= STEP_ONE_ALLOWED_MS) continue;
    if ((await addToOpenAlert(row.id, { adminOnAgainAt: now.toISOString() })) === 0) continue;
    ended += 1;
    const updated = await prisma.alert.findUnique({ where: { id: row.id } });
    if (updated) {
      await publishFamilyEvent(familyId, { type: "alert", payload: updated, ts: now.toISOString() }).catch(() => {});
    }
  }
  if (ended > 0) await getRedis().del(adminPauseKey(deviceId)).catch(() => 0);
  return ended;
}
