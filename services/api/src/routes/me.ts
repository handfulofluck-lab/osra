import type { FastifyInstance } from "fastify";
import { Prisma } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { requireParent } from "../middleware/requireFamily.js";
import { refusedAfterReset } from "../lib/resetWait.js";
import { SUGGESTIVE_SITE_CATEGORY, suggestiveSiteAlertsEnabled } from "../lib/siteNames.js";
import { registerParentPushToken, type ParentSessionClaims } from "../lib/sessions.js";
import { confirmedOutside } from "../lib/restoreRecord.js";
import { ReauthSchema, checkReauth, consentHeldElsewhere, eraseParentAccount } from "../lib/accountDeletion.js";
import { TRAINING_CONSENT_PURPOSE, lockTrainingParent, purgeTrainingFeedbackForParent } from "../lib/trainingFeedback.js";
import { AUTH_RATE_LIMIT } from "../lib/rateLimits.js";
import {
  LOCKED_NOTIFICATION_CATEGORIES,
  NOTIFICATION_CATEGORIES,
  NOTIFICATION_LEVELS,
  NotificationLevelsWriteSchema,
  effectiveLevels,
  mergeLevels,
  readOnSince,
  stampOnSince,
} from "../lib/notificationLevels.js";
import { approval1Enabled, consentCopyFor } from "../lib/consentCopy.js";
import { appPublicUrl, getEmailSender } from "../lib/email/index.js";
import { emailVerificationEmail } from "../lib/email/templates.js";
import {
  EmailVerificationResendError,
  dropEmailVerificationLink,
  issueEmailVerificationLinkIfUnverified,
} from "../lib/emailVerification.js";
import {
  AI_IMPROVEMENT_PURPOSE,
  AUTH_EVENT_AUTHENTICATED_SESSION,
  REACCEPT_SURFACE,
  TERMS_PURPOSE,
  consentHistory,
  consentWriteFor,
  currentConsents,
  recordConsent,
} from "../lib/parentConsent.js";

/** ADR-0059 D2: where an app tick happened. Sign-up uses `app_signup`, written by the register route. */
const SETTINGS_SURFACE = "app_settings";

/**
 * Parent-self routes (Phase 2a): push-token registry for the signed-in parent, and (#442) deleting
 * one's own account.
 * A token belongs to one parent; re-registering an existing token (new install, token refresh
 * on the same device, or a second parent logging in on that phone) moves it to the caller.
 */

const PushTokenSchema = z.object({
  token: z.string().min(20).max(4096),
  platform: z.enum(["android", "ios", "web"]),
  appVersion: z.string().max(40).optional(),
});

type AuthedUser = ParentSessionClaims & { sub: string; familyId: string };

/** ADR-0059 D3: a write from the app. The version and locale are the wording the parent was shown. */
const ConsentWriteSchema = z.object({
  granted: z.boolean(),
  textVersion: z.string().min(1).max(64),
  locale: z.string().min(2).max(16),
});

function visibleNotificationCategories() {
  return suggestiveSiteAlertsEnabled()
    ? NOTIFICATION_CATEGORIES
    : NOTIFICATION_CATEGORIES.filter((category) => category !== SUGGESTIVE_SITE_CATEGORY);
}

