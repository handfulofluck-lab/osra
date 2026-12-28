import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import argon2 from "argon2";
import { Prisma } from "@prisma/client";
import type { MfaResetRequest as MfaResetRequestRow } from "@prisma/client";
import { z } from "zod";
import { prisma } from "../db.js";
import { fillFamilyTimeZone } from "../lib/familyTimeZone.js";
import { appPublicUrl, emailConfigured, getEmailSender } from "../lib/email/index.js";
import {
  emailVerificationEmail,
  existingOwnerNoticeEmail,
  mfaRecoveredEmail,
  passwordChangedEmail,
  passwordResetEmail,
  phoneChangedEmail,
} from "../lib/email/templates.js";
import {
  EmailVerificationResendError,
  consumeEmailVerificationToken,
  dropEmailVerificationLink,
  issueEmailVerificationLink,
  verifyEmailFromRecovery,
} from "../lib/emailVerification.js";
import { getSmsSender, normalizeE164Phone, smsEnabled } from "../lib/sms/index.js";
import { getOtpSender, primaryLanguageOf } from "../lib/otp/index.js";
import {
  LINK_CHALLENGE_TTL_MS,
  LOGIN_CHALLENGE_TTL_MS,
  PHONE_CHALLENGE_MAX_ATTEMPTS,
  RESEND_COOLDOWN_SECONDS,
  buildPhoneChangedNoticeSmsBody,
  claimSmsSendQuotas,
  computePhoneChallengeDigest,
  generateSixDigitCode,
  isAccountAttemptBudgetExhausted,
  isAllowedSmsCountry,
  recordAccountFailedAttempt,
  releaseSmsCooldown,
  safeMaskedPhone,
  verifyPhoneChallengeDigest,
  type PhoneChallengePurpose,
} from "../lib/phoneMfa.js";
import { enqueueDeviceCommand } from "../lib/deviceCommands.js";
import { republishRulesAfterParentPhoneChange } from "../lib/ruleSync.js";
import {
  AUTH_EVENT_REGISTRATION_UNVERIFIED,
  consentEventFor,
  recordSignupConsent,
} from "../lib/parentConsent.js";
import {
  MFA_RESET_CODE_TTL_SECONDS,
  MFA_RESET_MAILBOX_TTL_SECONDS,
  MFA_RESET_MAX_CODE_ATTEMPTS,
  MFA_RESET_MAX_PER_WINDOW,
  MFA_RESET_REQUEST_WINDOW_MS,
  MFA_RESET_WITNESS_DEADLINE_MS,
  OPEN_RESET_STATES,
  clearResetCodePayloads,
  generateResetCode,
  hashResetCode,
  resetCodeMatches,
  resetWindowEndsAt,
} from "../lib/mfaReset.js";
import { generateTotpSecret } from "../lib/totp.js";
import { getRedis } from "../redis.js";
import { isValidTimeZone } from "../lib/digestSchedule.js";
import {
  RECOVERY_CODE_COUNT,
  RECOVERY_CODE_LENGTH,
  RECOVERY_CODE_TTL_MINUTES,
  formatRecoveryCode,
  generateRecoveryCodeBatch,
  hashRecoveryCode,
  normaliseRecoveryCode,
} from "../lib/mfaRecovery.js";
import { publishFamilyEvent } from "../realtime/gateway.js";
import {
  currentSessionVersion,
  invalidateSessionsBefore,
  isBearerSession,
  isParentSessionLive,
  newJti,
  reconcileSessionVersionCacheAfterCommit,
  revokeTokenOnce,
  signParentToken,
  withParentSessionLock,
} from "../lib/sessions.js";
import { encryptSecret, isEncryptedSecret } from "../lib/secretVault.js";
import { verifyTotpFresh } from "../lib/mfaVerify.js";
import { AUTH_RATE_LIMIT } from "../lib/rateLimits.js";
import { digitsSchema, normalizeDigits } from "../lib/digits.js";
import { knownCreatorCode } from "../lib/creatorCode.js";
import { signupAllowed } from "../lib/signupList.js";

const RegisterSchema = z.object({
  email: z.string().email().transform((e) => e.trim().toLowerCase()),
  password: z.string().min(12),
  // Roadmap 2.7 (osra-security#2): the name appears in a digest subject and body, so it is bounded at
  // the write. The templates clip as well — a row stored before this bound cannot stretch a send.
  displayName: z.string().min(1).max(80),
  familyName: z.string().min(1).max(80),
  region: z.enum(["US", "EU", "UK", "OTHER"]),
  // ADR-0020: optional, additive; existing clients send nothing and nothing changes.
  timezone: z.string().max(64).optional(),
  // #2484: a YouTuber's code. Only one the team gave out is accepted.
  creatorCode: z.string().max(64).optional(),
  // ADR-0059 D3: the one required choice at sign-up, with the version of the wording that was shown. It is
  // required from here on: no account may exist without its acceptance row, so a client that sends nothing
  // is refused rather than quietly creating an unaccepted account.
  consents: z.object({
    termsPrivacy: z.boolean(),
    textVersion: z.string().min(1).max(64),
    locale: z.string().min(2).max(16),
    // Parked by counsel's amendment (A2/A8). Accepted as fields so a caller that sends `true` gets a named
    // refusal instead of a silent drop — a stored row for text nobody was shown would be a false proof.
    // `aiImprovement` (ADR-0059 box 2) is offered while `CONSENT_AI_IMPROVEMENT_VISIBLE=true` (#1305 F1):
    // `true` then records a second row; `marketingEmail` stays parked.
    aiImprovement: z.boolean().optional(),
    marketingEmail: z.boolean().optional(),
  }),
});

/**
 * The parent's app language for a sign-in code message (#1691): the request's `Accept-Language` (the
 * parent app sends its current language), else the language stored with the parent's newest consent
 * record (older app builds), else `null` and the sender uses its fallback. Never fails the send.
 */
async function otpLocaleFor(
  req: FastifyRequest,
  parentId: string,
  channel: "whatsapp" | "sms",
): Promise<string | null> {
  // Only the WhatsApp template has a language; the SMS path stays free of the extra read.
  if (channel !== "whatsapp") return null;
  const header = req.headers["accept-language"];
  const fromHeader = primaryLanguageOf(Array.isArray(header) ? header[0] : header);
  if (fromHeader) return fromHeader;
  try {
    const row = await prisma.parentConsentEvent.findFirst({
      where: { parentId },
      orderBy: { createdAt: "desc" },
      select: { locale: true },
    });
    return primaryLanguageOf(row?.locale);
  } catch {
    return null;
  }
}

const LoginSchema = z.object({
  email: z.string().email().transform((e) => e.trim().toLowerCase()),
  password: z.string(),
  // ADR-0020: the device zone, used only to fill a family that has never set one.
  timezone: z.string().max(64).optional(),
});

/**
 * Re-authentication for replacing an already-enrolled TOTP secret: the account password (preferred)
 * or a code from the current authenticator. Either one proves the person holding the session is the
 * parent; without it a stolen session could swap the second factor for its own.
 */
const MfaEnrollSchema = z.object({
  password: z.string().min(1).optional(),
  code: digitsSchema(6).optional(),
});

/**
 * ADR-0023: the same proof of parentage that replaces a TOTP secret also guards replacing the codes
 * that survive it — a stolen session alone must not hand itself a fresh batch.
 */
const MfaRecoveryCodeRequestSchema = MfaEnrollSchema.extend({
  // The same bound as change-password: argon2 never runs on an unbounded string from a session holder.
  password: z.string().min(1).max(256).optional(),
});

/**
 * #716: change the password from a signed-in session. The new password follows the same rule as register and
 * reset (12 characters at least); the upper bound only caps the hashing work a request can ask for. `code` is a
 * current authenticator code or an unused recovery code, required when the account has MFA on.
 */
const PasswordChangeSchema = z.object({
  currentPassword: z.string().min(1).max(256),
  newPassword: z.string().min(12).max(256),
  code: z.string().min(1).max(64).optional(),
});

/** ADR-0023: recovery takes the account password and one unused code, nothing else. */
const MfaRecoverSchema = z.object({
  email: z.string().email().transform((e) => e.trim().toLowerCase()),
  password: z.string().min(1).max(256),
  code: z.string().min(1).max(64),
});

/**
 * A password hash to verify against when the email is unknown (ADR-0023): without it, an unknown
 * address answers in microseconds while a known one spends argon2's ~100 ms, which is an
 * enumeration oracle even though the body is identical. Computed once, lazily, with random input.
 */
let dummyPasswordHash: Promise<string> | null = null;
const unknownParentPasswordHash = (): Promise<string> =>
  (dummyPasswordHash ??= argon2.hash(randomBytes(16).toString("hex")));

