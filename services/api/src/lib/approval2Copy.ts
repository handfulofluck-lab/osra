import { createHash } from "node:crypto";

/**
 * #1373 (Legal Pack WP3, Schedule 3.4 & 3.6):
 * Verbatim Screen B — Optional Expanded AI Model Learning Consent (Approval 2).
 *
 * Every English string below is copied byte-for-byte from the client-approved 29 Nov 2026
 * final production implementation pack (`Schedule 3 — 3.4 Screen B`). Do NOT reword,
 * abbreviate, or paraphrase any field.
 *
 * Arabic translation is intentionally NOT served until the Arabic Language Bureau approves
 * a verbatim Arabic Screen B text. Requests for `ar` (or any unsupported locale) fall back
 * to `locale: "en"` so the stored `locale` and `noticeHash` always describe the exact text
 * the parent was shown.
 */

export const APPROVAL2_NOTICE_VERSION = "approval2-2026-11-29" as const;
export const APPROVAL2_EVENT_TYPE = "approval2_ai_learning" as const;
export const APPROVAL2_AWS_REGION = "eu-central-1" as const;
export const APPROVAL2_RETENTION_POLICY =
  "raw_intake_24h;pseudonymized_dataset_30d;encrypted_backup_14d" as const;

export const APPROVAL2_TRAINING_CATEGORIES = [
  "selected_visible_chat_text",
  "concerning_alert_excerpts",
  "chat_partner_context_identifiers",
  "safety_labels_and_corrections",
  "support_or_appeal_submissions",
] as const;
export type Approval2TrainingCategory = (typeof APPROVAL2_TRAINING_CATEGORIES)[number];

export const APPROVAL2_PURPOSES = [
  "train_own_models",
  "fine_tune_own_models",
  "evaluate_test_benchmark",
  "improve_detection_accuracy_dialects",
  "reduce_false_positives_negatives",
  "protect_security",
  "develop_improved_safety_features",
] as const;
export type Approval2Purpose = (typeof APPROVAL2_PURPOSES)[number];

export interface Approval2ScreenBCopy {
  noticeVersion: typeof APPROVAL2_NOTICE_VERSION;
  eventType: typeof APPROVAL2_EVENT_TYPE;
  locale: "en";
  defaultChecked: false;
  screenTitle: string;
  expandedNotice: string;
  trainingContent: string;
  purposes: string;
  processingAndProviders: string;
  deIdentification: string;
  retentionAndModels: string;
  otherPeopleAndLimitations: string;
  checkboxWording: string;
  consentButton: string;
  declineButton: string;
  withdrawalRoute: string;
  trainingCategories: readonly Approval2TrainingCategory[];
  purposeCodes: readonly Approval2Purpose[];
  awsRegion: typeof APPROVAL2_AWS_REGION;
  retentionPolicy: typeof APPROVAL2_RETENTION_POLICY;
  modelRightsDisclosed: true;
  noticeHash: string;
}

