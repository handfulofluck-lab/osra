import {
  grantEntitlement,
  isGranting,
  isRevoking,
  refundEntitlement,
  revokeEntitlement,
  type EntitlementSource,
  type EntitlementState,
  type RowSeen,
} from "../entitlement.js";
import { AppStoreUnavailable } from "./apple.js";
import { PlayUnavailable, PurchaseRejected, type PlayClient, type VerifiedPurchase } from "./google.js";

export type BillingLog = (event: string, fields?: Record<string, unknown>) => void;

/** Why the store gave no answer, for a log. Never the error's own text: it can carry what was sent. */
export function storeFailureReason(err: unknown): string {
  return err instanceof PlayUnavailable || err instanceof AppStoreUnavailable || err instanceof PurchaseRejected ? err.reason.split(":")[0] : "error";
}

/**
 * Report a verified purchase through the seam, choosing the half its state belongs to.
 *
 * The seam's types make the choice impossible to get wrong: [revokeEntitlement] accepts only the states
 * that end a purchase. Answers the state this purchase was stored with, not the one the store just reported: a
 * refunded, replaced, elapsed or already newer purchase is answered as what it is.
 */
export async function applyPurchase(
  source: EntitlementSource,
  purchase: VerifiedPurchase,
  familyId: string,
  cause: string,
  at: string,
  log: BillingLog,
  options: { reversesRefund?: true; ifStill?: RowSeen | null } = {},
): Promise<EntitlementState> {
  const base = {
    familyId,
    source,
    productId: purchase.productId,
    expiresAt: purchase.expiryTime,
    autoRenews: purchase.autoRenews,
    storeRef: purchase.storeRef,
    replacesStoreRef: purchase.linkedStoreRef,
    ...(purchase.periodRef ? { periodRef: purchase.periodRef, periodStart: purchase.periodStart } : {}),
    ...options,
    effectiveAt: at,
    cause,
  };
  const outcome = isRevoking(purchase.state)
    ? await revokeEntitlement({ ...base, state: purchase.state })
    : await grantEntitlement({ ...base, state: purchase.state });
  if (outcome.replacedAcrossFamilies) log("billing.replaced_across_families", { source });
  if (outcome.result === "refunded") {
    log("billing.refunded_purchase_refused", { familyId, cause });
  }
  if (outcome.duplicateOf) {
    // Karim, 18 December 2026: a double payment is recorded internally only. No refund, no extra notice.
    log("billing.duplicate_family_plan", { familyId, source, other: outcome.duplicateOf });
  }
  return outcome.state;
}

/**
 * When the change took effect: **the server's clock, unless the store's time is earlier.**
 *
 * A delayed push should record when the store acted rather than when we finally heard; a store time ahead of
 * ours is not trusted (clock skew, or a crafted time), so the server's clock wins there.
 */
export function effectiveAt(storeTimeMillis: string | number | undefined, now: number = Date.now()): string {
  const storeMs = Number(storeTimeMillis);
  return new Date(Number.isFinite(storeMs) && storeMs > 0 && storeMs < now ? storeMs : now).toISOString();
}

/**
 * Acknowledge a purchase Play still shows as unacknowledged, and never fail the request over it: refusing
 * would take away a plan the family has paid for over a retryable fault. Acknowledging tells Play the plan was
 * delivered, so it needs both: Play says the purchase is on now, and it is what gives this family its plan.
 *
 * The push is also the retry path: `/verify` can fail to acknowledge (a Play fault at that moment) and no client
 * is involved afterwards, so the next push — renewal, cancellation, anything — is the only chance to
 * tell Play we delivered the purchase.
 */
export async function acknowledgeIfPending(play: PlayClient, purchase: VerifiedPurchase, applied: EntitlementState, path: "verify" | "rtdn" | "recheck", log: BillingLog): Promise<void> {
  if (purchase.acknowledgementState !== "pending" || !isGranting(purchase.state) || !isGranting(applied)) return;
  try {
    await play.acknowledgeSubscription(purchase.storeRef, purchase.productId);
    log(`billing.${path}.acknowledged`, { productId: purchase.productId });
  } catch (err) {
    log(`billing.${path}.acknowledge_failed`, { productId: purchase.productId, reason: storeFailureReason(err) });
  }
}

/** Remember the refund, and end the plan unless an earlier period than the running one was refunded. */
export function refundAppStorePurchase(purchase: VerifiedPurchase, at: string, cause = "app_store_refund", ifStill?: RowSeen): Promise<string | null> {
  return refundEntitlement({
    source: "app_store",
    productId: purchase.productId,
    expiresAt: purchase.expiryTime,
    autoRenews: false,
    storeRef: purchase.storeRef,
    periodRef: purchase.periodRef,
    periodStart: purchase.periodStart,
    effectiveAt: at,
    cause,
    ifStill,
  });
}
