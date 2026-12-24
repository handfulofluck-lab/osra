import type { Prisma } from "@prisma/client";
import type { FastifyReply } from "fastify";
import { prisma } from "../db.js";
import { childGateFor, type ChildGateReason } from "./marketGate.js";

export interface ActiveConsentResult {
  active: boolean;
  reason?: "parental_consent_required" | "consent_jurisdiction_mismatch" | ChildGateReason;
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
 * ConsentRecord matching the family jurisdiction (spec §12.5, ADR-0008), and whether OSRA may process this
 * child's data at all (#1372: US under-13, legal adulthood). Every collection, pairing and rules gate goes
 * through here, so consent alone never opens a child the release gate keeps closed.
 */
export async function checkActiveConsent(
  childId: string,
  familyRegion?: string,
  db: Pick<Prisma.TransactionClient, "consentRecord"> = prisma,
): Promise<ActiveConsentResult> {
  const result = await checkConsentRecord(childId, familyRegion, db);
  if (!result.active) return result;
  // Inside a transaction the read stays on that connection; some callers pass a client with this table only.
  const child = (db as Partial<Prisma.TransactionClient>).child;
  const gate = await childGateFor(childId, child ? { child } : prisma);
  return gate ? { active: false, reason: gate, jurisdiction: result.jurisdiction, consent: result.consent } : result;
}

/** The consent record alone, for showing its state to the parent. Never use it to allow processing. */
export async function checkConsentRecord(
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
