import type { Prisma, PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import {
  APPROVAL2_AWS_REGION,
  APPROVAL2_EN_NOTICE_HASH,
  APPROVAL2_EVENT_TYPE,
  APPROVAL2_NOTICE_VERSION,
  APPROVAL2_PURPOSES,
  APPROVAL2_TRAINING_CATEGORIES,
  type Approval2Purpose,
  type Approval2TrainingCategory,
} from "./approval2Copy.js";
import { checkActiveConsent } from "./consent.js";

/**
 * #1373 (Legal Pack WP3, Schedule 3.7 & Schedule 13 E-04):
 * Fail-closed 6-dimension training-intake gate evaluated at intake AND before every training run.
 *
 * Hard invariants:
 * 1. E-04: **No training intake path exists yet**, and `TRAINING_INTAKE_PATH_AVAILABLE` is
 *    permanently `false` in this codebase (not configurable by environment variable or caller
 *    input). `evaluateTrainingIntakeGate` and `verifyTrainingIntakeAtDb` ALWAYS fail closed so
 *    no intake path or pre-consent archive can be created.
 * 2. Schedule 3.7: Independently verifies all 6 required dimensions — **account, child, category,
 *    purpose, build, region** — plus active Approval 2 state (`consented` only), notice version &
 *    hash match, non-expiry, non-withdrawal (`intakeStoppedAt == null`), US C22 hard-OFF, COPPA
 *    enhanced verification, legal-hold exclusion, unexpected-capture exclusion, and third-party
 *    participant authorization.
 * 3. A cached Approval 1 / Terms acceptance flag is NEVER accepted as Approval 2.
 */

export const TRAINING_INTAKE_PATH_AVAILABLE = false as const;

export const APPROVAL2_STATES = [
  "consented",
  "declined",
  "pending_verification",
  "withdrawn",
  "expired",
] as const;
export type Approval2State = (typeof APPROVAL2_STATES)[number];

export type TrainingGateStage = "intake" | "pre_run";

export type TrainingGateFailureReason =
  | "no_training_intake_path"
  | "approval2_missing"
  | "approval2_invalid_event_type"
  | "approval2_declined"
  | "approval2_pending_verification"
  | "approval2_withdrawn"
  | "approval2_expired"
  | "approval2_invalid_state"
  | "approval2_notice_mismatch"
  | "account_mismatch"
  | "account_inactive"
  | "child_missing"
  | "child_mismatch"
  | "child_consent_inactive"
  | "category_not_consented"
  | "purpose_not_consented"
  | "build_not_approved"
  | "region_us_c22_blocked"
  | "region_mismatch"
  | "region_not_approved"
  | "aws_region_mismatch"
  | "coppa_verification_incomplete"
  | "legal_hold_excluded"
  | "unexpected_capture_excluded"
  | "participant_authorization_missing";

/** A yes given while nothing was collected yet. It is a real yes; the releases in `marketGate.ts` decide when it is used. */
export const APPROVAL2_PENDING_RELEASE = "pending_release";

export interface Approval2LedgerSnapshot {
  consentId: string;
  eventType: string;
  parentId: string;
  childId: string | null;
  state: string;
  noticeVersion: string;
  noticeHash: string;
  trainingCategories: readonly string[];
  purposes: readonly string[];
  awsRegion: string;
  region: string | null;
  verificationStatus: string | null;
  expiresAt: Date | null;
  intakeStoppedAt: Date | null;
}

export interface TrainingIntakeDimensionInput {
  stage: TrainingGateStage;
  accountId: string;
  accountActive: boolean;
  childId: string;
  childFamilyMatchesAccount: boolean;
  childConsentActive: boolean;
  contentCategory: string;
  purpose: string;
  buildVersion: string;
  region: string;
  /** Allowlisted builds explicitly cleared for training intake (default empty: fail closed). */
  approvedBuilds?: readonly string[];
  /** Allowlisted non-US regions explicitly cleared for training intake (default empty: fail closed). */
  approvedRegions?: readonly string[];
  legalHoldActive?: boolean;
  unexpectedCapture?: boolean;
  requiresParticipantAuthorization?: boolean;
  participantAuthorized?: boolean;
  requiresEnhancedVerification?: boolean;
  record: Approval2LedgerSnapshot | null;
  now?: Date;
}

export interface DimensionCheckSummary {
  account: boolean;
  child: boolean;
  category: boolean;
  purpose: boolean;
  build: boolean;
  region: boolean;
  intakePathAvailable: false;
}

export type Approval2DimensionResult =
  | {
      eligible: true;
      stage: TrainingGateStage;
      consentId: string;
      checks: Omit<DimensionCheckSummary, "intakePathAvailable">;
    }
  | {
      eligible: false;
      stage: TrainingGateStage;
      reason: Exclude<TrainingGateFailureReason, "no_training_intake_path">;
      checks: Omit<DimensionCheckSummary, "intakePathAvailable">;
    };

export interface TrainingIntakeGateDecision {
  /** E-04 invariant: always `false` while no approved training intake path exists. */
  allowed: false;
  stage: TrainingGateStage;
  reason: TrainingGateFailureReason;
  checks: DimensionCheckSummary;
}

function normRegion(value: string | null | undefined): string {
  return (value ?? "").trim().toUpperCase();
}

export function isUsRegion(value: string | null | undefined): boolean {
  const n = normRegion(value);
  return n === "US" || n === "USA" || n.startsWith("US-");
}

/**
 * Pure 6-dimension + lifecycle + legal-exclusion evaluator (Schedule 3.7).
 *
 * Used inside `evaluateTrainingIntakeGate` so every dimension and every invalid state
 * (`declined`, `pending_verification`, `withdrawn`, `expired`, missing, mismatch, US C22,
 * COPPA, legal hold, unexpected capture, participant auth) fails closed with a specific,
 * auditable reason.
 */
export function evaluateApproval2ConsentDimensions(
  input: TrainingIntakeDimensionInput,
): Approval2DimensionResult {
  const now = input.now ?? new Date();
  const checks = {
    account: false,
    child: false,
    category: false,
    purpose: false,
    build: false,
    region: false,
  };
  const fail = (
    reason: Exclude<TrainingGateFailureReason, "no_training_intake_path">,
  ): Approval2DimensionResult => ({
    eligible: false,
    stage: input.stage,
    reason,
    checks,
  });

  // 1. Account dimension
  const accountId = input.accountId.trim();
  if (!accountId || !input.accountActive) return fail("account_inactive");

  // 2. Child dimension (pre-record structural checks)
  const childId = input.childId.trim();
  if (!childId || !input.childFamilyMatchesAccount) return fail("child_missing");
  if (!input.childConsentActive) return fail("child_consent_inactive");

  // 3. Hard legal exclusions (Schedule 3.7 bullet 4)
  if (input.legalHoldActive === true) return fail("legal_hold_excluded");
  if (input.unexpectedCapture === true) return fail("unexpected_capture_excluded");
  if (input.requiresParticipantAuthorization === true && input.participantAuthorized !== true) {
    return fail("participant_authorization_missing");
  }

  // 4. Region hard-OFF for US (C22 open — applies unconditionally before record check)
  const requestedRegion = normRegion(input.region);
  if (!requestedRegion || isUsRegion(requestedRegion)) {
    return fail("region_us_c22_blocked");
  }

  // 5. Approval 2 record presence, event type, and lifecycle state
  const record = input.record;
  if (!record || !record.consentId.trim()) return fail("approval2_missing");
  if (record.eventType !== APPROVAL2_EVENT_TYPE) return fail("approval2_invalid_event_type");

  if (record.parentId !== accountId) return fail("account_mismatch");
  checks.account = true;

  if (record.childId !== null && record.childId !== childId) return fail("child_mismatch");
  checks.child = true;

  if (record.state === "declined") return fail("approval2_declined");
  if (record.state === "pending_verification") return fail("approval2_pending_verification");
  if (record.state === "withdrawn" || record.intakeStoppedAt !== null) {
    return fail("approval2_withdrawn");
  }
  if (record.state === "expired") return fail("approval2_expired");
  if (record.state !== "consented") return fail("approval2_invalid_state");
  if (record.expiresAt !== null && record.expiresAt.getTime() <= now.getTime()) {
    return fail("approval2_expired");
  }

  // Notice version + verbatim hash proof
  if (
    record.noticeVersion !== APPROVAL2_NOTICE_VERSION ||
    record.noticeHash !== APPROVAL2_EN_NOTICE_HASH
  ) {
    return fail("approval2_notice_mismatch");
  }

  // Enhanced / COPPA verification check (Schedule 3.5)
  const recordRegion = normRegion(record.region);
  if (isUsRegion(recordRegion)) return fail("region_us_c22_blocked");
  // Every US child is already refused above, whatever the age.
  if (input.requiresEnhancedVerification === true && record.verificationStatus !== "verified") {
    return fail("coppa_verification_incomplete");
  }
  if (
    record.verificationStatus !== null &&
    record.verificationStatus !== "not_required" &&
    record.verificationStatus !== APPROVAL2_PENDING_RELEASE &&
    record.verificationStatus !== "verified"
  ) {
    return fail("approval2_pending_verification");
  }

  // 6. Category dimension
  const category = input.contentCategory.trim();
  if (
    !category ||
    !(APPROVAL2_TRAINING_CATEGORIES as readonly string[]).includes(category) ||
    !record.trainingCategories.includes(category)
  ) {
    return fail("category_not_consented");
  }
  checks.category = true;

  // 7. Purpose dimension
  const purpose = input.purpose.trim();
  if (
    !purpose ||
    !(APPROVAL2_PURPOSES as readonly string[]).includes(purpose) ||
    !record.purposes.includes(purpose)
  ) {
    return fail("purpose_not_consented");
  }
  checks.purpose = true;

  // 8. Build dimension (explicit allowlist, defaults to empty -> fail closed)
  const buildVersion = input.buildVersion.trim();
  const approvedBuilds = input.approvedBuilds ?? [];
  if (!buildVersion || !approvedBuilds.includes(buildVersion)) {
    return fail("build_not_approved");
  }
  checks.build = true;

  // 9. Region + OSRA AWS region dimension (explicit non-US allowlist, defaults to empty -> fail closed)
  if (!recordRegion || recordRegion !== requestedRegion) {
    return fail("region_mismatch");
  }
  if (record.awsRegion !== APPROVAL2_AWS_REGION) {
    return fail("aws_region_mismatch");
  }
  const approvedRegions = (input.approvedRegions ?? []).map(normRegion).filter((r) => !isUsRegion(r));
  if (!approvedRegions.includes(requestedRegion)) {
    return fail("region_not_approved");
  }
  checks.region = true;

  return {
    eligible: true,
    stage: input.stage,
    consentId: record.consentId,
    checks,
  };
}

/**
 * Production training-intake gate (Schedule 3.7 + E-04).
 *
 * Evaluates all 6 dimensions first so callers get exact diagnostic failure reasons for any
 * invalid consent/account/child/category/purpose/build/region state, and THEN enforces the
 * hard E-04 invariant (`TRAINING_INTAKE_PATH_AVAILABLE === false`): even if every single
 * dimension passes in a synthetic scenario, this gate STILL fails closed with
 * `no_training_intake_path` because no approved training intake path exists yet.
 */
export function evaluateTrainingIntakeGate(
  input: TrainingIntakeDimensionInput,
): TrainingIntakeGateDecision {
  const dim = evaluateApproval2ConsentDimensions(input);
  if (!dim.eligible) {
    return {
      allowed: false,
      stage: input.stage,
      reason: dim.reason,
      checks: { ...dim.checks, intakePathAvailable: TRAINING_INTAKE_PATH_AVAILABLE },
    };
  }
  // E-04 hard fail-closed barrier: no training intake path exists yet and none may be opened here.
  return {
    allowed: false,
    stage: input.stage,
    reason: "no_training_intake_path",
    checks: { ...dim.checks, intakePathAvailable: TRAINING_INTAKE_PATH_AVAILABLE },
  };
}

export interface VerifyTrainingIntakeDbInput {
  stage: TrainingGateStage;
  parentId: string;
  childId: string;
  contentCategory: string;
  purpose: string;
  buildVersion: string;
  region: string;
  approvedBuilds?: readonly string[];
  approvedRegions?: readonly string[];
  legalHoldActive?: boolean;
  unexpectedCapture?: boolean;
  requiresParticipantAuthorization?: boolean;
  participantAuthorized?: boolean;
  requiresEnhancedVerification?: boolean;
  now?: Date;
}

type IntakeDbClient = Pick<
  PrismaClient,
  "parent" | "child" | "consentRecord" | "approval2ConsentEvent"
>;

/**
 * The Approval 2 row that counts for this parent and child: the child's own newest row before the account's. A "no" for
 * the whole account ends every yes given for one child before it, also when the account says yes again later. A yes for
 * the child given after that "no" counts. At the same moment the "no" wins. Without a child: the account's newest row.
 */
export async function latestApproval2Record(
  parentId: string,
  childId: string | null,
  client: Pick<PrismaClient, "approval2ConsentEvent">,
) {
  const newest = (scope: string | null, only: Prisma.Approval2ConsentEventWhereInput = {}) =>
    client.approval2ConsentEvent.findFirst({ where: { parentId, childId: scope, ...only }, orderBy: { createdAt: "desc" } });
  const own = childId === null ? null : await newest(childId);
  if (!own) return newest(null);
  if (own.state !== "consented" || own.intakeStoppedAt !== null) return own;
  const endedByAccount = await newest(null, {
    createdAt: { gte: own.createdAt },
    OR: [{ state: { in: ["declined", "withdrawn"] } }, { intakeStoppedAt: { not: null } }],
  });
  return endedByAccount ? newest(null) : own;
}

type Approval2Use = { parentId: string; childId: string; region: string; childInParentsFamily: boolean; childConsentActive: boolean };

/**
 * May this parent's votes about this child be counted to judge OSRA's model (#1373)? Needs the active consent for the
 * child and this parent's own Approval 2, checked now. Counting takes no message and trains nothing, so the allowlists
 * of builds and regions for a training run are not asked; everything else is the same check. US children never pass.
 */
export async function mayCountVotes(input: Approval2Use, client: Pick<PrismaClient, "approval2ConsentEvent"> = prisma): Promise<boolean> {
  return (await approval2For(input, "safety_labels_and_corrections", "evaluate_test_benchmark", client)) !== null;
}

/**
 * This parent's Approval 2 for one category and one purpose, or null when it doesn't cover them now. It answers only the
 * consent: the country, the child's age and the release are `marketGate.ts` and `trainingFeedback.ts`.
 */
export async function approval2For(
  input: Approval2Use, category: Approval2TrainingCategory, purpose: Approval2Purpose,
  client: Pick<PrismaClient, "approval2ConsentEvent"> = prisma,
): Promise<{ noticeVersion: string } | null> {
  if (!input.childInParentsFamily || !input.childConsentActive) return null;
  const record = await latestApproval2Record(input.parentId, input.childId, client);
  const covered = evaluateApproval2ConsentDimensions({
    stage: "pre_run",
    accountId: input.parentId,
    accountActive: true,
    childId: input.childId,
    childFamilyMatchesAccount: true,
    childConsentActive: true,
    contentCategory: category,
    purpose,
    buildVersion: "consent-only",
    approvedBuilds: ["consent-only"],
    region: input.region,
    approvedRegions: [input.region],
    record,
  }).eligible;
  return covered && record ? { noticeVersion: record.noticeVersion } : null;
}

/**
 * DB-backed training-intake gate (intake AND pre-run).
 *
 * Independently reads `Parent`, `Child`, `ConsentRecord`, and the latest `Approval2ConsentEvent`
 * (see [latestApproval2Record] for which row counts; NEVER reads `ParentConsentEvent`
 * or trusts a cached Approval 1 flag).
 */
export async function verifyTrainingIntakeAtDb(
  input: VerifyTrainingIntakeDbInput,
  client: IntakeDbClient = prisma,
): Promise<TrainingIntakeGateDecision> {
  const now = input.now ?? new Date();
  const [parent, child] = await Promise.all([
    client.parent.findUnique({
      where: { id: input.parentId },
      select: { id: true, familyId: true },
    }),
    client.child.findUnique({
      where: { id: input.childId },
      select: { id: true, familyId: true, family: { select: { region: true } } },
    }),
  ]);

  const childFamilyMatchesAccount =
    parent != null && child != null && parent.familyId === child.familyId;
  const activeConsent = childFamilyMatchesAccount
    ? await checkActiveConsent(
        child.id,
        child.family?.region ?? input.region,
        client as unknown as Pick<PrismaClient, "consentRecord">,
      )
    : { active: false };

  const record = childFamilyMatchesAccount
    ? await latestApproval2Record(input.parentId, input.childId, client)
    : null;

  return evaluateTrainingIntakeGate({
    stage: input.stage,
    accountId: input.parentId,
    accountActive: parent != null,
    childId: input.childId,
    childFamilyMatchesAccount,
    childConsentActive: activeConsent.active,
    contentCategory: input.contentCategory,
    purpose: input.purpose,
    buildVersion: input.buildVersion,
    region: input.region || child?.family?.region || "",
    approvedBuilds: input.approvedBuilds,
    approvedRegions: input.approvedRegions,
    legalHoldActive: input.legalHoldActive,
    unexpectedCapture: input.unexpectedCapture,
    requiresParticipantAuthorization: input.requiresParticipantAuthorization,
    participantAuthorized: input.participantAuthorized,
    requiresEnhancedVerification: input.requiresEnhancedVerification,
    record,
    now,
  });
}
