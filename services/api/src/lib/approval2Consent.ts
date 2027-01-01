import { randomUUID } from "node:crypto";
import type { Prisma, PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import {
  APPROVAL2_AWS_REGION,
  APPROVAL2_EVENT_TYPE,
  APPROVAL2_NOTICE_VERSION,
  APPROVAL2_RETENTION_POLICY,
  approval2CopyFor,
} from "./approval2Copy.js";
import { aiImprovementVisible, consentCopyFor } from "./consentCopy.js";
import { aiLearningBoxReleased, aiLearningCollectionReleased, aiLearningCountryOpen, type MarketSignals } from "./marketGate.js";
import { AI_IMPROVEMENT_PURPOSE, TERMS_PURPOSE, consentWriteFor, currentConsents, recordConsent } from "./parentConsent.js";
import { lockTrainingParent, purgeTrainingFeedbackForParent } from "./trainingFeedback.js";
import { APPROVAL2_PENDING_RELEASE, isUsRegion, latestApproval2Record, type Approval2State } from "./trainingIntakeGate.js";

/**
 * #1373 (Legal Pack WP3, Schedules 3.1, 3.2, 3.4, 3.5, 3.6, 3.7):
 * Independent Approval 2 consent ledger (append-only).
 *
 * Hard invariants:
 * - Separate table (`Approval2ConsentEvent`), separate `eventType` (`approval2_ai_learning`),
 *   and independent lifecycle `consentId` UUID. Never inferred from Approval 1 (`terms_privacy`),
 *   Chat Check activation, payment, or device permissions.
 * - Five canonical states: `consented | declined | pending_verification | withdrawn | expired`.
 * - Affirmative consent requires an explicit unticked checkbox (`checkboxChecked === true`),
 *   the current verbatim Screen B `noticeVersion`, and an active Approval 1 (`terms_privacy`).
 * - US accounts/regions (C22 open) and enhanced/COPPA verification scopes NEVER record
 *   `consented` on click alone — they record `pending_verification` (`verificationStatus = "pending"`).
 * - Declining or withdrawing is accepted with any `noticeVersion`, and the row names the text it answers.
 * - Declining or withdrawing NEVER disables or modifies Approval 1 or unrelated core features.
 * - Declining or withdrawing stamps `intakeStoppedAt` and purges pending unexported `TrainingFeedbackSample` rows
 *   inside the same database transaction.
 */

/**
 * Whether the screen may be shown to this parent and a yes recorded: the switch is on, the screen has its release, the
 * family's country is open for AI learning on every server, and the parent is the owner, who decides for the family
 * (ADR-0059 D5). Declining and withdrawing never depend on this.
 */
export function approval2Offered(
  family: MarketSignals | null | undefined,
  role: string | null | undefined,
  env: NodeJS.ProcessEnv = process.env,
): boolean {
  return role === "owner" && aiImprovementVisible(env) && aiLearningBoxReleased(env) && aiLearningCountryOpen(family);
}

export const APPROVAL2_SURFACES = [
  "post_approval1",
  "settings_privacy_ai_learning",
] as const;
/** The button that takes a yes back. OSRA's own word: the signed text names none. The app shows it translated. */
export const APPROVAL2_TURN_OFF_BUTTON = "Turn off AI model learning";
export type Approval2Surface = (typeof APPROVAL2_SURFACES)[number];

export type Approval2Action = "consent" | "decline" | "withdraw";

export interface RecordApproval2Input {
  parentId: string;
  familyId: string;
  /** The parent's role, read from the database. Only an owner's yes is taken. */
  role: string | null | undefined;
  childId?: string | null;
  action: Approval2Action;
  /** The text the answer belongs to. Left out when a yes is only taken back: then the row names the text it ends. */
  noticeVersion?: string;
  /** A yes only: [approval2Revision] as the parent's page showed it. */
  revision?: string;
  /** A withdrawal only: also take back a yes to the retired short box. */
  endsEarlierYes?: boolean;
  locale?: string;
  checkboxChecked?: boolean;
  surface: Approval2Surface;
  clientVersion?: string | null;
  requiresEnhancedVerification?: boolean;
  now?: Date;
}

export type Approval2WriteRefusal =
  | "approval2_notice_outdated"
  | "approval2_checkbox_required"
  | "approval1_required"
  | "approval2_not_offered"
  | "approval2_changed"
  | "child_not_found";

export interface Approval2RecordedEvent {
  id: string;
  consentId: string;
  eventType: typeof APPROVAL2_EVENT_TYPE;
  parentId: string;
  childId: string | null;
  state: Approval2State;
  noticeVersion: string;
  noticeHash: string;
  checkboxWording: string;
  buttonWording: string;
  locale: string;
  trainingCategories: string[];
  purposes: string[];
  awsRegion: string;
  retentionPolicy: string;
  modelRightsDisclosed: boolean;
  region: string | null;
  verificationMethod: string | null;
  verificationStatus: string | null;
  expiresAt: Date | null;
  intakeStoppedAt: Date | null;
  surface: string;
  clientVersion: string | null;
  createdAt: Date;
}

export type RecordApproval2Outcome =
  | { ok: true; event: Approval2RecordedEvent }
  | { ok: false; reason: Approval2WriteRefusal; statusCode: 400 | 404 | 409 };

/** Compute read-time effective state (an active `consented` row past `expiresAt` is `expired`). */
export function effectiveApproval2State(
  row: { state: string; expiresAt: Date | null; intakeStoppedAt: Date | null } | null,
  now: Date = new Date(),
): Approval2State | null {
  if (!row) return null;
  if (row.state === "consented") {
    if (row.intakeStoppedAt !== null) return "withdrawn";
    if (row.expiresAt !== null && row.expiresAt.getTime() <= now.getTime()) return "expired";
    return "consented";
  }
  if (
    row.state === "declined" ||
    row.state === "pending_verification" ||
    row.state === "withdrawn" ||
    row.state === "expired"
  ) {
    return row.state;
  }
  return "expired";
}

/** Names this parent's newest choice of any scope. A yes must name the choice its page showed, so one that was still on
 * its way when the parent turned AI learning off can't turn it on again. */
export async function approval2Revision(
  parentId: string, client: Pick<PrismaClient, "approval2ConsentEvent"> = prisma,
): Promise<string> {
  return (await newestOf(parentId, client))?.id ?? "none";
}

const newestOf = (parentId: string, client: Pick<PrismaClient, "approval2ConsentEvent">) =>
  client.approval2ConsentEvent.findFirst({
    where: { parentId }, orderBy: [{ createdAt: "desc" }, { id: "desc" }], select: { id: true, createdAt: true },
  });

/** What a row says about the text the parent saw. */
const NOTICE_COLUMNS = {
  noticeVersion: true, noticeHash: true, checkboxWording: true, locale: true, trainingCategories: true, purposes: true,
} as const;

type Approval2DbClient = Pick<
  PrismaClient,
  | "approval2ConsentEvent"
  | "parentConsentEvent"
  | "child"
  | "family"
  | "trainingFeedbackSample"
  | "$transaction"
  | "$queryRaw"
>;

/**
 * What counts now for the account (`null`) or for one child, by the same order as the gate (`latestApproval2Record`). For a
 * child that can be the account's row: `childId` in the answer says whose it is. What was chosen for the child: `approval2History`.
 */
export async function currentApproval2State(
  parentId: string,
  childId: string | null = null,
  client: Pick<PrismaClient, "approval2ConsentEvent"> = prisma,
  now: Date = new Date(),
) {
  const row = await latestApproval2Record(parentId, childId, client);
  if (!row) return null;
  return {
    id: row.id,
    consentId: row.consentId,
    eventType: row.eventType,
    childId: row.childId,
    state: row.state as Approval2State,
    effectiveState: effectiveApproval2State(row, now),
    noticeVersion: row.noticeVersion,
    noticeHash: row.noticeHash,
    locale: row.locale,
    trainingCategories: row.trainingCategories,
    purposes: row.purposes,
    awsRegion: row.awsRegion,
    retentionPolicy: row.retentionPolicy,
    modelRightsDisclosed: row.modelRightsDisclosed,
    region: row.region,
    verificationMethod: row.verificationMethod,
    verificationStatus: row.verificationStatus,
    expiresAt: row.expiresAt,
    intakeStoppedAt: row.intakeStoppedAt,
    surface: row.surface,
    at: row.createdAt,
  };
}

/** Parent's append-only Approval 2 ledger history, newest first. */
export async function approval2History(
  parentId: string,
  childId?: string | null,
  client: Pick<PrismaClient, "approval2ConsentEvent"> = prisma,
) {
  const where = childId === undefined ? { parentId } : { parentId, childId };
  const rows = await client.approval2ConsentEvent.findMany({
    where,
    orderBy: { createdAt: "desc" },
  });
  return rows.map((row) => ({
    id: row.id,
    consentId: row.consentId,
    eventType: row.eventType,
    childId: row.childId,
    state: row.state,
    noticeVersion: row.noticeVersion,
    noticeHash: row.noticeHash,
    checkboxWording: row.checkboxWording,
    buttonWording: row.buttonWording,
    locale: row.locale,
    trainingCategories: row.trainingCategories,
    purposes: row.purposes,
    awsRegion: row.awsRegion,
    retentionPolicy: row.retentionPolicy,
    modelRightsDisclosed: row.modelRightsDisclosed,
    region: row.region,
    verificationMethod: row.verificationMethod,
    verificationStatus: row.verificationStatus,
    expiresAt: row.expiresAt,
    intakeStoppedAt: row.intakeStoppedAt,
    surface: row.surface,
    clientVersion: row.clientVersion,
    at: row.createdAt,
  }));
}

/**
 * Append a new Approval 2 consent lifecycle event (`consented`, `pending_verification`,
 * `declined`, or `withdrawn`). Never mutates or deletes prior ledger rows.
 */
export async function recordApproval2Choice(
  input: RecordApproval2Input,
  client: Approval2DbClient = prisma,
): Promise<RecordApproval2Outcome> {
  const now = input.now ?? new Date();
  const copy = approval2CopyFor(input.locale);

  // Only a yes needs today's text. A no is taken from a page that was opened before the text changed, too.
  if (input.action === "consent" && input.noticeVersion !== APPROVAL2_NOTICE_VERSION) {
    return { ok: false, reason: "approval2_notice_outdated", statusCode: 400 };
  }
  if (input.action === "consent" && input.checkboxChecked !== true) {
    return { ok: false, reason: "approval2_checkbox_required", statusCode: 400 };
  }

  // Family isolation for child-scoped choices.
  const childId = input.childId ?? null;
  if (childId !== null) {
    const child = await client.child.findUnique({
      where: { id: childId },
      select: { id: true, familyId: true },
    });
    if (!child || child.familyId !== input.familyId) {
      return { ok: false, reason: "child_not_found", statusCode: 404 };
    }
  }

  // Schedule 3.2 step 7: Approval 2 consent may only be granted after Approval 1 (`terms_privacy`).
  if (input.action === "consent") {
    const consents =
      client === prisma
        ? await currentConsents(input.parentId)
        : await readApproval1Consents(input.parentId, client);
    if (!consents[TERMS_PURPOSE]?.granted) {
      return { ok: false, reason: "approval1_required", statusCode: 409 };
    }
  }

  const family = await client.family.findUnique({
    where: { id: input.familyId },
    select: { region: true, timezone: true, timezoneSource: true },
  });
  const region = family?.region?.trim().toUpperCase() || null;
  if (input.action === "consent" && !approval2Offered(family, input.role)) {
    return { ok: false, reason: "approval2_not_offered", statusCode: 409 };
  }

  // Determine canonical state, button wording, verification status, and intake stop time.
  let state: Approval2State;
  let buttonWording: string;
  let verificationMethod: string | null = null;
  let verificationStatus: string | null = null;
  let intakeStoppedAt: Date | null = null;

  if (input.action === "decline") {
    state = "declined";
    buttonWording = copy.declineButton;
    verificationStatus = "not_required";
    intakeStoppedAt = now;
  } else if (input.action === "withdraw") {
    state = "withdrawn";
    buttonWording = APPROVAL2_TURN_OFF_BUTTON;
    verificationStatus = "not_required";
    intakeStoppedAt = now;
  } else {
    buttonWording = copy.consentButton;
    const usBlockedOrCoppa =
      !region ||
      isUsRegion(region) ||
      input.requiresEnhancedVerification === true;
    if (usBlockedOrCoppa) {
      // Schedule 3.2 step 8 & Schedule 3.4: click starts enhanced/regional verification and
      // NEVER completes the legal gate by itself.
      state = "pending_verification";
      verificationMethod = isUsRegion(region) ? "us_c22_and_coppa_required" : "enhanced_verification_required";
      verificationStatus = "pending";
    } else {
      state = "consented";
      // The proof says whether anything was collected when the parent said yes. Every use asks its own release again.
      verificationStatus = aiLearningCollectionReleased() ? "not_required" : APPROVAL2_PENDING_RELEASE;
    }
  }

  const refused = state === "withdrawn" || state === "declined";
  const writeRow = async (
    tx: Pick<Prisma.TransactionClient, "approval2ConsentEvent" | "parentConsentEvent" | "trainingFeedbackSample" | "$queryRaw">,
  ): Promise<Approval2RecordedEvent | null> => {
    // One choice after the other, and never beside a feedback sync. The order they are stored in is the order that counts.
    await lockTrainingParent(input.parentId, tx as never);
    const newest = await newestOf(input.parentId, tx as never);
    if (input.action === "consent" && input.revision !== (newest?.id ?? "none")) return null;
    const createdAt = newest && newest.createdAt >= now ? new Date(newest.createdAt.getTime() + 1) : now;
    const prior = await tx.approval2ConsentEvent.findFirst({
      where: { parentId: input.parentId, childId },
      orderBy: { createdAt: "desc" },
      select: { consentId: true, ...NOTICE_COLUMNS },
    });
    const consentId = prior?.consentId ?? randomUUID();
    // A no from an older page: the text of that version as this parent's own rows keep it, else the text it ends.
    const answered =
      input.noticeVersion === APPROVAL2_NOTICE_VERSION
        ? null
        : input.noticeVersion === undefined
        ? prior
        : (await tx.approval2ConsentEvent.findFirst({
            where: { parentId: input.parentId, noticeVersion: input.noticeVersion },
            orderBy: { createdAt: "desc" },
            select: NOTICE_COLUMNS,
          })) ?? prior;

    if (refused) {
      await purgeTrainingFeedbackForParent(input.parentId, tx as never);
    }
    if (input.action === "withdraw" && input.endsEarlierYes) await endEarlierYes(tx);

    const created = await tx.approval2ConsentEvent.create({
      data: {
        consentId,
        eventType: APPROVAL2_EVENT_TYPE,
        parentId: input.parentId,
        childId,
        state,
        noticeVersion: answered?.noticeVersion ?? copy.noticeVersion,
        noticeHash: answered?.noticeHash ?? copy.noticeHash,
        checkboxWording: answered?.checkboxWording ?? copy.checkboxWording,
        buttonWording,
        locale: answered?.locale ?? copy.locale,
        trainingCategories: [...(answered?.trainingCategories ?? copy.trainingCategories)],
        purposes: [...(answered?.purposes ?? copy.purposeCodes)],
        awsRegion: APPROVAL2_AWS_REGION,
        retentionPolicy: APPROVAL2_RETENTION_POLICY,
        modelRightsDisclosed: copy.modelRightsDisclosed,
        region,
        verificationMethod,
        verificationStatus,
        expiresAt: null,
        intakeStoppedAt,
        surface: input.surface,
        clientVersion: input.clientVersion ?? null,
        createdAt,
      },
    });
    return created as Approval2RecordedEvent;
  };

  const endEarlierYes = async (tx: Pick<Prisma.TransactionClient, "parentConsentEvent">) => {
    const old = await tx.parentConsentEvent.findFirst({
      where: { parentId: input.parentId, purpose: AI_IMPROVEMENT_PURPOSE }, orderBy: { createdAt: "desc" }, select: { action: true },
    });
    if (old?.action !== "granted") return;
    const choice = {
      purpose: AI_IMPROVEMENT_PURPOSE, granted: false,
      locale: input.locale ?? "en", textVersion: consentCopyFor(input.locale, process.env, true).textVersion,
    };
    const write = consentWriteFor(choice);
    // Never a half answer: without this row the whole withdrawal fails and the parent is told.
    if (!write.ok) throw new Error(`earlier yes not ended: ${write.reason}`);
    await recordConsent(input.parentId, choice, write.fields, write.action, "app_settings", input.clientVersion ?? null, tx, { region });
  };

  const event = await client.$transaction(async (tx) => writeRow(tx as never));
  return event ? { ok: true, event } : { ok: false, reason: "approval2_changed", statusCode: 409 };
}

async function readApproval1Consents(
  parentId: string,
  client: Pick<PrismaClient, "parentConsentEvent">,
): Promise<Record<string, { granted: boolean }>> {
  const rows = await client.parentConsentEvent.findMany({
    where: { parentId },
    orderBy: { createdAt: "desc" },
    select: { purpose: true, action: true },
  });
  const out: Record<string, { granted: boolean }> = {};
  for (const row of rows) {
    if (out[row.purpose]) continue;
    out[row.purpose] = { granted: row.action === "granted" };
  }
  return out;
}
