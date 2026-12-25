import type { Prisma, UsChildConsent } from "@prisma/client";
import { prisma } from "../db.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import { ageGroup } from "./childAge.js";
import { checkActiveConsent } from "./consent.js";
import { enqueueDeviceCommand, expireCommandsBeforeNewStart } from "./deviceCommands.js";
import { getEmailSender, type EmailMessage } from "./email/index.js";
import { usConsentNoticeEmail } from "./email/usConsentEmails.js";
import {
  familyZone, hasUsConsent, isUsUnder13, releaseGatesEnforced, STORED_CONSENT_SELECT, US_CONSENT_METHOD, usConsentStepOn, usConsentText,
} from "./marketGate.js";
import { publishChildRules } from "./ruleSync.js";
import { decryptSecret } from "./secretVault.js";
import { usConsentTextHash, type UsConsentText } from "./usConsentText.js";

/**
 * #1477: how the parent of a US child under 13 consents (16 C.F.R. §312.5(b)(2)(ii)).
 *
 * 1. The family's owner opens the notice for this child, and we email it to them.
 * 2. They agree to exactly that text. This counts only once our email provider took the notice.
 * 3. The store charges them real money after that. `jobs/usChildCharges.ts` reads what was charged and emails it.
 * 4. Then the consent is complete: [completeUsConsents] stores a `ConsentRecord` with a method no app can send, and the
 *    age gate (`marketGate.ts`) opens for this child.
 *
 * One charge covers every child of the family, but each child needs their own notice and agreement (Karim, 24 December
 * 2026). Withdrawing closes the child at once, and only a new notice and agreement open it again.
 */
const CHILD_SELECT = {
  birthDate: true,
  familyId: true,
  family: { select: { region: true, timezone: true, timezoneSource: true } },
  consents: { where: { method: US_CONSENT_METHOD, revokedAt: null }, select: STORED_CONSENT_SELECT },
} as const;

/**
 * - `not_started`, `opened`: the parent has not agreed yet.
 * - `waiting_for_payment`: agreed, and no plan is on.
 * - `waiting_for_next_payment`: a plan is on, but what was paid for it doesn't count (before the notice, a trial). The
 *   store does not sell it twice, so the next renewal does it.
 * - `confirming`: paid; we are reading the charge or sending the email about it.
 */
export type UsConsentState = "not_started" | "opened" | "waiting_for_payment" | "waiting_for_next_payment" | "confirming" | "complete";

export interface UsConsentStatus {
  /** This child is closed until the parent consents. */
  required: boolean;
  /** The parent can consent now. False while the step is off. */
  available: boolean;
  state: UsConsentState | null;
  nextPaymentAt?: string;
}

const currentRow = (db: Pick<Prisma.TransactionClient, "usChildConsent">, childId: string) =>
  db.usChildConsent.findFirst({ where: { childId, withdrawnAt: null }, orderBy: { openedAt: "desc" } });

export async function usConsentStatus(childId: string, now: Date = new Date()): Promise<UsConsentStatus> {
  const child = await prisma.child.findUnique({ where: { id: childId }, select: CHILD_SELECT });
  const on = usConsentStepOn();
  if (!child || !(on || releaseGatesEnforced()) || !isUsUnder13(child.birthDate, child.family, now)) {
    return { required: false, available: false, state: null };
  }
  if (!on) return { required: true, available: false, state: null };
  if (hasUsConsent(child.consents, now)) return { required: false, available: false, state: "complete" };
  const row = await currentRow(prisma, childId);
  const open = { required: true, available: true };
  if (!row) return { ...open, state: "not_started" };
  if (!row.agreedAt) return { ...open, state: "opened" };
  return { ...open, ...(await paymentState(child.familyId)) };
}

async function paymentState(familyId: string): Promise<Pick<UsConsentStatus, "state" | "nextPaymentAt">> {
  const plans = await prisma.familyPurchase.findMany({
    where: { familyId, status: { in: ["active", "grace"] } },
    orderBy: { expiresAt: "asc" },
  });
  if (plans.length === 0) return { state: "waiting_for_payment" };
  const charges = await prisma.familyCharge.findMany({ where: { familyId, verdict: { in: ["before_notice", "free", "test", "refunded", "not_needed"] } } });
  const settled = (plan: (typeof plans)[number]) =>
    plan.source === "grant" || charges.some((c) => c.source === plan.source && c.periodRefHash === plan.periodRefHash);
  if (!plans.every(settled)) return { state: "confirming" };
  const next = plans.find((plan) => plan.source !== "grant" && plan.autoRenews)?.expiresAt;
  return { state: "waiting_for_next_payment", ...(next ? { nextPaymentAt: next.toISOString() } : {}) };
}

