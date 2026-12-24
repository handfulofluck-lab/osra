/**
 * App Store purchases for the family plan (ADR-0041 D2, issue #621).
 *
 * Everything Apple tells us, from the app or as a server notification, is a signed message. Apple's own
 * library checks the certificate chain up to the pinned Apple root, the signature, the bundle and the
 * environment; this module turns what it verified into the same [VerifiedPurchase] Play purchases use. None of
 * that needs a credential or a call to Apple.
 *
 * [createAppStoreStatusReader] is the one exception (#815): it asks Apple for one subscription's current status,
 * with a key. Apple names no way to limit such a key to the sandbox or to reading, so it counts as opening live
 * purchases: in production only the closed exit may hold it, never the API.
 *
 * Certificate dates are checked at the time of signing. The library can also ask Apple whether a certificate
 * was revoked, but over plain HTTP on port 80, which the API's network rules do not allow; switching it on
 * would refuse every purchase.
 */
import {
  APIException,
  AppStoreServerAPIClient,
  Environment,
  SignedDataVerifier,
  type JWSRenewalInfoDecodedPayload,
  type JWSTransactionDecodedPayload,
} from "@apple/app-store-server-library";
import type { EntitlementState } from "../entitlement.js";
import { APPLE_ROOT_CA_G3 } from "./appleRoot.js";
import { StoreCharge, decimalAmount } from "./charge.js";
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
  if (renewal?.originalTransactionId && renewal.originalTransactionId !== tx.originalTransactionId) throw new PurchaseRejected("renewal_of_another_purchase");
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
    ...chargeOf(tx),
    ...(state === "refunded" ? { refundedAt: tx.revocationDate } : {}),
  };
}

/** What Apple charged for this transaction, or nothing when it did not say. `price` is in thousandths. */
function chargeOf(tx: JWSTransactionDecodedPayload): { charge?: StoreCharge } {
  const { price } = tx;
  if (typeof price !== "number" || !Number.isSafeInteger(price) || price < 0) return {};
  const charge = StoreCharge.safeParse({
    ref: tx.transactionId,
    amount: decimalAmount(String(Math.floor(price / 1000)), price % 1000, 3),
    currency: tx.currency,
    chargedAt: new Date(tx.purchaseDate!).toISOString(),
    state: tx.revocationDate ? "refunded" : "paid",
    trial: tx.offerDiscountType === "FREE_TRIAL",
    test: tx.environment === Environment.SANDBOX,
  });
  return charge.success ? { charge: charge.data } : {};
}

type Work = <T>(work: (verifier: SignedDataVerifier) => Promise<T>) => Promise<T>;

function signatureCheck(options: AppStoreClientOptions): Work {
  const roots = options.rootCertificates ?? [APPLE_ROOT_CA_G3];
  const verifiers = [new SignedDataVerifier(roots, false, Environment.PRODUCTION, options.bundleId, options.appAppleId)];
  if (options.allowSandbox) verifiers.push(new SignedDataVerifier(roots, false, Environment.SANDBOX, options.bundleId));

  /** The first environment whose verifier accepts it. Which check refused it is for the log only. */
  return async <T>(work: (verifier: SignedDataVerifier) => Promise<T>): Promise<T> => {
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
  };
}

export function createAppStoreClient(options: AppStoreClientOptions): AppStoreClient {
  const now = options.now ?? (() => Date.now());
  const verified = signatureCheck(options);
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

/** Apple could not be asked, or did not answer. Says nothing about the purchase. */
export class AppStoreUnavailable extends Error {
  constructor(readonly reason: string) {
    super(`app store unavailable: ${reason}`);
    this.name = "AppStoreUnavailable";
  }
}

export interface AppStoreKey {
  /** The In-App Purchase key from App Store Connect, in PEM. */
  privateKey: string;
  keyId: string;
  issuerId: string;
}

export type StatusFetch = (url: string, init: { headers: Record<string, string>; signal: AbortSignal; redirect: "error" }) => Promise<Response>;

const STATUS_TIMEOUT_MS = 10_000;
const STATUS_PATH = /^\/inApps\/v1\/subscriptions\/\d+$/;

/** Apple's own client signs the request; this class lets it make the one read and nothing else. */
export class StatusOnlyClient extends AppStoreServerAPIClient {
  constructor(key: AppStoreKey, bundleId: string, private readonly environment: Environment, private readonly fetchImpl: StatusFetch) {
    super(key.privateKey, key.keyId, key.issuerId, bundleId, environment);
  }

  protected override async makeFetchRequest(
    ...[path, , method, , headers]: Parameters<AppStoreServerAPIClient["makeFetchRequest"]>
  ): ReturnType<AppStoreServerAPIClient["makeFetchRequest"]> {
    if (method !== "GET" || !STATUS_PATH.test(path)) throw new Error("only the subscription status may be read");
    const host = this.environment === Environment.SANDBOX ? "api.storekit-sandbox.apple.com" : "api.storekit.apple.com";
    const response = await this.fetchImpl(`https://${host}${path}`, { headers, signal: AbortSignal.timeout(STATUS_TIMEOUT_MS), redirect: "error" });
    return response as unknown as Awaited<ReturnType<AppStoreServerAPIClient["makeFetchRequest"]>>;
  }
}

/**
 * Ask Apple what one subscription is now. The answer counts only through the signed transaction and renewal inside
 * it, checked like a notice, and only if they are about the purchase we asked for.
 */
export function createAppStoreStatusReader(
  options: AppStoreClientOptions,
  key: AppStoreKey,
  fetchImpl: StatusFetch = (url, init) => fetch(url, init),
): (storeRef: string) => Promise<AppStorePurchase> {
  const now = options.now ?? (() => Date.now());
  const verified = signatureCheck(options);
  const live = new StatusOnlyClient(key, options.bundleId, Environment.PRODUCTION, fetchImpl);
  const sandbox = new StatusOnlyClient(key, options.bundleId, Environment.SANDBOX, fetchImpl);

  return async (storeRef) => {
    const [, series, id] = /^(sandbox:)?(\d+)$/.exec(storeRef) ?? [];
    if (!id) throw new PurchaseRejected("not_an_app_store_reference");
    if (series && !options.allowSandbox) throw new PurchaseRejected("sandbox_not_allowed");
    let answer: Awaited<ReturnType<AppStoreServerAPIClient["getAllSubscriptionStatuses"]>>;
    try {
      answer = await (series ? sandbox : live).getAllSubscriptionStatuses(id);
    } catch (err) {
      const status = err instanceof APIException ? err.httpStatusCode : null;
      if (status === 404) throw new PurchaseRejected("status_404");
      throw new AppStoreUnavailable(status === null ? "status_transport" : `status_${status}`);
    }
    const item = answer.data?.flatMap((group) => group.lastTransactions ?? []).find((last) => last.originalTransactionId === id);
    if (!item?.signedTransactionInfo || !item.signedRenewalInfo || item.status === undefined) {
      throw new PurchaseRejected("status_without_purchase");
    }
    const { signedTransactionInfo, signedRenewalInfo, status } = item;
    const purchase = await verified(async (verifier) =>
      describe(
        await verifier.verifyAndDecodeTransaction(signedTransactionInfo),
        await verifier.verifyAndDecodeRenewalInfo(signedRenewalInfo),
        Number(status),
        now(),
        now(),
      ));
    if (purchase.storeRef !== storeRef) throw new PurchaseRejected("status_of_another_purchase");
    return purchase;
  };
}
