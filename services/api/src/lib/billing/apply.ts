import {
  grantEntitlement,
  isRevoking,
  revokeEntitlement,
  type EntitlementSource,
  type EntitlementState,
} from "../entitlement.js";
import type { VerifiedPurchase } from "./google.js";

export type BillingLog = (event: string, fields?: Record<string, unknown>) => void;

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
  options: { reversesRefund?: true } = {},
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
