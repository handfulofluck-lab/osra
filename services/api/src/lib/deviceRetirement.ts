import type { FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { markDeviceRevoked } from "./deviceRevocation.js";
import { effectiveDeviceStatus } from "./deviceStatus.js";

export interface RetirementCandidate {
  id: string;
  childId: string;
  platform: string;
  model: string;
  status: string;
  lastSeen: Date | string | null;
  pairedAt: Date | string | null;
  protectionRemovedAt: Date | string | null;
  deviceFingerprint: string | null;
  pushToken: string | null;
}

export interface NewlyPairedDevice {
  id: string;
  childId: string;
  platform: string;
  model: string;
  pairedAt: Date | string | null;
  deviceFingerprint: string | null;
  pushToken: string | null;
}

/**
 * Pure selector for #1409: decides which prior paired rows belonging to the SAME child are
 * superseded when a newly approved device proves itself (`middleware/pairedAt.ts`).
 *
 * Rules (all strictly confined to `sibling.childId === current.childId` and `sibling.pairedAt != null`):
 *  1. Exact hardware installation fingerprint match (`deviceFingerprint`): unconditionally retires the
 *     old enrollment of that exact physical phone, while leaving any second physical handset of the
 *     same model untouched because its fingerprint differs.
 *  2. Exact non-null `pushToken` match: same installation re-enrolled for the same child.
 *  3. Legacy pre-fingerprint upgrade match (`sibling.deviceFingerprint == null`): same `(platform, model)`
 *     AND the old row is already provably inactive (`protectionRemovedAt != null` or projected `offline`).
 *     A live, fresh-lastSeen legacy sibling is deliberately kept so two real identical devices on older
 *     builds are never collapsed.
 */
export function selectSupersededDevices(
  current: NewlyPairedDevice,
  siblings: RetirementCandidate[],
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
): RetirementCandidate[] {
  if (!current.pairedAt) return [];
  return siblings.filter((s) => {
    if (s.id === current.id) return false;
    if (s.childId !== current.childId) return false;
    if (!s.pairedAt) return false;

    if (current.deviceFingerprint && s.deviceFingerprint === current.deviceFingerprint) {
      return true;
    }
    if (current.pushToken && s.pushToken === current.pushToken) {
      return true;
    }
    if (
      s.deviceFingerprint == null &&
      s.platform === current.platform &&
      s.model === current.model &&
      (s.protectionRemovedAt != null || effectiveDeviceStatus(s, now, env) === "offline")
    ) {
      return true;
    }
    return false;
  });
}

/**
 * Retire superseded device rows for a newly proven pairing (#1409).
 *
 * Called ONLY from `markDevicePaired` when `pairedAt` transitions `null -> now` (after parent Allow
 * AND the new device's first accepted authenticated request). Deleting the superseded `Device` row
 * preserves child alerts (`Alert.deviceId` is `ON DELETE SET NULL`), social events, activity events,
 * and usage rollups, while immediately revoking the old device's long-lived JWT via `markDeviceRevoked`.
 */
export async function retireSupersededDevices(
  newDeviceId: string,
  now: Date = new Date(),
  log?: FastifyRequest["log"],
): Promise<string[]> {
  const current = await prisma.device.findUnique({
    where: { id: newDeviceId },
    select: {
      id: true,
      childId: true,
      platform: true,
      model: true,
      pairedAt: true,
      deviceFingerprint: true,
      pushToken: true,
    },
  });
  if (!current || !current.pairedAt) return [];

  const siblings = await prisma.device.findMany({
    where: {
      childId: current.childId,
      id: { not: current.id },
      pairedAt: { not: null },
    },
    select: {
      id: true,
      childId: true,
      platform: true,
      model: true,
      status: true,
      lastSeen: true,
      pairedAt: true,
      protectionRemovedAt: true,
      deviceFingerprint: true,
      pushToken: true,
    },
  });
  if (!Array.isArray(siblings) || siblings.length === 0) return [];

  const superseded = selectSupersededDevices(current, siblings, now);
  const retiredIds: string[] = [];
  const nowIso = now.toISOString();

  for (const old of superseded) {
    try {
      await prisma.device.delete({ where: { id: old.id } });
      await markDeviceRevoked(old.id, nowIso);
      await publishJson(`device:${old.id}:commands`, {
        type: "device_revoked",
        deviceId: old.id,
        ts: nowIso,
      }).catch(() => undefined);
      retiredIds.push(old.id);
    } catch (err) {
      log?.warn({ err, newDeviceId, supersededDeviceId: old.id }, "failed to retire superseded device");
    }
  }
  return retiredIds;
}
