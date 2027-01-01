import { createHash, randomUUID } from "node:crypto";
import type { Prisma, PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import { ageBounds } from "./childAge.js";
import { checkActiveConsent } from "./consent.js";
import { aiLearningCollectionReleased, aiLearningCountryOpen, type MarketSignals } from "./marketGate.js";
import { removeNames } from "./nameRemoval.js";
import { PLAY_PREVIEW_ORIGIN } from "./incomingPreviews.js";
import { decryptSnippet, encryptSnippet } from "./snippetVault.js";
import { approval2For } from "./trainingIntakeGate.js";

/**
 * #1305 item 8 / ADR-0050: consented real-user parent feedback stored with its encrypted message for
 * monthly model-training batches.
 *
 * Hard invariants:
 * 1. A sample is stored and exported ONLY when the voting parent's Approval 2 (`Approval2ConsentEvent`, #1373)
 *    covers this child now, the child has an active `ConsentRecord` and is 13 or older, and the family's country is
 *    open for AI learning. The US, the EU and the UK never are (`marketGate.ts`). A family that moves into a closed
 *    country loses its rows. The retired `ai_improvement` box is no yes here.
 * 2. Links, mail addresses, @names, numbers and the names we know leave the text BEFORE it is stored. The row never
 *    says who wrote the message. What is left is still personal data: no removal finds every name.
 * 3. Message text is encrypted at rest via `encryptSnippet(...)` (never plaintext in Postgres, Redis
 *    or logs).
 * 4. Vote withdrawal (`DELETE /v1/social/events/:id/feedback`), a "no" to Approval 2 or to the
 *    retired box (`PUT /v1/me/consents/ai_improvement`), child erasure, parent erasure, and family erasure all
 *    delete the corresponding `TrainingFeedbackSample` rows.
 * 5. A message preview from the Play edition (`SocialEvent.origin`) is never stored as a sample and never
 *    exported (ADR-0076).
 * 6. Changing a vote resets `exportedBatchId` to `null` so the updated verdict enters the next batch.
 */

export const TRAINING_CONSENT_PURPOSE = "ai_improvement";
export const TRAINING_BATCH_MIN_VOTES_DEFAULT = 2000;
/** Younger children stay out of every country's training until the lawyer has answered (#1373). */
export const TRAINING_MIN_AGE = 13;

export type TrainingIneligibilityReason =
  | "ai_consent_not_granted"
  | "child_consent_inactive"
  | "under_13_excluded"
  | "country_closed"
  | "collection_not_released"
  | "play_preview_excluded"
  | "empty_message";

export type TrainingEligibilityResult =
  | { eligible: true; consentTextVersion: string; text: string }
  | { eligible: false; reason: TrainingIneligibilityReason };

/**
 * A child under 13 is excluded from training. The day is counted in the last place on Earth to reach it, so the exclusion
 * never ends before the 13th birthday. An unknown date of birth is excluded too.
 */
export function tooYoungForTraining(birthDate: Date | null | undefined, now: Date = new Date()): boolean {
  const age = ageBounds(birthDate, null, now);
  return age === null || age.youngest < TRAINING_MIN_AGE;
}

/**
 * This parent's yes for storing flagged messages of this child to train OSRA's own models, or null. Callers have already
 * matched the child to the parent's family, and ask for the child's own consent themselves.
 */
export function trainingApproval(
  parentId: string, childId: string, region: string | null | undefined, client: Pick<PrismaClient, "approval2ConsentEvent">,
): Promise<{ noticeVersion: string } | null> {
  return approval2For(
    { parentId, childId, region: region ?? "", childInParentsFamily: true, childConsentActive: true },
    "concerning_alert_excerpts", "train_own_models", client,
  );
}

export interface TrainingEligibilityInput {
  aiConsentGranted: boolean;
  aiConsentTextVersion: string | null;
  childConsentActive: boolean;
  childJurisdiction: string | null | undefined;
  family: MarketSignals | null | undefined;
  childBirthDate: Date | null | undefined;
  messageText: string;
  /** `SocialEvent.origin` of the message. */
  origin?: string | null;
  now?: Date;
}

/** Pure, unit-tested gate shared by vote capture and monthly batch export. */
export function evaluateTrainingEligibility(input: TrainingEligibilityInput): TrainingEligibilityResult {
  if (input.origin === PLAY_PREVIEW_ORIGIN) return { eligible: false, reason: "play_preview_excluded" };
  if (!input.aiConsentGranted || !input.aiConsentTextVersion?.trim()) {
    return { eligible: false, reason: "ai_consent_not_granted" };
  }
  if (!input.childConsentActive) {
    return { eligible: false, reason: "child_consent_inactive" };
  }
  // #1372: the country and the release of its own come before consent can count (Schedule 11 section 11.2).
  if (!aiLearningCountryOpen(input.family, [input.childJurisdiction])) {
    return { eligible: false, reason: "country_closed" };
  }
  if (!aiLearningCollectionReleased()) return { eligible: false, reason: "collection_not_released" };
  const now = input.now ?? new Date();
  if (tooYoungForTraining(input.childBirthDate, now)) return { eligible: false, reason: "under_13_excluded" };
  const trimmed = input.messageText.trim();
  if (trimmed.length === 0) {
    return { eligible: false, reason: "empty_message" };
  }
  return { eligible: true, consentTextVersion: input.aiConsentTextVersion.trim(), text: trimmed };
}

export interface SyncTrainingFeedbackInput {
  socialEventId: string;
  parentId: string;
  childId: string;
  familyId: string;
  verdict: "concerning" | "not_concerning";
  previewCipher: string;
  /** Sender and group as the phone shows them (`SocialEvent.contact`). Only used to remove them from the text. */
  contact: string;
  app: string;
  concernTypes: string[];
  modelVersion: string | null;
  lang: string | null;
  topCategory: string | null;
  topScore: number | null;
  cutoff: number | null;
  path: string | null;
  severity: string | null;
  childBirthDate?: Date | null;
  origin?: string | null;
  /** Reset `exportedBatchId` to `null` when updating an existing row (true on verdict changes, false on unchanged re-submits). */
  resetExportedBatch?: boolean;
  now?: Date;
}

export type SyncTrainingFeedbackOutcome =
  | { stored: true; id: string }
  | { stored: false; reason: TrainingIneligibilityReason };

type TrainingDbClient = Pick<
  PrismaClient,
  "approval2ConsentEvent" | "consentRecord" | "child" | "parent" | "family" | "trainingFeedbackSample"
>;
type TrainingTransactionClient = TrainingDbClient & Pick<Prisma.TransactionClient, "$queryRaw">;

export async function lockTrainingParent(parentId: string, client: TrainingTransactionClient): Promise<boolean> {
  const rows = await client.$queryRaw<Array<{ id: string }>>`
    SELECT id FROM "Parent" WHERE id = ${parentId} FOR UPDATE
  `;
  return rows.length > 0;
}

/**
 * Sync a parent's current vote with `TrainingFeedbackSample`.
 *
 * Safe to invoke on every vote write: if the parent's Approval 2 doesn't cover it, if child
 * consent is inactive, or if the child is under 13, no sample is stored (and any stale sample
 * for `(socialEventId, parentId)` is removed).
 */
export async function syncTrainingFeedbackSample(
  input: SyncTrainingFeedbackInput,
  client: TrainingDbClient = prisma,
): Promise<SyncTrainingFeedbackOutcome> {
  const now = input.now ?? new Date();
  const family = await readFamilySignals(input.familyId, client);
  const approval = await trainingApproval(input.parentId, input.childId, family?.region, client);
  if (!approval) {
    await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, client);
    return { stored: false, reason: "ai_consent_not_granted" };
  }

  let childBirthDate = input.childBirthDate;
  if (childBirthDate === undefined) {
    const child = await client.child.findUnique?.({
      where: { id: input.childId },
      select: { birthDate: true, familyId: true },
    });
    childBirthDate = child?.birthDate ?? null;
  }

  const activeConsent = await checkActiveConsent(
    input.childId,
    family?.region ?? undefined,
    client as unknown as Pick<PrismaClient, "consentRecord">,
  );
  const names = [input.contact, ...(await readFamilyNames(input.familyId, client))];
  const plainText = removeNames(redactDirectIdentifiers(safeDecrypt(input.previewCipher)), names);
  const decide = (aiConsentTextVersion: string, place: MarketSignals | null, birthDate: Date | null) => evaluateTrainingEligibility({
    aiConsentGranted: true,
    aiConsentTextVersion,
    childConsentActive: activeConsent.active,
    childJurisdiction: activeConsent.jurisdiction ?? activeConsent.consent?.jurisdiction ?? null,
    family: place,
    childBirthDate: birthDate,
    messageText: plainText,
    origin: input.origin,
    now,
  });
  const decision = decide(approval.noticeVersion, family, childBirthDate ?? null);

  if (!decision.eligible) {
    await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, client);
    return { stored: false, reason: decision.reason };
  }

  let consentTextVersion = decision.consentTextVersion;
  const messageCipher = encryptSnippet(decision.text);
  const id = randomUUID();
  const sampleWhere = {
    socialEventId_parentId: { socialEventId: input.socialEventId, parentId: input.parentId },
  };
  const persistSample = async (tx: Pick<PrismaClient, "trainingFeedbackSample">) => {
    const existingSample = await tx.trainingFeedbackSample.findUnique?.({
      where: sampleWhere,
      select: { id: true, verdict: true, consentTextVersion: true, exportedBatchId: true },
    });
    const sampleOutOfSync =
      existingSample != null &&
      (existingSample.verdict !== input.verdict ||
        (existingSample.consentTextVersion !== undefined &&
          existingSample.consentTextVersion !== consentTextVersion));
    const shouldResetExport = input.resetExportedBatch !== false || sampleOutOfSync;

    const updateData: {
      verdict: "concerning" | "not_concerning";
      messageCipher: string;
      consentTextVersion: string;
      updatedAt: Date;
      exportedBatchId?: null;
    } = {
      verdict: input.verdict,
      messageCipher,
      consentTextVersion,
      updatedAt: now,
    };
    if (shouldResetExport) {
      // A revised verdict (or unsynchronized persisted training sample) becomes unexported for the next batch.
      updateData.exportedBatchId = null;
    }
    return tx.trainingFeedbackSample.upsert({
      where: sampleWhere,
      create: {
        id,
        socialEventId: input.socialEventId,
        parentId: input.parentId,
        childId: input.childId,
        familyId: input.familyId,
        verdict: input.verdict,
        messageCipher,
        app: input.app,
        concernTypes: input.concernTypes,
        modelVersion: input.modelVersion,
        lang: input.lang,
        topCategory: input.topCategory,
        topScore: input.topScore,
        cutoff: input.cutoff,
        path: input.path,
        severity: input.severity,
        consentTextVersion,
        createdAt: now,
        updatedAt: now,
        exportedBatchId: null,
      },
      update: updateData,
    });
  };
  const persistWithConsentGuard = async (tx: TrainingTransactionClient): Promise<SyncTrainingFeedbackOutcome> => {
    if (!(await lockTrainingParent(input.parentId, tx))) {
      return { stored: false, reason: "ai_consent_not_granted" };
    }
    // The time zone could have changed since the first look. The lock makes a move wait for this row, so it deletes it too.
    await tx.$queryRaw`SELECT "id" FROM "Family" WHERE "id" = ${input.familyId} FOR SHARE`;
    const currentFamily = await readFamilySignals(input.familyId, tx);
    const latest = await trainingApproval(input.parentId, input.childId, currentFamily?.region, tx);
    if (!latest) {
      await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, tx);
      return { stored: false, reason: "ai_consent_not_granted" };
    }
    // The same for the date of birth: a correction waits for this row, or is read here.
    await tx.$queryRaw`SELECT "id" FROM "Child" WHERE "id" = ${input.childId} FOR SHARE`;
    const currentChild = await tx.child.findUnique({ where: { id: input.childId }, select: { birthDate: true } });
    const currentDecision = decide(latest.noticeVersion, currentFamily, currentChild?.birthDate ?? null);
    if (!currentDecision.eligible) {
      await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, tx);
      return { stored: false, reason: currentDecision.reason };
    }
    consentTextVersion = currentDecision.consentTextVersion;
    const row = await persistSample(tx);
    return { stored: true, id: row?.id ?? id };
  };
  const txCapable = client as TrainingDbClient & {
    $transaction?: <T>(fn: (tx: TrainingTransactionClient) => Promise<T>) => Promise<T>;
  };
  return typeof txCapable.$transaction === "function"
    ? await txCapable.$transaction((tx) => persistWithConsentGuard(tx))
    : await persistWithConsentGuard(client as TrainingTransactionClient);
}

