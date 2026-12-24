import { prisma } from "../db.js";
import { applyGoogleRefund, forgetUnansweredRefund, nextRefundTry } from "../lib/billing/googleRefund.js";
import { PlayUnavailable, PurchaseRejected, type PlayClient, type VerifiedPurchase } from "../lib/billing/google.js";
import { storeFailureReason, type BillingLog } from "../lib/billing/apply.js";
import { AnswerOvertaken, openStoreRef, rememberUnboundRefund } from "../lib/entitlement.js";

/**
 * osra-security#230: Google refunds that wait because Play could not say which order is current.
 *
 * [retryUnansweredRefunds] asks Play again and is part of the hourly re-check, behind the same switch and the same
 * hourly number. [reportUnansweredRefunds] is not behind it: a refund must never wait a day without anyone knowing.
 */
const ALARM_AFTER_MS = 24 * 3_600_000;
const MAX_FAILURES_IN_A_ROW = 3;

/** One line with a count while any refund has waited a day since the first try. Nothing about the purchase. */
export async function reportUnansweredRefunds(now: Date, log: BillingLog): Promise<void> {
  const count = await prisma.unansweredRefund.count({ where: { firstTriedAt: { lte: new Date(now.getTime() - ALARM_AFTER_MS) } } });
  if (count > 0) log("billing.refund_unanswered", { count });
}

export async function retryUnansweredRefunds(play: PlayClient, clock: () => Date, log: BillingLog, limit: number): Promise<{ asked: number; playDown: boolean }> {
  const due = await prisma.unansweredRefund.findMany({ where: { nextTryAt: { lte: clock() } }, orderBy: { nextTryAt: "asc" }, take: limit });
  let asked = 0;
  let failures = 0;
  for (const row of due) {
    if (failures >= MAX_FAILURES_IN_A_ROW) break;
    const { source, storeRefHash, periodRefHash, nextTryAt } = row;
    const askedAt = clock();
    // Claimed before asking, so two servers never ask about the same refund.
    const claim = await prisma.unansweredRefund.updateMany({
      where: { source, storeRefHash, periodRefHash, nextTryAt },
      data: { tries: { increment: 1 }, nextTryAt: nextRefundTry(row.firstTriedAt, askedAt) },
    });
    if (claim.count !== 1) continue;
    const orderHash = periodRefHash || null;
    try {
      const purchase = await prisma.familyPurchase.findUnique({ where: { source_storeRefHash: { source, storeRefHash } } });
      // Without a family there is no reference left to ask with. A refund that named no order holds the whole purchase.
      if (!purchase && (await rememberUnboundRefund("google_play", storeRefHash, orderHash ?? storeRefHash, row.refundedAt))) {
        await forgetUnansweredRefund(storeRefHash, orderHash);
        continue;
      }
      const storeRef = purchase && openStoreRef(purchase);
      if (!storeRef) {
        log("billing.refund.unresolved", { reason: "reference_unreadable" });
        continue;
      }
      asked++;
      const answer = await playAnswer(play, storeRef);
      failures = 0;
      const outcome = await applyGoogleRefund(
        { storeRef, orderHash, refundedAt: row.refundedAt.toISOString(), seen: purchase },
        answer && { play, purchase: answer, askedAt: askedAt.toISOString() },
        log,
      );
      await forgetUnansweredRefund(storeRefHash, orderHash);
      log("billing.refund.answered", { outcome });
    } catch (err) {
      failures = err instanceof PlayUnavailable ? failures + 1 : 0;
      log("billing.refund.unresolved", { reason: err instanceof AnswerOvertaken ? "overtaken" : storeFailureReason(err) });
    }
  }
  return { asked, playDown: failures > 0 };
}

/** Null when Play no longer knows the purchase: no later order can be paid, so the refund ends it. */
async function playAnswer(play: PlayClient, storeRef: string): Promise<VerifiedPurchase | null> {
  try {
    return await play.verifySubscription(storeRef);
  } catch (err) {
    if (err instanceof PurchaseRejected) return null;
    throw err;
  }
}
