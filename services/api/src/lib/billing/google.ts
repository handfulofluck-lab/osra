/**
 * Google Play Developer API client for the family plan (ADR-0041 D2, issue #620).
 *
 * Its calls all go through an injectable [BillingTransport] so a test passes fixtures and no socket is
 * opened: `purchases.subscriptionsv2.get` (what the purchase is), `purchases.subscriptions.acknowledge` (tell Play we
 * delivered it) and `orders.get` (what the latest period cost, #1477).
 *
 * No credential lives here: the caller supplies a function that answers a short-lived access token
 * (`googleFederation.ts`, #685).
 */
import { timingSafeEqual } from "node:crypto";
import type { EntitlementState } from "../entitlement.js";
import { StoreCharge, decimalAmount } from "./charge.js";

/** `(url, init) => Response`. The default is global `fetch`; tests inject a fixture table. */
export type BillingTransport = (url: string, init: RequestInit) => Promise<Response>;

/** What a verified store purchase means to us, already normalised to our own vocabulary. */
export interface VerifiedPurchase {
  /**
   * The account id Play echoes back from `externalAccountIdentifiers`. It is the family's stored
   * `store_account_id` (B1, via `storeAccountIdFor`) — the value to *compare*, not one to reverse.
   */
  familyIdFromObfuscatedAccountId: string | null;
  state: EntitlementState;
  /** The store reference: the Play purchase token, which is what a later RTDN carries. */
  storeRef: string;
  /** The one paid period this describes: Apple's transaction, or Play's latest successful order. See `EntitlementChange`. */
  periodRef?: string;
  /** When that period began, in ISO form. Play does not say; Apple always does. */
  periodStart?: string;
  /** When the store refunded it, in ms. Only for `refunded`, and only when the store says it (Apple). */
  refundedAt?: number;
  /** Latest `lineItems[].expiryTime`, ISO 8601, or `null` when Play sent none. */
  expiryTime: string | null;
  productId: string;
  /** The purchase token this one replaces after a plan change or a resubscribe, when Play names one. */
  linkedStoreRef: string | null;
  /** Whether any line item is set to renew. A cancelled-but-paid purchase is `active` and `false`. */
  autoRenews: boolean;
  acknowledgementState: "pending" | "acknowledged" | "unknown";
  /** What this period cost, when the store says so with the purchase. Apple does; for Play see [PlayClient.readCharge]. */
  charge?: StoreCharge;
}

/**
 * Reasons a `/verify` call is refused. Each carries a stable `code`, which is what the route sends and
 * the client reads; the message is for our logs and never reaches the caller.
 */
export class PurchaseRejected extends Error {
  readonly code = "purchase_rejected";
  constructor(readonly reason: string) {
    super(`purchase rejected: ${reason}`);
    this.name = "PurchaseRejected";
  }
}

/** The purchase is real but bound to another family's `obfuscatedAccountId`. */
export class PurchaseAlreadyOwned extends Error {
  readonly code = "purchase_owned_by_another_family";
  constructor(readonly reason: string) {
    super(`purchase belongs to another family: ${reason}`);
    this.name = "PurchaseAlreadyOwned";
  }
}

/** Play did not answer, or answered with a fault of its own: the client should retry later. */
export class PlayUnavailable extends Error {
  readonly code = "play_unavailable";
  constructor(readonly reason: string) {
    super(`play unavailable: ${reason}`);
    this.name = "PlayUnavailable";
  }
}

export interface PlayClient {
  verifySubscription(purchaseToken: string): Promise<VerifiedPurchase>;
  acknowledgeSubscription(purchaseToken: string, productId: string): Promise<void>;
  /** What Google charged for the latest paid period of this purchase. */
  readCharge(purchaseToken: string): Promise<StoreCharge>;
}

export interface PlayClientOptions {
  /** The applicationId from the Android manifest, e.g. `com.osratech.child.full`. */
  packageName: string;
  /** Fresh OAuth bearer token for the Developer API. Re-read per call; the provider caches itself. */
  getAccessToken: () => Promise<string>;
  transport?: BillingTransport;
  /** Default `https://androidpublisher.googleapis.com`. */
  baseUrl?: string;
}

const DEFAULT_BASE_URL = "https://androidpublisher.googleapis.com";

/** The one permission a Play token is asked for. */
export const ANDROID_PUBLISHER_SCOPE = "https://www.googleapis.com/auth/androidpublisher";

export const defaultTransport: BillingTransport = (url, init) => fetch(url, init);

/**
 * Whether Play's `obfuscatedAccountId` is the family's stored account id (B1's random value, reached
 * through `storeAccountIdFor` — nothing is derived here). Constant-time, though the id is not a bearer
 * secret: nothing needs to leak a prefix.
 */
export function accountIdMatches(expected: string, actual: string | null): boolean {
  if (!actual) return false;
  const a = Buffer.from(expected, "utf8");
  const b = Buffer.from(actual, "utf8");
  return a.length === b.length && timingSafeEqual(a, b);
}

