import type { Prisma } from "@prisma/client";

/** What the locked Device row says right now. */
export interface LockedDevice {
  setupCompletedAt: Date | null;
  capabilities: unknown;
  capabilitiesReportedAt: Date | null;
  /** #1419: a PIN-authorised removal excuses the missing Device Admin grant (and the setup notice). */
  protectionRemovedAt: Date | null;
  pairedAt: Date | null;
}

/** Whose device a writer believes it is about to change, as read before its transaction began. */
export interface DeviceOwner {
  deviceId: string;
  childId: string;
  familyId: string;
}

/**
 * Take the row locks of a transaction that changes a Device and stores an alert for it: Family, Child, Device,
 * always in that order. Every other writer that needs a child and its devices starts at the child as well
 * (erasure, unpair, commands, rule changes), so two of them queue instead of waiting for each other in a circle.
 *
 * Family and Child are held with KEY SHARE, the lock the alert's own foreign keys take: ordinary updates of those
 * rows go on, a delete waits. The Device is held with NO KEY UPDATE, so other rows may still refer to it.
 *
 * The rows are matched against the expected owner under the lock. Null means that the family, the child or the
 * device is gone or no longer belongs together: the caller writes nothing and sends nothing.
 *
 * Call this first in the transaction, before any write. Three statements, because one statement that locks
 * joined rows does not promise the order.
 */
export async function lockDeviceWithOwner(tx: Prisma.TransactionClient, owner: DeviceOwner): Promise<LockedDevice | null> {
  const { deviceId, childId, familyId } = owner;
  const family = await tx.$queryRaw<unknown[]>`SELECT "id" FROM "Family" WHERE "id" = ${familyId} FOR KEY SHARE`;
  if (!family?.[0]) return null;
  const child = await tx.$queryRaw<unknown[]>`
    SELECT "id" FROM "Child" WHERE "id" = ${childId} AND "familyId" = ${familyId} FOR KEY SHARE`;
  if (!child?.[0]) return null;
  const device = await tx.$queryRaw<LockedDevice[]>`
    SELECT "setupCompletedAt", "capabilities", "capabilitiesReportedAt", "protectionRemovedAt", "pairedAt"
    FROM "Device" WHERE "id" = ${deviceId} AND "childId" = ${childId} FOR NO KEY UPDATE`;
  return device?.[0] ?? null;
}
