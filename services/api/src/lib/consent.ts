import type { Prisma } from "@prisma/client";
import type { FastifyReply } from "fastify";
import { prisma } from "../db.js";
import { childGateFor, gateEndKind, gateRunningSince, type ChildGateReason } from "./marketGate.js";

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

/**
 * Since when protection has run without a break, for each child whose protection is on. A child that isn't in the
 * map has protection off, by the same rule as [assertProcessingAllowed].
 *
 * The device-silence watch needs both: while protection is off the server refuses a phone's reports, so its silence
 * means nothing, and after a new start the phone gets the normal time to report. Granting consent again while it is
 * still valid is no new start; a time zone put right is one (`Child.protectionRestartedAt`).
 */
export async function protectionRunningSince(
  childIds: readonly string[],
  now: Date = new Date(),
): Promise<Map<string, Date>> {
  const running = new Map<string, Date>();
  if (childIds.length === 0) return running;
  const records = await prisma.consentRecord.findMany({
    where: { childId: { in: [...new Set(childIds)] } },
    orderBy: { grantedAt: "desc" },
    select: { childId: true, grantedAt: true, expiresAt: true, revokedAt: true },
  });
  const endOf = (r: { expiresAt: Date | null; revokedAt: Date | null }) =>
    Math.min(r.expiresAt?.getTime() ?? Infinity, r.revokedAt?.getTime() ?? Infinity);
  for (const r of records) {
    if (!r.revokedAt && endOf(r) > now.getTime()) {
      const known = running.get(r.childId);
      if (!known || r.grantedAt < known) running.set(r.childId, r.grantedAt);
    }
  }
  // Newest first: a record that reached the start found so far continues the same run.
  for (const r of records) {
    const since = running.get(r.childId);
    if (since && r.grantedAt < since && endOf(r) >= since.getTime()) running.set(r.childId, r.grantedAt);
  }
  if (running.size === 0) return running;
  // An age rule can close a child whose consent is valid, and open it again.
  const gates = await gateRunningSince([...running.keys()], now);
  for (const [childId, since] of running) {
    const gate = gates.get(childId);
    if (gate === "closed") running.delete(childId);
    else if (gate && gate > since) running.set(childId, gate);
  }
  return running;
}

/**
 * How protection ended. After a `final` end the app also gives up its removal protection; after a `pause` it keeps
 * it. A payment pause is not sent from here: it is a normal rules answer.
 */
export type ProtectionEndKind = "final" | "pause";

/**
 * Whether the closed gate is a real end of protection, because the device then releases every lock and block.
 * - The owner withdrew consent: the newest record is the revoked one. Final.
 * - The owner confirmed a date of birth or a time zone that ends OSRA for this child. Final.
 * - The 18th birthday. Final, and nobody has to tap anything.
 * - The server filled the family's time zone and that alone closed the child. A pause until the owner answers.
 * Everything else only pauses, without the mark: consent that was never given, has expired or belongs to another
 * region, and a child without a date of birth.
 */
async function protectionEndKind(childId: string, reason: ActiveConsentResult["reason"]): Promise<ProtectionEndKind | null> {
  if (reason === "parental_consent_required") {
    const newest = await prisma.consentRecord.findFirst({ where: { childId }, orderBy: { grantedAt: "desc" } });
    return newest?.revokedAt ? "final" : null;
  }
  if (reason !== "not_yet_available" && reason !== "monitoring_ended") return null;
  return gateEndKind(childId, reason);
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