/** Remove the real-user training sample when a parent withdraws their vote. */
export async function deleteTrainingFeedbackForVote(
  socialEventId: string,
  parentId: string,
  client: Pick<PrismaClient, "trainingFeedbackSample"> = prisma,
): Promise<number> {
  const res = await client.trainingFeedbackSample.deleteMany?.({
    where: { socialEventId, parentId },
  });
  return res?.count ?? 0;
}

/** Purge all stored training samples for a parent when they say no to AI model learning. */
export async function purgeTrainingFeedbackForParent(
  parentId: string,
  client: Pick<PrismaClient, "trainingFeedbackSample"> = prisma,
): Promise<number> {
  const res = await client.trainingFeedbackSample.deleteMany?.({
    where: { parentId },
  });
  return res?.count ?? 0;
}

/**
 * A family whose place has changed: when its country is closed for AI learning, every stored sample goes. The box goes by
 * itself, because it is only offered where the country is open. Call it after the new place is saved, in the same transaction.
 */
export async function purgeTrainingFeedbackOutsideMarkets(
  familyId: string,
  family: MarketSignals | null,
  client: Pick<PrismaClient, "trainingFeedbackSample"> = prisma,
): Promise<number> {
  if (aiLearningCountryOpen(family)) return 0;
  const res = await client.trainingFeedbackSample.deleteMany?.({ where: { familyId } });
  return res?.count ?? 0;
}

