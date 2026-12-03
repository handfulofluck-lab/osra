import type { FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { raiseAlertOnce } from "./alerts.js";
import { markDeviceRevoked } from "./deviceRevocation.js";

export interface RetirementCandidate {
  id: string;
  childId: string;
  platform: string;
  model: string;
  pairedAt: Date | string | null;
  deviceFingerprint: string | null;
}

export interface NewlyPairedDevice {
  id: string;
  childId: string;
  platform: string;
  model: string;
  pairedAt: Date | string | null;
  deviceFingerprint: string | null;
}

function toDate(value: Date | string | null | undefined): Date | null {
  if (!value) return null;
  const d = value instanceof Date ? value : new Date(value);
  return Number.isNaN(d.getTime()) ? null : d;
}

/**
 * Total order over paired enrollments: returns true iff `candidate` is strictly older than
 * `current` under `(pairedAt, id)`. Using a deterministic tie-breaker on `id` ensures that two
 * concurrent first-proof acknowledgments at the exact same millisecond always agree on which
 * single enrollment survives and never delete each other.
 */
export function isStrictlyOlderEnrollment(
  candidate: Pick<RetirementCandidate, "id" | "pairedAt">,
  current: Pick<NewlyPairedDevice, "id" | "pairedAt">,
): boolean {
  const candidatePaired = toDate(candidate.pairedAt);
  const currentPaired = toDate(current.pairedAt);
  if (!candidatePaired || !currentPaired) return false;
  const cmp = candidatePaired.getTime() - currentPaired.getTime();
  if (cmp !== 0) return cmp < 0;
  return candidate.id < current.id;
}

/**
 * Pure selector for #1409 / osra-security#114: decides which prior paired rows belonging to the
 * SAME child are superseded when a newly approved device proves itself (`middleware/pairedAt.ts`).
 *
 * Security invariants:
 *  - Requires an **exact** non-null `deviceFingerprint` match within the same `childId`.
 *  - Never retires on `(platform, model)`, `offline`, `protectionRemovedAt`, or claim-supplied
 *    `pushToken`: ambiguous or legacy fingerprint-less rows remain visible with their computed
 *    `offline` status for explicit manual removal by the parent (`#1353`).
 *  - Strictly order-aware via `(pairedAt, id)`: only strictly older matching enrollments are
 *    eligible, so concurrent first-proof acknowledgments always preserve exactly one current row.
 */
export function selectSupersededDevices(
  current: NewlyPairedDevice,
  siblings: RetirementCandidate[],
): RetirementCandidate[] {
  if (!current.pairedAt || !current.deviceFingerprint) return [];
  return siblings.filter((s) => {
    if (s.id === current.id) return false;
    if (s.childId !== current.childId) return false;
    if (!s.pairedAt || !s.deviceFingerprint) return false;
    if (s.deviceFingerprint !== current.deviceFingerprint) return false;
    return isStrictlyOlderEnrollment(s, current);
  });
}

/**
 * Retire superseded device rows for a newly proven pairing (#1409 / osra-security#114).
 *
 * Called ONLY from `markDevicePaired` when `pairedAt` transitions `null -> now` (after parent Allow
 * AND the new device's first accepted authenticated request). Inside one transaction per superseded
 * row, location history (`LocationPing`) is re-pointed to `current.id` before the conditional
 * order-guarded delete so zero location or alert history (`Alert.deviceId` is `ON DELETE SET NULL`)
 * is lost. Every completed retirement revokes the old JWT and emits a parent-visible replacement
 * alert (`device_replaced`). `deviceFingerprint` is never written to alerts or log lines.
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
      child: { select: { familyId: true, displayName: true } },
    },
  });
  const currentPairedAt = toDate(current?.pairedAt);
  if (!current || !currentPairedAt || !current.deviceFingerprint) return [];

  const siblings = await prisma.device.findMany({
    where: {
      childId: current.childId,
      id: { not: current.id },
      pairedAt: { not: null },
      deviceFingerprint: current.deviceFingerprint,
    },
    select: {
      id: true,
      childId: true,
      platform: true,
      model: true,
      pairedAt: true,
      deviceFingerprint: true,
    },
  });
  if (!Array.isArray(siblings) || siblings.length === 0) return [];

  const superseded = selectSupersededDevices(current, siblings);
  const retiredIds: string[] = [];
  const nowIso = now.toISOString();

  for (const old of superseded) {
    try {
      const orderGuard = {
        id: old.id,
        childId: current.childId,
        deviceFingerprint: current.deviceFingerprint,
        OR: [
          { pairedAt: { lt: currentPairedAt } },
          { pairedAt: currentPairedAt, id: { lt: current.id } },
        ],
      };

      const retired = await prisma.$transaction(async (tx) => {
        // Re-verify inside the transaction that `current` itself has not been superseded by a newer
        // concurrent proof before migrating history onto it.
        const stillCurrent = await tx.device.findUnique({
          where: { id: current.id },
          select: { id: true },
        });
        if (!stillCurrent) return false;

        // Preserve child location history (migration 0002 cascades LocationPing on Device delete).
        await tx.locationPing.updateMany({
          where: { deviceId: old.id, childId: current.childId },
          data: { deviceId: current.id },
        });

        const deleted = await tx.device.deleteMany({ where: orderGuard });
        return (deleted?.count ?? 0) > 0;
      });

      if (!retired) continue;

      await markDeviceRevoked(old.id, nowIso);
      await publishJson(`device:${old.id}:commands`, {
        type: "device_revoked",
        deviceId: old.id,
        ts: nowIso,
      }).catch(() => undefined);

      // osra-security#114: retirement is never silent — emit a parent-visible replacement notice.
      const familyId = current.child?.familyId;
      if (familyId) {
        const replacedName = old.model.trim() || "previous device";
        const newName = current.model.trim() || "new device";
        await raiseAlertOnce({
          childId: current.childId,
          familyId,
          deviceId: current.id,
          severity: "warning",
          category: "tamper",
          title: "Device enrollment replaced",
          body: `A newly paired ${newName} replaced the previous ${replacedName} enrollment and revoked its access. If you did not re-pair this phone, check your child's devices.`,
          metadata: {
            type: "device_replaced",
            replacedDeviceId: old.id,
            replacedModel: replacedName,
            newDeviceId: current.id,
            newModel: newName,
          },
          dedupeKey: `device_replaced|${current.id}|${old.id}`,
          childName: current.child?.displayName,
        }).catch((err) => {
          log?.warn({ err, newDeviceId, supersededDeviceId: old.id }, "device_replaced alert failed");
        });
      }

      retiredIds.push(old.id);
    } catch (err) {
      log?.warn({ err, newDeviceId, supersededDeviceId: old.id }, "failed to retire superseded device");
    }
  }
  return retiredIds;
}
