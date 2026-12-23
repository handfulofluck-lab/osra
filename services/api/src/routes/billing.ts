import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { requireVerifiedEmail } from "../middleware/requireVerifiedEmail.js";
import { z } from "zod";
import { fromHttp } from "@aws-sdk/credential-provider-http";
import { prisma } from "../db.js";
import { requireOwner, requireParent } from "../middleware/requireFamily.js";
import {
  PurchaseBoundElsewhere,
  findFamilyByStoreAccountId,
  findFamilyForPurchase,
  isGranting,
  refundEntitlement,
  storeAccountIdFor,
  type EntitlementState,
} from "../lib/entitlement.js";
import { applyPurchase, effectiveAt, type BillingLog as Log } from "../lib/billing/apply.js";
import {
  PlayUnavailable,
  PurchaseAlreadyOwned,
  PurchaseRejected,
  assertPurchaseBelongsToFamily,
  createPlayClient,
  type PlayClient,
  type VerifiedPurchase,
} from "../lib/billing/google.js";
import { createFederatedTokenProvider } from "../lib/billing/googleFederation.js";
import {
  MalformedNotification,
  createGoogleOidcVerifier,
  createRedisSeenMessages,
  decodeNotification,
  notificationCause,
  type OidcVerifier,
  type SeenMessages,
} from "../lib/billing/rtdn.js";

/**
 * Play Billing verification and real-time developer notifications (ADR-0041 D2, issue #620).
 *
 * `POST /google/verify` is the parent app's half: it proves a purchase token is real, that it belongs
 * to the caller's family, acknowledges it so Play does not refund it, and reports the state through
 * the entitlement seam. `POST /google/rtdn` is Google's half: a Pub/Sub push, authenticated by the
 * OIDC token rather than by a parent session, that keeps the plan current with no app involved.
 *
 * Neither route reads or writes a billing table. Everything the plan means goes through
 * `lib/entitlement.ts`, which is B1's (#619) to replace behind the same calls.
 */

/** What a route needs from outside; every field is optional so `app.register(billingRoutes)` works. */
export interface BillingDeps {
  /**
   * The Play client, or `null` for "not configured". Injected by tests; by default built from
   * `PLAY_PACKAGE_NAME`, `PLAY_WIF_PROVIDER` and `PLAY_SERVICE_ACCOUNT_EMAIL`.
   */
  play?: PlayClient | null;
  /** Pub/Sub OIDC verifier. Injected by tests; by default built from the two `PLAY_RTDN_*` names. */
  verifyPushToken?: OidcVerifier;
  /** RTDN dedupe set. Injected by tests; by default Redis (`SET NX`). */
  seen?: SeenMessages;
  /** Structured log sink. Injected by tests so "ignored, and logged" is assertable. */
  log?: (event: string, fields?: Record<string, unknown>) => void;
}

const VerifySchema = z.object({
  purchaseToken: z.string().trim().min(1).max(4096),
  productId: z.string().trim().min(1).max(200),
});

/** The Pub/Sub push envelope. Extra members are ignored: Google adds fields over time. */
const RtdnEnvelopeSchema = z
  .object({
    message: z
      .object({
        data: z.string().min(1),
        messageId: z.string().min(1).max(200),
      })
      .passthrough(),
    subscription: z.string().optional(),
  })
  .passthrough();

const redisSeen = createRedisSeenMessages();

/** Built once per process so the verifier's certificate cache survives a burst of pushes. */
let envVerifier: OidcVerifier | null = null;
let envPlay: Promise<PlayClient | null> | null = null;

function loggerFor(opts: BillingDeps, req: FastifyRequest): Log {
  return opts.log ?? ((event, fields) => req.log.warn(fields ?? {}, event));
}

function bearerToken(header: string | undefined): string | null {
  if (!header) return null;
  const [scheme, ...rest] = header.trim().split(/\s+/);
  if (scheme?.toLowerCase() !== "bearer") return null;
  const token = rest.join("");
  return token.length > 0 ? token : null;
}

function pushVerifier(opts: BillingDeps): OidcVerifier | null {
  if (opts.verifyPushToken) return opts.verifyPushToken;
  const audience = process.env.PLAY_RTDN_AUDIENCE?.trim();
  const serviceAccountEmail = process.env.PLAY_RTDN_SERVICE_ACCOUNT_EMAIL?.trim();
  if (!audience || !serviceAccountEmail) return null;
  envVerifier ??= createGoogleOidcVerifier({ audience, serviceAccountEmail });
  return envVerifier;
}

