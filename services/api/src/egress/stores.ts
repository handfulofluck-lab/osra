import { fromHttp } from "@aws-sdk/credential-provider-http";
import { AppStoreUnavailable, createAppStoreStatusReader } from "../lib/billing/apple.js";
import { PlayUnavailable, PurchaseRejected, createPlayClient, type BillingTransport, type PlayClient, type VerifiedPurchase } from "../lib/billing/google.js";
import { StoreCharge } from "../lib/billing/charge.js";
import { createFederatedTokenProvider } from "../lib/billing/googleFederation.js";
import { ASKS, PURCHASE_SHAPE, PurchaseAnswer, type StoreAsk } from "../lib/billing/storeExit.js";

/**
 * The exit's store questions (ADR-0077 D1, #637, #815). Five fixed ones, each to a fixed address of Google or Apple. The
 * caller chooses the store and the purchase. The Google sign-in and the Apple key live in this service's task only.
 *
 * A log line holds the store, the question, the decision and one of our own fixed reasons, never the purchase.
 */
export interface StoreLogEntry {
  event: "store";
  store: "google" | "apple" | "unknown";
  ask: StoreAsk | "unknown";
  decision: "answered" | "refused" | "failed";
  reason?: string;
}

export interface StoreDeskOptions {
  play?: PlayClient;
  apple?: (storeRef: string) => Promise<VerifiedPurchase>;
  /** For Google's public signing keys. */
  transport?: BillingTransport;
  log: (entry: StoreLogEntry) => void;
  now?: () => number;
  /** Protects this process, so store questions can never take the place of a push. Not a usage limit: Google's notice or the re-check asks again. */
  maxInFlight?: number;
}

export interface StoreAnswer {
  status: number;
  body?: unknown;
}

const GOOGLE_KEYS_URL = "https://www.googleapis.com/oauth2/v3/certs";
/** A stranger can send a notice with an unknown key name, and each one makes the API ask. Google changes keys far less often. */
const KEYS_LIFE_MS = 5 * 60_000;
const STORE_TIMEOUT_MS = 8_000;

const timed: BillingTransport = (url, init) => fetch(url, { ...init, signal: AbortSignal.timeout(STORE_TIMEOUT_MS) });

/** Our reasons are fixed words. Some add detail after a colon, which can hold an address, so only the word stays. */
function reasonOf(err: PurchaseRejected | PlayUnavailable | AppStoreUnavailable): string {
  const word = err.reason.split(":")[0];
  return /^[a-z0-9_]{1,80}$/.test(word) ? word : "other";
}

