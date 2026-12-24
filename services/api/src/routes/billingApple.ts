import type { FastifyInstance, FastifyRequest } from "fastify";
import { z } from "zod";
import { requireVerifiedEmail } from "../middleware/requireVerifiedEmail.js";
import { requireOwner, requireParent } from "../middleware/requireFamily.js";
import {
  PurchaseBoundElsewhere,
  findFamilyByStoreAccountId,
  findFamilyForPurchase,
  reverseRefund,
  storeAccountIdFor,
  type EntitlementState,
} from "../lib/entitlement.js";
import {
  createAppStoreClient,
  createAppStoreStatusReader,
  type AppStoreClient,
  type AppStoreClientOptions,
  type AppStorePurchase,
} from "../lib/billing/apple.js";
import { appStoreThroughExit } from "../lib/billing/storeExit.js";
import type { VerifiedPurchase } from "../lib/billing/google.js";
import { applyPurchase, effectiveAt, refundAppStorePurchase, type BillingLog } from "../lib/billing/apply.js";
import { PurchaseAlreadyOwned, PurchaseRejected, assertPurchaseBelongsToFamily } from "../lib/billing/google.js";
import { createRedisSeenMessages, type SeenMessages } from "../lib/billing/rtdn.js";
import { callersFamily } from "./billing.js";

/**
 * App Store purchases (ADR-0041 D2, issue #621). `POST /apple/verify` takes the signed transaction the
 * iPhone app got from StoreKit; `POST /apple/notifications` takes Apple's signed server notices, which keep
 * the plan current with no app involved. Both prove themselves by Apple's signature.
 */
export interface AppleBillingDeps {
  /** Injected by tests; by default built from the `APPLE_IAP_*` settings, or `null` when they are absent. */
  appStore?: AppStoreClient | null;
  seen?: SeenMessages;
  log?: BillingLog;
}

const VerifySchema = z.object({ signedTransaction: z.string().trim().min(1).max(32_768) });
const NoticeSchema = z.object({ signedPayload: z.string().min(1).max(262_144) });

const redisSeen = createRedisSeenMessages();

function optionsFromEnv(): AppStoreClientOptions | null {
  const bundleId = process.env.APPLE_IAP_BUNDLE_ID?.trim();
  const appAppleId = Number(process.env.APPLE_IAP_APP_ID);
  if (!bundleId || !Number.isSafeInteger(appAppleId) || appAppleId <= 0) return null;
  return { bundleId, appAppleId, allowSandbox: process.env.APPLE_IAP_ALLOW_SANDBOX === "true" };
}

function clientFromEnv(): AppStoreClient | null {
  const options = optionsFromEnv();
  return options && createAppStoreClient(options);
}

/**
 * For the re-check job (#815). Production's API asks through the closed exit, which alone holds the key
 * (`check-production-taskdef.mjs`). Elsewhere null without the key.
 */
export function statusReaderFromEnv(): ((storeRef: string) => Promise<VerifiedPurchase>) | null {
  const options = optionsFromEnv();
  const exit = process.env.OSRA_PUSH_SENDER_URL;
  if (options && exit) return appStoreThroughExit(exit);
  const privateKey = process.env.APPLE_IAP_KEY_P8;
  const keyId = process.env.APPLE_IAP_KEY_ID?.trim();
  const issuerId = process.env.APPLE_IAP_ISSUER_ID?.trim();
  if (!options || !privateKey || !keyId || !issuerId) return null;
  return createAppStoreStatusReader(options, { privateKey, keyId, issuerId });
}