export async function meRoutes(app: FastifyInstance) {
  app.post("/email-verification/resend", {
    preHandler: requireParent,
    config: { rateLimit: AUTH_RATE_LIMIT },
  }, async (req, reply) => {
    // Cooldown, cap, already confirmed and sent all get this one answer (ADR-0051 §1).
    const accept = () => reply.code(202).send({ accepted: true, verificationRequired: true });
    // #2251: only when a link was due and could not be sent, so the app doesn't say one is on its way. The
    // account is the caller's own, so this tells nothing about another address.
    const notSent = () => reply.code(503).send({ error: "verification_unavailable" });
    const user = req.user as AuthedUser;
    let issued;
    try {
      issued = await issueEmailVerificationLinkIfUnverified(user.sub);
    } catch (err) {
      if (err instanceof EmailVerificationResendError) return accept();
      req.log.warn("email verification resend issuance failed");
      return notSent();
    }
    if (!issued) return accept();

    const link = `${appPublicUrl()}/verify-email?token=${encodeURIComponent(issued.rawToken)}`;
    let delivered = false;
    let reason = "threw";
    try {
      const sent = await getEmailSender().send(emailVerificationEmail(issued.recipientEmail, { link }));
      delivered = sent.ok;
      if (!sent.ok) reason = sent.reason;
    } catch {
      delivered = false;
    }
    if (!delivered) {
      // #1450: masked provider reason, as at registration.
      req.log.warn({ reason }, "email verification resend failed; dropping the unsent link");
      await dropEmailVerificationLink(user.sub, issued.id).catch(() => {
        req.log.warn("unsent email verification resend cleanup failed");
      });
      return notSent();
    }
    return accept();
  });

  app.post("/push-token", { preHandler: requireParent }, async (req, reply) => {
    const parsed = PushTokenSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const { token, platform, appVersion } = parsed.data;
    const row = await registerParentPushToken({ user, token, platform, appVersion });
    if (!row) {
      return reply.code(401).send({ error: "session_revoked" });
    }
    return reply.code(201).send({ id: row.id, platform: row.platform, registeredAt: row.createdAt });
  });

  /**
   * Settings > Notifications: this parent's level per alert category (lib/notificationLevels.ts). The
   * answer lists every available category with its effective level, plus which ones are locked, so the app
   * draws the screen from the server and never invents a category the server does not raise.
   */
  app.get("/notification-levels", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({
      where: { id: user.sub },
      select: { notificationLevels: true, notificationLevelsOnSince: true, role: true, permissions: true },
    });
    if (!parent) return reply.code(404).send({ error: "not_found" });
    const prefs = await prisma.digestPrefs.findUnique({ where: { familyId: user.familyId } });
    return {
      categories: visibleNotificationCategories(),
      levels: effectiveLevels(parent.notificationLevels),
      // Per category, when it was last turned back on from "in the app only": the Android catch-up skips any
      // alert created before then, so an alert decided "in the app only" never pops up later (ADR-0058).
      onSince: readOnSince(parent.notificationLevelsOnSince),
      locked: LOCKED_NOTIFICATION_CATEGORIES,
      allowedLevels: NOTIFICATION_LEVELS,
      // Fable review: the screen must not promise "with sound" when nothing will arrive. The family-wide
      // digest switch mutes routine pushes for everyone (notify.ts), and a guardian without `alerts` is
      // never pushed an alert at all (ADR-0014 amendment).
      familyPushMuted: prefs?.pushEnabled === false,
      receivesAlerts: parent.role !== "guardian" || (parent.permissions ?? []).includes("alerts"),
    };
  });

  /** A partial write: only the named categories change. Locked, unavailable or unknown categories answer 400. */
  app.put("/notification-levels", { preHandler: requireParent }, async (req, reply) => {
    const parsed = NotificationLevelsWriteSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    if (Object.hasOwn(parsed.data.levels, SUGGESTIVE_SITE_CATEGORY) && !suggestiveSiteAlertsEnabled()) {
      return reply.code(400).send({ error: "invalid_category" });
    }
    const user = req.user as AuthedUser;
    // Read and write in one Serializable transaction so two quick toggles on two rows cannot overwrite each
    // other (a concurrent writer fails and the app reverts that one row and says so).
    const stored = await prisma.$transaction(async (tx) => {
      const parent = await tx.parent.findUnique({
        where: { id: user.sub },
        select: { notificationLevels: true, notificationLevelsOnSince: true },
      });
      if (!parent) return null;
      const merged = mergeLevels(parent.notificationLevels, parsed.data.levels);
      const onSince = stampOnSince(parent.notificationLevelsOnSince, parent.notificationLevels, parsed.data.levels, new Date());
      await tx.parent.update({
        where: { id: user.sub },
        data: { notificationLevels: merged, notificationLevelsOnSince: onSince },
      });
      return { merged, onSince };
    }, { isolationLevel: Prisma.TransactionIsolationLevel.Serializable });
    if (stored === null) return reply.code(404).send({ error: "not_found" });
    return {
      categories: visibleNotificationCategories(),
      levels: effectiveLevels(stored.merged),
      onSince: stored.onSince,
      locked: LOCKED_NOTIFICATION_CATEGORIES,
      allowedLevels: NOTIFICATION_LEVELS,
    };
  });

  /** Called on logout so a shared phone stops receiving the previous parent's alerts. */
  app.delete("/push-token", { preHandler: requireParent }, async (req, reply) => {
    const parsed = z.object({ token: z.string().min(1) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const result = await prisma.parentPushToken.deleteMany({ where: { token: parsed.data.token, parentId: user.sub } });
    return { removed: result.count };
  });

  app.get("/push-tokens", { preHandler: requireParent }, async (req) => {
    const user = req.user as AuthedUser;
    const { parent, rows } = await prisma.$transaction(
      async (tx) => {
        const p = await tx.parent.findUnique({ where: { id: user.sub }, select: { sessionVersion: true } });
        const list = await tx.parentPushToken.findMany({
          where: { parentId: user.sub },
          select: { id: true, platform: true, appVersion: true, sessionVersion: true, createdAt: true, lastSeenAt: true },
          orderBy: { lastSeenAt: "desc" },
        });
        return { parent: p, rows: list };
      },
      { isolationLevel: Prisma.TransactionIsolationLevel.RepeatableRead },
    );
    const minVersion = typeof parent?.sessionVersion === "number" ? parent.sessionVersion : 0;
    const tokens = rows
      .filter((r) => (typeof r.sessionVersion === "number" ? r.sessionVersion : 0) >= minVersion)
      .map(({ id, platform, appVersion, createdAt, lastSeenAt }) => ({ id, platform, appVersion, createdAt, lastSeenAt }));
    return { tokens };
  });

  /**
   * ADR-0059 D3/D4 / #846 part A step 3: the parent's own consent state, with the copy to show.
   *
   * `requiresAcceptance` is the re-accept signal D6 asks for: an account created before step 2 — or one
   * whose `terms_privacy` row predates a wording change — has no granted row at the version served today,
   * and the app blocks on the re-accept screen until it does. The server decides that, not the app, so a
   * phone with a stale copy cannot decide it has already agreed.
   */
  app.get("/consents", { preHandler: requireParent }, async (req) => {
    const user = req.user as AuthedUser;
    const current = await currentConsents(user.sub);
    // Ahmed's B1 on #886: the copy served here must be the copy a later write records the hash of. Serving
    // English and writing Arabic would put the Arabic hash beside text the parent never saw.
    const requested = (req.query as { locale?: unknown } | undefined)?.locale;
    const copy = consentCopyFor(typeof requested === "string" ? requested : undefined);
    const terms = current[TERMS_PURPOSE];
    const purposes: Array<Record<string, unknown>> = [
      {
        key: TERMS_PURPOSE,
        required: true,
        granted: terms?.granted ?? false,
        at: terms?.at ?? null,
        textVersion: terms?.textVersion ?? null,
        copy: copy.purposes[0],
      },
    ];
    // #1305 F1: box 2 is listed only while the copy offers it (its switch is on), so Settings can show the
    // parent's current choice and let them switch it off. It is optional: it never sets `requiresAcceptance`.
    const aiCopy = copy.purposes.find((entry) => entry.key === AI_IMPROVEMENT_PURPOSE);
    if (aiCopy) {
      const ai = current[AI_IMPROVEMENT_PURPOSE];
      purposes.push({
        key: AI_IMPROVEMENT_PURPOSE,
        required: false,
        granted: ai?.granted ?? false,
        at: ai?.at ?? null,
        textVersion: ai?.textVersion ?? null,
        copy: aiCopy,
      });
    }
    return {
      requiresAcceptance: !(terms?.granted === true && terms.textVersion === copy.textVersion),
      purposes,
      ...(copy.approval1 ? { approval1: copy.approval1 } : {}),
    };
  });

  /** ADR-0059 D3: the parent's own rows, oldest and newest alike — a data-subject answer, not a UI feed. */
  app.get("/consents/history", { preHandler: requireParent }, async (req) => {
    const user = req.user as AuthedUser;
    return { items: await consentHistory(user.sub) };
  });

  /**
   * ADR-0059 D3/D5/D8: tick a purpose from the app. Withdrawing the terms is account deletion, and the two
   * parked purposes are refused while their switches are off — both by name, so the app can say why.
   * `ai_improvement` accepts grant and withdrawal while `CONSENT_AI_IMPROVEMENT_VISIBLE=true` (#1305 F1).
   */
  app.put("/consents/:purpose", { preHandler: requireParent }, async (req, reply) => {
    const parsed = ConsentWriteSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const { purpose } = req.params as { purpose: string };
    const write = consentWriteFor({ purpose, ...parsed.data });
    if (!write.ok) return reply.code(400).send({ error: write.reason });
    const clientVersion = (req as unknown as { client?: { version?: string } }).client?.version ?? null;
    const surface = purpose === TERMS_PURPOSE && approval1Enabled() ? REACCEPT_SURFACE : SETTINGS_SURFACE;
    let region: string | null = null;
    try {
      const fam = await prisma.family.findUnique({ where: { id: user.familyId }, select: { region: true } });
      region = fam?.region ?? null;
    } catch {
      region = null;
    }
    const recordCtx = { authEvent: AUTH_EVENT_AUTHENTICATED_SESSION, region };
    const { recorded } =
      purpose === TRAINING_CONSENT_PURPOSE && write.action === "withdrawn"
        ? await prisma.$transaction(async (tx) => {
            if (!(await lockTrainingParent(user.sub, tx))) throw new Error("parent_not_found");
            const res = await recordConsent(
              user.sub,
              { purpose, ...parsed.data },
              write.fields,
              write.action,
              surface,
              clientVersion,
              tx,
              recordCtx,
            );
            await purgeTrainingFeedbackForParent(user.sub, tx);
            return res;
          })
        : await recordConsent(
            user.sub,
            { purpose, ...parsed.data },
            write.fields,
            write.action,
            surface,
            clientVersion,
            prisma,
            recordCtx,
          );
    // 201 when a row was appended; 200 when the newest row already said exactly this (Ahmed's N1).
    return reply
      .code(recorded ? 201 : 200)
      .send({ purpose, granted: write.action === "granted", textVersion: write.fields.textVersion, recorded });
  });

  /**
   * #442 (Play account deletion): a co-parent or guardian deletes their own account — their `Parent`
   * row and the rows that are theirs alone. The family and the children stay. The owner deletes the
   * whole family instead (`DELETE /v1/family`), so here they get `409 owner_must_delete_family`:
   * ownership transfer is a later feature, and a family with no owner could not be managed or deleted.
   *
   * Same re-authentication as the family deletion: `{ password, mfaCode? }`, `401 reauth_failed`, and
   * `409 consent_records_held` for a parent who gave consent in an earlier family (`consentHeldElsewhere`).
   */
  app.delete("/", { preHandler: requireParent, config: { rateLimit: AUTH_RATE_LIMIT } }, async (req, reply) => {
    const parsed = ReauthSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    if (parent.role === "owner") return reply.code(409).send({ error: "owner_must_delete_family" });
    const refusal = await checkReauth(parent, parsed.data);
    if (refusal) return reply.code(401).send({ error: refusal });
    if (await refusedAfterReset(parent.id, reply)) return reply;
    if (await consentHeldElsewhere(parent.id, parent.familyId)) {
      return reply.code(409).send({ error: "consent_records_held" });
    }
    return reply.code(200).send({ ...(await eraseParentAccount(parent)), ...(await confirmedOutside(parent.id)) });
  });
}
