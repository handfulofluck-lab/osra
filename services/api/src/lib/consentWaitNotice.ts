import type { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { raiseAlertOnce } from "./alerts.js";
import { getEmailSender, type EmailResult } from "./email/index.js";
import { consentWaitEmail, dayWithZone, normalizeEmailLocale } from "./email/templates.js";
import { CONSENT_WAIT_NOTICE, consentWaitNoticesAbout } from "./usageModel.js";

/**
 * #1372: before a US child under 13 is deleted for missing consent, the parents are told (`lib/unconfirmedChild.ts` says when).
 *
 * - Like the other messages that need a parent to act, it goes two ways: one alert in the app with a push for the family,
 *   and an email. Only the email tells us that it was taken for one certain parent, so only the email counts.
 * - The email goes to every parent who can consent: the family's owner, as `requireOwner` on the consent routes.
 * - `DigestSend` remembers it per child, date and parent, and only after the email provider took it. So a repeat sends
 *   nothing, a failed email is tried again every hour, and a new date after a restore gets a new message.
 * - A short claim in Redis keeps two servers from sending at once. Without Redis nothing goes out and nobody is deleted.
 *   A server that stops between sending and remembering sends twice: better than a child deleted without a word.
 */
const CLAIM_SECONDS = 10 * 60;
/** The parents who can consent. */
const CAN_CONSENT = { role: "owner" } satisfies Prisma.ParentWhereInput;

const noticeKey = (childId: string, dueAt: Date, parentId: string) => `${childId}:${dueAt.toISOString()}:${parentId}`;

interface Deletion { childName: string; dueAt: Date; deletedOn: Date; timeZone: string }

/** The code goes into the job's log line. It names no person and no address. */
const notSent = (code: string) => Object.assign(new Error("the message before a deletion was not sent"), { code });

/** True when a message went out now. `read` answers null when nobody has to be told. */
export async function tellBeforeDeletion(
  { childId, familyId, now }: { childId: string; familyId: string; now: Date }, read: () => Promise<Deletion | null>,
): Promise<boolean> {
  if ((await getRedis().set(`consent-wait:notice:${childId}`, "sending", "EX", CLAIM_SECONDS, "NX")) !== "OK") return false;
  const deletion = await read();
  if (!deletion) return false;
  const { childName, dueAt, deletedOn, timeZone } = deletion;
  const [owners, rows] = await Promise.all([
    prisma.parent.findMany({ where: { familyId, ...CAN_CONSENT }, select: { id: true, email: true, language: true } }),
    prisma.digestSend.findMany({ where: { familyId, ...consentWaitNoticesAbout(childId) }, select: { period: true } }),
  ]);
  if (owners.length === 0) throw notSent("NO_OWNER");
  const told = new Set(rows.map((row) => row.period));
  const waiting = owners.filter((owner) => !told.has(noticeKey(childId, dueAt, owner.id)));
  if (waiting.length === 0) return false;

  const child = childName.trim() || "Your child";
  await raiseAlertOnce({
    childId, familyId, severity: "warning", category: CONSENT_WAIT_NOTICE,
    title: "Consent is still missing",
    body: `${child} was added to OSRA, but the family owner's consent is still missing. Without it, OSRA deletes ${child}'s name and date of birth, and everything set up for ${child}, on ${dayWithZone("en", deletedOn, timeZone)}. To keep ${child} in OSRA, the family owner can complete the consent in the OSRA app before that day. Otherwise nobody needs to do anything. ${child} can be added again later.`,
    bodyKey: "alertBodyConsentWait",
    params: { child, deletedOn: deletedOn.toISOString(), timeZone },
    dedupeKey: `${CONSENT_WAIT_NOTICE}:${childId}:${dueAt.toISOString()}`,
  });

  let failed: string | null = null;
  for (const owner of waiting) {
    const period = noticeKey(childId, dueAt, owner.id);
    const message = {
      ...consentWaitEmail(owner.email, { childName, deletedOn, timeZone }, normalizeEmailLocale(owner.language)),
      idempotencyKey: `${CONSENT_WAIT_NOTICE}:${period}`,
    };
    const answer: EmailResult = await getEmailSender().send(message).catch(() => ({ ok: false, reason: "threw", retryable: true }));
    if (answer.ok && answer.delivered !== false) await prisma.digestSend.create({ data: { familyId, kind: CONSENT_WAIT_NOTICE, period, sentAt: now } });
    else failed = answer.ok ? "EMAIL_NOT_SET_UP" : answer.retryable ? "EMAIL_NOT_SENT" : "EMAIL_REFUSED";
  }
  if (failed) throw notSent(failed);
  return true;
}

/** Whether everybody who can consent now was told about this date, at `toldBy` or before. */
export async function everyOwnerToldInTime(
  tx: Pick<Prisma.TransactionClient, "parent" | "digestSend">,
  { childId, familyId, dueAt, toldBy }: { childId: string; familyId: string; dueAt: Date; toldBy: Date },
): Promise<boolean> {
  const owners = await tx.parent.findMany({ where: { familyId, ...CAN_CONSENT }, select: { id: true } });
  const rows = await tx.digestSend.findMany({
    where: { familyId, ...consentWaitNoticesAbout(childId), sentAt: { lte: toldBy } }, select: { period: true },
  });
  const told = new Set(rows.map((row) => row.period));
  return owners.length > 0 && owners.every((owner) => told.has(noticeKey(childId, dueAt, owner.id)));
}
