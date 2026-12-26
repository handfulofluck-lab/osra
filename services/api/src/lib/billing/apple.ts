/**
 * App Store purchases for the family plan (ADR-0041 D2, issue #621).
 *
 * Everything Apple tells us, from the app or as a server notification, is a signed message. Apple's own
 * library checks the certificate chain up to the pinned Apple root, the signature, the bundle and the
 * environment; this module turns what it verified into the same [VerifiedPurchase] Play purchases use. No
 * credential is needed and no call leaves this server.
 *
 * Certificate dates are checked at the time of signing. The library can also ask Apple whether a certificate
 * was revoked, but over plain HTTP on port 80, which the API's network rules do not allow; switching it on
 * would refuse every purchase.
 */
import {
  Environment,
  SignedDataVerifier,
  type JWSRenewalInfoDecodedPayload,
  type JWSTransactionDecodedPayload,
} from "@apple/app-store-server-library";
import type { EntitlementState } from "../entitlement.js";
import { APPLE_ROOT_CA_G3 } from "./appleRoot.js";
import { PurchaseRejected, type VerifiedPurchase } from "./google.js";

export interface AppStorePurchase extends VerifiedPurchase {
  periodRef: string;
  periodStart: string;
  /** When Apple signed this, in ms: the order of two messages about one purchase. */
  signedAt: number;
}

export interface AppStoreNotice {
  id: string;
  type: string;
  subtype: string | null;
  /** Null for a notice that is not about a subscription, such as Apple's test notice. */
  purchase: AppStorePurchase | null;
}

export interface AppStoreClient {
  verifyTransaction(signedTransaction: string): Promise<AppStorePurchase>;
  verifyNotice(signedPayload: string): Promise<AppStoreNotice>;
}

export interface AppStoreClientOptions {
  bundleId: string;
  /** The app's numeric Apple ID in App Store Connect. */
  appAppleId: number;
  /**
   * Accept Apple's sandbox as well. App Review and TestFlight buy there with the released build, so a server
   * that refuses it fails review; no money moves in it.
   */
  allowSandbox: boolean;
  /** Tests pin their own root. */
  rootCertificates?: Buffer[];
  now?: () => number;
}

/** Apple's subscription status codes. Billing retry is after any grace period, so the plan waits for payment. */
const STATUSES: Readonly<Record<number, EntitlementState>> = {
  1: "active",
  2: "expired",
  3: "on_hold",
  4: "grace",
  5: "revoked",
};

/** `appAccountToken` is a UUID; the family's store account id is the same 128 bits as plain hex. */
export function accountIdFromAppToken(token: string | undefined): string | null {
  const hex = (token ?? "").replace(/-/g, "").toLowerCase();
  return /^[0-9a-f]{32}$/.test(hex) ? hex : null;
}

function describe(
  tx: JWSTransactionDecodedPayload,
  renewal: JWSRenewalInfoDecodedPayload | null,
  status: number | undefined,
  signedAt: number | undefined,
  now: number,
): AppStorePurchase {
  if (tx.type !== "Auto-Renewable Subscription") throw new PurchaseRejected("not_a_subscription");
  if (!tx.originalTransactionId || !tx.transactionId || !tx.productId || !tx.purchaseDate || !tx.expiresDate || !signedAt) {
    throw new PurchaseRejected("incomplete_transaction");
  }
  let state: EntitlementState;
  if (tx.revocationDate) state = tx.revocationType === "FAMILY_REVOKE" ? "revoked" : "refunded";
  else if (status === undefined) state = tx.expiresDate > now ? "active" : "expired";
  else {
    const known = STATUSES[status];
    if (!known) throw new PurchaseRejected(`unknown_subscription_status:${status}`);
    state = known;
  }
  const expires = state === "grace" ? renewal?.gracePeriodExpiresDate ?? tx.expiresDate : tx.expiresDate;
  // Sandbox ids are a separate series, so they never share a row with a real purchase.
  const series = tx.environment === Environment.SANDBOX ? "sandbox:" : "";
  return {
    familyIdFromObfuscatedAccountId: accountIdFromAppToken(tx.appAccountToken ?? renewal?.appAccountToken),
    state,
    storeRef: `${series}${tx.originalTransactionId}`,
    periodRef: `${series}${tx.transactionId}`,
    periodStart: new Date(tx.purchaseDate).toISOString(),
    expiryTime: new Date(expires).toISOString(),
    productId: tx.productId,
    linkedStoreRef: null,
    // Only a notice carries the renewal choice. A purchase straight from the app starts out renewing.
    autoRenews: renewal ? renewal.autoRenewStatus === 1 : state === "active",
    acknowledgementState: "acknowledged",
    signedAt,
  };
}

export function createAppStoreClient(options: AppStoreClientOptions): AppStoreClient {
  const roots = options.rootCertificates ?? [APPLE_ROOT_CA_G3];
  const now = options.now ?? (() => Date.now());
  const verifiers = [new SignedDataVerifier(roots, false, Environment.PRODUCTION, options.bundleId, options.appAppleId)];
  if (options.allowSandbox) verifiers.push(new SignedDataVerifier(roots, false, Environment.SANDBOX, options.bundleId));

  /** The first environment whose verifier accepts it. Which check refused it is for the log only. */
  async function verified<T>(work: (verifier: SignedDataVerifier) => Promise<T>): Promise<T> {
    const reasons: string[] = [];
    for (const verifier of verifiers) {
      try {
        return await work(verifier);
      } catch (err) {
        if (err instanceof PurchaseRejected) throw err;
        reasons.push(String((err as { status?: unknown }).status ?? "error"));
      }
    }
    throw new PurchaseRejected(`app_store_signature:${reasons.join(",")}`);
  }

  return {
    verifyTransaction: (signed) =>
      verified(async (verifier) => {
        const tx = await verifier.verifyAndDecodeTransaction(signed);
        return describe(tx, null, undefined, tx.signedDate, now());
      }),
    verifyNotice: (signed) =>
      verified(async (verifier) => {
        const body = await verifier.verifyAndDecodeNotification(signed);
        if (!body.notificationUUID || !body.notificationType) throw new PurchaseRejected("incomplete_notice");
        const notice = { id: body.notificationUUID, type: body.notificationType, subtype: body.subtype ?? null };
        if (!body.data?.signedTransactionInfo) return { ...notice, purchase: null };
        // Signed separately inside the signed notice, so each is checked on its own.
        const tx = await verifier.verifyAndDecodeTransaction(body.data.signedTransactionInfo);
        const renewal = body.data.signedRenewalInfo
          ? await verifier.verifyAndDecodeRenewalInfo(body.data.signedRenewalInfo)
          : null;
        if (tx.type !== "Auto-Renewable Subscription") return { ...notice, purchase: null };
        return { ...notice, purchase: describe(tx, renewal, body.data.status, body.signedDate, now()) };
      }),
  };
}
