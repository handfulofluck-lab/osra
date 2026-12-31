import type { FastifyBaseLogger } from "fastify";
import { prisma } from "../db.js";
import { eraseFamilyData, type FamilyDeletionResult } from "./accountDeletion.js";
import { getEmailSender, type EmailMessage } from "./email/index.js";
import { accountDeletedEmail, familyDeletedEmail, type Locale } from "./email/templates.js";
import { parentEmailLocale } from "./mfaResetNotices.js";

/**
 * #2401: when the owner deletes the family, everybody whose account goes with it gets one email. The app's route and
 * the web page both delete through here.
 *
 * The addresses are read before the deletion, because afterwards there is nobody to ask, and are used only once the
 * rows are really gone. They live in memory only: an email that fails is logged without its address and not repeated.
 */

/** Where a parent writes to us: the address in the privacy policy and on the website. */
export const SUPPORT_EMAIL = "support@osratech.com";

type Log = Pick<FastifyBaseLogger, "error">;
type Recipient = { id: string; email: string; locale: Locale };

export interface FamilyDeletedBy {
  id: string;
  familyId: string;
  /** Where the owner did it. The owner's email says so. */
  from: "app" | "web";
  /** The language of the owner's email. */
  locale: Locale;
}

async function readRecipients(owner: FamilyDeletedBy): Promise<{ parents: Recipient[]; timeZone: string | null | undefined }> {
  const [family, rows] = await Promise.all([
    prisma.family.findUnique({ where: { id: owner.familyId }, select: { timezone: true } }).catch(() => null),
    prisma.parent.findMany({ where: { familyId: owner.familyId }, select: { id: true, email: true } }),
  ]);
  const parents = await Promise.all(
    rows.map(async (row) => ({ ...row, locale: row.id === owner.id ? owner.locale : await parentEmailLocale(row.id) })),
  );
  return { parents, timeZone: family?.timezone };
}

/** Delete the family, then tell its parents. Fails exactly when `eraseFamilyData` does, and never waits for an email. */
export async function eraseFamilyAndTell(owner: FamilyDeletedBy, log: Log): Promise<FamilyDeletionResult> {
  // Without the addresses the deletion still goes ahead: it is what the owner asked for.
  const told = await readRecipients(owner).catch((err: unknown) => {
    log.error({ err }, "[family-deleted] recipients not read; nobody gets an email");
    return null;
  });
  return eraseFamilyData(owner.familyId, () => {
    if (!told) return;
    const at = { deletedAt: new Date(), timeZone: told.timeZone };
    for (const parent of told.parents) {
      track(send(() => parent.id === owner.id
        ? accountDeletedEmail(parent.email, { ...at, family: true, from: owner.from, supportEmail: SUPPORT_EMAIL }, parent.locale)
        : familyDeletedEmail(parent.email, at, parent.locale), log));
    }
  });
}

async function send(message: () => EmailMessage, log: Log): Promise<void> {
  try {
    const result = await getEmailSender().send(message());
    if (!result.ok) log.error("[family-deleted] email failed");
  } catch {
    // Not the error itself: a provider's message can hold the address.
    log.error("[family-deleted] email failed");
  }
}

const inFlight = new Set<Promise<void>>();

function track(work: Promise<void>): void {
  inFlight.add(work);
  void work.finally(() => inFlight.delete(work));
}

/** For tests: wait for the emails a deletion started. */
export async function settleFamilyDeletedMails(): Promise<void> {
  await Promise.allSettled([...inFlight]);
}
