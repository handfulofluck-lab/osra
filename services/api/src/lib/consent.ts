import type { Prisma } from "@prisma/client";
import type { FastifyReply } from "fastify";
import { prisma } from "../db.js";

export interface ActiveConsentResult {
  active: boolean;
  reason?: "parental_consent_required" | "consent_jurisdiction_mismatch";
  jurisdiction?: string;
  consent?: {
    id: string;
    childId: string;
    parentId: string;
    method: string;
    jurisdiction: string;
    grantedAt: Date;
    expiresAt: Date | null;
    revokedAt: Date | null;
    thirdPartySharing: boolean;
  };
}

/**
 * Check whether a child currently has an active (non-revoked, non-expired)
 * ConsentRecord matching the family jurisdiction (spec §12.5, ADR-0008).
 */
export async function checkActiveConsent(
  childId: string,
  familyRegion?: string,
  db: Pick<Prisma.TransactionClient, "consentRecord"> = prisma,
): Promise<ActiveConsentResult> {
  const now = new Date();
  const consent = await db.consentRecord.findFirst({
    where: {
      childId,
      revokedAt: null,
      OR: [
        { expiresAt: null },
        { expiresAt: { gt: now } },
      ],
    },
    orderBy: { grantedAt: "desc" },
  });

  if (!consent) {
    return {
      active: false,
      reason: "parental_consent_required",
      jurisdiction: familyRegion,
    };
  }

  if (familyRegion && consent.jurisdiction !== familyRegion) {
    return {
      active: false,
      reason: "consent_jurisdiction_mismatch",
      jurisdiction: familyRegion,
      consent,
    };
  }

  return {
    active: true,
    jurisdiction: consent.jurisdiction,
    consent,
  };
}

/**
 * Processing gate for device-originated data and device reads (ADR-0008 §2b).
 *
 * Withdrawal of consent must stop *collection*, not only configuration: once a parent revokes,
 * location pings, social scans, telemetry, activity, content events and agent alerts are refused
 * with 428, and the device's rule/command reads return 428 so the agent knows to pause
 * monitoring. Device JWTs are deliberately left valid so re-granting consent resumes the same
 * pairing without re-enrolment.
 *
 * Returns `true` when processing may continue; otherwise the 428 has already been sent.
 */
export async function assertProcessingAllowed(childId: string, reply: FastifyReply): Promise<boolean> {
  const result = await checkActiveConsent(childId);
  if (result.active) return true;
  await reply.code(428).send({ error: result.reason ?? "parental_consent_required", childId });
  return false;
}

/**
 * How protection ended. After a `final` end the app also gives up its removal protection; after a `pause` it keeps
 * it. A payment pause is not sent from here: it is a normal rules answer.
 */
export type ProtectionEndKind = "final" | "pause";

/**
 * Whether the closed gate is a real end of protection. The device then releases every lock and block, so only the
 * owner's own withdrawal counts: the newest record is the revoked one. Consent that was never given, has expired or
 * belongs to another region only pauses.
 */
async function protectionEndKind(childId: string, reason: ActiveConsentResult["reason"]): Promise<ProtectionEndKind | null> {
  if (reason !== "parental_consent_required") return null;
  const newest = await prisma.consentRecord.findFirst({ where: { childId }, orderBy: { grantedAt: "desc" } });
  return newest?.revokedAt ? "final" : null;
}

/**
 * [assertProcessingAllowed] for the two signed-in reads that tell a device its state: the rules and the commands.
 * Only their 428 carries `protectionEnded` and `endKind`. Uploads get the plain 428, which releases nothing.
 *
 * [extra] adds to the 428. It is always a 428 while protection is off: phones that are already installed switch
 * collection on again after any successful commands read.
 */
export async function assertDeviceReadAllowed(
  childId: string,
  reply: FastifyReply,
  extra?: () => Promise<Record<string, unknown>>,
): Promise<boolean> {
  const result = await checkActiveConsent(childId);
  if (result.active) return true;
  const endKind = await protectionEndKind(childId, result.reason);
  await reply.code(428).send({
    error: result.reason ?? "parental_consent_required",
    childId,
    ...(endKind ? { protectionEnded: true, endKind } : {}),
    ...(extra ? await extra() : {}),
  });
  return false;
}
