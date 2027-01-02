import { randomUUID } from "node:crypto";
import argon2 from "argon2";
import type { FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import type { LiveDeletionLink } from "./accountDeletionLink.js";
import { RECOVERY_CODE_LENGTH, hashRecoveryCode, normaliseRecoveryCode } from "./mfaRecovery.js";
import { getOtpSender } from "./otp/index.js";
import { otpLocaleFor, verifyAndSpendPhoneChallenge } from "./phoneChallenge.js";
import {
  LINK_CHALLENGE_TTL_MS,
  claimSmsSendQuotas,
  computePhoneChallengeDigest,
  generateSixDigitCode,
  isAccountAttemptBudgetExhausted,
  isAllowedSmsCountry,
  recordAccountFailedAttempt,
  releaseSmsCooldown,
} from "./phoneMfa.js";
import { recentSecurityChange } from "./securityChange.js";
import { normalizeE164Phone } from "./sms/index.js";

/**
 * #2379: the second proof on the public deletion page for a parent whose account asks for two steps but
 * has no authenticator (ADR-0052: their second step is a text message). It is a code sent to the phone they
 * sign in with, or one unused recovery code. Always on top of the mailed link and the password, never
 * instead of an authenticator that is set up.
 *
 *  - The code has a purpose of its own (`delete_account`), so a sign-in code deletes nothing and this one
 *    signs nobody in.
 *  - It belongs to one mailed link: the link's id is part of the stored digest, and a new link ends it.
 *  - Wrong codes count for the account (`recordAccountFailedAttempt`), so a new link gives no new tries.
 *  - A phone number verified in the last 24 hours is not a proof here yet, with the same check as the other
 *    security changes (`recentSecurityChange`). Until then only a recovery code works.
 */

/**
 * #894: the same code, with its own purpose, is the second proof for a new authenticator and for new recovery codes when
 * the account has none to ask a code from. There it belongs to the session that asked (`routes/auth.ts`, `provesOwner`).
 */
export interface CodeUse {
  purpose: "delete_account" | "change_authenticator";
  /** The mailed link or the session the code belongs to. */
  boundTo: string;
  /** Never longer than this, when it is set. */
  until?: Date;
}
const forLink = (link: LiveDeletionLink): CodeUse => ({ purpose: "delete_account", boundTo: link.id, until: link.expiresAt });

/** The parent fields these checks read. */
export interface DeletionCodeParent {
  id: string;
  passwordHash: string;
  mfaEnabled: boolean;
  mfaSecret: string | null;
  mfaSmsEnabled?: boolean | null;
  phoneNumber?: string | null;
  phoneVerifiedAt?: Date | string | null;
  sessionVersion?: number | null;
}

/** Two steps are on, but there is no authenticator to ask a code from. */
export const needsDeletionCode = (parent: DeletionCodeParent): boolean => parent.mfaEnabled && !parent.mfaSecret;

export const passwordMatches = (parent: DeletionCodeParent, password: string): Promise<boolean> =>
  argon2.verify(parent.passwordHash, password).catch(() => false);

/** `from`: when a number that is too new may get a code. */
type NoPhone = { ok: false; reason: "no_phone" } | { ok: false; reason: "new_phone"; from: Date };
type PhoneState = { ok: true; phone: string } | NoPhone;

/** The number a code may go to: the one this parent signs in with, verified more than 24 hours ago. */
export function deletionPhone(parent: DeletionCodeParent, now: Date): PhoneState {
  const phone = parent.mfaSmsEnabled && parent.phoneVerifiedAt && parent.phoneNumber
    ? normalizeE164Phone(parent.phoneNumber)
    : null;
  if (!phone || !isAllowedSmsCountry(phone)) return { ok: false, reason: "no_phone" };
  const from = recentSecurityChange(new Date(parent.phoneVerifiedAt!), now.getTime());
  if (from) return { ok: false, reason: "new_phone", from };
  return { ok: true, phone };
}

export type SendDeletionCodeResult =
  | { ok: true; phone: string }
  | NoPhone
  | { ok: false; reason: "wait_a_minute" | "too_many_attempts" | "not_sent" };

/** Send a code for this link. Call it only after the link and the password are right. */
export const sendDeletionCode = (req: FastifyRequest, parent: DeletionCodeParent, link: LiveDeletionLink, now = new Date()) =>
  sendAccountCode(req, parent, forLink(link), now);

/** Call it only after the password is right. */
export async function sendAccountCode(
  req: FastifyRequest,
  parent: DeletionCodeParent,
  use: CodeUse,
  now = new Date(),
): Promise<SendDeletionCodeResult> {
  const target = deletionPhone(parent, now);
  if (!target.ok) return target;

  const quota = await claimSmsSendQuotas(parent.id, use.purpose);
  if (!quota.ok) {
    if (quota.reason === "sms_cooldown_active") return { ok: false, reason: "wait_a_minute" };
    return { ok: false, reason: quota.reason === "too_many_attempts" ? "too_many_attempts" : "not_sent" };
  }

  const challengeId = randomUUID();
  const code = generateSixDigitCode();
  await prisma.$transaction([
    prisma.phoneVerificationChallenge.updateMany({
      where: { parentId: parent.id, purpose: use.purpose, usedAt: null, invalidatedAt: null },
      data: { invalidatedAt: now },
    }),
    prisma.phoneVerificationChallenge.create({
      data: {
        id: challengeId,
        parentId: parent.id,
        purpose: use.purpose,
        targetPhone: target.phone,
        codeDigest: computePhoneChallengeDigest({
          challengeId: `${challengeId}:${use.boundTo}`,
          parentId: parent.id,
          purpose: use.purpose,
          targetPhone: target.phone,
          code,
        }),
        // Never longer than the link it belongs to.
        expiresAt: new Date(Math.min(now.getTime() + LINK_CHALLENGE_TTL_MS, use.until?.getTime() ?? Infinity)),
        // The account whose password was just checked; a password or phone change since then refuses the code.
        parentSessionVersion: parent.sessionVersion ?? 0,
        createdAt: now,
      },
    }),
  ]);

  const sender = getOtpSender();
  const status = await sender
    .sendOtp({ to: target.phone, code, purpose: use.purpose, locale: await otpLocaleFor(req, parent.id, sender.channel) })
    .then((r) => r.status, () => "temporarily_failed" as const);
  if (status === "accepted") return { ok: true, phone: target.phone };
  await prisma.phoneVerificationChallenge
    .updateMany({ where: { id: challengeId }, data: { invalidatedAt: new Date() } })
    .catch(() => undefined);
  if (status === "temporarily_failed") await releaseSmsCooldown(parent.id, use.purpose);
  return { ok: false, reason: "not_sent" };
}

/** The phone the parent's open code went to, if there is one. For the page that asks for it again. */
export async function openDeletionCodePhone(parentId: string, now = new Date()): Promise<string | null> {
  const row = await prisma.phoneVerificationChallenge.findFirst({
    where: { parentId, purpose: "delete_account", usedAt: null, invalidatedAt: null, lockedAt: null, expiresAt: { gt: now } },
    orderBy: { createdAt: "desc" },
  });
  return row?.targetPhone ?? null;
}

export type DeletionProofRefusal = "wrong_code" | "code_ended" | "too_many_attempts";

/** Check and spend the code from the message. Null when it proves this parent, for this link, now. */
export const checkDeletionCode = (parentId: string, link: LiveDeletionLink, code: string, now = new Date()) =>
  checkAccountCode(parentId, forLink(link), code, now);

export async function checkAccountCode(
  parentId: string,
  use: CodeUse,
  code: string,
  now = new Date(),
): Promise<DeletionProofRefusal | null> {
  const open = await prisma.phoneVerificationChallenge.findFirst({
    where: { parentId, purpose: use.purpose, usedAt: null, invalidatedAt: null },
    orderBy: { createdAt: "desc" },
  });
  if (!open) return "code_ended";
  const result = await verifyAndSpendPhoneChallenge({
    challengeId: open.id,
    expectedParentId: parentId,
    allowedPurposes: [use.purpose],
    code,
    boundTo: use.boundTo,
  });
  if (!result.ok) {
    if (result.error === "invalid_code") return "wrong_code";
    return result.error === "too_many_attempts" ? "too_many_attempts" : "code_ended";
  }
  // Read again after the spend: the account must still be the one whose password was checked, with the
  // same phone as its second step and no authenticator set up in the meantime.
  const parent = await prisma.parent.findUnique({ where: { id: parentId } });
  if (!parent || !needsDeletionCode(parent)) return "code_ended";
  if (result.challenge.parentSessionVersion !== (parent.sessionVersion ?? 0)) return "code_ended";
  const phone = deletionPhone(parent, now);
  return phone.ok && phone.phone === result.challenge.targetPhone ? null : "code_ended";
}

/** Check and spend one recovery code. Wrong ones use the same account-wide budget as wrong message codes. */
export async function checkDeletionRecoveryCode(parentId: string, input: string, now = new Date()): Promise<DeletionProofRefusal | null> {
  if (await isAccountAttemptBudgetExhausted(parentId)) return "too_many_attempts";
  const code = normaliseRecoveryCode(input);
  const spent = code.length === RECOVERY_CODE_LENGTH
    ? await prisma.parentMfaRecoveryCode.updateMany({
      where: { parentId, codeHash: hashRecoveryCode(code), usedAt: null },
      data: { usedAt: now },
    })
    : { count: 0 };
  if (spent.count === 1) return null;
  return (await recordAccountFailedAttempt(parentId)).exhausted ? "too_many_attempts" : "wrong_code";
}
