import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { ageBounds } from "./childAge.js";
import { familyZone, isUsUnder13, US_CONSENT_AGE, type MarketSignals } from "./marketGate.js";
import { CHILD_SCOPED_DELETE_ORDER } from "./usageModel.js";

/**
 * #1372: a US child under 13 who was just added is deleted when the parent's consent does not come within 30 days
 * (legal pack v3, Privacy Policy 13).
 *
 * - Off by default (`US_CONSENT_DELETION_ENABLED=1`), and refused in production by
 *   `scripts/check-production-taskdef.mjs` until the consent step (#1477) is live. While it is off no date is stored
 *   and nothing is deleted, so switching it on never deletes a child whose parent was not told.
 * - `Child.consentDueAt` is the whole state: set when the child is added, empty when no consent is awaited. The tick
 *   box stored with every new child is not this consent (ruling D2). #1477 empties the date in the transaction that
 *   stores its verified consent, after locking the child's row.
 * - A child who becomes a US child under 13 later never gets a date: that child may already have used OSRA, and the
 *   text keeps that information for the normal periods.
 */
export const CONSENT_WAIT_DAYS = 30;

export function usConsentDeletionEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.US_CONSENT_DELETION_ENABLED === "1";
}

/** The date to store on a child being added now, or null when none applies. */
export function consentDueAt(birthDate: Date, family: MarketSignals, now: Date = new Date()): Date | null {
  if (!usConsentDeletionEnabled() || !isUsUnder13(birthDate, family, now)) return null;
  return new Date(now.getTime() + CONSENT_WAIT_DAYS * 86_400_000);
}

/** Ids of the children whose time is over, the longest overdue first. */
export async function overdueChildren(now: Date, limit: number): Promise<Array<{ id: string; familyId: string }>> {
  return prisma.child.findMany({
    where: { consentDueAt: { lte: now } },
    select: { id: true, familyId: true },
    orderBy: { consentDueAt: "asc" },
    take: limit,
  });
}

/** `kept`: consent is no longer awaited and the date is emptied. `waiting`: nothing changed, a later run decides. */
export type OverdueOutcome = "deleted" | "kept" | "waiting";

/**
 * Decide one overdue child. Everything is read again under the locks, because deleting cannot be undone:
 * the family's row holds back a time zone change, the child's row a consent, an edit, a new device or a second server.
 */
export async function settleOverdueChild(
  { id: childId, familyId }: { id: string; familyId: string },
  now: Date = new Date(),
): Promise<OverdueOutcome> {
  return prisma.$transaction(async (tx) => {
    // Family before child, as a time zone change does.
    await tx.$queryRaw`SELECT "id" FROM "Family" WHERE "id" = ${familyId} FOR SHARE`;
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
    const child = await tx.child.findUnique({
      where: { id: childId },
      select: {
        birthDate: true,
        consentDueAt: true,
        family: { select: { region: true, timezone: true, timezoneSource: true } },
        _count: { select: { devices: true, pairingDecisions: true } },
      },
    });
    if (!child?.consentDueAt || child.consentDueAt > now) return "waiting";
    // A child who had a phone is not "just added". The release gate prevents it in production.
    const hadPhone = child._count.devices > 0 || child._count.pairingDecisions > 0;
    if (hadPhone || !isUsUnder13(child.birthDate, child.family, now)) {
      await tx.child.update({ where: { id: childId }, data: { consentDueAt: null } });
      return "kept";
    }
    // Without a time zone the 13th birthday starts at different moments. If it has started anywhere, wait it out.
    const age = ageBounds(child.birthDate, familyZone(child.family), now);
    if (!age || age.oldest >= US_CONSENT_AGE) return "waiting";
    await deleteChildWithoutDevices(tx, childId);
    return "deleted";
  });
}

/**
 * The tables of `eraseChildData`, from the same list, inside the caller's transaction. The two device-scoped tables
 * have no rows for a child without devices, and there is no phone or cached usage to clean up.
 */
async function deleteChildWithoutDevices(tx: Prisma.TransactionClient, childId: string): Promise<void> {
  type DeleteMany = { deleteMany: (args: { where: { childId: string } }) => Promise<unknown> };
  for (const table of CHILD_SCOPED_DELETE_ORDER) {
    if (table === "deviceCommand" || table === "deviceApp" || table === "child") continue;
    await (tx[table] as unknown as DeleteMany).deleteMany({ where: { childId } });
  }
  await tx.child.delete({ where: { id: childId } });
}