/**
 * The Play client from the environment, or `null` when this deployment has no Play settings, which is a 503
 * rather than a guess. None of the three settings is a secret: access comes from this task's own AWS role
 * (`googleFederation.ts`, #685), and no Google key exists anywhere.
 */
async function buildEnvPlay(log: Log): Promise<PlayClient | null> {
  const packageName = process.env.PLAY_PACKAGE_NAME?.trim();
  const provider = process.env.PLAY_WIF_PROVIDER?.trim();
  const serviceAccountEmail = process.env.PLAY_SERVICE_ACCOUNT_EMAIL?.trim();
  if (!packageName || !provider || !serviceAccountEmail) {
    log("billing.play.not_configured", {
      missing: [
        !packageName && "PLAY_PACKAGE_NAME",
        !provider && "PLAY_WIF_PROVIDER",
        !serviceAccountEmail && "PLAY_SERVICE_ACCOUNT_EMAIL",
      ].filter(Boolean),
    });
    return null;
  }
  // The task role only: never a key somebody left in the environment.
  const getAccessToken = createFederatedTokenProvider({ provider, serviceAccountEmail, credentials: fromHttp() });
  return createPlayClient({ packageName, getAccessToken });
}

async function resolvePlay(opts: BillingDeps, log: Log): Promise<PlayClient | null> {
  if (opts.play !== undefined) return opts.play;
  envPlay ??= buildEnvPlay(log).catch((err: unknown) => {
    // A failed secret fetch is not cached: the next request tries again rather than staying dark.
    envPlay = null;
    throw err;
  });
  return envPlay;
}