/** A corrected date of birth makes the child too young: its stored messages go in the same transaction as the new date. */
export async function purgeTrainingFeedbackUnderAge(
  childId: string, birthDate: Date, client: Pick<PrismaClient, "trainingFeedbackSample">,
): Promise<void> {
  if (tooYoungForTraining(birthDate)) await client.trainingFeedbackSample.deleteMany({ where: { childId } });
}

/** Everybody OSRA knows by name in this family: the parents, the child and its brothers and sisters. */
async function readFamilyNames(familyId: string, client: Pick<PrismaClient, "child" | "parent">): Promise<string[]> {
  const [children, parents] = await Promise.all([
    client.child.findMany({ where: { familyId }, select: { displayName: true } }),
    client.parent.findMany({ where: { familyId }, select: { displayName: true } }),
  ]);
  return [...children, ...parents].map((person) => person.displayName);
}

/** What the country check needs to know of a family, or null when there is no such family. */
async function readFamilySignals(familyId: string, client: Pick<PrismaClient, "family">): Promise<MarketSignals | null> {
  return await client.family.findUnique?.({
    where: { id: familyId },
    select: { region: true, timezone: true, timezoneSource: true },
  }) ?? null;
}

export interface TrainingFeedbackRecord {
  id: string;
  text: string;
  label: "concerning" | "not_concerning";
  top_category: string | null;
  concern_types: string[];
  lang: string | null;
  app: string;
  model_version: string | null;
  top_score: number | null;
  cutoff: number | null;
  path: string | null;
  severity: string | null;
  provenance: {
    kind: "real_user_feedback";
    batch_month: string;
    consent_text_version: string;
  };
}

