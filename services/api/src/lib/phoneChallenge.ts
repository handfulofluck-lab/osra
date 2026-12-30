import type { FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { primaryLanguageOf } from "./otp/index.js";
import {
  PHONE_CHALLENGE_MAX_ATTEMPTS,
  isAccountAttemptBudgetExhausted,
  recordAccountFailedAttempt,
  verifyPhoneChallengeDigest,
  type PhoneChallengePurpose,
} from "./phoneMfa.js";

/** What sign-in, the phone routes (`routes/auth.ts`) and the web deletion page (#2379) share about codes by message. */

/**
 * The parent's app language for a sign-in code message (#1691): the request's `Accept-Language` (the
 * parent app sends its current language), else the language stored with the parent's newest consent
 * record (older app builds), else `null` and the sender uses its fallback. Never fails the send.
 */
export async function otpLocaleFor(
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

/**
 * Constant-time verification + atomic single-use spend of a durable `PhoneVerificationChallenge`.
 * Locks the challenge after 5 wrong guesses and charges the account-wide attempt budget across
 * resends so requesting a new code never replenishes guesses.
 */
export async function verifyAndSpendPhoneChallenge(opts: {
  challengeId: string;
  expectedParentId?: string;
  allowedPurposes: PhoneChallengePurpose[];
  code: string;
  /** What else the code belongs to: the digest was made for `<challenge id>:<boundTo>` (#2379, the mailed link). */
  boundTo?: string;
}): Promise<
  | {
    ok: true;
    challenge: {
      id: string; parentId: string; purpose: PhoneChallengePurpose; targetPhone: string;
      parentSessionVersion: number | null;
    };
  }
  | { ok: false; statusCode: number; error: string }
> {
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
    challengeId: opts.boundTo ? `${challenge.id}:${opts.boundTo}` : challenge.id,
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
}