export async function authRoutes(app: FastifyInstance) {
  // Review API-11: stricter bucket on auth endpoints (brute-force protection).
  const RL = { rateLimit: AUTH_RATE_LIMIT };
  const REFRESH_TTL_MS = 30 * 24 * 60 * 60 * 1000; // 30 days

  // --- Redis-backed refresh-token store (handoff items 1-3) ---
  // Live key  refresh:{sha256(token)}            -> JSON {parentId, expiresAt, jti, sv} (30 d TTL)
  // Marker    refresh:used:{sha256(token)}       -> "1" (rotation/reuse detection, same TTL)
  // Index     refresh:index:{parentId}           -> SET of live token hashes (for logout-all); TTL re-armed
  //                                                  to 30 d on every issue, members removed on
  //                                                  rotation / logout / expiry (#57)
  // `sv` is the parent's sessions version at issue time (#158). `/token/refresh` refuses a record
  // whose `sv` is below the current version, so a token issued before a revocation can never mint
  // again, whatever the interleaving with the revocation.
  const hashToken = (token: string) => createHash("sha256").update(token).digest("hex");
  const liveKey = (hash: string) => `refresh:${hash}`;
  const usedKey = (hash: string) => `refresh:used:${hash}`;
  const indexKey = (parentId: string) => `refresh:index:${parentId}`;

  /** Issue a new opaque refresh token, storing only its sha256 hash in Redis. */
  const issueRefreshToken = async (parentId: string, sv: number, accessJti?: string): Promise<string> => {
    const token = randomBytes(48).toString("hex");
    const hash = hashToken(token);
    const redis = getRedis();
    await redis.set(liveKey(hash), JSON.stringify({ parentId, expiresAt: Date.now() + REFRESH_TTL_MS, jti: accessJti ?? null, sv }), "EX", Math.floor(REFRESH_TTL_MS / 1000));
    // The access token issued alongside: `/logout` with this refresh token revokes it too (ADR-0014).
    if (accessJti) await redis.set(`refresh:jwt:${hash}`, accessJti, "EX", Math.floor(REFRESH_TTL_MS / 1000));
    await redis.sadd(indexKey(parentId), hash);
    // #57: a SET member does not expire with the live key it indexes, so the index itself is bounded —
    // it lives exactly as long as the newest token it could still reference. Refreshed on every issue,
    // so an abandoned index disappears one refresh-lifetime after the last login even if a removal
    // path is ever missed. The members are still removed eagerly below (rotation, logout, expiry).
    await redis.expire(indexKey(parentId), Math.floor(REFRESH_TTL_MS / 1000));
    return token;
  };

  /**
   * Retire one refresh token: drop the live key, mark the hash consumed (reuse detection), and remove
   * it from its parent's index (#57 — a logout or a naturally expired token used to leave the hash in
   * the SET forever). `parentId` comes from the live record when it is still there; a token whose
   * record is already gone needs no index work.
   */
  const retireRefreshToken = async (hash: string, parentId: string | null): Promise<void> => {
    const redis = getRedis();
    await redis.del(liveKey(hash));
    await redis.set(usedKey(hash), "1", "EX", Math.floor(REFRESH_TTL_MS / 1000));
    if (parentId) await redis.srem(indexKey(parentId), hash);
  };

  const retireParentRefreshIndexBeforeCutoff = async (parentId: string, cutoffVersion: number | null): Promise<void> => {
    if (cutoffVersion === null) return;
    const redis = getRedis();
    const hashes = await redis.smembers(indexKey(parentId)).catch(() => [] as string[]);
    for (const hash of hashes) {
      const raw = await redis.get(liveKey(hash));
      if (raw !== null) {
        try {
          const rec = JSON.parse(raw) as { sv?: unknown };
          if (typeof rec?.sv === "number" && rec.sv >= cutoffVersion) {
            // Refresh credential issued at or after the revocation cutoff: preserve it.
            continue;
          }
        } catch {
          // Retire unreadable entries below.
        }
      }
      await redis.del(liveKey(hash));
      await redis.set(usedKey(hash), "1", "EX", Math.floor(REFRESH_TTL_MS / 1000));
      await redis.srem(indexKey(parentId), hash);
    }
  };

  const publishParentSessionRevoked = async (parentId: string): Promise<void> => {
    try {
      const row = await prisma.parent.findUnique({ where: { id: parentId }, select: { familyId: true } });
      if (row?.familyId) await publishFamilyEvent(row.familyId, { type: "session_revoked", payload: { parentId } });
    } catch (err) {
      app.log.warn({ err, parentId }, "session_revoked signal not published; the per-frame check closes the sockets");
    }
  };

  /** Revoke every refresh token of a parent (password reset / MFA recover / MFA reset / logout-all / theft). */
  const revokeAllRefreshTokens = async (
    parentId: string,
    inTransaction?: (tx: Prisma.TransactionClient) => Promise<void>,
  ): Promise<number | null> => {
    let durableCommitted = false;
    let committedCutoff: number | null = null;
    try {
      // ADR-0014 / ADR-0025 / ADR-0032: commit the `Parent.sessionVersion` increment and conditional
      // `ParentPushToken` retirement (`sessionVersion < cutoff`) atomically in one transaction before mutating
      // Redis refresh keys, so a failed DB write rolls back without invalidating the caller's retry session.
      committedCutoff = await invalidateSessionsBefore(parentId, undefined, {
        retirePushTokens: true,
        inTransaction,
        onDurableCommit: (ver) => {
          durableCommitted = true;
          committedCutoff = ver;
        },
      });
      await retireParentRefreshIndexBeforeCutoff(parentId, committedCutoff);
    } catch (err) {
      if (durableCommitted) {
        await retireParentRefreshIndexBeforeCutoff(parentId, committedCutoff).catch(() => {});
        await publishParentSessionRevoked(parentId);
      }
      throw err;
    }
    await publishParentSessionRevoked(parentId);
    return committedCutoff;
  };

  /**
   * Mint a sign-in session only if the account's credentials did not change since [parent] was read
   * (osra-security#151). A password change writes the new hash and bumps `Parent.sessionVersion` in one
   * transaction, so the version is the fence: read the row (and check the password against it), mint, then
   * re-read the version. Unchanged → the token carries a version no later than any change committed after
   * this point, which that change then revokes. Changed → a change committed in between and the token could
   * carry the new version, so nothing is issued (null) and the caller answers with its neutral refusal.
   */
  const mintFencedSession = async (
    parent: { id: string; familyId: string; role?: string | null; sessionVersion?: number | null },
  ): Promise<{ token: string; refreshToken: string } | null> => {
    const { token, jti, sv } = await signParentToken(app, parent);
    const now = await prisma.parent.findUnique({ where: { id: parent.id }, select: { sessionVersion: true } });
    if (!now || (now.sessionVersion ?? 0) !== (parent.sessionVersion ?? 0)) return null;
    return { token, refreshToken: await issueRefreshToken(parent.id, sv, jti) };
  };

  const acceptRegistration = (reply: FastifyReply) =>
    reply.code(202).send({ accepted: true, verificationRequired: true });

  const notifyExistingOwner = async (parent: { email: string }, req: FastifyRequest) => {
    try {
      const sent = await getEmailSender().send(existingOwnerNoticeEmail(parent.email));
      if (!sent.ok) req.log.warn("existing-owner registration notice failed");
    } catch {
      req.log.warn("existing-owner registration notice failed");
    }
  };

  const sendRegistrationVerification = async (parentId: string, email: string, req: FastifyRequest) => {
    let issued;
    try {
      issued = await issueEmailVerificationLink(parentId);
    } catch (err) {
      if (!(err instanceof EmailVerificationResendError)) {
        req.log.warn("email verification link issuance failed after registration commit");
      }
      return;
    }
    const link = `${appPublicUrl()}/verify-email?token=${encodeURIComponent(issued.rawToken)}`;
    let delivered = false;
    let reason = "threw";
    try {
      const sent = await getEmailSender().send(emailVerificationEmail(email, { link }));
      delivered = sent.ok;
      if (!sent.ok) reason = sent.reason;
    } catch {
      delivered = false;
    }
    if (delivered) return;
    // #1450: the provider's reason (addresses already masked by the sender) is what tells "SES sandbox, recipient
    // not verified" from a permission or configuration fault; without it the 2 Dec D4 failure was undiagnosable.
    req.log.warn({ reason }, "registration verification email failed; dropping the unsent link");
    await dropEmailVerificationLink(parentId, issued.id).catch(() => {
      req.log.warn("unsent email verification link cleanup failed");
    });
  };

  app.post("/register", { config: RL }, async (req, reply) => {
    const parsed = RegisterSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { email: rawEmail, password, displayName, familyName, region, timezone } = parsed.data;
    const email = rawEmail.trim().toLowerCase();

    // Before any lookup, so an address that is not on the list gets the same answer whether it has an account or not.
    if (!signupAllowed(email)) return reply.code(403).send({ error: "signup_closed" });

    // ADR-0059 D3: the text and its hash come from the copy the server serves, never from the request.
    const consent = consentEventFor(parsed.data.consents);
    if (!consent.ok) return reply.code(400).send({ error: consent.reason });
    const clientVersion = (req as unknown as { client?: { version?: string } }).client?.version ?? null;
    // Before the lookup too: the answer about a code says nothing about the address.
    const creatorCode = parsed.data.creatorCode?.trim() ? knownCreatorCode(parsed.data.creatorCode) : undefined;
    if (creatorCode === null) return reply.code(400).send({ error: "unknown_code" });

    const existing = await prisma.parent.findUnique({ where: { email } });
    if (existing) {
      // Match the argon2 work of a new registration without changing the existing account.
      await argon2.verify(await unknownParentPasswordHash(), password).catch(() => false);
      await notifyExistingOwner(existing, req);
      return acceptRegistration(reply);
    }

    const passwordHash = await argon2.hash(password);
    let registeredParent: { id: string };
    try {
      registeredParent = await prisma.$transaction(async (tx) => {
        const zone = timezone && isValidTimeZone(timezone) ? timezone : null;
        const family = await tx.family.create({
          data: {
            name: familyName, region, ...(zone ? { timezone: zone, timezoneSource: "device" } : {}),
            ...(creatorCode ? { creatorCode, creatorCodeAt: new Date() } : {}),
          },
        });
        const parent = await tx.parent.create({
          data: {
            familyId: family.id,
            email,
            passwordHash,
            displayName,
            role: "owner",
            emailVerificationRequiredAt: new Date(),
          },
        });
        // Same transaction as the account: an account without its acceptance row is the state the ADR forbids,
        // and a failed insert here rolls the Parent and the Family back with it.
        await recordSignupConsent(tx, parent.id, consent.fields, clientVersion, consent.aiImprovement, {
          authEvent: AUTH_EVENT_REGISTRATION_UNVERIFIED,
          region,
        });
        return parent;
      });
    } catch (err) {
      if (!(err instanceof Prisma.PrismaClientKnownRequestError) || err.code !== "P2002") throw err;
      const target = err.meta?.target;
      if (target !== "Parent.email" && !(Array.isArray(target) && target.length === 1 && target[0] === "email")) {
        throw err;
      }
      // Another request won the email unique race. Its account is now the existing owner; this request
      // has no committed family, consent or token to clean up and must have the same public outcome.
      const owner = await prisma.parent.findUnique({ where: { email } }).catch(() => null);
      if (owner) await notifyExistingOwner(owner, req);
      return acceptRegistration(reply);
    }

    await sendRegistrationVerification(registeredParent.id, email, req);
    return acceptRegistration(reply);
  });

  app.post("/login", { config: RL }, async (req, reply) => {
    const parsed = LoginSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const email = parsed.data.email.trim().toLowerCase();
    const parent = await prisma.parent.findUnique({ where: { email } });
    if (!parent) return reply.code(401).send({ error: "invalid_credentials" });
    const ok = await argon2.verify(parent.passwordHash, parsed.data.password);
    if (!ok) return reply.code(401).send({ error: "invalid_credentials" });
    // Review 3.1: MFA is enforced here — a TOTP code is required when enabled.
    //
    // #183: `mfaEnabled` is the account's policy and survives a recovery; `mfaSecret` is the bound
    // factor and does not. Between the two, a correct password reaches an account with nothing to
    // ask a code from — and it gets no session: not a token, not a refresh record, and deliberately
    // **not** a recovery token either. Minting one here would hand a stolen password the
    // re-enrolment credential it needs, which is the same takeover this check removes, two calls
    // later. The 15-minute token from `/mfa/recover` (password + an unused code) is the only way in.
    if (parent.mfaEnabled) {
      // ADR-0052 / Ahmed #1305#7247488442: enrolled TOTP ALWAYS takes precedence and can NEVER be
      // downgraded or bypassed via SMS at login.
      if (parent.mfaSecret) {
        const code = (req.body as { code?: unknown })?.code;
        if (typeof code !== "string" || !(await verifyTotpFresh(parent.id, parent.mfaSecret, code))) {
          return reply.code(401).send({ error: "mfa_required" });
        }
      } else if (parent.mfaSmsEnabled) {
        if (!parent.phoneVerifiedAt || !parent.phoneNumber) {
          return reply.code(401).send({ error: "mfa_reenroll_required" });
        }
        const normalizedPhone = normalizeE164Phone(parent.phoneNumber);
        if (!normalizedPhone || !isAllowedSmsCountry(normalizedPhone)) {
          return reply.code(401).send({
            error: "mfa_sms_unavailable",
            deliveryStatus: "permanently_failed",
            recoveryOptions: ["recovery_code", "mfa_reset"],
          });
        }
        const quota = await claimSmsSendQuotas(parent.id, "login", process.env);
        if (!quota.ok) {
          return reply.code(429).send({
            error: quota.reason,
            recoveryOptions: ["recovery_code", "mfa_reset"],
          });
        }
        const now = new Date();
        const expiresAt = new Date(now.getTime() + LOGIN_CHALLENGE_TTL_MS);
        const challengeId = randomUUID();
        const otpCode = generateSixDigitCode();
        const codeDigest = computePhoneChallengeDigest({
          challengeId,
          parentId: parent.id,
          purpose: "login",
          targetPhone: normalizedPhone,
          code: otpCode,
        });
        // osra-security#151: the challenge is created under the same `Parent` row lock a credential change takes
        // (`invalidateSessionsBefore`), and only while the row still has the sessions version whose password was
        // checked above. That version is stored on the challenge and compared again at `/login/sms-verify`.
        const checkedVersion = parent.sessionVersion ?? 0;
        const created = await prisma.$transaction(async (tx) => {
          await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${parent.id} FOR NO KEY UPDATE`;
          const locked = await tx.parent.findUnique({ where: { id: parent.id }, select: { sessionVersion: true } });
          if (!locked || (locked.sessionVersion ?? 0) !== checkedVersion) return false;
          await tx.phoneVerificationChallenge.updateMany({
            where: { parentId: parent.id, purpose: "login", usedAt: null, invalidatedAt: null },
            data: { invalidatedAt: now },
          });
          await tx.phoneVerificationChallenge.create({
            data: {
              id: challengeId,
              parentId: parent.id,
              purpose: "login",
              targetPhone: normalizedPhone,
              codeDigest,
              expiresAt,
              parentSessionVersion: checkedVersion,
            },
          });
          return true;
        });
        if (!created) {
          // The credentials changed after they were checked: no text, no challenge, the neutral refusal.
          await releaseSmsCooldown(parent.id, "login");
          return reply.code(401).send({ error: "invalid_credentials" });
        }
        const otpSender = getOtpSender();
        let smsStatus: "accepted" | "temporarily_failed" | "permanently_failed" | "disabled" = "temporarily_failed";
        try {
          const otpRes = await otpSender.sendOtp({
            to: normalizedPhone,
            code: otpCode,
            purpose: "login",
            locale: await otpLocaleFor(req, parent.id, otpSender.channel),
          });
          smsStatus = otpRes.status;
        } catch {
          smsStatus = "temporarily_failed";
        }
        if (smsStatus !== "accepted") {
          await prisma.phoneVerificationChallenge
            .updateMany({ where: { id: challengeId }, data: { invalidatedAt: new Date() } })
            .catch(() => undefined);
          if (smsStatus === "temporarily_failed") {
            await releaseSmsCooldown(parent.id, "login");
          }
          return reply.code(401).send({
            error: "mfa_sms_unavailable",
            deliveryStatus: smsStatus,
            channel: otpSender.channel,
            recoveryOptions: ["recovery_code", "mfa_reset"],
          });
        }
        return reply.code(401).send({
          error: "mfa_sms_required",
          challengeId,
          maskedPhone: safeMaskedPhone(normalizedPhone),
          expiresAt: expiresAt.toISOString(),
          channel: otpSender.channel,
          recoveryOptions: ["recovery_code", "mfa_reset"],
        });
      } else {
        return reply.code(401).send({ error: "mfa_reenroll_required" });
      }
    }
    // Lazy upgrade of a legacy plaintext MFA secret to the encrypted form (ADR-0014).
    if (parent.mfaSecret && !isEncryptedSecret(parent.mfaSecret)) {
      try {
        await prisma.parent.update({ where: { id: parent.id }, data: { mfaSecret: encryptSecret(parent.mfaSecret) } });
      } catch (err) {
        req.log.warn({ err }, "mfa secret lazy encryption failed");
      }
    }
    // ADR-0020 decision 4: the device fills a family ONCE. The guard is `timezoneSource = 'default'`,
    // not `<> 'parent'` - with the latter every login re-filled the zone, so a parent travelling abroad
    // moved the family's digest (caught in review of #101, see the ADR amendment). One statement, so
    // there is no read-then-write race with a parent saving an explicit choice at the same moment.
    const zone = parsed.data.timezone;
    if (zone && isValidTimeZone(zone)) {
      await fillFamilyTimeZone(parent.familyId, zone).catch((err) => req.log.warn({ err }, "timezone fill failed"));
    }
    // ADR-0031 decision 3: a successful sign-in by the parent is the main defence of a pending MFA
    // reset — whoever can sign in is not locked out, so the request was not theirs. It is cancelled
    // here, before any session is minted, and `complete` refuses a cancelled request. This covers a
    // request still waiting for its mailbox click as well as one inside the 72-hour window: a parent
    // who signs in has no reason to keep either alive.
    // #305 review: a cancelled request must not keep a live code on the child's phone for its
    // remaining 10 minutes. The ids are read first because `updateMany` does not return them.
    const openBeforeSignIn = (await prisma.mfaResetRequest.findMany({
      where: { parentId: parent.id, state: { in: [...OPEN_RESET_STATES] } },
      select: { id: true },
    })) ?? [];
    await prisma.mfaResetRequest.updateMany({
      where: { parentId: parent.id, state: { in: [...OPEN_RESET_STATES] } },
      data: { state: "cancelled_by_signin", cancelledReason: "signin", outcomeAt: new Date() },
    });
    for (const open of openBeforeSignIn) {
      await clearResetCodePayloads(open.id).catch((err) =>
        req.log.warn({ err, requestId: open.id }, "[mfa-reset] could not clear the code of a cancelled request"),
      );
    }
    // osra-security#151: the session is issued only against the row whose password was checked above.
    const session = await mintFencedSession(parent);
    if (!session) return reply.code(401).send({ error: "invalid_credentials" });
    return session;
  });

  /**
   * Require a live parent SESSION token for the MFA and logout-all endpoints.
   *
   * Issue #146: signature validity is not authorization. A password-reset link is signed with the
   * same secret (`/reset/request`) but carries `purpose:"password_reset"` and no role; accepting it
   * here let mailbox control reach `/mfa/enroll` and, with the password the reset had just set,
   * replace the second factor. Only a token with no `purpose` (or `"session"`) and `role:"parent"`
   * is a bearer credential; the reset token stays valid only on `/reset/confirm`.
   */
  const requireJwt = async (req: FastifyRequest, reply: FastifyReply) => {
    try {
      await req.jwtVerify();
    } catch {
      await reply.code(401).send({ error: "unauthorized" });
      return;
    }
    const user = req.user as { sub?: string; role?: string; purpose?: string; jti?: string; iat?: number; sv?: number };
    if (!isBearerSession(user) || user.role !== "parent") {
      await reply.code(401).send({ error: "unauthorized" });
      return;
    }
    // ADR-0014 / ADR-0025: a revoked or pre-revocation-generation token is dead here too, not
    // only behind the global hook.
    if (!(await isParentSessionLive(user))) {
      await reply.code(401).send({ error: "session_revoked" });
    }
  };

  // --- ADR-0023: one-time MFA recovery codes ---------------------------------------------------
  // The recovery token is NOT a session. It is minted only by `/mfa/recover`, lives 15 minutes in
  // Redis under `mfa:recovery:<jti>`, carries no `familyId` and no `role`, and is accepted only by
  // `/mfa/enroll` and `/mfa/verify` while the account is still short of a complete second factor
  // (#183: `mfaEnabled` stays true through a recovery, so completion is a live batch, not the flag).
  // Every other route goes through `requireJwt`, whose #146/#147 rule (`isBearerSession` +
  // `role:"parent"`) rejects the purpose claim untouched.
  const RECOVERY_TTL_SECONDS = RECOVERY_CODE_TTL_MINUTES * 60;
  const recoveryKey = (jti: string) => `mfa:recovery:${jti}`;

  /**
   * Has this account finished the recovery and bound a new factor? The routes that write a batch of
   * unused codes are `/mfa/verify` (a completed enrolment) and `/mfa/recovery-codes` (an explicit
   * regeneration), and `/mfa/recover` deletes the old batch — so a recovery token can only exist
   * while this is false, and "a live batch exists" is the durable completion state. It is the
   * database half of the token boundary; the Redis `jti` delete in `/mfa/verify` is the first half,
   * so a store failure cannot keep a spent token alive.
   */
  const holdsLiveRecoveryBatch = async (parentId: string): Promise<boolean> =>
    (await prisma.parentMfaRecoveryCode.count({ where: { parentId, usedAt: null } })) > 0;

  /** Ten fresh codes plus the rows that store their hashes — the plaintext exists only in `codes`. */
  const newRecoveryCodeRows = (parentId: string, issuedAt: Date) => {
    const codes = generateRecoveryCodeBatch(RECOVERY_CODE_COUNT);
    return {
      codes,
      rows: codes.map((code) => ({ parentId, codeHash: hashRecoveryCode(code), createdAt: issuedAt })),
    };
  };

  /**
   * #139's rule, shared by the two routes that can replace a second factor or the codes guarding it:
   * the account password (preferred) or a code from the current authenticator. Only meaningful when
   * a secret exists — a first enrolment is onboarding, not a replacement.
   */
  const provesParent = async (
    req: FastifyRequest,
    parent: { id: string; passwordHash: string; mfaSecret: string | null },
    data: { password?: string; code?: string },
  ): Promise<boolean> => {
    if (data.password) {
      try {
        if (await argon2.verify(parent.passwordHash, data.password)) return true;
      } catch (err) {
        req.log.warn({ err }, "MFA re-authentication password check failed");
      }
    }
    if (data.code && parent.mfaSecret) return verifyTotpFresh(parent.id, parent.mfaSecret, data.code);
    return false;
  };

  /**
   * A live parent session OR a live `mfa_recovery` token, for the two enrolment routes only.
   *
   * The session half is #146/#147 unchanged. The recovery half is deliberately narrow: signature,
   * `purpose === "mfa_recovery"`, and a `jti` the store still knows and still attributes to this
   * parent. The store check fails closed even outside production (`/mfa/enroll` and `/mfa/verify`
   * are 15-minute high-value surfaces, not a session read), and the handlers additionally refuse
   * the token once the account holds a live batch again (#183 — `mfaEnabled` no longer says that).
   */
  const requireParentOrMfaRecovery = async (req: FastifyRequest, reply: FastifyReply) => {
    try {
      await req.jwtVerify();
    } catch {
      await reply.code(401).send({ error: "unauthorized" });
      return;
    }
    const user = req.user as { sub?: string; role?: string; purpose?: string; jti?: string; iat?: number; sv?: number };
    if (isBearerSession(user) && user.role === "parent") {
      if (!(await isParentSessionLive(user))) {
        await reply.code(401).send({ error: "session_revoked" });
      }
      return;
    }
    if (user.purpose === "mfa_recovery" && user.sub && user.jti) {
      let owner: string | null = null;
      try {
        owner = await getRedis().get(recoveryKey(user.jti));
      } catch (err) {
        req.log.error({ err }, "[security] MFA recovery store unreachable — rejecting recovery token");
      }
      if (owner === user.sub) return;
    }
    await reply.code(401).send({ error: "unauthorized" });
  };

  /**
   * Generate a TOTP secret for the authenticated parent and return an otpauth URL.
   *
   * First-time enrolment needs only the session (onboarding). Replacing an existing secret requires
   * re-authentication with the account password or a current TOTP code — otherwise a bearer token
   * alone would let whoever holds it rebind the second factor and lock the parent out.
   */
  app.post("/mfa/enroll", { preHandler: requireParentOrMfaRecovery, config: RL }, async (req, reply) => {
    const user = req.user as { sub: string; purpose?: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });

    // ADR-0023 decision 3, as amended by #183: a recovery token may bind the missing factor, but its
    // job ends when the account holds a live batch again — otherwise a 15-minute token would outlive
    // the recovery it served. `mfaEnabled` cannot stand in for that any more (it stays true through
    // a recovery), so this asks for the durable completion state instead.
    if (user.purpose === "mfa_recovery" && (await holdsLiveRecoveryBatch(parent.id))) {
      return reply.code(401).send({ error: "unauthorized" });
    }

    if (parent.mfaSecret && user.purpose !== "mfa_recovery") {
      // A recovery token has already proved password + a one-time code at `/mfa/recover`, and it is
      // accepted here only before a new batch exists — so replacing an *unverified* secret with it
      // (a retry after a bad scan, #183) is not the replacement #139 guards against.
      const parsed = MfaEnrollSchema.safeParse(req.body ?? {});
      if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
      if (!(await provesParent(req, parent, parsed.data))) {
        return reply.code(401).send({ error: "reauth_required" });
      }
    }

    const secret = generateTotpSecret();
    const updated = await prisma.parent.update({
      where: { id: parent.id },
      data: {
        mfaSecret: encryptSecret(secret),
        // #894: with two-step verification on, the new secret counts at once, so this changes the account's second
        // factor. A first set-up, and its repeat after a bad scan, changes nothing that protected the account.
        ...(parent.mfaEnabled ? { lastSecurityChangeAt: new Date() } : {}),
      },
    });
    const otpauthUrl = `otpauth://totp/OSRA:${encodeURIComponent(updated.email)}?secret=${secret}&issuer=OSRA`;
    return { secret, otpauthUrl };
  });

  /**
   * Verify a 6-digit TOTP code against the enrolled secret, enable MFA, and issue the account's
   * one-time recovery codes (ADR-0023). This response is the **only** time the plaintext codes
   * exist: the rows hold SHA-256 hashes, no route reads them back, and a replacement batch is a
   * destructive overwrite.
   */
  app.post("/mfa/verify", { preHandler: requireParentOrMfaRecovery, config: RL }, async (req, reply) => {
    const parsed = z.object({ code: digitsSchema(6) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as { sub: string; purpose?: string; jti?: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent?.mfaSecret) return reply.code(400).send({ error: "mfa_not_enrolled" });
    // #183: the token's authority ends with the recovery, and a completed recovery is a live batch.
    if (user.purpose === "mfa_recovery" && (await holdsLiveRecoveryBatch(parent.id))) {
      return reply.code(401).send({ error: "unauthorized" });
    }
    if (!(await verifyTotpFresh(parent.id, parent.mfaSecret, parsed.data.code))) {
      return reply.code(401).send({ error: "invalid_code" });
    }
    const issuedAt = new Date();
    const { codes, rows } = newRecoveryCodeRows(parent.id, issuedAt);
    const priorVersion = typeof (parent as { sessionVersion?: unknown }).sessionVersion === "number"
      ? (parent as { sessionVersion: number }).sessionVersion
      : 0;
    // Commit MFA enablement, the replacement recovery-code hashes, and the `Parent.sessionVersion` bump
    // together in one transaction: a pre-commit failure throws 5xx without touching recovery tokens, refresh
    // credentials, or push rows, whereas once committed, downstream cleanup failures never discard `codes`.
    const committedCutoff = await withParentSessionLock(parent.id, async () =>
      prisma.$transaction(async (tx) => {
        await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${parent.id} FOR NO KEY UPDATE`;
        const updated = await tx.parent.update({
          where: { id: parent.id },
          data: { mfaEnabled: true, sessionVersion: { increment: 1 } },
        });
        // The previous batch belonged to the previous secret: it goes, even on a re-enrolment.
        await tx.parentMfaRecoveryCode.deleteMany({ where: { parentId: parent.id } });
        await tx.parentMfaRecoveryCode.createMany({ data: rows });
        return typeof (updated as { sessionVersion?: unknown } | null)?.sessionVersion === "number"
          ? (updated as { sessionVersion: number }).sessionVersion
          : priorVersion + 1;
      }),
    );
    // The recovery token has done its job. The batch check above already refuses it once a new batch
    // exists, so the token is dead twice over and a failed delete only shortens the window.
    if (user.purpose === "mfa_recovery" && user.jti) {
      await getRedis().del(recoveryKey(user.jti)).catch(() => undefined);
    }
    await reconcileSessionVersionCacheAfterCommit(parent.id, committedCutoff);
    await prisma.parentPushToken.deleteMany({
      where: { parentId: parent.id, sessionVersion: { lt: committedCutoff } },
    }).catch((err) => {
      app.log.warn({ err, parentId: parent.id }, "push-token cleanup deferred after MFA sessionVersion commit; delivery fence active");
    });
    await retireParentRefreshIndexBeforeCutoff(parent.id, committedCutoff).catch((err) => {
      app.log.warn({ err, parentId: parent.id }, "refresh-index cleanup failed after MFA sessionVersion commit");
    });
    await publishParentSessionRevoked(parent.id);
    // #1443: the device that turned 2FA on keeps its session. Every session older than the new version
    // is revoked above (other phones, and this request's own token), so a session caller gets a fresh
    // access + refresh pair minted AT the committed version; `retireParentRefreshIndexBeforeCutoff`
    // keeps refresh records with `sv >= cutoff`, so the pair survives. A recovery-token caller gets no
    // session here: recovery ends at the login screen, as ADR-0023 decision 2 designed. A minting
    // failure must never lose the one-time codes, so it degrades to the old "sign in again" answer.
    let session: { token: string; refreshToken: string } | null = null;
    if (user.purpose !== "mfa_recovery") {
      try {
        const minted = await signParentToken(app, parent, { sv: committedCutoff });
        session = { token: minted.token, refreshToken: await issueRefreshToken(parent.id, minted.sv, minted.jti) };
      } catch (err) {
        app.log.warn({ err, parentId: parent.id }, "MFA enabled but the enrolling session could not be re-issued; the parent signs in again");
      }
    }
    return {
      ok: true,
      mfaEnabled: true,
      recoveryCodes: codes.map(formatRecoveryCode),
      recoveryCodesIssuedAt: issuedAt.toISOString(),
      ...(session ? { ...session, otherSessionsSignedOut: true } : {}),
    };
  });

  /**
   * Issue a fresh batch of one-time recovery codes (ADR-0023).
   *
   * Generation and regeneration are the same operation: a batch exists only as hashes, so "show me
   * the codes again" is not possible by design — the only way to get codes is to replace them.
   *
   * Every batch needs the #139 proof of parentage, **with or without an authenticator**: the account
   * password, or a current authenticator code when one is set up. A recovery code signs a parent in
   * without the second factor they have, so a session alone must not be able to mint them — for a
   * parent whose second factor is text-message codes only, the password is the proof (hardening,
   * osra-security#150). A wrong or missing proof is the same neutral `401 reauth_required`, and the
   * route keeps the shared auth rate limit (`RL`).
   */
  app.post("/mfa/recovery-codes", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    const parsed = MfaRecoveryCodeRequestSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    // `provesParent` accepts an authenticator code only when `mfaSecret` exists, so a parent without one
    // can pass with the password alone.
    if (!(await provesParent(req, parent, parsed.data))) {
      return reply.code(401).send({ error: "reauth_required" });
    }
    const issuedAt = new Date();
    const { codes, rows } = newRecoveryCodeRows(parent.id, issuedAt);
    await prisma.$transaction(async (tx) => {
      await tx.parentMfaRecoveryCode.deleteMany({ where: { parentId: parent.id } });
      await tx.parentMfaRecoveryCode.createMany({ data: rows });
    });
    return { recoveryCodes: codes.map(formatRecoveryCode), recoveryCodesIssuedAt: issuedAt.toISOString() };
  });

  /**
   * Recover the account after losing the authenticator (ADR-0023 decision 2, as amended by #183).
   *
   * Password + one unused code, and the result is a 15-minute purpose-scoped token — **not** a
   * session. The authenticator is cleared because the old one is presumed gone, the used code is
   * spent, the rest of the batch is deleted (a stolen list is bounded to one use), every session is
   * revoked, and the account owner is notified. Enrolment and verification must happen before the
   * parent can read family data again — and before then `POST /login` answers
   * `401 mfa_reenroll_required` to the password alone, because the policy stays on (`mfaEnabled`)
   * while the factor does not (`mfaSecret`). That is the difference between this route and a
   * password reset: it removes a broken factor, it does not downgrade the account.
   *
   * Every failure is the same `401 invalid_recovery` — unknown address, wrong password, wrong or
   * spent code, MFA not enabled — so the endpoint is not an account or MFA state oracle.
   */
  app.post("/mfa/recover", { config: RL }, async (req, reply) => {
    const parsed = MfaRecoverSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const parent = await prisma.parent.findUnique({ where: { email: parsed.data.email } });
    // Verify a hash even when the address is unknown, so the work done (and the time taken) does
    // not distinguish "no such account" from "wrong password".
    const passwordHash = parent?.passwordHash ?? (await unknownParentPasswordHash());
    const passwordOk = await argon2.verify(passwordHash, parsed.data.password).catch(() => false);
    if (!parent || !passwordOk || !parent.mfaEnabled) {
      return reply.code(401).send({ error: "invalid_recovery" });
    }

    const normalised = normaliseRecoveryCode(parsed.data.code);
    if (normalised.length !== RECOVERY_CODE_LENGTH) {
      return reply.code(401).send({ error: "invalid_recovery" });
    }
    // #199: only an unused row leads to revocation. A spent row still matches its hash, and without
    // this filter a replay would reach the revocation below and answer 401 — a logout lever for
    // anyone holding the password and a spent code.
    const candidate = await prisma.parentMfaRecoveryCode.findFirst({
      where: { parentId: parent.id, codeHash: hashRecoveryCode(normalised), usedAt: null },
    });
    if (!candidate) return reply.code(401).send({ error: "invalid_recovery" });

    // #199 item 3: the recovery token's Redis record is written *before* anything is spent, for the
    // same reason the revocation below moved earlier. Registering it after the commit left an
    // identical lockout: a Redis failure there answered 5xx with the code claimed, the siblings
    // deleted, `mfaSecret` cleared and no token to show for it. Registering first costs one entry
    // that a lost race deletes (below) and that expires on its own if the process dies.
    // Signing happens after the commit because it does no I/O and must not exist for a rollback.
    const jti = randomBytes(16).toString("hex");
    await getRedis().set(recoveryKey(jti), parent.id, "EX", RECOVERY_TTL_SECONDS);

    // #199: revoke *before* the code is consumed, not after the commit. `revokeAllRefreshTokens`
    // bumps the sessions version, and that bump is deliberately not best-effort (sessions.ts:113-114):
    // if Redis rejects it, this throws and the request answers 5xx with the code still unspent, so
    // the parent retries instead of being locked out with the code gone. The other failure direction
    // is the safe one: a revocation that succeeds and a transaction that then fails leaves every
    // session dead and the code usable.
    // A lost device must not keep a live session: revoking also bumps the sessions version, so
    // access tokens die with the refresh tokens (ADR-0025).
    await revokeAllRefreshTokens(parent.id);

    const usedAt = new Date();
    const consumed = await prisma.$transaction(async (tx) => {
      // One-time use is this count: of two concurrent requests with the same code, exactly one can
      // flip `usedAt` from null, so the loser never reaches the half that clears MFA.
      const claimed = await tx.parentMfaRecoveryCode.updateMany({
        where: { id: candidate.id, usedAt: null },
        data: { usedAt },
      });
      if (claimed.count !== 1) return false;
      // The used row is the record that the batch was spent; its siblings are dead credentials.
      await tx.parentMfaRecoveryCode.deleteMany({
        where: { parentId: parent.id, id: { not: candidate.id } },
      });
      // #183 + ADR-0052: clear the bound factor(s) (`mfaSecret` and `mfaSmsEnabled`), leaving `mfaEnabled`
      // on so `/login` refuses password-only sign-in until deliberate re-enrolment; verified phone stays.
      await tx.parent.update({ where: { id: parent.id }, data: { mfaSecret: null, mfaSmsEnabled: false, lastSecurityChangeAt: usedAt } });
      return true;
    });
    if (!consumed) {
      // Lost the race (or the batch vanished): the record registered above names no token, because
      // none was signed, so deleting it is tidiness rather than correctness — and a failure here must
      // not turn a 401 into a 5xx.
      await getRedis().del(recoveryKey(jti)).catch(() => {});
      return reply.code(401).send({ error: "invalid_recovery" });
    }

    const recoveryToken = app.jwt.sign(
      { sub: parent.id, purpose: "mfa_recovery", jti },
      { expiresIn: `${RECOVERY_CODE_TTL_MINUTES}m` },
    );

    const notice = await getEmailSender().send(mfaRecoveredEmail(parent.email));
    if (!notice.ok) req.log.error({ reason: notice.reason }, "MFA recovery notice email failed");

    return { recoveryToken };
  });

  // --- ADR-0031: MFA reset with a family witness and a 72-hour window ----------------------------
  // The route for a parent who has lost the authenticator AND every recovery code. It ends in the
  // same purpose-scoped `mfa_recovery` token `/mfa/recover` issues (decision 5), so there is exactly
  // one path to "MFA cleared" and one forced re-enrolment after it. Four factors in order: password,
  // mailbox, a family witness (a paired child device or another owner/co-parent), then a 72-hour
  // window. Nothing here reads, stores or logs the plaintext device code except the `show_reset_code`
  // payload itself, which the device command queue clears (claim 6).
  //
  // Email and push templates are deliberately not built with this API half: the send points are
  // `[mfa-reset] ... hook` log lines, and the 24-hour reminder has no sender at all (the expiry job
  // says so). The parent-app and Android screens are out of scope too.
  const resetConfirmKey = (jti: string) => `mfa:reset:confirm:${jti}`;
  const echoResetTokens = !emailConfigured() && process.env.NODE_ENV !== "production";

  /** The two witnesses decision 6 asks about, counted for a family before anything is written. */
  const familyWitnesses = async (familyId: string, parentId: string) => {
    const [devices, parents] = await Promise.all([
      // Issue #790: a pending device is not a witness. It was created by an approved claim whose phone
      // has not yet made one accepted request, so it is neither the family's device (the list and the
      // count elsewhere exclude it) nor something that can receive and show the reset code.
      prisma.device.count({ where: { child: { familyId }, pairedAt: { not: null } } }),
      prisma.parent.count({ where: { familyId, id: { not: parentId }, role: { in: ["owner", "co-parent"] } } }),
    ]);
    return { devices, parents, any: devices > 0 || parents > 0 };
  };

  /**
   * The shared second half of the witness step: whichever witness passed, every session of the parent
   * being reset dies and the 72-hour window opens (claim 2).
   *
   * The revocation runs before the state write and is not best-effort — the same ordering and reasoning
   * as `/mfa/recover` (#199): if it throws, the request stays where it was and the parent retries,
   * instead of a window opening with a live session still signed in.
   */
  const passWitness = async (
    request: { id: string; parentId: string },
    witness: { kind: "device" | "parent"; ref: string | null },
    req: FastifyRequest,
  ): Promise<Date | null> => {
    await revokeAllRefreshTokens(request.parentId);
    const witnessAt = new Date();
    const windowEndsAt = resetWindowEndsAt(witnessAt);
    const claimed = await prisma.mfaResetRequest.updateMany({
      where: { id: request.id, state: "mailbox_confirmed" },
      data: { state: "witness_passed", witnessKind: witness.kind, witnessRef: witness.ref, witnessAt, windowEndsAt },
    });
    if (claimed.count !== 1) return null;
    // The code has done its job; nothing in the command queue may keep it.
    await clearResetCodePayloads(request.id).catch((err) =>
      req.log.warn({ err }, "[mfa-reset] could not clear the device code payload after the witness"),
    );
    return windowEndsAt;
  };

  /**
   * Ask for a reset: `{email, password}`, with `/login`'s rate limit and `/login`'s refusal (claim 1a).
   *
   * Nothing is sent to a child device here — not even a wake-up — because the mailbox step has not
   * happened yet (claim 1b). Nothing is written for a family with no witness (claim 7).
   *
   * A `requested` or `mailbox_confirmed` request of the same parent is superseded rather than answered
   * with `reset_already_pending` (amendment 2026-10-22, gap 3); a `witness_passed` one still blocks.
   */
  app.post("/mfa/reset/request", { config: RL }, async (req, reply) => {
    const parsed = z
      .object({
        email: z.string().email().transform((e) => e.trim().toLowerCase()),
        password: z.string().min(1).max(256),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const parent = await prisma.parent.findUnique({ where: { email: parsed.data.email } });
    // The same unknown-address handling as /login: verify against a dummy hash so timing does not
    // distinguish the two, and answer one refusal.
    const passwordHash = parent?.passwordHash ?? (await unknownParentPasswordHash());
    const passwordOk = await argon2.verify(passwordHash, parsed.data.password).catch(() => false);
    if (!parent || !passwordOk) return reply.code(401).send({ error: "invalid_credentials" });
    // Nothing to reset: /login already works for an account without a second factor, and this route
    // must not become a way to clear one that is off.
    if (!parent.mfaEnabled) return reply.code(409).send({ error: "mfa_not_enabled" });

    const witnesses = await familyWitnesses(parent.familyId, parent.id);
    // Decision 6 / claim 7: refuse before the first write, so the refusal leaves no row, no email and
    // no command. Only the route's own rate-limit counter is touched.
    if (!witnesses.any) return reply.code(409).send({ error: "no_witness" });

    const open: Array<{ id: string; state: string }> = await prisma.mfaResetRequest.findMany({
      where: { parentId: parent.id, state: { in: [...OPEN_RESET_STATES] } },
      select: { id: true, state: true },
    });
    // A request whose witness already passed holds a 72-hour window nobody may overwrite: replacing it
    // would let a second `request` restart a clock a co-parent has already approved.
    if (open.some((request) => request.state === "witness_passed")) {
      return reply.code(409).send({ error: "reset_already_pending" });
    }
    // The limit is counted before anything is superseded: a request that is about to be refused as the
    // fourth in 30 days must not first expire the open one it then cannot replace. Rows are never
    // deleted by a supersede, so a superseded attempt still counts (decision 7, three per 30 days).
    const recent = await prisma.mfaResetRequest.count({
      where: { parentId: parent.id, createdAt: { gt: new Date(Date.now() - MFA_RESET_REQUEST_WINDOW_MS) } },
    });
    if (recent >= MFA_RESET_MAX_PER_WINDOW) return reply.code(429).send({ error: "reset_limit_reached" });

    // Amendment 2026-10-22, gap 3: a request the parent cannot finish is replaceable, not a dead end.
    // Reaching a child's phone with the code inside its 10 minutes can fail; the row used to sit in
    // `mailbox_confirmed` answering `reset_already_pending` until the 24-hour sweep, having already
    // spent one of the three attempts. It is superseded here — `expired`, `outcomeAt` now, its code
    // cleared from the child's phone — and the attempt keeps counting.
    const superseded = open.filter((request) => request.state === "requested" || request.state === "mailbox_confirmed");
    if (superseded.length > 0) {
      await prisma.mfaResetRequest.updateMany({
        where: { parentId: parent.id, state: { in: ["requested", "mailbox_confirmed"] } },
        data: { state: "expired", outcomeAt: new Date() },
      });
      // A superseded request must not keep a live code on the child's phone for its remaining minutes.
      for (const request of superseded) {
        await clearResetCodePayloads(request.id).catch((err) =>
          req.log.warn({ err, requestId: request.id }, "[mfa-reset] could not clear the code of a superseded request"),
        );
      }
    }

    const row = await prisma.mfaResetRequest.create({
      data: { parentId: parent.id, familyId: parent.familyId, state: "requested" },
    });
    // The mailbox link: a JWT naming this request, plus the Redis record that makes it single-use and
    // 30 minutes long. It is not a session and no route accepts it as one (#146's rule).
    const jti = newJti();
    const token = app.jwt.sign(
      { sub: parent.id, purpose: "mfa_reset_confirm", jti },
      { expiresIn: `${MFA_RESET_MAILBOX_TTL_SECONDS / 60}m` },
    );
    await getRedis().set(resetConfirmKey(jti), `${row.id}|${parent.id}`, "EX", MFA_RESET_MAILBOX_TTL_SECONDS);
    const cancelToken = app.jwt.sign(
      { sub: parent.id, purpose: "mfa_reset_cancel", requestId: row.id },
      { expiresIn: "7d" },
    );
    const linkBase = `${appPublicUrl()}/mfa/reset`;
    const link = `${linkBase}/confirm?token=${encodeURIComponent(token)}`;
    const cancelLink = `${linkBase}/cancel?token=${encodeURIComponent(cancelToken)}`;
    // Email hook, templates deferred (see CHANGELOG.d/2026-10-22-mfa-reset-api.md). In dev and test the
    // link is logged so the flow can be walked by hand; in production only the request id is logged,
    // because a live single-use link belongs in the mailbox and nowhere else.
    if (process.env.NODE_ENV !== "production") {
      req.log.info({ email: parent.email, requestId: row.id, link, cancelLink }, "[mfa-reset] email hook: confirm + cancel (templates deferred)");
    } else {
      req.log.info({ requestId: row.id }, "[mfa-reset] email hook: confirm + cancel not sent (templates deferred)");
    }
    return {
      ok: true,
      requestId: row.id,
      expiresAt: new Date(Date.now() + MFA_RESET_MAILBOX_TTL_SECONDS * 1000).toISOString(),
      ...(echoResetTokens ? { confirmToken: token } : {}),
    };
  });

  /**
   * The mailbox step: consume the 30-minute single-use link, mark the request `mailbox_confirmed`,
   * record the parent's email proof and retire separate verification links in the same transaction,
   * and only now tell the family's paired devices to show the code (claim 1b).
   *
   * A family whose only witness is a second parent gets no code and no command; the approving parent
   * is the witness.
   */
  app.post("/mfa/reset/confirm", { config: RL }, async (req, reply) => {
    const parsed = z.object({ token: z.string().min(1) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    let payload: { sub: string; purpose?: string; jti?: string };
    try {
      payload = app.jwt.verify(parsed.data.token);
    } catch {
      return reply.code(401).send({ error: "invalid_or_expired_token" });
    }
    if (payload.purpose !== "mfa_reset_confirm" || !payload.jti) {
      return reply.code(401).send({ error: "invalid_or_expired_token" });
    }
    // Atomic single use, the same Lua GET+DEL `/reset/confirm` uses (Redis 5.0 has no GETDEL).
    let record: string | null;
    try {
      record = (await getRedis().eval(
        "local v = redis.call('GET', KEYS[1]); if v then redis.call('DEL', KEYS[1]) end; return v",
        1,
        resetConfirmKey(payload.jti),
      )) as string | null;
    } catch (err) {
      req.log.error({ err }, "[security] MFA reset link store unreachable — refusing confirm");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    if (!record) return reply.code(401).send({ error: "invalid_or_expired_token" });
    const [requestId, parentId] = record.split("|");
    if (!requestId || parentId !== payload.sub) return reply.code(401).send({ error: "invalid_or_expired_token" });
    const request = await prisma.mfaResetRequest.findUnique({ where: { id: requestId } });
    if (!request) return reply.code(401).send({ error: "invalid_or_expired_token" });
    if (request.state !== "requested") return reply.code(409).send({ error: "request_not_open" });

    const [parent, devices] = await Promise.all([
      prisma.parent.findUnique({ where: { id: request.parentId }, select: { displayName: true } }),
      // #790: the reset code is shown by a phone that can prove it is the family's device. A pending
      // row would be handed a command the app never told the parent about, so it is not a recipient.
      prisma.device.findMany({ where: { child: { familyId: request.familyId }, pairedAt: { not: null } }, select: { id: true } }),
    ]);
    const code = devices.length > 0 ? generateResetCode() : null;
    const confirmedAt = new Date();
    const codeExpiresAt = code ? new Date(confirmedAt.getTime() + MFA_RESET_CODE_TTL_SECONDS * 1000) : null;
    const claimed = await prisma.$transaction(async (tx) => {
      const updated = await tx.mfaResetRequest.updateMany({
        where: { id: request.id, state: "requested" },
        data: {
          state: "mailbox_confirmed",
          emailConfirmedAt: confirmedAt,
          ...(code && codeExpiresAt ? { codeHash: hashResetCode(code), codeExpiresAt } : {}),
        },
      });
      if (updated.count !== 1) return false;
      await verifyEmailFromRecovery(request.parentId, tx);
      return true;
    });
    if (!claimed) return reply.code(409).send({ error: "request_not_open" });

    if (code && codeExpiresAt) {
      try {
        for (const device of devices) {
          await enqueueDeviceCommand(
            device.id,
            "show_reset_code",
            {
              requestId: request.id,
              parentName: parent?.displayName ?? "",
              code,
              expiresAt: codeExpiresAt.toISOString(),
            },
            // The command lives exactly as long as the code it carries.
            { ttlSeconds: MFA_RESET_CODE_TTL_SECONDS },
          );
        }
      } catch (err) {
        // Fail closed and say so: the mailbox step is spent, no phone can show the code, and the
        // 24-hour expiry ends the request. Answering 200 would promise a code nobody received.
        req.log.error({ err, requestId: request.id }, "[mfa-reset] witness dispatch failed");
        return reply.code(503).send({ error: "witness_dispatch_failed", requestId: request.id });
      }
    }
    return {
      ok: true,
      requestId: request.id,
      witness: code ? "device" : "parent",
      ...(codeExpiresAt ? { codeExpiresAt: codeExpiresAt.toISOString() } : {}),
    };
  });

  /**
   * Submit the 8-digit code shown on a paired device. Unauthenticated by construction: the parent
   * being reset cannot hold a session — `/login` needs the authenticator they lost — so the request id
   * (a 122-bit uuid, returned only to whoever passed the password and mailbox steps) and the code are
   * the whole proof. Five wrong codes end the request (claim 1c).
   */
  app.post("/mfa/reset/witness", { config: RL }, async (req, reply) => {
    const parsed = z
      .object({ requestId: z.string().min(1).max(64), code: digitsSchema(8) })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const request = await prisma.mfaResetRequest.findUnique({ where: { id: parsed.data.requestId } });
    if (!request) return reply.code(401).send({ error: "invalid_witness" });
    if (request.state !== "mailbox_confirmed") return reply.code(409).send({ error: "request_not_open" });
    // An expired code spends no attempt: a guess against it cannot win, so the counter would only
    // burn the request for a parent who needs a fresh link.
    if (!request.codeHash || !request.codeExpiresAt || request.codeExpiresAt.getTime() <= Date.now()) {
      return reply.code(401).send({ error: "invalid_witness" });
    }
    if (!resetCodeMatches(parsed.data.code, request.codeHash)) {
      // One atomic increment with RETURNING, so two concurrent guesses cannot both read "4".
      const rows = await prisma.$queryRaw<Array<{ failedCodeAttempts: number }>>`
        UPDATE "MfaResetRequest"
        SET "failedCodeAttempts" = "failedCodeAttempts" + 1
        WHERE "id" = ${request.id} AND "state" = 'mailbox_confirmed'
        RETURNING "failedCodeAttempts"`;
      if (!rows[0]) return reply.code(409).send({ error: "request_not_open" });
      const attempts = rows[0].failedCodeAttempts;
      if (attempts >= MFA_RESET_MAX_CODE_ATTEMPTS) {
        await prisma.mfaResetRequest.updateMany({
          where: { id: request.id, state: "mailbox_confirmed" },
          data: { state: "too_many_attempts", outcomeAt: new Date() },
        });
        await clearResetCodePayloads(request.id).catch(() => 0);
        return reply.code(401).send({ error: "too_many_attempts" });
      }
      return reply.code(401).send({ error: "invalid_witness", attemptsRemaining: MFA_RESET_MAX_CODE_ATTEMPTS - attempts });
    }
    const windowEndsAt = await passWitness(request, { kind: "device", ref: null }, req);
    if (!windowEndsAt) return reply.code(409).send({ error: "request_not_open" });
    return { ok: true, state: "witness_passed", windowEndsAt: windowEndsAt.toISOString() };
  });

  /**
   * The other witness: another `owner` or `co-parent` of the same family approves from their own
   * signed-in app (claim 4). A `guardian` cannot — that access is deliberately partial — and a parent
   * of another family cannot, even an owner of one.
   *
   * The scope is the *request's* family, not the token's snapshot, so the check cannot be borrowed.
   */
  app.post("/mfa/reset/approve", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const parsed = z.object({ requestId: z.string().min(1).max(64) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as { sub: string };
    const caller = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!caller) return reply.code(404).send({ error: "parent_not_found" });
    const request = await prisma.mfaResetRequest.findUnique({ where: { id: parsed.data.requestId } });
    if (!request) return reply.code(404).send({ error: "not_found" });
    if (request.familyId !== caller.familyId) return reply.code(403).send({ error: "forbidden" });
    if (request.parentId === caller.id) return reply.code(403).send({ error: "forbidden" });
    if (caller.role !== "owner" && caller.role !== "co-parent") return reply.code(403).send({ error: "role_not_allowed" });
    if (request.state !== "mailbox_confirmed") return reply.code(409).send({ error: "request_not_open" });

    const windowEndsAt = await passWitness(request, { kind: "parent", ref: caller.id }, req);
    if (!windowEndsAt) return reply.code(409).send({ error: "request_not_open" });
    return { ok: true, state: "witness_passed", windowEndsAt: windowEndsAt.toISOString() };
  });

  /**
   * Cancel a request. Two callers, one outcome, and neither needs anything the other has:
   *
   *  - the cancel link, one click, no sign-in — cancelling can only keep things as they are;
   *  - another owner or co-parent of the family, signed in, from their app.
   *
   * Cancelling is idempotent: a request that has already left the open set answers with its state.
   */
  app.post("/mfa/reset/cancel", { config: RL }, async (req, reply) => {
    const parsed = z
      .object({ token: z.string().min(1).optional(), requestId: z.string().min(1).max(64).optional() })
      .safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    const finish = async (requestId: string, state: "cancelled_by_link" | "cancelled_by_parent", reason: "link" | "parent") => {
      const updated = await prisma.mfaResetRequest.updateMany({
        where: { id: requestId, state: { in: [...OPEN_RESET_STATES] } },
        data: { state, cancelledReason: reason, outcomeAt: new Date() },
      });
      if (updated.count === 1) {
        await clearResetCodePayloads(requestId).catch((err) =>
          req.log.warn({ err }, "[mfa-reset] could not clear the device code payload after cancellation"),
        );
      }
      const fresh = await prisma.mfaResetRequest.findUnique({ where: { id: requestId } });
      return reply.send({ ok: true, state: fresh?.state ?? state });
    };

    if (parsed.data.token) {
      let payload: { sub?: string; purpose?: string; requestId?: string };
      try {
        payload = app.jwt.verify(parsed.data.token);
      } catch {
        return reply.code(401).send({ error: "invalid_or_expired_token" });
      }
      if (payload.purpose !== "mfa_reset_cancel" || !payload.requestId || !payload.sub) {
        return reply.code(401).send({ error: "invalid_or_expired_token" });
      }
      const request = await prisma.mfaResetRequest.findUnique({ where: { id: payload.requestId } });
      // The link names one request and one parent; anything else is a stale or forged link.
      if (!request || request.parentId !== payload.sub) {
        return reply.code(401).send({ error: "invalid_or_expired_token" });
      }
      return finish(request.id, "cancelled_by_link", "link");
    }

    try {
      await req.jwtVerify();
    } catch {
      return reply.code(401).send({ error: "unauthorized" });
    }
    const user = req.user as { sub?: string; role?: string; purpose?: string; jti?: string; iat?: number; sv?: number };
    if (!isBearerSession(user) || user.role !== "parent" || !user.sub) {
      return reply.code(401).send({ error: "unauthorized" });
    }
    if (!(await isParentSessionLive(user))) return reply.code(401).send({ error: "session_revoked" });
    if (!parsed.data.requestId) return reply.code(400).send({ error: "request_id_required" });
    const caller = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!caller) return reply.code(404).send({ error: "parent_not_found" });
    const request = await prisma.mfaResetRequest.findUnique({ where: { id: parsed.data.requestId } });
    if (!request) return reply.code(404).send({ error: "not_found" });
    if (request.familyId !== caller.familyId) return reply.code(403).send({ error: "forbidden" });
    if (request.parentId === caller.id) return reply.code(403).send({ error: "forbidden" });
    if (caller.role !== "owner" && caller.role !== "co-parent") return reply.code(403).send({ error: "role_not_allowed" });
    return finish(request.id, "cancelled_by_parent", "parent");
  });

  /**
   * The end of the wait: `{email, password, requestId}`, refused until `windowEndsAt` (claim 1d) and
   * for any request that is not `witness_passed`.
   *
   * On success it runs ADR-0023's recovery sequence exactly as amended on 2026-10-22 (decision 5):
   * register the recovery token's record, revoke every session, one transaction that clears
   * `mfaSecret`, deletes any remaining codes and records the outcome, then sign the 15-minute
   * `purpose: "mfa_recovery"` token. `mfaEnabled` stays true, so the account still demands a second
   * factor and `/login` answers `mfa_reenroll_required` until the parent enrols again (claim 5).
   *
   * There is no second "MFA cleared" path in this file, and this one refuses everything except a
   * request that passed its witness and waited out its window.
   */
  app.post("/mfa/reset/complete", { config: RL }, async (req, reply) => {
    const parsed = z
      .object({
        email: z.string().email().transform((e) => e.trim().toLowerCase()),
        password: z.string().min(1).max(256),
        requestId: z.string().min(1).max(64),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const parent = await prisma.parent.findUnique({ where: { email: parsed.data.email } });
    const passwordHash = parent?.passwordHash ?? (await unknownParentPasswordHash());
    const passwordOk = await argon2.verify(passwordHash, parsed.data.password).catch(() => false);
    if (!parent || !passwordOk) return reply.code(401).send({ error: "invalid_credentials" });

    const request = await prisma.mfaResetRequest.findUnique({ where: { id: parsed.data.requestId } });
    // "No such request" and "another parent's request" are one answer: this route is not an oracle
    // for other accounts' request ids.
    if (!request || request.parentId !== parent.id) return reply.code(404).send({ error: "request_not_found" });

    const refusals: Record<string, string> = {
      requested: "witness_required",
      mailbox_confirmed: "witness_required",
      cancelled_by_signin: "request_cancelled",
      cancelled_by_link: "request_cancelled",
      cancelled_by_parent: "request_cancelled",
      expired: "request_expired",
      too_many_attempts: "too_many_attempts",
      completed: "request_completed",
    };
    const refusal = refusals[request.state];
    if (refusal) return reply.code(409).send({ error: refusal });
    if (request.state !== "witness_passed") return reply.code(409).send({ error: "request_not_open" });

    // Claim 1d: before the window ends nothing changes at all — no token, no revocation, no write.
    const windowEndsAt = request.windowEndsAt;
    if (!windowEndsAt || windowEndsAt.getTime() > Date.now()) return reply.code(409).send({ error: "window_open" });

    // ADR-0023 step 1: the token's record first, so a failure after the commit cannot leave the
    // parent recovered with no token (#199's lockout, one path across).
    const jti = randomBytes(16).toString("hex");
    await getRedis().set(recoveryKey(jti), parent.id, "EX", RECOVERY_TTL_SECONDS);
    // Step 2: every session, not best-effort (#199): if this throws the request stays open.
    await revokeAllRefreshTokens(parent.id);

    // Step 3: one transaction — the factor goes, the remaining codes go, the outcome is recorded once.
    const completedAt = new Date();
    const consumed = await prisma.$transaction(async (tx) => {
      const claimed = await tx.mfaResetRequest.updateMany({
        where: { id: request.id, state: "witness_passed" },
        data: { state: "completed", completedAt, outcomeAt: completedAt },
      });
      if (claimed.count !== 1) return false;
      await tx.parentMfaRecoveryCode.deleteMany({ where: { parentId: parent.id } });
      // #183 + ADR-0052: clear TOTP secret and SMS login factor alike while retaining verified phone.
      await tx.parent.update({ where: { id: parent.id }, data: { mfaEnabled: true, mfaSecret: null, mfaSmsEnabled: false, lastSecurityChangeAt: completedAt } });
      return true;
    });
    if (!consumed) {
      await getRedis().del(recoveryKey(jti)).catch(() => {});
      return reply.code(409).send({ error: "request_not_open" });
    }
    await clearResetCodePayloads(request.id).catch(() => 0);

    // Step 4: the same 15-minute purpose-scoped token `/mfa/recover` signs. No new token type.
    const recoveryToken = app.jwt.sign(
      { sub: parent.id, purpose: "mfa_recovery", jti },
      { expiresIn: `${RECOVERY_CODE_TTL_MINUTES}m` },
    );
    // Completion notice hook, templates deferred (ADR-0031 decision 4).
    req.log.info({ requestId: request.id }, "[mfa-reset] completion notice hook: email + push not sent (templates deferred)");
    return { recoveryToken };
  });

  // --- ADR-0031 amendment 2026-10-23: the two reads the parent app needs -------------------------
  // Decision 8's read for "the parent it is about" had no route the requester could use, because that
  // parent has no session; and a co-parent's approval prompt had no way to find a request or name its
  // requester. This is exactly two routes, both read-only. Neither adds a state, a token or a cancel
  // path: the state machine and decision 3's cancel rules are unchanged.

  /** `createdAt` + 30 min, the mailbox link's life (decision 2.2) — only a `requested` row waits on it. */
  const mailboxLinkExpiresAt = (request: { state: string; createdAt: Date }): Date | null =>
    request.state === "requested" ? new Date(request.createdAt.getTime() + MFA_RESET_MAILBOX_TTL_SECONDS * 1000) : null;

  /** `emailConfirmedAt` + 24 h, the witness step's deadline (decision 3) — only `mailbox_confirmed` waits. */
  const witnessDeadline = (request: { state: string; emailConfirmedAt: Date | null }): Date | null =>
    request.state === "mailbox_confirmed" && request.emailConfirmedAt
      ? new Date(request.emailConfirmedAt.getTime() + MFA_RESET_WITNESS_DEADLINE_MS)
      : null;

  /**
   * The read-only view of one request: the stage and the deadline that stage is waiting on, and
   * nothing that is a credential.
   *
   * The fields are listed here, never spread from the row, so `codeHash`, the plaintext code,
   * `witnessRef`, device ids and anything about another parent are absent by construction rather than
   * by filtering. A derived field that does not apply to the current state is `null`, never a stale
   * value: the link exists only while `requested`; the code, its deadline and the attempt count only
   * while `mailbox_confirmed` (the code is spent when the witness passes). `emailConfirmedAt`,
   * `witnessKind`, `witnessAt`, `windowEndsAt` and `outcomeAt` are the row's own nulls when the
   * request never reached them.
   */
  const resetStatusView = (request: MfaResetRequestRow) => ({
    requestId: request.id,
    state: request.state,
    createdAt: request.createdAt,
    emailConfirmedAt: request.emailConfirmedAt,
    mailboxLinkExpiresAt: mailboxLinkExpiresAt(request),
    witnessDeadline: witnessDeadline(request),
    codeExpiresAt: request.state === "mailbox_confirmed" ? request.codeExpiresAt : null,
    attemptsRemaining:
      request.state === "mailbox_confirmed" ? MFA_RESET_MAX_CODE_ATTEMPTS - request.failedCodeAttempts : null,
    witnessKind: request.witnessKind,
    witnessAt: request.witnessAt,
    windowEndsAt: request.windowEndsAt,
    outcomeAt: request.outcomeAt,
  });

  /**
   * The requester re-reads their own request (amendment 2026-10-23, item 1).
   *
   * `POST`, not `GET`, because a password never goes in a URL — and the front door is `/complete`'s,
   * copied from it: this route's own 20/min bucket, the dummy hash for an unknown address so the work
   * is the same either way, `401 invalid_credentials` for a bad email or password, and one
   * `404 request_not_found` for "no such id" and "another parent's id" alike, so it is not an oracle
   * for other accounts' request ids.
   *
   * **It writes nothing.** It is not a sign-in, so it must not cancel the request: decision 3 makes a
   * successful sign-in the cancel signal precisely because that needs the authenticator this parent
   * has lost. It revokes nothing, acks nothing, and touches no row, command, email or counter except
   * this route's own rate-limit bucket.
   */
  app.post("/mfa/reset/status", { config: RL }, async (req, reply) => {
    const parsed = z
      .object({
        email: z.string().email().transform((e) => e.trim().toLowerCase()),
        password: z.string().min(1).max(256),
        requestId: z.string().min(1).max(64),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const parent = await prisma.parent.findUnique({ where: { email: parsed.data.email } });
    // The same unknown-address path as `/complete` and `/login`: verify against a dummy hash so timing
    // does not distinguish the two, and answer one refusal.
    const passwordHash = parent?.passwordHash ?? (await unknownParentPasswordHash());
    const passwordOk = await argon2.verify(passwordHash, parsed.data.password).catch(() => false);
    if (!parent || !passwordOk) return reply.code(401).send({ error: "invalid_credentials" });

    const request = await prisma.mfaResetRequest.findUnique({ where: { id: parsed.data.requestId } });
    if (!request || request.parentId !== parent.id) return reply.code(404).send({ error: "request_not_found" });

    return resetStatusView(request);
  });

  /**
   * The family's open requests, for whoever has to act on one before decision 4's push messages exist
   * (amendment 2026-10-23, item 2): another `owner`/`co-parent` approving (decision 2.3) or cancelling
   * (decision 3) from their own app.
   *
   * The gate is `/approve`'s, copied: a live parent session, then the caller's own row, then the role —
   * a `guardian` is refused `403 role_not_allowed` because partial access is not approval. Only
   * `mailbox_confirmed` and `witness_passed` are listed: nothing reaches a child device before the
   * mailbox step, and an approval comes after it. The caller's own requests are not listed — those are
   * what `status` is for, and this list exists to act on someone else's.
   *
   * The requester's `displayName` and role are returned because the prompt has to name them. The
   * address is not, and neither is `witnessRef`.
   */
  app.get("/mfa/reset/pending", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const user = req.user as { sub: string };
    const caller = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!caller) return reply.code(404).send({ error: "parent_not_found" });
    if (caller.role !== "owner" && caller.role !== "co-parent") return reply.code(403).send({ error: "role_not_allowed" });

    // The caller's family, not a token snapshot: the same rule `/approve` applies to the request's
    // family, so the scope cannot be borrowed from a stale claim.
    const open = await prisma.mfaResetRequest.findMany({
      where: {
        familyId: caller.familyId,
        parentId: { not: caller.id },
        state: { in: ["mailbox_confirmed", "witness_passed"] },
      },
      orderBy: { createdAt: "asc" },
      select: { id: true, parentId: true, state: true, createdAt: true, emailConfirmedAt: true, windowEndsAt: true },
    });
    const requesters = open.length
      ? await prisma.parent.findMany({
          where: { id: { in: [...new Set(open.map((request) => request.parentId))] } },
          select: { id: true, displayName: true, role: true },
        })
      : [];
    const byId = new Map(requesters.map((parent) => [parent.id, parent]));
    return {
      requests: open.map((request) => {
        // A request cascades with its parent row, so a missing one is unreachable in practice.
        const requester = byId.get(request.parentId);
        return {
          requestId: request.id,
          state: request.state,
          requester: {
            parentId: request.parentId,
            displayName: requester?.displayName ?? "",
            role: requester?.role ?? "",
          },
          createdAt: request.createdAt,
          emailConfirmedAt: request.emailConfirmedAt,
          witnessDeadline: witnessDeadline(request),
          windowEndsAt: request.windowEndsAt,
        };
      }),
    };
  });

  // --- #167: a password-reset link is single-use ------------------------------------------------
  // `reset:<jti>` is the record the Lua consume removes (the token's `jti` is its only identity);
  // `reset:latest:<parentId>` names the one jti still honoured, so a second /reset/request kills the
  // first. Both live 15 minutes, the token's own lifetime.
  const RESET_TTL_SECONDS = 15 * 60;
  /** One link per address per minute — see the SET NX at the top of /reset/request. */
  const RESET_COOLDOWN_SECONDS = 60;
  const resetKey = (jti: string) => `reset:${jti}`;
  const resetLatestKey = (parentId: string) => `reset:latest:${parentId}`;
  const resetCooldownKey = (email: string) => `reset:cooldown:${createHash("sha256").update(email).digest("hex")}`;

  /**
   * Put a consumed `reset:<jti>` record back after a failure past the point of consumption.
   *
   * #162 made a 5xx from the counter bump retryable with the same token, and that is load-bearing:
   * the client retries a failed reset instead of asking for a new link. Because the single-use
   * consume runs *before* the work, the record must be restored here or the retry would answer 401.
   * The TTL is the token's own remaining lifetime (`exp - now`), not a fresh 900 — a restored record
   * must never outlive the signed token it stands for. If the token has already expired there is
   * nothing to restore. Do not delete this as dead code.
   */
  const restoreResetToken = async (parentId: string, jti: string, exp: number | undefined, req: FastifyRequest): Promise<void> => {
    if (typeof exp !== "number") return;
    const remaining = exp - Math.floor(Date.now() / 1000);
    if (remaining <= 0) return;
    await getRedis().set(resetKey(jti), parentId, "EX", remaining).catch((err) => {
      req.log.error({ err }, "[security] could not restore a consumed reset token; the client's retry will need a new link");
    });
  };

  /** Issue a 15-minute password-reset token (logged to console as the email stub). */
  // NOTE: email delivery is stubbed — production would send this token via a real email
  // provider; it is printed to the server log instead.
  app.post("/reset/request", { config: RL }, async (req, reply) => {
    const parsed = z.object({ email: z.string().email().transform((e) => e.trim().toLowerCase()) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const redis = getRedis();
    // #167 review: one link per address per minute, claimed *before* the parent lookup. Two reasons:
    // the cooldown stops a stranger from repeatedly superseding a parent's newest link (and flooding
    // their inbox) — a lever the supersession rule creates; and because the claim runs first, a Redis
    // outage answers the same 503 for a known and an unknown address alike.
    let claimed: string | null;
    try {
      claimed = await redis.set(resetCooldownKey(parsed.data.email), "1", "EX", RESET_COOLDOWN_SECONDS, "NX");
    } catch (err) {
      req.log.error({ err }, "[security] reset cooldown store unreachable — refusing reset request");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    // Inside the cooldown: the same `{ok:true}` as a fresh request, but no new link and no email.
    if (claimed === null) return { ok: true };
    // A failure after the claim must release it, or the parent's retry inside the minute is told
    // "sent" while nothing was sent — the rule the cooldown was built on. The release runs only on
    // failure paths, and the lookup that can fail runs for known and unknown addresses alike, so it
    // reveals nothing (and /register's 409 already publishes existence).
    const releaseCooldown = () => redis.del(resetCooldownKey(parsed.data.email)).catch(() => 0);
    try {
      const parent = await prisma.parent.findUnique({ where: { email: parsed.data.email } });
      if (parent) {
        const jti = newJti();
        const token = app.jwt.sign({ sub: parent.id, purpose: "password_reset", jti }, { expiresIn: "15m" });
        // Issuing a link that can never be redeemed is worse than a 5xx, so both writes are awaited
        // before the email goes out. Superseding is the `latest` write alone: the older key stays
        // until its TTL, but no confirm will honour it.
        await redis.set(resetKey(jti), parent.id, "EX", RESET_TTL_SECONDS);
        await redis.set(resetLatestKey(parent.id), jti, "EX", RESET_TTL_SECONDS);
        // Phase 2a: the live token goes only into the email (audit API-07: it used to be logged).
        const link = `${appPublicUrl()}/reset?token=${encodeURIComponent(token)}`;
        const result = await getEmailSender().send(passwordResetEmail(parent.email, link));
        if (!result.ok) {
          req.log.error({ reason: result.reason }, "password reset email failed");
          await releaseCooldown(); // provider refused: let the parent's retry send again
        }
      }
    } catch (err) {
      await releaseCooldown();
      req.log.error({ err }, "[security] reset request failed after the cooldown claim; released for the retry");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    return { ok: true };
  });

  /**
   * ADR-0051 §3: spend an emailed verification link. Only an explicit POST spends it (the link page's button),
   * never the page GET, so a mail scanner that prefetches the link changes nothing. Unknown, expired, retired,
   * spent and malformed tokens all get the same answer. The token is never logged.
   */
  app.post("/email-verification/confirm", { config: RL }, async (req, reply) => {
    const parsed = z.object({ token: z.string().min(1).max(256) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_or_expired_link" });
    let result: "verified" | "invalid";
    try {
      result = await consumeEmailVerificationToken(parsed.data.token);
    } catch {
      req.log.error("[security] email verification confirm failed in the store; nothing was spent");
      return reply.code(503).send({ error: "verification_unavailable" });
    }
    if (result !== "verified") return reply.code(400).send({ error: "invalid_or_expired_link" });
    return reply.code(200).send({ verified: true });
  });

  /** Validate a reset token, set the argon2 password and record its mailbox proof atomically. */
  app.post("/reset/confirm", { config: RL }, async (req, reply) => {
    const parsed = z.object({ token: z.string().min(1), password: z.string().min(12) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    let payload: { sub: string; purpose?: string; jti?: string; exp?: number };
    try {
      payload = app.jwt.verify<{ sub: string; purpose?: string; jti?: string; exp?: number }>(parsed.data.token);
    } catch {
      return reply.code(401).send({ error: "invalid_or_expired_token" });
    }
    // A token minted before #167 has no `jti` and no store record: it is refused like a spent link,
    // the same one-re-login migration cost ADR-0025 accepted for legacy refresh records.
    if (payload.purpose !== "password_reset" || !payload.jti) {
      return reply.code(401).send({ error: "invalid_or_expired_token" });
    }
    const redis = getRedis();
    // Atomic single use, before the hash is computed: the Lua GET+DEL returns the owner to exactly
    // one caller, so of two concurrent confirmations of the same link only one can proceed. A missing
    // key is a spent, superseded or expired token. Redis 5.0 has no GETDEL (the shared test server
    // runs 5.0.14, and devices.ts:217 uses this same script for pairing codes).
    let owner: string | null;
    try {
      owner = (await redis.eval(
        "local v = redis.call('GET', KEYS[1]); if v then redis.call('DEL', KEYS[1]) end; return v",
        1,
        resetKey(payload.jti),
      )) as string | null;
    } catch (err) {
      // Not a spent link but an unreachable store: report a 5xx, which the #162 retry contract
      // already treats as transient, instead of telling the parent the link is dead. A script that
      // fails to run deletes nothing, so there is no record to restore.
      req.log.error({ err }, "[security] reset-token store unreachable — refusing reset confirm");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    if (owner !== payload.sub) return reply.code(401).send({ error: "invalid_or_expired_token" });
    // Superseded by a newer request (read after the consume: a request that lands between the two
    // still wins, and the older token stays dead either way). A store error here is not "superseded":
    // put the record back and fail as a 5xx, so the client's retry is not turned into a spent link.
    let latest: string | null;
    try {
      latest = await redis.get(resetLatestKey(payload.sub));
    } catch (err) {
      await restoreResetToken(payload.sub, payload.jti, payload.exp, req);
      req.log.error({ err }, "[security] reset-token store unreachable after the consume; restored for the retry");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    if (latest !== payload.jti) return reply.code(401).send({ error: "invalid_or_expired_token" });

    let passwordHash: string;
    try {
      passwordHash = await argon2.hash(parsed.data.password);
    } catch (err) {
      await restoreResetToken(payload.sub, payload.jti, payload.exp, req);
      req.log.error({ err }, "[security] password hashing failed after the reset token was consumed; restored for the retry");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    // osra-security#151: the new hash, the mailbox proof and the sessions-version bump (which ends every
    // session) commit in ONE transaction, the same fence as `/password`. A failure rolls all of it back and
    // the restored link makes the retry work; there is no window with the new password and old sessions live.
    let committed: number | null;
    try {
      committed = await revokeAllRefreshTokens(payload.sub, async (tx) => {
        await tx.parent.update({ where: { id: payload.sub }, data: { passwordHash, lastSecurityChangeAt: new Date() } });
        await verifyEmailFromRecovery(payload.sub, tx);
        await tx.phoneVerificationChallenge.updateMany({
          where: { parentId: payload.sub, purpose: "login", usedAt: null, invalidatedAt: null },
          data: { invalidatedAt: new Date() },
        });
      });
    } catch (err) {
      // Review API-8 answered 404 for "parent deleted between issuance and confirmation", which is
      // right for a *missing* parent but was used for every failure, so a transient database error
      // told the client its account was gone and the retry #162 promised never came. Decide from the
      // update error alone: P2025 is "record not found", everything else is transient. A re-read here
      // turned "cannot reach the database" into "not found" (and killed the link), so there is none.
      if (err instanceof Prisma.PrismaClientKnownRequestError && err.code === "P2025") {
        return reply.code(404).send({ error: "account_not_found" }); // really gone: link stays dead
      }
      await restoreResetToken(payload.sub, payload.jti, payload.exp, req);
      req.log.error({ err }, "[security] password update failed after the reset token was consumed; restored for the retry");
      return reply.code(503).send({ error: "reset_unavailable" });
    }
    // A missing row is a deleted account (`invalidateSessionsBefore` reads none); nothing was written.
    if (committed === null) return reply.code(404).send({ error: "account_not_found" });
    return { ok: true };
  });

  /** Exchange a refresh token for a new JWT + rotated refresh token (old one invalidated). */
  app.post("/token/refresh", { config: RL }, async (req, reply) => {
    const parsed = z.object({ refreshToken: z.string().min(1) }).safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const hash = hashToken(parsed.data.refreshToken);
    const redis = getRedis();
    const raw = await redis.get(liveKey(hash)).catch(() => null);
    if (!raw) {
      // Reuse detection (handoff item 1): a consumed token presented again = theft.
      const used = await redis.get(usedKey(hash)).catch(() => null);
      if (used) {
        const parentId = await redis.get(`refresh:owner:${hash}`).catch(() => null);
        if (parentId) {
          await revokeAllRefreshTokens(parentId);
          const jti = await redis.get(`refresh:jwt:${hash}`).catch(() => null);
          if (jti) {
            // ADR-0032: this is a revocation too, so it is written where a restart cannot lose it.
            // The version bump above already kills the token (it was minted at the previous `sv`);
            // the row covers the case the other way round, and costs one upsert on a path that has
            // already touched Postgres through `invalidateSessionsBefore`.
            await revokeTokenOnce(jti, parentId, 24 * 3600);
          }
        }
        return reply.code(401).send({ error: "refresh_token_reused" });
      }
      return reply.code(401).send({ error: "invalid_refresh_token" });
    }
    const stored = JSON.parse(raw) as { parentId: string; expiresAt: number; sv?: number };
    if (stored.expiresAt < Date.now()) {
      // Expired-but-present (the key's TTL and the stored instant can disagree by a few seconds):
      // retire it fully so the hash leaves the index too (#57).
      await retireRefreshToken(hash, stored.parentId);
      return reply.code(401).send({ error: "invalid_refresh_token" });
    }
    // #158: read the sessions version ONCE, before retiring the token and before the DB round trip,
    // then use that same value for the checks below and for the tokens minted at the end. A
    // revocation that lands after this read makes the new credentials stale (dead on use); a
    // revocation that landed before it is visible here and refuses the refresh outright. Reading the
    // version again at mint time was the TOCTOU: it let a refresh accepted before the revocation mint
    // a token stamped with the post-revocation version.
    const sv = await currentSessionVersion(stored.parentId);
    // A record without `sv` was written before #158. Its issuance time cannot be established
    // reliably (the legacy epoch is best-effort and expires after 8 days), and treating an unknown
    // version as current is exactly the fail-open this change removes. Force a re-login instead:
    // one authentication event per parent on deploy, once, against silent session resurrection.
    if (typeof stored.sv !== "number" || stored.sv < sv) {
      return reply.code(401).send({ error: "session_revoked" });
    }
    // Rotation: mark the presented token consumed before issuing new credentials.
    await retireRefreshToken(hash, stored.parentId);
    await redis.set(`refresh:owner:${hash}`, stored.parentId, "EX", Math.floor(REFRESH_TTL_MS / 1000));
    const parent = await prisma.parent.findUnique({ where: { id: stored.parentId } });
    if (!parent) return reply.code(401).send({ error: "invalid_refresh_token" });
    const { token, jti } = await signParentToken(app, parent, { sv });
    // Theft response: if the token we just consumed is ever presented again, the SESSION IT ROTATED
    // INTO (this jti) is what must die — `refresh:jwt:<old hash>` is how the reuse path finds it.
    await redis.set(`refresh:jwt:${hash}`, jti, "EX", Math.floor(REFRESH_TTL_MS / 1000));
    return { token, refreshToken: await issueRefreshToken(parent.id, sv, jti) };
  });

  /** Revoke a single refresh token (logout; always 200 — handoff item 2). */
  app.post("/logout", { config: RL }, async (req) => {
    const parsed = z.object({ refreshToken: z.string().min(1) }).safeParse(req.body);
    if (parsed.success) {
      const hash = hashToken(parsed.data.refreshToken);
      // Read the owner BEFORE deleting the live key — it is the only place the parentId lives for a
      // token that has never been rotated (#57).
      const redis = getRedis();
      const raw = await redis.get(liveKey(hash)).catch(() => null);
      let parentId: string | null = null;
      let jti: string | null = null;
      try {
        const rec = raw ? (JSON.parse(raw) as { parentId?: string; jti?: string | null }) : null;
        parentId = rec?.parentId ?? null;
        jti = rec?.jti ?? null;
      } catch { parentId = null; }
      await retireRefreshToken(hash, parentId);
      // ADR-0014: logging out a session also kills the access token that was issued with it.
      // ADR-0032: the record goes to Postgres before the cache, so a restarted or evicted Redis
      // cannot bring the token back. Both writes fail closed — a 200 that means "logged out" must
      // not rest on a revocation that exists nowhere durable.
      //
      // `parentId` is read from the same refresh record as `jti`, so it is present whenever `jti` is;
      // the empty-string fallback only covers a record someone wrote without one, and such a row is
      // stored for the record (its parent's cache rebuild cannot find it, and a refresh record with
      // no owner cannot be rotated back into a session anyway).
      if (jti) await revokeTokenOnce(jti, parentId ?? "");
    }
    return { ok: true };
  });

  /**
   * #716: a signed-in parent changes their password.
   *
   * A session alone is not enough: the current password is checked with the same argon2 compare as `/login`,
   * and an account with MFA also needs a current authenticator code or an unused recovery code, so a stolen
   * access token cannot take the account over. On success every session ends (the same revocation as
   * `/logout-all` and `/reset/confirm`, which also bumps the sessions version and closes sockets), and the
   * caller gets a fresh token pair in the response so this device stays signed in. The parent is emailed.
   *
   * The new hash and the sessions-version bump commit in one transaction (osra-security#151), so there is no
   * moment with a new password and the old sessions live, or an old-password sign-in carrying the new version.
   */
  app.post("/password", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const parsed = PasswordChangeSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(401).send({ error: "unauthorized" });
    const ok = await argon2.verify(parent.passwordHash, parsed.data.currentPassword).catch(() => false);
    if (!ok) return reply.code(401).send({ error: "invalid_credentials" });
    if (parsed.data.newPassword === parsed.data.currentPassword) {
      return reply.code(400).send({ error: "password_unchanged" });
    }

    let recoveryCodeId: string | null = null;
    if (parent.mfaEnabled) {
      const code = parsed.data.code?.trim() ?? "";
      // ADR-0052: a parent whose second step is a text message has no authenticator bound. No text is sent
      // for a password change (that would be a new message quota), so only a recovery code proves the second
      // factor there, and the refusal says so: the app must not ask for an authenticator code that cannot exist.
      // The reason is given only after the current password matched, so it tells a stranger nothing.
      const refusal = parent.mfaSecret ? "mfa_required" : "mfa_recovery_code_required";
      // Arabic-Indic and Persian digits (and spaces or direction marks) are read as the same code, as `/mfa/*` does.
      const digits = normalizeDigits(code);
      if (parent.mfaSecret && digits !== null && /^\d{6}$/.test(digits)) {
        if (!(await verifyTotpFresh(parent.id, parent.mfaSecret, digits))) {
          return reply.code(401).send({ error: refusal });
        }
      } else {
        const normalised = normaliseRecoveryCode(code);
        const candidate = normalised.length === RECOVERY_CODE_LENGTH
          ? await prisma.parentMfaRecoveryCode.findFirst({
            where: { parentId: parent.id, codeHash: hashRecoveryCode(normalised), usedAt: null },
          })
          : null;
        if (!candidate) return reply.code(401).send({ error: refusal });
        recoveryCodeId = candidate.id;
      }
    }

    const passwordHash = await argon2.hash(parsed.data.newPassword);
    // osra-security#151: the new hash, the recovery-code claim, the end of every open text-message sign-in
    // and the sessions-version bump commit in ONE transaction. No sign-in can then check the old password
    // against a row that already carries the new version (sign-ins also re-check the version they read,
    // `mintFencedSession`), and a failure anywhere rolls all of it back: old password, old sessions, code unspent.
    const codeSpent = new Error("recovery_code_spent");
    const staleSnapshot = new Error("credentials_changed");
    let committed: number | null;
    try {
      committed = await revokeAllRefreshTokens(parent.id, async (tx) => {
        // Under the row lock: the account must still have the sessions version whose current password (and
        // second step) was checked above. Otherwise another change committed in between; refuse, write nothing.
        const locked = await tx.parent.findUnique({ where: { id: parent.id }, select: { sessionVersion: true } });
        if (!locked || (locked.sessionVersion ?? 0) !== (parent.sessionVersion ?? 0)) throw staleSnapshot;
        if (recoveryCodeId) {
          // One-time use: of two concurrent requests with the same code, exactly one flips `usedAt`.
          const claimed = await tx.parentMfaRecoveryCode.updateMany({
            where: { id: recoveryCodeId, usedAt: null },
            data: { usedAt: new Date() },
          });
          if (claimed.count !== 1) throw codeSpent;
        }
        await tx.parent.update({ where: { id: parent.id }, data: { passwordHash, lastSecurityChangeAt: new Date() } });
        await tx.phoneVerificationChallenge.updateMany({
          where: { parentId: parent.id, purpose: "login", usedAt: null, invalidatedAt: null },
          data: { invalidatedAt: new Date() },
        });
      });
    } catch (err) {
      if (err === codeSpent) {
        return reply.code(401).send({ error: parent.mfaSecret ? "mfa_required" : "mfa_recovery_code_required" });
      }
      if (err === staleSnapshot) return reply.code(401).send({ error: "invalid_credentials" });
      throw err;
    }
    if (committed === null) throw new Error("password change committed no sessions version");
    // The caller's replacement session carries exactly the version this change committed.
    const { token, jti, sv } = await signParentToken(app, parent, { sv: committed });
    const refreshToken = await issueRefreshToken(parent.id, sv, jti);
    // The change has happened; a mail provider outage must not turn it into an error the app retries.
    try {
      const sent = await getEmailSender().send(passwordChangedEmail(parent.email));
      if (!sent.ok) req.log.warn({ reason: sent.reason }, "password changed email failed");
    } catch (err) {
      req.log.warn({ err }, "password changed email failed");
    }
    return { ok: true, token, refreshToken };
  });

  /** Revoke every refresh token of the authenticated parent (handoff item 2). */
  app.post("/logout-all", { preHandler: requireJwt, config: RL }, async (req) => {
    const user = req.user as { sub: string };
    await revokeAllRefreshTokens(user.sub);
    return { ok: true };
  });

  // --- ADR-0052 (#1305 item 13): parent phone verification & SMS 2FA ---------------------------

  /**
   * Strict re-auth proof for phone-number changes and SMS 2FA enable/disable:
   * - If TOTP is enrolled (`mfaEnabled && mfaSecret`), MUST prove with a fresh TOTP code (password
   *   alone cannot bypass or weaken an enrolled authenticator — Ahmed #1305#7247488442).
   * - Otherwise, requires the account password.
   */
  const provesForPhoneOrSmsChange = async (
    req: FastifyRequest,
    parent: { id: string; passwordHash: string; mfaEnabled: boolean; mfaSecret: string | null },
    data: { password?: string; code?: string },
  ): Promise<{ ok: true } | { ok: false; error: "totp_reauth_required" | "reauth_required" }> => {
    if (parent.mfaEnabled && parent.mfaSecret) {
      if (data.code && (await verifyTotpFresh(parent.id, parent.mfaSecret, data.code))) {
        return { ok: true };
      }
      return { ok: false, error: "totp_reauth_required" };
    }
    if (data.password) {
      try {
        if (await argon2.verify(parent.passwordHash, data.password)) return { ok: true };
      } catch (err) {
        req.log.warn({ err }, "Phone/SMS re-auth password check failed");
      }
    }
    return { ok: false, error: "reauth_required" };
  };

  /**
   * Constant-time verification + atomic single-use spend of a durable `PhoneVerificationChallenge`.
   * Locks the challenge after 5 wrong guesses and charges the account-wide attempt budget across
   * resends so requesting a new code never replenishes guesses.
   */
  const verifyAndSpendPhoneChallenge = async (opts: {
    challengeId: string;
    expectedParentId?: string;
    allowedPurposes: PhoneChallengePurpose[];
    code: string;
  }): Promise<
    | {
      ok: true;
      challenge: {
        id: string; parentId: string; purpose: PhoneChallengePurpose; targetPhone: string;
        parentSessionVersion: number | null;
      };
    }
    | { ok: false; statusCode: number; error: string }
  > => {
    const challenge = await prisma.phoneVerificationChallenge.findUnique({ where: { id: opts.challengeId } });
    if (
      !challenge ||
      (opts.expectedParentId && challenge.parentId !== opts.expectedParentId) ||
      !opts.allowedPurposes.includes(challenge.purpose as PhoneChallengePurpose)
    ) {
      return { ok: false, statusCode: 401, error: "invalid_or_expired_challenge" };
    }
    if (await isAccountAttemptBudgetExhausted(challenge.parentId)) {
      return { ok: false, statusCode: 429, error: "too_many_attempts" };
    }
    const now = new Date();
    if (challenge.lockedAt || challenge.attempts >= PHONE_CHALLENGE_MAX_ATTEMPTS) {
      return { ok: false, statusCode: 429, error: "challenge_locked" };
    }
    if (challenge.usedAt || challenge.invalidatedAt || challenge.expiresAt.getTime() <= now.getTime()) {
      return { ok: false, statusCode: 401, error: "invalid_or_expired_challenge" };
    }

    // Atomically claim one attempt slot BEFORE comparing the digest (Ahmed #1323 Finding 2):
    // concurrent wrong guesses cannot exceed PHONE_CHALLENGE_MAX_ATTEMPTS comparisons.
    const claimed = await prisma.phoneVerificationChallenge.updateMany({
      where: {
        id: challenge.id,
        parentId: challenge.parentId,
        purpose: challenge.purpose,
        attempts: { lt: PHONE_CHALLENGE_MAX_ATTEMPTS },
        lockedAt: null,
        usedAt: null,
        invalidatedAt: null,
        expiresAt: { gt: now },
      },
      data: { attempts: { increment: 1 } },
    });
    if (!claimed || claimed.count !== 1) {
      const latest = await prisma.phoneVerificationChallenge.findUnique({ where: { id: challenge.id } });
      if (latest && (latest.lockedAt || latest.attempts >= PHONE_CHALLENGE_MAX_ATTEMPTS)) {
        return { ok: false, statusCode: 429, error: "challenge_locked" };
      }
      return { ok: false, statusCode: 401, error: "invalid_or_expired_challenge" };
    }

    const matches = verifyPhoneChallengeDigest(challenge.codeDigest, {
      challengeId: challenge.id,
      parentId: challenge.parentId,
      purpose: challenge.purpose as PhoneChallengePurpose,
      targetPhone: challenge.targetPhone,
      code: opts.code,
    });
    if (!matches) {
      const locked = await prisma.phoneVerificationChallenge.updateMany({
        where: {
          id: challenge.id,
          attempts: { gte: PHONE_CHALLENGE_MAX_ATTEMPTS },
          lockedAt: null,
          usedAt: null,
        },
        data: { lockedAt: now },
      });
      const acct = await recordAccountFailedAttempt(challenge.parentId);
      if (acct.exhausted) {
        await prisma.phoneVerificationChallenge
          .updateMany({
            where: { parentId: challenge.parentId, usedAt: null, invalidatedAt: null },
            data: { invalidatedAt: now },
          })
          .catch(() => undefined);
      }
      if (locked && locked.count > 0) {
        return { ok: false, statusCode: 429, error: "challenge_locked" };
      }
      const post = await prisma.phoneVerificationChallenge.findUnique({ where: { id: challenge.id } });
      if (post && (post.lockedAt || post.attempts >= PHONE_CHALLENGE_MAX_ATTEMPTS)) {
        return { ok: false, statusCode: 429, error: "challenge_locked" };
      }
      if (acct.exhausted) return { ok: false, statusCode: 429, error: "too_many_attempts" };
      return { ok: false, statusCode: 401, error: "invalid_code" };
    }

    const spent = await prisma.phoneVerificationChallenge.updateMany({
      where: {
        id: challenge.id,
        usedAt: null,
        lockedAt: null,
        invalidatedAt: null,
        expiresAt: { gt: now },
      },
      data: { usedAt: now },
    });
    if (!spent || spent.count !== 1) {
      return { ok: false, statusCode: 401, error: "invalid_or_expired_challenge" };
    }

    return {
      ok: true,
      challenge: {
        id: challenge.id,
        parentId: challenge.parentId,
        purpose: challenge.purpose as PhoneChallengePurpose,
        targetPhone: challenge.targetPhone,
        parentSessionVersion: typeof challenge.parentSessionVersion === "number" ? challenge.parentSessionVersion : null,
      },
    };
  };

  /** Return MFA and masked phone status for the authenticated parent (never exposes raw phone). */
  app.get("/mfa/status", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    return {
      mfaEnabled: Boolean(parent.mfaEnabled),
      totpEnabled: Boolean(parent.mfaEnabled && parent.mfaSecret),
      mfaSmsEnabled: Boolean(parent.mfaSmsEnabled),
      phoneVerified: Boolean(parent.phoneVerifiedAt && parent.phoneNumber),
      maskedPhone: safeMaskedPhone(parent.phoneNumber),
      otpChannel: getOtpSender().channel,
    };
  });

  /** Start phone verification (first-time link or re-authenticated phone number change). */
  app.post("/phone/start", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const parsed = z
      .object({
        phoneNumber: z.string().min(4).max(32),
        password: z.string().min(1).max(256).optional(),
        code: digitsSchema(6).optional(),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    const normalized = normalizeE164Phone(parsed.data.phoneNumber);
    if (!normalized) return reply.code(400).send({ error: "invalid_phone_number" });
    if (!isAllowedSmsCountry(normalized)) {
      return reply.code(400).send({ error: "phone_country_not_allowed" });
    }

    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });

    const isChange = Boolean(parent.phoneVerifiedAt && parent.phoneNumber);
    const purpose: PhoneChallengePurpose = isChange ? "change_phone" : "link_phone";
    if (isChange) {
      const proof = await provesForPhoneOrSmsChange(req, parent, parsed.data);
      if (!proof.ok) return reply.code(401).send({ error: proof.error });
    }

    const quota = await claimSmsSendQuotas(parent.id, purpose, process.env, normalized);
    if (!quota.ok) return reply.code(429).send({ error: quota.reason });

    const now = new Date();
    const expiresAt = new Date(now.getTime() + LINK_CHALLENGE_TTL_MS);
    const challengeId = randomUUID();
    const otpCode = generateSixDigitCode();
    const codeDigest = computePhoneChallengeDigest({
      challengeId,
      parentId: parent.id,
      purpose,
      targetPhone: normalized,
      code: otpCode,
    });

    await prisma.$transaction(async (tx) => {
      await tx.phoneVerificationChallenge.updateMany({
        where: { parentId: parent.id, purpose, usedAt: null, invalidatedAt: null },
        data: { invalidatedAt: now },
      });
      await tx.phoneVerificationChallenge.create({
        data: {
          id: challengeId,
          parentId: parent.id,
          purpose,
          targetPhone: normalized,
          codeDigest,
          expiresAt,
        },
      });
    });

    const otpSender = getOtpSender();
    let smsStatus: "accepted" | "temporarily_failed" | "permanently_failed" | "disabled" = "temporarily_failed";
    try {
      const res = await otpSender.sendOtp({
        to: normalized,
        code: otpCode,
        purpose,
        locale: await otpLocaleFor(req, parent.id, otpSender.channel),
      });
      smsStatus = res.status;
    } catch {
      smsStatus = "temporarily_failed";
    }

    if (smsStatus !== "accepted") {
      await prisma.phoneVerificationChallenge
        .updateMany({ where: { id: challengeId }, data: { invalidatedAt: new Date() } })
        .catch(() => undefined);
      if (smsStatus === "temporarily_failed") {
        await releaseSmsCooldown(parent.id, purpose, normalized, process.env, { refundPhoneDailyCap: true });
        return reply
          .code(503)
          .send({ error: "sms_temporarily_unavailable", deliveryStatus: smsStatus, channel: otpSender.channel });
      }
      if (smsStatus === "disabled") {
        return reply.code(503).send({ error: "sms_disabled", deliveryStatus: smsStatus, channel: otpSender.channel });
      }
      return reply
        .code(422)
        .send({ error: "sms_delivery_failed", deliveryStatus: smsStatus, channel: otpSender.channel });
    }

    return {
      challengeId,
      purpose,
      maskedPhone: safeMaskedPhone(normalized),
      expiresAt: expiresAt.toISOString(),
      deliveryStatus: "accepted" as const,
      channel: otpSender.channel,
      resendAfterSeconds: RESEND_COOLDOWN_SECONDS,
    };
  });

  /** Confirm a phone-link or phone-change challenge. Changing a verified phone notifies old phone + email and revokes sessions. */
  app.post("/phone/confirm", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const parsed = z
      .object({
        challengeId: z.string().min(1).max(64),
        code: digitsSchema(6),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });

    const previousVerifiedPhone = parent.phoneVerifiedAt && parent.phoneNumber ? parent.phoneNumber : null;
    const verification = await verifyAndSpendPhoneChallenge({
      challengeId: parsed.data.challengeId,
      expectedParentId: parent.id,
      allowedPurposes: ["link_phone", "change_phone"],
      code: parsed.data.code,
    });
    if (!verification.ok) {
      return reply.code(verification.statusCode).send({ error: verification.error });
    }

    const newPhone = verification.challenge.targetPhone;
    const maskedNewPhone = safeMaskedPhone(newPhone) ?? "***";
    const verifiedAt = new Date();
    const isPhoneChange = verification.challenge.purpose === "change_phone" || previousVerifiedPhone !== null;

    if (isPhoneChange) {
      // Ahmed #1305#7247488442 & #1323 Finding 1 (#1252 contract): changing a verified phone
      // atomically updates the phone, bumps sessionVersion, deletes push tokens below the new
      // version, invalidates open login challenges, retires refresh tokens, emits session_revoked,
      // and notifies both the old phone number and the account email (masked new number only).
      const priorVersion = typeof (parent as { sessionVersion?: unknown }).sessionVersion === "number"
        ? (parent as { sessionVersion: number }).sessionVersion
        : 0;
      const committedCutoff = await withParentSessionLock(parent.id, async () =>
        prisma.$transaction(async (tx) => {
          await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${parent.id} FOR NO KEY UPDATE`;
          const updated = await tx.parent.update({
            where: { id: parent.id },
            data: { phoneNumber: newPhone, phoneVerifiedAt: verifiedAt, sessionVersion: { increment: 1 } },
          });
          const nextVersion = typeof (updated as { sessionVersion?: unknown } | null)?.sessionVersion === "number"
            ? (updated as { sessionVersion: number }).sessionVersion
            : priorVersion + 1;
          await tx.parentPushToken.deleteMany({
            where: { parentId: parent.id, sessionVersion: { lt: nextVersion } },
          });
          await tx.phoneVerificationChallenge.updateMany({
            where: { parentId: parent.id, purpose: "login", usedAt: null, invalidatedAt: null },
            data: { invalidatedAt: verifiedAt },
          });
          return nextVersion;
        }),
      );

      await reconcileSessionVersionCacheAfterCommit(parent.id, committedCutoff);
      await retireParentRefreshIndexBeforeCutoff(parent.id, committedCutoff).catch(() => undefined);
      await publishParentSessionRevoked(parent.id);

      if (previousVerifiedPhone && previousVerifiedPhone !== newPhone && smsEnabled()) {
        await getSmsSender()
          .send({ to: previousVerifiedPhone, body: buildPhoneChangedNoticeSmsBody() })
          .catch(() => undefined);
      }
      await getEmailSender()
        .send(phoneChangedEmail(parent.email, { maskedNewPhone }))
        .catch(() => undefined);
    } else {
      await prisma.parent.update({
        where: { id: parent.id },
        data: { phoneNumber: newPhone, phoneVerifiedAt: verifiedAt },
      });
    }

    // #1394 review (Claude, 7315494522): verifying or changing a parent phone changes the child rules
    // projection's `parentCall` contacts. Bump each child's rules version and republish, so the child
    // picks the new contact list up on its next poll/sync. A family with no ruleset yet serves defaults,
    // so there is nothing to push. Never failed into the response: a projection hiccup must not make a
    // confirmed phone look unconfirmed to the parent, and the next change republishes anyway.
    try {
      await republishRulesAfterParentPhoneChange(parent.familyId);
    } catch (error) {
      req.log.error({ err: error, parentId: parent.id }, "parent phone rules republish failed");
    }

    return {
      ok: true,
      phoneVerified: true,
      maskedPhone: maskedNewPhone,
      sessionsRevoked: isPhoneChange,
    };
  });

  /**
   * Enable SMS 2FA for a parent with a verified phone (ADR-0052).
   * - Requires re-auth (valid TOTP code if TOTP is enrolled; else password).
   * - Bumps `sessionVersion` and retires old push tokens & refresh tokens in one transaction (#1252).
   * - Issues one-time recovery codes if the account does not already hold a live batch, guaranteeing
   *   a supported recovery path whenever SMS delivery is unavailable.
   */
  app.post("/mfa/sms/enable", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const parsed = MfaEnrollSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });
    if (!parent.phoneVerifiedAt || !parent.phoneNumber) {
      return reply.code(400).send({ error: "phone_not_verified" });
    }

    const proof = await provesForPhoneOrSmsChange(req, parent, parsed.data);
    if (!proof.ok) return reply.code(401).send({ error: proof.error });

    const alreadyHasBatch = await holdsLiveRecoveryBatch(parent.id);
    const issuedAt = new Date();
    const freshBatch = alreadyHasBatch ? null : newRecoveryCodeRows(parent.id, issuedAt);
    const priorVersion = typeof (parent as { sessionVersion?: unknown }).sessionVersion === "number"
      ? (parent as { sessionVersion: number }).sessionVersion
      : 0;

    const committedCutoff = await withParentSessionLock(parent.id, async () =>
      prisma.$transaction(async (tx) => {
        await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${parent.id} FOR NO KEY UPDATE`;
        const updated = await tx.parent.update({
          where: { id: parent.id },
          data: { mfaEnabled: true, mfaSmsEnabled: true, sessionVersion: { increment: 1 } },
        });
        if (freshBatch) {
          await tx.parentMfaRecoveryCode.deleteMany({ where: { parentId: parent.id } });
          await tx.parentMfaRecoveryCode.createMany({ data: freshBatch.rows });
        }
        const nextVersion = typeof (updated as { sessionVersion?: unknown } | null)?.sessionVersion === "number"
          ? (updated as { sessionVersion: number }).sessionVersion
          : priorVersion + 1;
        await tx.parentPushToken.deleteMany({
          where: { parentId: parent.id, sessionVersion: { lt: nextVersion } },
        });
        return nextVersion;
      }),
    );

    await reconcileSessionVersionCacheAfterCommit(parent.id, committedCutoff);
    await retireParentRefreshIndexBeforeCutoff(parent.id, committedCutoff).catch(() => undefined);
    await publishParentSessionRevoked(parent.id);

    return {
      ok: true,
      mfaEnabled: true,
      mfaSmsEnabled: true,
      maskedPhone: safeMaskedPhone(parent.phoneNumber),
      ...(freshBatch
        ? {
            recoveryCodes: freshBatch.codes.map(formatRecoveryCode),
            recoveryCodesIssuedAt: issuedAt.toISOString(),
          }
        : {}),
    };
  });

  /** Disable SMS 2FA (requires TOTP re-auth when TOTP is enrolled, or password otherwise; revokes sessions). */
  app.post("/mfa/sms/disable", { preHandler: requireJwt, config: RL }, async (req, reply) => {
    const parsed = MfaEnrollSchema.safeParse(req.body ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    const user = req.user as { sub: string };
    const parent = await prisma.parent.findUnique({ where: { id: user.sub } });
    if (!parent) return reply.code(404).send({ error: "parent_not_found" });

    const proof = await provesForPhoneOrSmsChange(req, parent, parsed.data);
    if (!proof.ok) return reply.code(401).send({ error: proof.error });

    const keepMfaEnabled = Boolean(parent.mfaSecret);
    const priorVersion = typeof (parent as { sessionVersion?: unknown }).sessionVersion === "number"
      ? (parent as { sessionVersion: number }).sessionVersion
      : 0;

    const committedCutoff = await withParentSessionLock(parent.id, async () =>
      prisma.$transaction(async (tx) => {
        await tx.$queryRaw`SELECT 1 FROM "Parent" WHERE "id" = ${parent.id} FOR NO KEY UPDATE`;
        const updated = await tx.parent.update({
          where: { id: parent.id },
          data: {
            mfaSmsEnabled: false,
            mfaEnabled: keepMfaEnabled,
            lastSecurityChangeAt: new Date(),
            sessionVersion: { increment: 1 },
          },
        });
        await tx.phoneVerificationChallenge.updateMany({
          where: { parentId: parent.id, purpose: "login", usedAt: null, invalidatedAt: null },
          data: { invalidatedAt: new Date() },
        });
        const nextVersion = typeof (updated as { sessionVersion?: unknown } | null)?.sessionVersion === "number"
          ? (updated as { sessionVersion: number }).sessionVersion
          : priorVersion + 1;
        await tx.parentPushToken.deleteMany({
          where: { parentId: parent.id, sessionVersion: { lt: nextVersion } },
        });
        return nextVersion;
      }),
    );

    await reconcileSessionVersionCacheAfterCommit(parent.id, committedCutoff);
    await retireParentRefreshIndexBeforeCutoff(parent.id, committedCutoff).catch(() => undefined);
    await publishParentSessionRevoked(parent.id);

    return {
      ok: true,
      mfaEnabled: keepMfaEnabled,
      mfaSmsEnabled: false,
    };
  });

  /**
   * Complete SMS-only 2FA login by verifying the password-bound single-use login challenge.
   * Only after atomic spend does this route mint an ordinary session (`token` + `refreshToken`).
   */
  app.post("/login/sms-verify", { config: RL }, async (req, reply) => {
    const parsed = z
      .object({
        challengeId: z.string().min(1).max(64),
        code: digitsSchema(6),
        timezone: z.string().max(64).optional(),
      })
      .safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });

    // osra-security#151: the account as it stood BEFORE the challenge is spent. A password change invalidates
    // open login challenges in the same transaction as its version bump, so a change that commits before the
    // spend makes the spend fail, and one that commits after it is caught by the version fence at the mint.
    const pending = await prisma.phoneVerificationChallenge.findUnique({
      where: { id: parsed.data.challengeId },
      select: { parentId: true },
    });
    const snapshot = pending ? await prisma.parent.findUnique({ where: { id: pending.parentId } }) : null;

    const verification = await verifyAndSpendPhoneChallenge({
      challengeId: parsed.data.challengeId,
      allowedPurposes: ["login"],
      code: parsed.data.code,
    });
    if (!verification.ok) {
      return reply.code(verification.statusCode).send({ error: verification.error });
    }

    const parent = await prisma.parent.findUnique({ where: { id: verification.challenge.parentId } });
    if (!parent || !parent.mfaEnabled || !parent.mfaSmsEnabled) {
      return reply.code(401).send({ error: "invalid_or_expired_challenge" });
    }
    if (!snapshot || snapshot.id !== parent.id || (snapshot.sessionVersion ?? 0) !== (parent.sessionVersion ?? 0)) {
      return reply.code(401).send({ error: "invalid_or_expired_challenge" });
    }
    // osra-security#151: the version whose password check created this challenge must still be the account's.
    // A challenge with none (written before the column) is refused; a new one is a sign-in away.
    if (verification.challenge.parentSessionVersion === null ||
        verification.challenge.parentSessionVersion !== (parent.sessionVersion ?? 0)) {
      return reply.code(401).send({ error: "invalid_or_expired_challenge" });
    }
    // No downgrade: if TOTP was enrolled while this SMS login challenge was open, refuse SMS login.
    if (parent.mfaSecret) {
      return reply.code(401).send({ error: "mfa_required" });
    }

    const zone = parsed.data.timezone;
    if (zone && isValidTimeZone(zone)) {
      await fillFamilyTimeZone(parent.familyId, zone).catch((err) => req.log.warn({ err }, "timezone fill failed"));
    }

    const openBeforeSignIn =
      (await prisma.mfaResetRequest.findMany({
        where: { parentId: parent.id, state: { in: [...OPEN_RESET_STATES] } },
        select: { id: true },
      })) ?? [];
    await prisma.mfaResetRequest.updateMany({
      where: { parentId: parent.id, state: { in: [...OPEN_RESET_STATES] } },
      data: { state: "cancelled_by_signin", cancelledReason: "signin", outcomeAt: new Date() },
    });
    for (const open of openBeforeSignIn) {
      await clearResetCodePayloads(open.id).catch((err) =>
        req.log.warn({ err, requestId: open.id }, "[mfa-reset] could not clear the code of a cancelled request"),
      );
    }

    const session = await mintFencedSession(snapshot);
    if (!session) return reply.code(401).send({ error: "invalid_or_expired_challenge" });
    return session;
  });
}
