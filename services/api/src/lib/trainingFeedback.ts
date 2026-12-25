import { createHash, randomUUID } from "node:crypto";
import type { Prisma, PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import { ageBounds } from "./childAge.js";
import { checkActiveConsent } from "./consent.js";
import { aiModelLearningReleased } from "./marketGate.js";
import { PLAY_PREVIEW_ORIGIN } from "./incomingPreviews.js";
import { currentConsents } from "./parentConsent.js";
import { decryptSnippet } from "./snippetVault.js";

/**
 * #1305 item 8 / ADR-0050: consented real-user parent feedback for monthly model-training batches.
 *
 * Hard invariants:
 * 1. A sample is stored and exported ONLY when the voting parent currently holds `ai_improvement`
 *    consent (`ParentConsentEvent`), the child has an active `ConsentRecord`, and the child is NOT
 *    US under-13 (conservative by date of birth).
 * 2. A sample never holds the message or a copy of it. The batch reads the text from the alert itself
 *    (`SocialEvent.previewCipher`) and keeps it in memory only, so no raw training text waits anywhere
 *    (signed legal text of 24 Dec 2026: raw intake is deleted within 24 hours).
 * 3. Vote withdrawal (`DELETE /v1/social/events/:id/feedback`), `ai_improvement` consent withdrawal
 *    (`PUT /v1/me/consents/ai_improvement`), child erasure, parent erasure, and family erasure all
 *    delete the corresponding `TrainingFeedbackSample` rows.
 * 4. A message preview from the Play edition (`SocialEvent.origin`) is never stored as a sample and never
 *    exported (ADR-0076).
 * 5. Changing a vote resets `exportedBatchId` to `null` so the updated verdict enters the next batch.
 */

export const TRAINING_CONSENT_PURPOSE = "ai_improvement";
export const TRAINING_BATCH_MIN_VOTES_DEFAULT = 2000;
export const US_COPPA_MIN_AGE = 13;

export type TrainingIneligibilityReason =
  | "ai_consent_not_granted"
  | "child_consent_inactive"
  | "us_under_13_excluded"
  | "region_not_released"
  | "play_preview_excluded"
  | "empty_message";

export type TrainingEligibilityResult =
  | { eligible: true; consentTextVersion: string; text: string }
  | { eligible: false; reason: TrainingIneligibilityReason };

/**
 * COPPA guard: a US child under 13 is excluded from training. The day is counted in the last place on Earth to reach
 * it, so the exclusion never ends before the 13th birthday. A missing date of birth fails closed for US families.
 */
export function isUsUnderThirteen(
  jurisdictionOrRegion: string | null | undefined,
  birthDate: Date | null | undefined,
  now: Date = new Date(),
): boolean {
  const normalized = jurisdictionOrRegion?.trim().toUpperCase();
  if (normalized !== "US") return false;
  const age = ageBounds(birthDate, null, now);
  return age === null || age.youngest < US_COPPA_MIN_AGE;
}

export interface TrainingEligibilityInput {
  aiConsentGranted: boolean;
  aiConsentTextVersion: string | null;
  childConsentActive: boolean;
  childJurisdiction: string | null | undefined;
  familyRegion: string | null | undefined;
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
  // #1372: the region's own release comes before consent can count (Schedule 11 section 11.2).
  if (!aiModelLearningReleased([input.childJurisdiction, input.familyRegion])) {
    return { eligible: false, reason: "region_not_released" };
  }
  const now = input.now ?? new Date();
  if (
    isUsUnderThirteen(input.childJurisdiction, input.childBirthDate, now) ||
    isUsUnderThirteen(input.familyRegion, input.childBirthDate, now)
  ) {
    return { eligible: false, reason: "us_under_13_excluded" };
  }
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
  familyRegion?: string | null;
  /** Reset `exportedBatchId` to `null` when updating an existing row (true on verdict changes, false on unchanged re-submits). */
  resetExportedBatch?: boolean;
  now?: Date;
}

export type SyncTrainingFeedbackOutcome =
  | { stored: true; id: string }
  | { stored: false; reason: TrainingIneligibilityReason };

type TrainingDbClient = Pick<
  PrismaClient,
  "parentConsentEvent" | "consentRecord" | "child" | "family" | "trainingFeedbackSample"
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
 * Safe to invoke on every vote write: if the parent has not granted `ai_improvement`, if child
 * consent is inactive, or if the child is US under-13, no sample is stored (and any stale sample
 * for `(socialEventId, parentId)` is removed).
 */
export async function syncTrainingFeedbackSample(
  input: SyncTrainingFeedbackInput,
  client: TrainingDbClient = prisma,
): Promise<SyncTrainingFeedbackOutcome> {
  const now = input.now ?? new Date();
  const consents = await readCurrentConsents(input.parentId, client);
  const aiConsent = consents[TRAINING_CONSENT_PURPOSE];
  if (!aiConsent?.granted) {
    await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, client);
    return { stored: false, reason: "ai_consent_not_granted" };
  }

  let childBirthDate = input.childBirthDate;
  let familyRegion = input.familyRegion;
  if (childBirthDate === undefined) {
    const child = await client.child.findUnique?.({
      where: { id: input.childId },
      select: { birthDate: true, familyId: true },
    });
    childBirthDate = child?.birthDate ?? null;
  }
  if (familyRegion === undefined) {
    const family = await client.family.findUnique?.({
      where: { id: input.familyId },
      select: { region: true },
    });
    familyRegion = family?.region ?? null;
  }

  const activeConsent = await checkActiveConsent(
    input.childId,
    familyRegion ?? undefined,
    client as unknown as Pick<PrismaClient, "consentRecord">,
  );
  const plainText = safeDecrypt(input.previewCipher);
  const decision = evaluateTrainingEligibility({
    aiConsentGranted: aiConsent.granted,
    aiConsentTextVersion: aiConsent.textVersion,
    childConsentActive: activeConsent.active,
    childJurisdiction: activeConsent.jurisdiction ?? activeConsent.consent?.jurisdiction ?? null,
    familyRegion: familyRegion ?? null,
    childBirthDate: childBirthDate ?? null,
    messageText: plainText,
    origin: input.origin,
    now,
  });

  if (!decision.eligible) {
    await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, client);
    return { stored: false, reason: decision.reason };
  }

  let consentTextVersion = decision.consentTextVersion;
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
      consentTextVersion: string;
      updatedAt: Date;
      exportedBatchId?: null;
    } = {
      verdict: input.verdict,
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
    const current = await readCurrentConsents(input.parentId, tx);
    const latestAi = current[TRAINING_CONSENT_PURPOSE];
    if (!latestAi?.granted) {
      await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, tx);
      return { stored: false, reason: "ai_consent_not_granted" };
    }
    if (latestAi.textVersion !== consentTextVersion) {
      const currentDecision = evaluateTrainingEligibility({
        aiConsentGranted: true,
        aiConsentTextVersion: latestAi.textVersion,
        childConsentActive: activeConsent.active,
        childJurisdiction: activeConsent.jurisdiction ?? activeConsent.consent?.jurisdiction ?? null,
        familyRegion: familyRegion ?? null,
        childBirthDate: childBirthDate ?? null,
        messageText: plainText,
        now,
      });
      if (!currentDecision.eligible) {
        await deleteTrainingFeedbackForVote(input.socialEventId, input.parentId, tx);
        return { stored: false, reason: currentDecision.reason };
      }
      consentTextVersion = currentDecision.consentTextVersion;
    }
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