const SCREEN_B_EN_SECTIONS = {
  screenTitle: "Optional Expanded AI Model Learning Consent — Approval 2",
  expandedNotice:
    "You may separately allow OSRA to improve its own AI and machine-learning models. This is optional and is different from your required Approval 1 and any Chat Check permission. OSRA will not create a training copy unless you affirmatively consent here and every legal and technical release gate is satisfied.",
  trainingContent:
    "If enabled for your account and region, Training Content may include selected visible chat text, concerning Alert Excerpts, displayed chat-partner identifiers needed for context, safety labels and corrections, and support or appeal submissions that you separately submit for improvement. It may contain your child’s and another participant’s words and sensitive or contextual information. Content collected only for an unrelated purpose is not automatically included.",
  purposes:
    "OSRA may use Training Content to train, fine-tune, evaluate, test and benchmark its own models, classifiers and safety rules; improve detection, accuracy and language/dialect coverage; reduce false positives and false negatives; protect security; and develop improved OSRA safety features.",
  processingAndProviders:
    "Training occurs only in OSRA-controlled AWS infrastructure. No Training Content is sent to a third-party AI model, external AI API, external labeling provider or another provider for independent use. AWS supplies third-party infrastructure and must not use the content for its own purposes. OSRA does not sell family data or use it for third-party advertising.",
  deIdentification:
    "Before training, OSRA automatically removes, replaces, tokenizes or generalizes identifiers and tests for residual identifying information. Data that passes the approved anonymization validation may be treated as anonymized where law permits; data that does not pass remains pseudonymized personal data, isolated and encrypted. Changing names alone is not anonymization.",
  retentionAndModels:
    "Raw training intake is targeted for deletion within 24 hours after preprocessing and quality checks; pseudonymized training datasets within 30 days after the approved training or evaluation run; encrypted backups expire after 14 days. OSRA may retain resulting model parameters, checkpoints, rules and improvements subject to law and privacy testing. Source deletion may not remove every learned statistical influence; OSRA must test and apply quarantine, unlearning, retraining, output controls or deletion where required.",
  otherPeopleAndLimitations:
    "Your consent does not automatically supply another participant’s consent or eliminate non-waivable rights. Where additional authorization or regional approval is required, the affected content remains excluded. Models can make mistakes and must not be used to reconstruct a person’s messages.",
  checkboxWording:
    "I separately consent to OSRA using the Training Content described in this notice to train, fine-tune, evaluate, test and benchmark OSRA’s own AI and machine-learning models in OSRA-controlled AWS. I understand that this optional Approval 2 is different from Approval 1 and Chat Check, is not required for unrelated core services, and may be withdrawn at any time. Withdrawal stops new training intake; existing data and models are handled under the retention, deletion and privacy-rights schedule.",
  consentButton: "I consent to optional AI model learning",
  declineButton: "Decline AI model learning",
  withdrawalRoute:
    "You can change this choice later in Settings → Privacy → AI Model Learning or by contacting support@osratech.com. Changing this choice does not cancel Approval 1, Chat Check or another feature unless you separately choose to do so.",
} as const;

/** Canonical concatenation of every verbatim Screen B block, hashed with SHA-256. */
export function canonicalApproval2NoticeText(sections: typeof SCREEN_B_EN_SECTIONS = SCREEN_B_EN_SECTIONS): string {
  return [
    sections.screenTitle,
    sections.expandedNotice,
    sections.trainingContent,
    sections.purposes,
    sections.processingAndProviders,
    sections.deIdentification,
    sections.retentionAndModels,
    sections.otherPeopleAndLimitations,
    sections.checkboxWording,
    sections.consentButton,
    sections.declineButton,
    sections.withdrawalRoute,
  ].join("\n\n");
}

export function approval2NoticeHash(text: string): string {
  return createHash("sha256").update(text, "utf8").digest("hex");
}

export const APPROVAL2_EN_NOTICE_HASH = approval2NoticeHash(canonicalApproval2NoticeText());

/**
 * Resolve Screen B copy for a requested locale.
 *
 * Until the Arabic Language Bureau supplies an approved Arabic Screen B translation, every
 * request receives `locale: "en"` with its exact SHA-256 hash so no unapproved legal copy
 * is ever served or recorded.
 */
export function approval2CopyFor(_requestedLocale?: string): Approval2ScreenBCopy {
  return {
    noticeVersion: APPROVAL2_NOTICE_VERSION,
    eventType: APPROVAL2_EVENT_TYPE,
    locale: "en",
    defaultChecked: false,
    ...SCREEN_B_EN_SECTIONS,
    trainingCategories: APPROVAL2_TRAINING_CATEGORIES,
    purposeCodes: APPROVAL2_PURPOSES,
    awsRegion: APPROVAL2_AWS_REGION,
    retentionPolicy: APPROVAL2_RETENTION_POLICY,
    modelRightsDisclosed: true,
    noticeHash: APPROVAL2_EN_NOTICE_HASH,
  };
}
