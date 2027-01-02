import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { ageBounds } from "./childAge.js";
import { everyOwnerToldInTime, tellBeforeDeletion } from "./consentWaitNotice.js";
import { familyZone, isUsUnder13, US_CONSENT_AGE, type MarketSignals } from "./marketGate.js";
import { CHILD_SCOPED_DELETE_ORDER, consentWaitNoticesAbout } from "./usageModel.js";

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
 * - Nobody is deleted before every parent who can consent was told and then had `CONSENT_NOTICE_DAYS`
 *   (`lib/consentWaitNotice.ts`). A message that can't be sent holds the deletion back.
 */
export const CONSENT_WAIT_DAYS = 30;

/**
 * How many days before the deletion the parent is told, and has at least from a late message on.
 * QUESTION FOR THE LEGAL THREAD: 7 is a proposal. The published text names the 30 days, but no message and no number for it.
 */
export const CONSENT_NOTICE_DAYS = 7;
const NOTICE_MS = CONSENT_NOTICE_DAYS * 86_400_000;

export function usConsentDeletionEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.US_CONSENT_DELETION_ENABLED === "1";
}

/** The date to store on a child being added now, or null when none applies. */
export function consentDueAt(birthDate: Date, family: MarketSignals, now: Date = new Date()): Date | null {
  if (!usConsentDeletionEnabled() || !isUsUnder13(birthDate, family, now)) return null;
  return new Date(now.getTime() + CONSENT_WAIT_DAYS * 86_400_000);
}

const PAGE = 200;

export interface WaitingChild { id: string; familyId: string; consentDueAt: Date | null }

/** Every child whose parents have to be told by now, or whose time is over. Page by page, so that no child holds up the others. */
export async function* waitingChildren(now: Date): AsyncGenerator<WaitingChild> {
  for (let after = ""; ;) {
    const page = await prisma.child.findMany({
      where: { id: { gt: after }, consentDueAt: { lte: new Date(now.getTime() + NOTICE_MS) } },
      select: { id: true, familyId: true, consentDueAt: true },
      orderBy: { id: "asc" },
      take: PAGE,
    });
    yield* page;
    if (page.length < PAGE) return;
    after = page.at(-1)!.id;
  }
}

const CHILD_SELECT = {
  displayName: true,
  birthDate: true,
  consentDueAt: true,
  family: { select: { region: true, timezone: true, timezoneSource: true } },
  _count: { select: { devices: true, pairingDecisions: true } },
} as const;

/** Whether the rule covers this child at `at`. `unsure`: the 13th birthday has started somewhere, or there is no date of birth. */
function covered(child: Prisma.ChildGetPayload<{ select: typeof CHILD_SELECT }>, at: Date): "yes" | "no" | "unsure" {
  // A child who had a phone is not "just added". The release gate prevents it in production.
  const hadPhone = child._count.devices > 0 || child._count.pairingDecisions > 0;
  if (hadPhone || !isUsUnder13(child.birthDate, child.family, at)) return "no";
  // Without a time zone the 13th birthday starts at different moments. If it has started anywhere, wait it out.
  const age = ageBounds(child.birthDate, familyZone(child.family), at);
  return !age || age.oldest >= US_CONSENT_AGE ? "unsure" : "yes";
}

/**
 * Tell the parents of one child, once, `CONSENT_NOTICE_DAYS` before the deletion. Throws when a message did not go out.
 * The day in it is never earlier than that many days from now, also after a failed try, and nothing is deleted before it.
 */
export async function announceDeletion({ id: childId, familyId }: WaitingChild, now: Date = new Date()): Promise<boolean> {
  return tellBeforeDeletion({ childId, familyId, now }, async () => {
    // Read again here: a parent may have consented since the list was made.
    const child = await prisma.child.findUnique({ where: { id: childId }, select: CHILD_SELECT });
    const earliest = now.getTime() + NOTICE_MS;
    if (!child?.consentDueAt || child.consentDueAt.getTime() > earliest) return null;
    const deletedOn = new Date(Math.max(child.consentDueAt.getTime(), earliest));
    // A child who is 13 by then is not deleted, so nobody is told that.
    if (covered(child, deletedOn) !== "yes") return null;
    return { childName: child.displayName, dueAt: child.consentDueAt, deletedOn, timeZone: child.family.timezone };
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
    const child = await tx.child.findUnique({ where: { id: childId }, select: CHILD_SELECT });
    if (!child?.consentDueAt || child.consentDueAt > now) return "waiting";
    const rule = covered(child, now);
    if (rule === "no") {
      await tx.child.update({ where: { id: childId }, data: { consentDueAt: null } });
      return "kept";
    }
    if (rule === "unsure") return "waiting";
    const toldBy = new Date(now.getTime() - NOTICE_MS);
    if (!(await everyOwnerToldInTime(tx, { childId, familyId, dueAt: child.consentDueAt, toldBy }))) return "waiting";
    await tx.digestSend.deleteMany({ where: { familyId, ...consentWaitNoticesAbout(childId) } });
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