export type OpenedNotice = { notice: UsConsentText["notice"]; noticeHash: string };
type Refusal = "consent_step_unavailable" | "notice_changed" | "notice_email_failed";

/** The current row for this text, under the child's lock, so two taps never make two. Null when no consent is needed. */
async function openRow(childId: string, parentId: string, text: UsConsentText, now: Date): Promise<UsChildConsent | null> {
  const noticeHash = usConsentTextHash(text);
  return prisma.$transaction(async (tx) => {
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
    const child = await tx.child.findUnique({ where: { id: childId }, select: CHILD_SELECT });
    if (!child || !isUsUnder13(child.birthDate, child.family, now) || hasUsConsent(child.consents, now)) return null;
    const row = await currentRow(tx, childId);
    // The same person and text go on where they were. An agreement to an earlier text is not one to this text.
    if (row?.noticeHash === noticeHash && row.parentId === parentId) return row;
    await withdrawUsConsent(tx, childId, now);
    return tx.usChildConsent.create({ data: { childId, parentId, noticeVersion: text.version, noticeHash, openedAt: now } });
  });
}

/** The parent opens the notice: remembered, emailed once, and answered with the text to show. */
export async function openUsConsentNotice(
  input: { childId: string; parentId: string; email: string }, now: Date = new Date(),
): Promise<{ ok: true } & OpenedNotice | { ok: false; error: Refusal }> {
  const text = usConsentText();
  const row = text && (await openRow(input.childId, input.parentId, text, now));
  if (!text || !row) return { ok: false, error: "consent_step_unavailable" };
  // If the email fails here the parent can still read; agreeing sends it again and does not go on without it.
  await emailNotice(row, text, input.email);
  return { ok: true, notice: text.notice, noticeHash: row.noticeHash };
}

/** Whether a provider took the message. The console sender only prints, which is enough where the gates don't apply. */
export async function emailAccepted(message: EmailMessage): Promise<{ id: string | null } | null> {
  const sent = await getEmailSender().send(message).catch(() => null);
  if (!sent?.ok || (sent.delivered === false && releaseGatesEnforced())) return null;
  return { id: sent.id ?? null };
}

async function emailNotice(row: UsChildConsent, text: UsConsentText, email: string): Promise<boolean> {
  if (row.noticeEmailedAt) return true;
  const sent = await emailAccepted({ ...usConsentNoticeEmail(email, text), idempotencyKey: `us-consent-notice-${row.id}` });
  if (!sent) return false;
  await prisma.usChildConsent.update({ where: { id: row.id }, data: { noticeEmailedAt: new Date(), noticeMessageId: sent.id } });
  return true;
}

/** The parent agrees to the text they were shown. */
export async function agreeToUsConsentNotice(
  input: { childId: string; parentId: string; email: string; noticeHash: string },
): Promise<{ ok: true } | { ok: false; error: Refusal }> {
  const { childId, parentId, noticeHash } = input;
  const text = usConsentText();
  if (!text) return { ok: false, error: "consent_step_unavailable" };
  const row = await currentRow(prisma, childId);
  if (!row || row.parentId !== parentId || row.noticeHash !== noticeHash || usConsentTextHash(text) !== noticeHash) {
    return { ok: false, error: "notice_changed" };
  }
  if (!(await emailNotice(row, text, input.email))) return { ok: false, error: "notice_email_failed" };
  // Conditional: a withdrawal that arrived meanwhile stays, and a second tap keeps the first time.
  await prisma.usChildConsent.updateMany({ where: { id: row.id, withdrawnAt: null, agreedAt: null }, data: { agreedAt: new Date() } });
  return { ok: true };
}

/** Part of withdrawing consent, in its transaction and under the child's lock. */
export async function withdrawUsConsent(tx: Prisma.TransactionClient, childId: string, now: Date): Promise<void> {
  await tx.usChildConsent.updateMany({ where: { childId, withdrawnAt: null }, data: { withdrawnAt: now } });
}

/** When this family's owner first agreed for a child who still needs it. Null when no child does. */
export async function firstUsAgreement(familyId: string, now: Date = new Date()): Promise<Date | null> {
  const rows = await prisma.usChildConsent.findMany({
    where: { child: { familyId }, agreedAt: { not: null }, withdrawnAt: null },
    orderBy: { agreedAt: "asc" },
    select: { agreedAt: true, child: { select: CHILD_SELECT } },
  });
  return rows.find(({ child }) => isUsUnder13(child.birthDate, child.family, now))?.agreedAt ?? null;
}