export async function appleBillingRoutes(app: FastifyInstance, opts: AppleBillingDeps = {}): Promise<void> {
  const appStore = opts.appStore === undefined ? clientFromEnv() : opts.appStore;
  const seen = opts.seen ?? redisSeen;
  const loggerFor = (req: FastifyRequest): BillingLog =>
    opts.log ?? ((event, fields) => req.log.warn(fields ?? {}, event));

  /** Owner-only, like the Play route: the family owner is who buys (ADR-0041 D1). */
  app.post("/apple/verify", { preHandler: [requireParent, requireOwner, requireVerifiedEmail] }, async (req, reply) => {
    const log = loggerFor(req);
    const parsed = VerifySchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const familyId = await callersFamily(req, reply);
    if (!familyId) return reply;
    if (!appStore) {
      log("billing.apple.not_configured");
      return reply.code(503).send({ error: "app_store_unavailable" });
    }

    let purchase: AppStorePurchase;
    let state: EntitlementState;
    try {
      purchase = await appStore.verifyTransaction(parsed.data.signedTransaction);
      assertPurchaseBelongsToFamily(await storeAccountIdFor(familyId), purchase);
      const bound = await findFamilyForPurchase("app_store", purchase.storeRef);
      if (bound && bound !== familyId) throw new PurchaseAlreadyOwned("bound_to_another_family");
      const at = effectiveAt(purchase.signedAt);
      if (purchase.state === "refunded") {
        await refundAppStorePurchase(purchase, at);
        state = "refunded";
      } else if (purchase.state === "expired" && bound) {
        // The app cannot see grace or a failed payment: its last transaction only looks expired. For a
        // purchase we already follow, Apple's notices end the plan, never the app.
        state = "expired";
      } else {
        state = await applyPurchase("app_store", purchase, familyId, "verify", at, log);
      }
    } catch (err) {
      if (err instanceof PurchaseRejected) {
        log("billing.apple.verify_rejected", { reason: err.reason });
        return reply.code(400).send({ error: err.code });
      }
      if (err instanceof PurchaseAlreadyOwned || err instanceof PurchaseBoundElsewhere) {
        log("billing.apple.foreign_purchase");
        return reply.code(403).send({ error: "purchase_owned_by_another_family" });
      }
      log("billing.apple.entitlement_failed", { familyId, error: (err as Error).message });
      return reply.code(503).send({ error: "entitlement_unavailable" });
    }

    return reply.code(200).send({
      state,
      source: "app_store",
      productId: purchase.productId,
      expiresAt: purchase.expiryTime,
      autoRenews: purchase.autoRenews,
    });
  });

  /** Apple retries anything but a 2xx, so 503 means "send it again" and a refusal is final. */
  app.post("/apple/notifications", async (req, reply) => {
    const log = loggerFor(req);
    if (!appStore) {
      log("billing.apple.not_configured");
      return reply.code(503).send({ error: "app_store_unavailable" });
    }
    const parsed = NoticeSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "malformed_notification" });

    let notice: Awaited<ReturnType<AppStoreClient["verifyNotice"]>>;
    try {
      notice = await appStore.verifyNotice(parsed.data.signedPayload);
    } catch (err) {
      log("billing.apple.notice_rejected", { reason: err instanceof PurchaseRejected ? err.reason : "error" });
      return reply.code(401).send({ error: "invalid_notification" });
    }

    const { purchase, type } = notice;
    const messageId = `apple:${notice.id}`;
    if (!purchase) {
      log("billing.apple.notice_without_subscription", { messageId, type });
      return reply.code(204).send();
    }
    if (!(await seen.claim(messageId))) {
      log("billing.apple.notice_duplicate", { messageId });
      return reply.code(204).send();
    }

    try {
      const at = effectiveAt(purchase.signedAt);
      if (purchase.state === "refunded") {
        const refunded = await refundAppStorePurchase(purchase, at);
        log("billing.apple.refunded", { messageId, bound: refunded !== null });
        return reply.code(204).send();
      }
      const accountId = purchase.familyIdFromObfuscatedAccountId;
      const familyId =
        (await findFamilyForPurchase("app_store", purchase.storeRef)) ??
        (accountId ? await findFamilyByStoreAccountId(accountId) : null);
      const reversal = type === "REFUND_REVERSED";
      if (!familyId) {
        if (reversal) await reverseRefund("app_store", purchase.periodRef, at);
        log("billing.apple.unknown_purchase", { messageId, type });
        return reply.code(204).send();
      }
      const cause = [type, notice.subtype].filter(Boolean).join(":").toLowerCase();
      await applyPurchase("app_store", purchase, familyId, cause, at, log, reversal ? { reversesRefund: true } : {});
      return reply.code(204).send();
    } catch (err) {
      await seen.release(messageId).catch(() => undefined);
      log("billing.apple.notice_failed", { messageId, error: (err as Error).message });
      return reply.code(503).send({ error: "notification_retry" });
    }
  });
}
