import { prisma } from "../../db.js";
import { hashStoreRef, refundEntitlement, type RowSeen } from "../entitlement.js";
import { acknowledgeIfPending, applyPurchase, type BillingLog } from "./apply.js";
import type { PlayClient, VerifiedPurchase } from "./google.js";

/**
 * What a Google refund does, for the notice and for the job that asks again (osra-security#230).
 *
 * Every renewal has its own order under one purchase token. Only a refund of the current order ends the plan. For an
 * earlier one the family has paid since: the refund is remembered, and Play's current state counts.
 */
const SOURCE = "google_play" as const;
const HOUR_MS = 3_600_000;
const DAY_MS = 24 * HOUR_MS;

export interface GoogleRefund {
  storeRef: string;
  /** SHA-256 of the refunded order, or null when the notice named none. */
  orderHash: string | null;
  /** The store's time of the refund. */
  refundedAt: string;
  /** The purchase's row before Play was asked. If it changed since, `AnswerOvertaken` is thrown and Play is asked again. */
  seen: RowSeen | null;
}

export async function applyGoogleRefund(
  refund: GoogleRefund,
  /** Play's answer, or null when it was not asked or no longer knows the purchase. */
  answer: { play: PlayClient; purchase: VerifiedPurchase; askedAt: string } | null,
  log: BillingLog,
): Promise<"no_family" | "earlier_order" | "refunded"> {
  const current = answer?.purchase.periodRef ? hashStoreRef(answer.purchase.periodRef) : null;
  const order = refund.orderHash ?? current;
  const earlier = current !== null && order !== current;
  const familyId = await refundEntitlement({
    source: SOURCE,
    productId: answer?.purchase.productId ?? "",
    expiresAt: null,
    autoRenews: false,
    storeRef: refund.storeRef,
    ...(order ? { periodRefHash: order } : {}),
    ...(earlier ? { rememberOnly: true as const } : {}),
    effectiveAt: refund.refundedAt,
    cause: "voided_purchase",
    ifStill: refund.seen,
  });
  if (!familyId) return "no_family";
  if (!answer || !earlier) return "refunded";
  const applied = await applyPurchase(SOURCE, answer.purchase, familyId, "earlier_order_refunded", answer.askedAt, log, { ifStill: refund.seen });
  await acknowledgeIfPending(answer.play, answer.purchase, applied, "rtdn", log);
  return "earlier_order";
}

const keyOf = (storeRefHash: string, orderHash: string | null) =>
  ({ source: SOURCE, storeRefHash, periodRefHash: orderHash ?? "" });

/** Play could not be asked. The plan stays on; the first time is kept, however often Google repeats the notice. */
export async function keepUnansweredRefund(refund: Omit<GoogleRefund, "seen">, now = new Date()): Promise<void> {
  const key = keyOf(hashStoreRef(refund.storeRef), refund.orderHash);
  await prisma.unansweredRefund.upsert({
    where: { source_storeRefHash_periodRefHash: key },
    create: { ...key, refundedAt: new Date(refund.refundedAt), firstTriedAt: now, nextTryAt: nextRefundTry(now, now) },
    update: { tries: { increment: 1 } },
  });
}

/** Only after the answer has been applied. */
export async function forgetUnansweredRefund(storeRefHash: string, orderHash: string | null): Promise<void> {
  await prisma.unansweredRefund.deleteMany({ where: keyOf(storeRefHash, orderHash) });
}

/** The gap grows with the wait, so it doubles: at least an hour, at most a day. */
export function nextRefundTry(firstTriedAt: Date, now: Date): Date {
  return new Date(now.getTime() + Math.min(Math.max(now.getTime() - firstTriedAt.getTime(), HOUR_MS), DAY_MS));
}
