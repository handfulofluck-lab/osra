import type { FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { publishJson } from "../redis.js";
import { storeAlertOnce, type AlertStore } from "./alerts.js";
import { deviceLifecycleLockKey } from "./deviceCommands.js";
import { deviceDisplayName } from "./deviceDisplayName.js";
import { markDeviceRevoked } from "./deviceRevocation.js";

/** Internal rollback sentinel thrown inside `$transaction` when a guarded delete matches 0 rows. */
class RetirementSkippedError extends Error {
  constructor() {
    super("retirement_skipped");
  }
}

export interface RetirementCandidate {
  id: string;
  childId: string;
  platform: string;
  model: string;
  displayName?: string | null;
  pairedAt: Date | string | null;
  deviceFingerprint: string | null;
}

export interface NewlyPairedDevice {
  id: string;
  childId: string;
  platform: string;
  model: string;
  displayName?: string | null;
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
 * AND the new device's first accepted authenticated request). Inside ONE atomic transaction per
 * superseded row:
 *  1. Re-verify `current.id` still exists.
 *  2. Migrate `LocationPing` history onto `current.id`.
 *  3. Expire any un-acked `DeviceCommand` rows (`pending`/`delivered` -> `expired`) so stale locks
 *     never execute on the fresh install, then migrate `DeviceCommand` history onto `current.id`.
 *  4. Execute the conditional order-guarded delete; if 0 rows match, throw `RetirementSkippedError`
 *     so Postgres rolls back every migration and alert write atomically.
 *  5. Persist the parent-visible `device_replaced` `Alert` via `storeAlertOnce(..., tx)` inside the
 *     same transaction so a transient post-commit Redis/push error can never make a replacement silent.
 * Post-commit: revoke the old JWT in Redis (best-effort; logged if Redis hiccups), emit `device_revoked`,
 * and dispatch push/realtime notifications. `deviceFingerprint` is never written to alerts or log lines.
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
      displayName: true,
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
      displayName: true,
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

      const txResult = await prisma.$transaction(async (tx) => {
        // #1647 follow-up (osra-security#139 point 1): acquire the same per-device lifecycle lock
        // held by `enqueueDeviceCommand` so no command can be enqueued on `old.id` mid-retirement.
        if (typeof tx.$executeRaw === "function") {
          await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${deviceLifecycleLockKey(old.id)}))`;
        }
        // #969: unpair/re-pair takes the shared child lock so a retry's roster check cannot pass
        // and then be overtaken by this device leaving the roster.
        if (typeof tx.$queryRaw === "function") {
          await tx.$queryRaw`SELECT id FROM "Child" WHERE id = ${current.childId} FOR UPDATE`;
        }

        // Re-verify inside the transaction that `current` itself has not been superseded by a newer
        // concurrent proof before migrating history onto it.
        const stillCurrent = await tx.device.findUnique({
          where: { id: current.id },
          select: { id: true },
        });
        if (!stillCurrent) return { retired: false as const, dispatch: null };

        // Preserve child location history (migration 0002 cascades LocationPing on Device delete).
        await tx.locationPing.updateMany({
          where: { deviceId: old.id, childId: current.childId },
          data: { deviceId: current.id },
        });

        // #1647 Part 2 (Item D) + follow-up (osra-security#139 point 1): expire any un-acked
        // commands on the retired row with `reason: "not_delivered"` and derive the parent-notice
        // count/types strictly from the rows that actually transitioned to `expired` (never from
        // an unchecked earlier read if a concurrent device ack settled one in between).
        const candidatesRaw =
          typeof tx.deviceCommand.findMany === "function"
            ? await tx.deviceCommand.findMany({
                where: { deviceId: old.id, status: { in: ["pending", "delivered"] } },
                select: { id: true, type: true },
              })
            : [];
        const candidates = Array.isArray(candidatesRaw)
          ? candidatesRaw.filter((c): c is { id: string; type: string } => typeof c?.id === "string" && c.id.length > 0)
          : [];
        const expiredResultPayload = {
          reason: "not_delivered",
          cause: "device_repaired",
          supersededDeviceId: old.id,
        };
        let expiredRows: Array<{ id: string; type: string }> = [];
        if (candidates.length > 0) {
          const candidateIds = candidates.map((c) => c.id);
          const expiredRes = await tx.deviceCommand.updateMany({
            where: {
              deviceId: old.id,
              id: { in: candidateIds },
              status: { in: ["pending", "delivered"] },
            },
            data: {
              status: "expired",
              result: expiredResultPayload,
            },
          });
          const transitionedCount = typeof expiredRes?.count === "number" ? expiredRes.count : 0;
          if (transitionedCount === candidates.length) {
            expiredRows = candidates;
          } else if (transitionedCount > 0) {
            const confirmedRaw = await tx.deviceCommand.findMany({
              where: { deviceId: old.id, id: { in: candidateIds }, status: "expired" },
              select: { id: true, type: true },
            });
            expiredRows = Array.isArray(confirmedRaw) ? confirmedRaw : [];
          }
        }
        const sweepRes = await tx.deviceCommand.updateMany({
          where: { deviceId: old.id, status: { in: ["pending", "delivered"] } },
          data: {
            status: "expired",
            result: expiredResultPayload,
          },
        });
        // #1108: these rows are about to move to the replacement device's history; a PIN hash must not travel.
        await tx.deviceCommand.updateMany({
          where: { deviceId: old.id, type: "reset_pin" },
          data: { payload: {} },
        });
        const sweepCount = typeof sweepRes?.count === "number" ? sweepRes.count : 0;
        const notDeliveredCount = expiredRows.length + sweepCount;
        const notDeliveredTypes = Array.from(new Set(expiredRows.map((c) => c.type).filter(Boolean)));
        await tx.deviceCommand.updateMany({
          where: { deviceId: old.id },
          data: { deviceId: current.id },
        });

        const deleted = await tx.device.deleteMany({ where: orderGuard });
        if ((deleted?.count ?? 0) === 0) {
          // Roll back location/command migrations atomically when another worker won or order failed.
          throw new RetirementSkippedError();
        }

        // osra-security#114: persist the parent-visible replacement alert durably in the SAME
        // transaction as deletion so a post-commit Redis/push hiccup can never make replacement silent.
        let dispatch: (() => Promise<void>) | null = null;
        const familyId = current.child?.familyId;
        if (familyId) {
          const replacedName = deviceDisplayName(old, "previous device");
          const newName = deviceDisplayName(current, "new device");
          const typesNote = notDeliveredTypes.length > 0 ? ` (${notDeliveredTypes.join(", ")})` : "";
          const notDeliveredSuffix =
            notDeliveredCount > 0
              ? ` ${notDeliveredCount} pending command${notDeliveredCount === 1 ? "" : "s"}${typesNote} were not delivered before re-pair.`
              : "";
          const stored = await storeAlertOnce(
            {
              childId: current.childId,
              familyId,
              deviceId: current.id,
              severity: "warning",
              category: "tamper",
              title: "Device enrollment replaced",
              body: `A newly paired ${newName} replaced the previous ${replacedName} enrollment and revoked its access. If you did not re-pair this phone, check your child's devices.${notDeliveredSuffix}`,
              metadata: {
                type: "device_replaced",
                replacedDeviceId: old.id,
                replacedModel: replacedName,
                newDeviceId: current.id,
                newModel: newName,
                ...(notDeliveredCount > 0
                  ? {
                      notDeliveredCommandCount: notDeliveredCount,
                      ...(notDeliveredTypes.length > 0 ? { notDeliveredCommandTypes: notDeliveredTypes } : {}),
                    }
                  : {}),
              },
              dedupeKey: `device_replaced|${current.id}|${old.id}`,
              childName: current.child?.displayName,
            },
            tx as unknown as AlertStore,
          );
          dispatch = stored.dispatch;
        }

        return { retired: true as const, dispatch };
      });

      if (!txResult.retired) continue;

      // Best-effort revocation cache + wakeup + push dispatch after durable commit.
      // Because the superseded Device row is already deleted, any DB-backed check already rejects it;
      // catching Redis errors ensures notification dispatch still runs and never masks retirement.
      await markDeviceRevoked(old.id, nowIso).catch((err) => {
        log?.warn({ err, newDeviceId, supersededDeviceId: old.id }, "device_revoked cache write failed");
      });
      await publishJson(`device:${old.id}:commands`, {
        type: "device_revoked",
        deviceId: old.id,
        ts: nowIso,
      }).catch(() => undefined);
      if (txResult.dispatch) {
        await txResult.dispatch().catch((err) => {
          log?.warn({ err, newDeviceId, supersededDeviceId: old.id }, "device_replaced alert dispatch failed");
        });
      }

      retiredIds.push(old.id);
    } catch (err) {
      if (err instanceof RetirementSkippedError) continue;
      log?.warn({ err, newDeviceId, supersededDeviceId: old.id }, "failed to retire superseded device");
    }
  }
  return retiredIds;
}