/**
 * Complete every agreement that a charge covers: real money, taken after the notice, the parent told by email, not
 * refunded, and the plan it paid for still on. Without `familyId`, for all families: what an interrupted run left.
 */
export async function completeUsConsents(familyId?: string, limit = 100): Promise<number> {
  if (!usConsentStepOn()) return 0;
  const waiting = await prisma.$queryRaw<Array<{ id: string; childId: string; chargeId: string }>>`
    SELECT DISTINCT ON (u."id") u."id", u."child_id" AS "childId", f."id" AS "chargeId"
    FROM "us_child_consents" u
    JOIN "Child" c ON c."id" = u."child_id"
    JOIN "family_charges" f ON f."family_id" = c."familyId" AND f."verdict" = 'counts' AND f."emailed_at" IS NOT NULL
    JOIN "family_purchases" p ON p."source" = f."source" AND p."store_ref" = f."store_ref" AND p."family_id" = f."family_id"
      AND p."status" IN ('active', 'grace')
    WHERE u."agreed_at" IS NOT NULL AND u."notice_emailed_at" IS NOT NULL
      AND u."withdrawn_at" IS NULL AND u."confirmed_at" IS NULL
      AND (${familyId ?? null}::text IS NULL OR c."familyId" = ${familyId ?? null}::text)
      AND NOT EXISTS (
        SELECT 1 FROM "refunded_purchases" r
        WHERE r."source" = f."source" AND NOT r."reversed" AND r."store_ref" IN (f."store_ref", f."period_ref"))
    ORDER BY u."id", f."charged_at" DESC
    LIMIT ${limit}`;
  let completed = 0;
  for (const { id, childId, chargeId } of waiting) {
    if (await completeOne(id, childId, chargeId)) completed += 1;
  }
  return completed;
}

async function completeOne(id: string, childId: string, chargeId: string): Promise<boolean> {
  // A new start never brings an old Lock or Pause back.
  if (!(await checkActiveConsent(childId)).active) await expireCommandsBeforeNewStart(childId);
  const now = new Date();
  const done = await prisma.$transaction(async (tx) => {
    // The lock the 30-day deletion (#1372) and a withdrawal take too. If the child is gone, nothing is stored.
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${childId} FOR UPDATE`;
    const [child, row] = await Promise.all([
      tx.child.findUnique({ where: { id: childId }, select: CHILD_SELECT }),
      tx.usChildConsent.findUnique({ where: { id } }),
    ]);
    if (!child || !row?.agreedAt || row.withdrawnAt || row.confirmedAt) return null;
    const startsNow = !(await checkActiveConsent(childId, undefined, tx)).active;
    const consent = await tx.consentRecord.create({
      data: {
        childId,
        parentId: row.parentId,
        method: US_CONSENT_METHOD,
        jurisdiction: child.family.region,
        ageGroup: ageGroup(child.birthDate, familyZone(child.family), now),
      },
    });
    await tx.usChildConsent.update({ where: { id }, data: { confirmedAt: now, chargeId, consentRecordId: consent.id } });
    await tx.child.update({
      where: { id: childId },
      data: { consentDueAt: null, protectionEndConfirmedAt: null, protectionEndConfirmedBy: null, ...(startsNow ? { protectionRestartedAt: now } : {}) },
    });
    await tx.ruleSet.updateMany({ where: { childId }, data: { rulesVersion: { increment: 1 } } });
    return child;
  });
  if (!done) return false;
  // Stored. A phone that misses this asks again by itself.
  await publishChildRules(childId, "consent_granted").catch(() => undefined);
  const devices = await prisma.device.findMany({ where: { childId }, select: { id: true } }).catch(() => []);
  for (const device of devices) await enqueueDeviceCommand(device.id, "consent_granted", { childId }).catch(() => undefined);
  await publishFamilyEvent(done.familyId, { type: "consent_granted", payload: { childId }, ts: now.toISOString() }).catch(() => undefined);
  return true;
}

/** For the family's data export: without the hashes and our own bookkeeping, and with the order number readable. */
export async function exportCharges(familyId: string) {
  const charges = await prisma.familyCharge.findMany({ where: { familyId, amount: { not: null } }, orderBy: { chargedAt: "asc" } });
  return charges.map((c) => ({
    store: c.source, product: c.productId, amount: c.amount, currency: c.currency, chargedAt: c.chargedAt,
    orderNumber: decryptSecret(c.orderRefEnc) || null, emailedAt: c.emailedAt,
  }));
}
