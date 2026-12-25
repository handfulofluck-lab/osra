import { z } from "zod";
import { AppStoreUnavailable } from "./apple.js";
import { StoreCharge } from "./charge.js";
import { PlayUnavailable, PurchaseRejected, type BillingTransport, type PlayClient, type VerifiedPurchase } from "./google.js";

/**
 * The store questions production's API may ask through the closed exit (ADR-0077 D1, #637, #815). The API has no route
 * to Google or Apple and holds nothing that opens a store. It names a store and a purchase, and nothing else: no
 * address, no header, no text and no product. The other half is `src/egress/stores.ts`.
 */
export const ASKS = ["google_check", "google_confirm", "google_charge", "google_keys", "apple_check"] as const;
export type StoreAsk = (typeof ASKS)[number];

/** What a purchase may look like. Checked before sending as well, so a parent's nonsense never reaches the exit. */
export const PURCHASE_SHAPE: Record<Exclude<StoreAsk, "google_keys">, RegExp> = {
  google_check: /^[A-Za-z0-9._~-]{1,4096}$/,
  google_confirm: /^[A-Za-z0-9._~-]{1,4096}$/,
  google_charge: /^[A-Za-z0-9._~-]{1,4096}$/,
  apple_check: /^(sandbox:)?\d{1,20}$/,
};

/** Only what the API needs. The reference is not repeated: the API knows what it asked about. */
export const PurchaseAnswer = z.object({
  familyIdFromObfuscatedAccountId: z.string().nullable(),
  state: z.enum(["pending", "active", "grace", "on_hold", "paused", "expired", "revoked", "refunded", "superseded", "abandoned"]),
  periodRef: z.string().optional(),
  periodStart: z.string().optional(),
  refundedAt: z.number().optional(),
  expiryTime: z.string().nullable(),
  productId: z.string(),
  linkedStoreRef: z.string().nullable(),
  autoRenews: z.boolean(),
  acknowledgementState: z.enum(["pending", "acknowledged", "unknown"]),
  charge: StoreCharge.optional(),
});

/** A reason is one of our own fixed words, so nothing the caller or a store wrote travels in it. */
const Reason = z.string().regex(/^[a-z0-9_]{1,80}$/);
const Refusal = z.union([z.object({ rejected: Reason }), z.object({ unavailable: Reason })]);
const Answer = z.union([z.object({ purchase: PurchaseAnswer }), z.object({ confirmed: z.literal(true) }), z.object({ charge: StoreCharge }), z.object({ keys: z.array(z.object({ kid: z.string(), kty: z.string(), n: z.string(), e: z.string() })) }), Refusal]);

/** Longer than the exit's own calls to a store together, or an answer would be lost on the way back. */
const TIMEOUT_MS = 45_000;

/** Throws the same two errors a direct call does, so nothing behind it changes. */
async function ask(url: string, question: StoreAsk, purchase: string | null, down: (reason: string) => Error, fetchImpl: BillingTransport) {
  if (question !== "google_keys" && !PURCHASE_SHAPE[question].test(purchase ?? "")) throw new PurchaseRejected("reference_shape");
  let answer: z.infer<typeof Answer>;
  try {
    const res = await fetchImpl(`${url}/store`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ ask: question, ...(purchase === null ? {} : { purchase }) }),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!res.ok) throw down(`exit_status_${res.status}`);
    answer = Answer.parse(await res.json());
  } catch (err) {
    if (err instanceof PlayUnavailable || err instanceof AppStoreUnavailable) throw err;
    // Never the error's own text: it can carry what was sent.
    throw down("exit_unreachable");
  }
  if ("rejected" in answer) throw new PurchaseRejected(answer.rejected);
  if ("unavailable" in answer) throw down(answer.unavailable);
  return answer;
}

const playDown = (reason: string) => new PlayUnavailable(reason);

function purchaseIn(answer: object, storeRef: string, down: (reason: string) => Error): VerifiedPurchase {
  if (!("purchase" in answer)) throw down("exit_answer");
  return { ...(answer.purchase as z.infer<typeof PurchaseAnswer>), storeRef };
}

export function playThroughExit(url: string, fetchImpl: BillingTransport = fetch): PlayClient {
  return {
    verifySubscription: async (token) => purchaseIn(await ask(url, "google_check", token, playDown, fetchImpl), token, playDown),
    // The product is not sent: the exit reads it from Google.
    acknowledgeSubscription: async (token) => {
      await ask(url, "google_confirm", token, playDown, fetchImpl);
    },
    readCharge: async (token) => {
      const answer = await ask(url, "google_charge", token, playDown, fetchImpl);
      if (!("charge" in answer)) throw playDown("exit_answer");
      return answer.charge;
    },
  };
}

export function appStoreThroughExit(url: string, fetchImpl: BillingTransport = fetch): (storeRef: string) => Promise<VerifiedPurchase> {
  const down = (reason: string) => new AppStoreUnavailable(reason);
  return async (storeRef) => purchaseIn(await ask(url, "apple_check", storeRef, down, fetchImpl), storeRef, down);
}

/** Google's public signing keys, which prove that a notice is Google's. For the notice verifier's `transport`. */
export function googleKeysThroughExit(url: string, fetchImpl: BillingTransport = fetch): BillingTransport {
  return async () => {
    const answer = await ask(url, "google_keys", null, playDown, fetchImpl);
    return Response.json("keys" in answer ? { keys: answer.keys } : {});
  };
}