/** Purge all stored training samples for a parent when they withdraw `ai_improvement` consent. */
export async function purgeTrainingFeedbackForParent(
  parentId: string,
  client: Pick<PrismaClient, "trainingFeedbackSample"> = prisma,
): Promise<number> {
  const res = await client.trainingFeedbackSample.deleteMany?.({
    where: { parentId },
  });
  return res?.count ?? 0;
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
  /** The alert the vote is about: the only place the message text comes from. */
  socialEvent?: { origin: string | null; previewCipher: string } | null;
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

/** A record's id in a set. It names the vote row only to someone who has that row. */
export function trainingRecordId(sampleId: string): string {
  return createHash("sha256").update(`osra-feedback:${sampleId}`).digest("hex").slice(0, 32);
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
  const rawText = safeDecrypt(sample.socialEvent?.previewCipher).trim();
  if (!rawText) return null;
  const text = redactDirectIdentifiers(rawText).trim();
  if (!text) return null;
  return {
    id: trainingRecordId(sample.id),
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

async function readCurrentConsents(
  parentId: string,
  client: Pick<PrismaClient, "parentConsentEvent">,
): Promise<Record<string, { granted: boolean; at: Date; textVersion: string }>> {
  if (client === prisma) {
    return (await currentConsents(parentId)) ?? {};
  }
  const rows =
    (await client.parentConsentEvent.findMany?.({
      where: { parentId },
      orderBy: { createdAt: "desc" },
      select: { purpose: true, action: true, textVersion: true, createdAt: true },
    })) ?? [];
  const out: Record<string, { granted: boolean; at: Date; textVersion: string }> = {};
  for (const row of rows) {
    if (out[row.purpose]) continue;
    out[row.purpose] = { granted: row.action === "granted", at: row.createdAt, textVersion: row.textVersion };
  }
  return out;
}