/** Play's `SubscriptionState` → our states. An unknown string is a rejected purchase, never a guess. */
const SUBSCRIPTION_STATES: Readonly<Record<string, EntitlementState>> = {
  SUBSCRIPTION_STATE_ACTIVE: "active",
  SUBSCRIPTION_STATE_IN_GRACE_PERIOD: "grace",
  // Still the family's subscription, but no money has arrived for this period: the plan waits for it.
  SUBSCRIPTION_STATE_ON_HOLD: "on_hold",
  SUBSCRIPTION_STATE_PAUSED: "paused",
  SUBSCRIPTION_STATE_PENDING: "pending",
  SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED: "abandoned",
  // Canceled means "will not renew", not "gone": Google's reference defines it as "canceled but not
  // expired yet", and a refund or a revocation comes back as EXPIRED. Mapping it to `revoked` would cut a
  // paying family off the moment they turn off auto-renew (#684 review). `autoRenews` carries the fact.
  SUBSCRIPTION_STATE_CANCELED: "active",
  SUBSCRIPTION_STATE_EXPIRED: "expired",
};

interface SubscriptionPurchaseV2 {
  /** Present only on a purchase by a licence tester. */
  testPurchase?: object | null;
  subscriptionState?: string;
  acknowledgementState?: string;
  linkedPurchaseToken?: string;
  externalAccountIdentifiers?: { obfuscatedExternalAccountId?: string | null } | null;
  lineItems?: Array<{ productId?: string; expiryTime?: string; latestSuccessfulOrderId?: string; autoRenewingPlan?: { autoRenewEnabled?: boolean } | null; offerPhase?: { freeTrial?: object | null } | null }> | null;
}

function acknowledgementState(raw: string | undefined): VerifiedPurchase["acknowledgementState"] {
  if (raw === "ACKNOWLEDGEMENT_STATE_PENDING") return "pending";
  if (raw === "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED") return "acknowledged";
  return "unknown";
}

/** Turn a `subscriptionsv2.get` body into [VerifiedPurchase]; a shape we do not recognise is refused. */
export function normaliseSubscriptionPurchase(raw: unknown, purchaseToken: string): VerifiedPurchase {
  if (!raw || typeof raw !== "object") throw new PurchaseRejected("unreadable_purchase");
  const body = raw as SubscriptionPurchaseV2;

  const state = body.subscriptionState ? SUBSCRIPTION_STATES[body.subscriptionState] : undefined;
  if (!state) throw new PurchaseRejected(`unknown_subscription_state:${body.subscriptionState ?? "missing"}`);

  const lineItems = Array.isArray(body.lineItems) ? body.lineItems : [];
  const productId = lineItems.find((item) => typeof item?.productId === "string" && item.productId)?.productId;
  if (!productId) throw new PurchaseRejected("missing_product_id");

  // A purchase with several line items is entitled until the last of them lapses.
  const expiryTime = lineItems.reduce<string | null>((latest, item) => {
    const value = typeof item?.expiryTime === "string" ? item.expiryTime : null;
    if (!value) return latest;
    return latest === null || Date.parse(value) > Date.parse(latest) ? value : latest;
  }, null);

  // Every renewal has its own order under the same token; a refund notice names the order (osra-security#230).
  const order = lineItems.find((item) => (item?.expiryTime ?? null) === expiryTime)?.latestSuccessfulOrderId;

  // A user who cancels keeps the subscription to the end of the paid period: Play reports `CANCELED` (not
  // `ACTIVE`), and `autoRenewEnabled` is what turns false. That flag is the difference the plan screen
  // shows; the state stays `active` and `expiresAt` still ends it.
  const autoRenews = lineItems.some((item) => item?.autoRenewingPlan?.autoRenewEnabled === true);

  const obfuscated = body.externalAccountIdentifiers?.obfuscatedExternalAccountId;

  return {
    familyIdFromObfuscatedAccountId: typeof obfuscated === "string" && obfuscated ? obfuscated : null,
    state,
    storeRef: purchaseToken,
    ...(typeof order === "string" && order ? { periodRef: order } : {}),
    expiryTime,
    productId,
    linkedStoreRef: typeof body.linkedPurchaseToken === "string" && body.linkedPurchaseToken ? body.linkedPurchaseToken : null,
    autoRenews,
    acknowledgementState: acknowledgementState(body.acknowledgementState),
  };
}

/** Everything but a processed order is money we don't have. An unknown state is refused, never guessed. */
const ORDER_STATES: Readonly<Record<string, StoreCharge["state"]>> = {
  PENDING: "waiting",
  PROCESSED: "paid",
  CANCELED: "refunded",
  PENDING_REFUND: "refunded",
  PARTIALLY_REFUNDED: "refunded",
  REFUNDED: "refunded",
};