export interface TrainingFeedbackSampleRow {
  id: string;
  socialEventId: string;
  parentId: string;
  childId: string;
  familyId: string;
  verdict: string;
  messageCipher: string;
  app: string;
  concernTypes: string[];
  modelVersion: string | null;
  lang: string | null;
  topCategory: string | null;
  topScore: number | null;
  cutoff: number | null;
  path: string | null;
  severity: string | null;
  consentTextVersion: string;
}

/**
 * Best-effort deterministic scrubber for direct identifiers inside free-text messages before
 * training-batch export (emails, URLs, social handles, and phone numbers in Latin or Arabic-Indic
 * digits).
 *
 * IMPORTANT: even after structured IDs are dropped and direct identifiers are scrubbed, free-text
 * messages remain classified as **sensitive user text** (`sensitive_user_text_redacted`) because
 * free text may still contain informal names, schools, or contextual clues.
 */
export function redactDirectIdentifiers(text: string): string {
  return text
    // 1. URLs (scheme or www.) first so URL paths/numbers do not partially match handle/phone rules.
    .replace(/\b(?:https?:\/\/|www\.)[^\s<>()]+/gi, "[URL]")
    // 2. Email addresses before @handles so user@domain.tld is scrubbed as [EMAIL].
    .replace(/\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/g, "[EMAIL]")
    // 3. Social @handles (preceded by start-of-string or non-word char).
    .replace(/(^|[^\w@])@[A-Za-z0-9_][A-Za-z0-9_.-]{1,31}\b/g, "$1[HANDLE]")
    // 4. Phone numbers (Latin or Arabic-Indic digits, >= 7 digits with optional +, spaces, dashes, parens).
    .replace(/(?:\+|00)?[\d\u0660-\u0669\u06F0-\u06F9][\d\u0660-\u0669\u06F0-\u06F9\s().-]{6,}[\d\u0660-\u0669\u06F0-\u06F9]/g, (match) => {
      const digitCount = (match.match(/[\d\u0660-\u0669\u06F0-\u06F9]/g) ?? []).length;
      return digitCount >= 7 ? "[PHONE]" : match;
    });
}