/** One status per typed refusal: 400 forged, 403 another family's, 503 Play's own trouble. */
function refusal(reply: FastifyReply, log: Log, err: unknown) {
  if (err instanceof PurchaseRejected) {
    log("billing.verify.rejected", { reason: err.reason });
    return reply.code(400).send({ error: err.code });
  }
  if (err instanceof PurchaseAlreadyOwned) {
    log("billing.verify.foreign_purchase", { reason: err.reason });
    return reply.code(403).send({ error: err.code });
  }
  if (err instanceof PlayUnavailable) {
    log("billing.verify.play_unavailable", { reason: err.reason });
    return reply.code(503).send({ error: err.code });
  }
  throw err as Error;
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
async function acknowledgeIfPending(play: PlayClient, purchase: VerifiedPurchase, applied: EntitlementState, path: "verify" | "rtdn", log: Log): Promise<void> {
  if (purchase.acknowledgementState !== "pending" || !isGranting(purchase.state) || !isGranting(applied)) return;
  try {
    await play.acknowledgeSubscription(purchase.storeRef, purchase.productId);
    log(`billing.${path}.acknowledged`, { productId: purchase.productId });
  } catch (err) {
    log(`billing.${path}.acknowledge_failed`, { productId: purchase.productId, error: (err as Error).message });
  }
}

/**
 * The signed-in parent's family, or `null` after answering the refusal. The token's `familyId` is a snapshot
 * from minting time; the Parent row is authoritative, the same rule `requireFamily` applies. A stale claim
 * must not decide which family a plan is written to.
 */
export async function callersFamily(req: FastifyRequest, reply: FastifyReply): Promise<string | null> {
  const user = req.user as { sub?: string; familyId?: string };
  const parent = user.sub
    ? await prisma.parent.findUnique({ where: { id: user.sub }, select: { familyId: true } })
    : null;
  if (!parent) {
    await reply.code(401).send({ error: "unauthorized" });
    return null;
  }
  if (user.familyId && user.familyId !== parent.familyId) {
    await reply.code(403).send({ error: "forbidden" });
    return null;
  }
  return parent.familyId;
}

export async function billingRoutes(app: FastifyInstance, opts: BillingDeps = {}): Promise<void> {
  /**
   * Owner-only (ADR-0014 roles, ADR-0041 D1: "who buys: the family owner"). A co-parent or guardian
   * gets 403 `owner_role_required` from `requireOwner` before any Play call is made.
   */
  app.post("/google/verify", { preHandler: [requireParent, requireOwner, requireVerifiedEmail] }, async (req, reply) => {
    const log = loggerFor(opts, req);
    const parsed = VerifySchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    const familyId = await callersFamily(req, reply);
    if (!familyId) return reply;

    let play: PlayClient | null;
    try {
      play = await resolvePlay(opts, log);
    } catch (err) {
      log("billing.play.unavailable", { error: (err as Error).message });
      return reply.code(503).send({ error: "play_unavailable" });
    }
    if (!play) return reply.code(503).send({ error: "play_unavailable" });

    let purchase: VerifiedPurchase;
    try {
      purchase = await play.verifySubscription(parsed.data.purchaseToken);
      // The account id is the family's stored value (B1), not something this server derives.
      assertPurchaseBelongsToFamily(await storeAccountIdFor(familyId), purchase);
    } catch (err) {
      return refusal(reply, log, err);
    }

    // The body's productId is what the client believes it bought; a mismatch means the request and the
    // purchase describe different things, which is a refusal rather than something to reconcile.
    if (purchase.productId !== parsed.data.productId) {
      log("billing.verify.product_mismatch", { productId: purchase.productId });
      return reply.code(400).send({ error: "purchase_rejected" });
    }

    let state: EntitlementState;
    try {
      state = await applyPurchase("google_play", purchase, familyId, "verify", new Date().toISOString(), log);
    } catch (err) {
      if (err instanceof PurchaseBoundElsewhere) return refusal(reply, log, new PurchaseAlreadyOwned("bound_to_another_family"));
      log("billing.verify.entitlement_failed", { familyId, error: (err as Error).message });
      return reply.code(503).send({ error: "entitlement_unavailable" });
    }
    await acknowledgeIfPending(play, purchase, state, "verify", log);

    return reply.code(200).send({
      state,
      source: "google_play",
      productId: purchase.productId,
      expiresAt: purchase.expiryTime,
      autoRenews: purchase.autoRenews,
    });
  });

  /**
   * The Pub/Sub push. No parent session: the OIDC token **is** the authentication, and it is verified
   * before the body is looked at.
   *
   * The state never comes from the notification type. Every push re-fetches `subscriptionsv2` and takes
   * Play's answer as the truth; the type only names the `cause`. A push whose Play call fails answers
   * 503 so Pub/Sub retries — the alternative, a 204, would lose a renewal for good.
   */
  app.post("/google/rtdn", async (req, reply) => {
    const log = loggerFor(opts, req);

    const verifier = pushVerifier(opts);
    if (!verifier) {
      log("billing.rtdn.not_configured", {});
      return reply.code(503).send({ error: "rtdn_not_configured" });
    }
    const token = bearerToken(req.headers.authorization);
    if (!token) return reply.code(401).send({ error: "invalid_push_token" });
    try {
      await verifier(token);
    } catch (err) {
      log("billing.rtdn.bad_push_token", { reason: (err as Error).message });
      return reply.code(401).send({ error: "invalid_push_token" });
    }

    const parsed = RtdnEnvelopeSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "malformed_notification" });
    const { data, messageId } = parsed.data.message;

    let notification: ReturnType<typeof decodeNotification>;
    try {
      notification = decodeNotification(data);
    } catch (err) {
      if (!(err instanceof MalformedNotification)) throw err;
      log("billing.rtdn.malformed", { messageId, reason: err.reason });
      return reply.code(400).send({ error: "malformed_notification" });
    }

    const seen = opts.seen ?? redisSeen;
    // Claimed before any work: a redelivery of a message we already applied changes nothing at all.
    if (!(await seen.claim(messageId))) {
      log("billing.rtdn.duplicate", { messageId });
      return reply.code(204).send();
    }

    try {
      // #692: a refund arrives as a voided purchase, not a subscription notification. ADR-0041 D3's rule is
      // one rule — a revocation, a refund and a chargeback all end access when we learn of it.
      // Every renewal has its own order under one token, so Play is asked which order is current: only a refund of
      // that one ends the plan. For an earlier one the family has paid since, and Play's current state counts
      // (osra-security#230).
      const voided = notification.voidedPurchaseNotification;
      // `productType` 2 is a one-time product: voiding it must not touch a family plan. Only a subscription
      // (1) or an unstated type — which Play only omits on older payloads — can revoke one.
      if (voided && voided.productType === 2) {
        log("billing.rtdn.voided_non_subscription", { messageId, productType: 2 });
        return reply.code(204).send();
      }
      if (voided && (voided.purchaseToken ?? "") !== "") {
        const token = voided.purchaseToken!;
        const askedAt = new Date().toISOString();
        let play: PlayClient | null = null;
        let current: VerifiedPurchase | null = null;
        // Without a family there is no plan to end: the named order is remembered, and nothing needs asking.
        if (!voided.orderId || (await findFamilyForPurchase("google_play", token))) {
          play = await resolvePlay(opts, log);
          if (!play) {
            await seen.release(messageId).catch(() => undefined);
            log("billing.rtdn.play_unavailable", { messageId });
            return reply.code(503).send({ error: "play_unavailable" });
          }
          try {
            current = await play.verifySubscription(token);
          } catch (err) {
            if (err instanceof PlayUnavailable) {
              await seen.release(messageId).catch(() => undefined);
              log("billing.rtdn.play_unavailable", { messageId, reason: err.reason });
              return reply.code(503).send({ error: "play_unavailable" });
            }
            // Play no longer knows the token, so no later order can be paid: the refund ends it.
            if (!(err instanceof PurchaseRejected)) throw err;
            log("billing.rtdn.purchase_rejected", { messageId, reason: err.reason });
          }
        }
        const order = voided.orderId || current?.periodRef;
        const earlier = !!current?.periodRef && order !== current.periodRef;
        const familyId = await refundEntitlement({
          source: "google_play",
          productId: voided.productId ?? "",
          expiresAt: null,
          autoRenews: false,
          storeRef: token,
          ...(order ? { periodRef: order } : {}),
          ...(earlier ? { rememberOnly: true as const } : {}),
          effectiveAt: effectiveAt(notification.eventTimeMillis),
          cause: "voided_purchase",
        });
        if (!familyId) {
          // No family yet, but the refund is remembered, so a later verify cannot grant this purchase.
          log("billing.rtdn.unknown_refund", { messageId });
          return reply.code(204).send();
        }
        if (play && current && earlier) {
          const applied = await applyPurchase("google_play", current, familyId, "earlier_order_refunded", askedAt, log);
          await acknowledgeIfPending(play, current, applied, "rtdn", log);
          log("billing.rtdn.earlier_order_refunded", { messageId, orderId: voided.orderId ?? null });
          return reply.code(204).send();
        }
        log("billing.rtdn.refunded", { messageId, orderId: voided.orderId ?? null });
        return reply.code(204).send();
      }

      const sub = notification.subscriptionNotification;
      if (!sub?.purchaseToken) {
        log("billing.rtdn.no_subscription", { messageId, packageName: notification.packageName ?? null });
        return reply.code(204).send();
      }

      const play = await resolvePlay(opts, log);
      if (!play) {
        await seen.release(messageId).catch(() => undefined);
        log("billing.rtdn.play_unavailable", { messageId });
        return reply.code(503).send({ error: "play_unavailable" });
      }

      let purchase: VerifiedPurchase;
      try {
        purchase = await play.verifySubscription(sub.purchaseToken);
      } catch (err) {
        if (err instanceof PlayUnavailable) {
          // Play's fault: hand the claim back and let Pub/Sub bring the message again.
          await seen.release(messageId).catch(() => undefined);
          log("billing.rtdn.play_unavailable", { messageId, reason: err.reason });
          return reply.code(503).send({ error: "play_unavailable" });
        }
        if (err instanceof PurchaseRejected) {
          // Play does not know this token. Retrying cannot change that, so it is acknowledged and logged.
          log("billing.rtdn.purchase_rejected", { messageId, reason: err.reason });
          return reply.code(204).send();
        }
        throw err;
      }

      // A plan change, a resubscribe in Play or a payment that cleared late makes a token no app has sent
      // us. The purchase names its family by the opaque id only that family's owner is given.
      const accountId = purchase.familyIdFromObfuscatedAccountId;
      const familyId =
        (await findFamilyForPurchase("google_play", sub.purchaseToken)) ??
        (accountId ? await findFamilyByStoreAccountId(accountId) : null);
      if (!familyId) {
        log("billing.rtdn.unknown_purchase", { messageId, type: sub.notificationType ?? null });
        return reply.code(204).send();
      }

      const { cause, known } = notificationCause(sub.notificationType);
      if (!known) log("billing.rtdn.unknown_type", { messageId, type: sub.notificationType ?? null, cause });

      const applied = await applyPurchase("google_play", purchase, familyId, cause, effectiveAt(notification.eventTimeMillis), log);
      await acknowledgeIfPending(play, purchase, applied, "rtdn", log);
      return reply.code(204).send();
    } catch (err) {
      // The claim is handed back so the store's retry of this same message can still land.
      await seen.release(messageId).catch(() => undefined);
      log("billing.rtdn.failed", { messageId, error: (err as Error).message });
      return reply.code(503).send({ error: "rtdn_retry" });
    }
  });
}