/** Turn an `orders.get` body into a [StoreCharge]. The order must be for the purchase we asked about. */
function normaliseOrder(raw: unknown, purchase: { token: string; order: string; trial: boolean; test: boolean }): StoreCharge {
  const order = (raw ?? {}) as {
    orderId?: string; purchaseToken?: string; state?: string; createTime?: string;
    total?: { currencyCode?: string; units?: string | number; nanos?: number };
  };
  if (order.orderId !== purchase.order || order.purchaseToken !== purchase.token) throw new PurchaseRejected("order_of_another_purchase");
  const state = ORDER_STATES[order.state ?? ""];
  if (!state) throw new PurchaseRejected("unknown_order_state");
  const at = Date.parse(order.createTime ?? "");
  const charge = StoreCharge.safeParse({
    ref: order.orderId,
    amount: decimalAmount(String(order.total?.units ?? 0), order.total?.nanos ?? 0, 9),
    currency: order.total?.currencyCode,
    chargedAt: Number.isNaN(at) ? null : new Date(at).toISOString(),
    state,
    trial: purchase.trial,
    test: purchase.test,
  });
  if (!charge.success) throw new PurchaseRejected("unreadable_order");
  return charge.data;
}

/**
 * A status Play answered that is not a purchase we can use. `400`/`404`/`410` mean the token is unknown
 * or spent (forged, replayed, or from another package); `401`/`403` mean *our* credential is wrong,
 * which is not the caller's fault and must not be reported as a forged purchase; `429`/`5xx` are Play's.
 */
function failureFor(status: number, what: string): PurchaseRejected | PlayUnavailable {
  if (status === 400 || status === 404 || status === 410) return new PurchaseRejected(`${what}_status_${status}`);
  if (status === 401 || status === 403) return new PlayUnavailable(`${what}_credentials_refused_${status}`);
  return new PlayUnavailable(`${what}_status_${status}`);
}

/**
 * Refuse a purchase that is not bound to this family.
 *
 * A purchase with no `obfuscatedAccountId` is not ours either: we cannot prove it was bought for this
 * family, and a family that never sent one bought through a path this server does not recognise.
 */
export function assertPurchaseBelongsToFamily(expectedAccountId: string, purchase: VerifiedPurchase): void {
  if (!accountIdMatches(expectedAccountId, purchase.familyIdFromObfuscatedAccountId)) {
    throw new PurchaseAlreadyOwned(purchase.familyIdFromObfuscatedAccountId ? "obfuscated_account_id_mismatch" : "missing_obfuscated_account_id");
  }
}

export function createPlayClient(options: PlayClientOptions): PlayClient {
  const transport = options.transport ?? defaultTransport;
  const base = options.baseUrl ?? DEFAULT_BASE_URL;
  const appPath = `${base}/androidpublisher/v3/applications/${encodeURIComponent(options.packageName)}`;

  async function call(url: string, init: RequestInit): Promise<Response> {
    const accessToken = await options.getAccessToken();
    try {
      return await transport(url, {
        ...init,
        headers: { authorization: `Bearer ${accessToken}`, ...(init.headers as Record<string, string> | undefined) },
      });
    } catch {
      // Not the error's own text: the address asked carries the purchase token, and the reason is logged.
      throw new PlayUnavailable("transport");
    }
  }

  async function read(path: string, what: string): Promise<unknown> {
    const res = await call(`${appPath}/${path}`, { method: "GET" });
    if (!res.ok) throw failureFor(res.status, what);
    try {
      return await res.json();
    } catch {
      throw new PlayUnavailable(`${what}_unreadable_body`);
    }
  }
  const readSubscription = (token: string) => read(`purchases/subscriptionsv2/tokens/${encodeURIComponent(token)}`, "verify");

  return {
    async verifySubscription(purchaseToken: string): Promise<VerifiedPurchase> {
      return normaliseSubscriptionPurchase(await readSubscription(purchaseToken), purchaseToken);
    },

    async readCharge(purchaseToken: string): Promise<StoreCharge> {
      const body = await readSubscription(purchaseToken);
      const { periodRef: order } = normaliseSubscriptionPurchase(body, purchaseToken);
      if (!order) throw new PurchaseRejected("no_order");
      const { testPurchase, lineItems } = body as SubscriptionPurchaseV2;
      return normaliseOrder(await read(`orders/${encodeURIComponent(order)}`, "order"), {
        token: purchaseToken,
        order,
        trial: (lineItems ?? []).some((item) => item?.offerPhase?.freeTrial != null),
        test: testPurchase != null,
      });
    },

    async acknowledgeSubscription(purchaseToken: string, productId: string): Promise<void> {
      const url = `${appPath}/purchases/subscriptions/${encodeURIComponent(productId)}/tokens/${encodeURIComponent(purchaseToken)}:acknowledge`;
      const res = await call(url, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: "{}",
      });
      if (res.ok) return;
      // Acknowledging twice is not a failure: the purchase is acknowledged, which is all we wanted.
      if (res.status === 400 || res.status === 409) {
        const text = await res.text().catch(() => "");
        if (/already/i.test(text)) return;
        throw new PurchaseRejected(`acknowledge_status_${res.status}`);
      }
      throw failureFor(res.status, "acknowledge");
    },
  };
}