/**
 * Build a de-identified JSONL record for model training. Deliberately omits every family, parent,
 * child, event, contact, and display-name identifier; hashes `sample.id` into an opaque sample id;
 * and scrubs direct identifiers inside free text via [redactDirectIdentifiers].
 *
 * Exported records remain classified as sensitive user text and must stay inside the restricted
 * Frankfurt (`eu-central-1`) encrypted training bucket.
 */
export function buildTrainingFeedbackRecord(
  sample: TrainingFeedbackSampleRow,
  batchMonth: string,
): TrainingFeedbackRecord | null {
  if (sample.verdict !== "concerning" && sample.verdict !== "not_concerning") return null;
  const rawText = safeDecrypt(sample.messageCipher).trim();
  if (!rawText) return null;
  const text = redactDirectIdentifiers(rawText).trim();
  if (!text) return null;
  const opaqueId = createHash("sha256").update(`osra-feedback:${sample.id}`).digest("hex").slice(0, 32);
  return {
    id: opaqueId,
    text,
    label: sample.verdict,
    top_category: sample.topCategory,
    concern_types: sample.concernTypes ?? [],
    lang: sample.lang,
    app: sample.app,
    model_version: sample.modelVersion,
    top_score: sample.topScore,
    cutoff: sample.cutoff,
    path: sample.path,
    severity: sample.severity,
    provenance: {
      kind: "real_user_feedback",
      batch_month: batchMonth,
      consent_text_version: sample.consentTextVersion,
    },
  };
}

function safeDecrypt(cipher: string | null | undefined): string {
  if (!cipher) return "";
  try {
    return decryptSnippet(cipher);
  } catch {
    return "";
  }
}
