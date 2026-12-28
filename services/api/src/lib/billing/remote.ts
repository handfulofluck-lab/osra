import { withBackoff } from "../push/retry.js";
import { PlayUnavailable, PurchaseRejected, type BillingTransport, type PlayClient, type VerifiedPurchase } from "./google.js";

/**
 * What may go into Google's address, percent-encoded. Both sides check: here, so that a purchase a parent made up is a
 * refused purchase, and in the exit, where anything else means that this program does not behave, and rings.
 */
export const PURCHASE_TOKEN = /^(?!\.{1,2}$)[A-Za-z0-9_.~+/=-]{1,4096}$/;
export const PRODUCT_ID = /^[A-Za-z0-9][A-Za-z0-9_.]{0,199}$/;

/** What the exit service answers for one billing operation (src/egress/sender.ts). */
export type RemoteAnswer<T> = { ok: true; value: T } | { ok: false; rejected: boolean; reason: string };

/** Longer than the exit's own three calls to Google, at 10 seconds each, can take. */
const TIMEOUT_MS = 35_000;

async function ask<T>(exitUrl: string, path: string, body: unknown, fetchImpl: BillingTransport): Promise<T> {
  let answer: RemoteAnswer<T>;
  try {
    // Every operation may be repeated safely, so a lost connection is tried again, on the other exit task if there is one.
    const res = await withBackoff(() =>
      fetchImpl(`${exitUrl}${path}`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(TIMEOUT_MS),
      }),
    );
    if (!res.ok) throw new PlayUnavailable(`exit_status_${res.status}`);
    answer = (await res.json()) as RemoteAnswer<T>;
  } catch (err) {
    if (err instanceof PlayUnavailable) throw err;
    throw new PlayUnavailable("exit_transport");
  }
  if (answer.ok) return answer.value;
  throw answer.rejected ? new PurchaseRejected(answer.reason) : new PlayUnavailable(answer.reason);
}

/** Production's API has no route to Google and no Google identity. The exit service checks purchases for it (#685). */
export function createRemotePlayClient(exitUrl: string, fetchImpl: BillingTransport = (url, init) => fetch(url, init)): PlayClient {
  const check = (shape: RegExp, value: string) => {
    if (!shape.test(value)) throw new PurchaseRejected("malformed");
  };
  return {
    async verifySubscription(purchaseToken) {
      check(PURCHASE_TOKEN, purchaseToken);
      return ask<VerifiedPurchase>(exitUrl, "/play/verify", { purchaseToken }, fetchImpl);
    },
    async acknowledgeSubscription(purchaseToken, productId) {
      check(PURCHASE_TOKEN, purchaseToken);
      check(PRODUCT_ID, productId);
      await ask<null>(exitUrl, "/play/acknowledge", { purchaseToken, productId }, fetchImpl);
    },
  };
}

/** For the check of a Play notice: Google's public keys, through the exit. The address asked for is always that one. */
export function remoteGoogleKeys(exitUrl: string, fetchImpl: BillingTransport = (url, init) => fetch(url, init)): BillingTransport {
  return async () => Response.json(await ask<unknown>(exitUrl, "/google/keys", {}, fetchImpl));
}