export function createStoreDesk(options: StoreDeskOptions): (body: Record<string, unknown> | null) => Promise<StoreAnswer> {
  const now = options.now ?? (() => Date.now());
  const transport = options.transport ?? timed;
  const maxInFlight = options.maxInFlight ?? 50;
  let inFlight = 0;
  let keys: { list: unknown[]; at: number } | null = null;

  async function googleKeys(): Promise<unknown[]> {
    if (keys && now() - keys.at < KEYS_LIFE_MS) return keys.list;
    const res = await transport(GOOGLE_KEYS_URL, { method: "GET" }).catch(() => null);
    if (!res?.ok) throw new PlayUnavailable(res ? `keys_status_${res.status}` : "keys_transport");
    const body = (await res.json().catch(() => null)) as { keys?: { kid?: unknown; kty?: unknown; n?: unknown; e?: unknown }[] } | null;
    if (!Array.isArray(body?.keys)) throw new PlayUnavailable("keys_unreadable");
    const list = body.keys
      .map(({ kid, kty, n, e }) => ({ kid, kty, n, e }))
      .filter((key) => Object.values(key).every((value) => typeof value === "string"));
    keys = { list, at: now() };
    return list;
  }

  async function answer(ask: StoreAsk, purchase: string): Promise<unknown> {
    if (ask === "google_keys") return { keys: await googleKeys() };
    // `parse` drops every other field, so a new one never leaves here by itself.
    if (ask === "apple_check") return { purchase: PurchaseAnswer.parse(await options.apple!(purchase)) };
    if (ask === "google_charge") return { charge: StoreCharge.parse(await options.play!.readCharge(purchase)) };
    const found = await options.play!.verifySubscription(purchase);
    if (ask === "google_check") return { purchase: PurchaseAnswer.parse(found) };
    // Confirming tells Google that the plan was delivered. Only for a purchase Google itself calls paid and waiting.
    if (found.acknowledgementState === "pending") {
      if (found.state !== "active" && found.state !== "grace") throw new PurchaseRejected("confirm_not_paid");
      await options.play!.acknowledgeSubscription(purchase, found.productId);
    }
    return { confirmed: true };
  }

  return async (body) => {
    const ask = ASKS.find((name) => name === body?.ask);
    const store = !ask ? "unknown" : ask === "apple_check" ? "apple" : "google";
    const entry = (decision: StoreLogEntry["decision"], reason?: string) =>
      options.log({ event: "store", store, ask: ask ?? "unknown", decision, ...(reason ? { reason } : {}) });
    const refuse = (status: number, reason: string): StoreAnswer => {
      entry("refused", reason);
      return { status };
    };
    if (!body || !ask) return refuse(400, "malformed");
    const { purchase } = body;
    const allowed = ask === "google_keys" ? ["ask"] : ["ask", "purchase"];
    if (Object.keys(body).some((name) => !allowed.includes(name))) return refuse(400, "malformed");
    if (ask !== "google_keys" && (typeof purchase !== "string" || !PURCHASE_SHAPE[ask].test(purchase))) return refuse(400, "purchase");
    if (ask === "apple_check" ? !options.apple : ask !== "google_keys" && !options.play) return refuse(503, "not_configured");
    if (inFlight >= maxInFlight) {
      entry("failed", "too_many");
      return { status: 503 };
    }
    const cached = ask === "google_keys" && keys !== null && now() - keys.at < KEYS_LIFE_MS;
    inFlight += 1;
    try {
      const result = await answer(ask, typeof purchase === "string" ? purchase : "");
      if (!cached) entry("answered");
      return { status: 200, body: result };
    } catch (err) {
      if (err instanceof PurchaseRejected) {
        entry("answered", reasonOf(err));
        return { status: 200, body: { rejected: reasonOf(err) } };
      }
      const reason = err instanceof PlayUnavailable || err instanceof AppStoreUnavailable ? reasonOf(err) : "error";
      entry("failed", reason);
      return { status: 200, body: { unavailable: reason } };
    } finally {
      inFlight -= 1;
    }
  };
}

/** From this task's own settings. A store without them is refused, and the others work. */
export function storesFromEnv(env: NodeJS.ProcessEnv = process.env): Pick<StoreDeskOptions, "play" | "apple"> {
  const { PLAY_PACKAGE_NAME: packageName, PLAY_WIF_PROVIDER: provider, PLAY_SERVICE_ACCOUNT_EMAIL: serviceAccountEmail } = env;
  const { APPLE_IAP_BUNDLE_ID: bundleId, APPLE_IAP_KEY_P8: privateKey, APPLE_IAP_KEY_ID: keyId, APPLE_IAP_ISSUER_ID: issuerId } = env;
  const appAppleId = Number(env.APPLE_IAP_APP_ID);
  return {
    ...(packageName && provider && serviceAccountEmail
      ? {
          play: createPlayClient({
            packageName,
            transport: timed,
            // This task's own role only: never a key somebody left in the environment.
            getAccessToken: createFederatedTokenProvider({ provider, serviceAccountEmail, credentials: fromHttp(), transport: timed }),
          }),
        }
      : {}),
    ...(bundleId && privateKey && keyId && issuerId && Number.isSafeInteger(appAppleId) && appAppleId > 0
      ? {
          apple: createAppStoreStatusReader(
            { bundleId, appAppleId, allowSandbox: env.APPLE_IAP_ALLOW_SANDBOX === "true" },
            { privateKey, keyId, issuerId },
          ),
        }
      : {}),
  };
}
