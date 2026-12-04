import { Prisma } from "@prisma/client";
import { prisma } from "../db.js";
import {
  aiImprovementVisible,
  approval1DocumentVersionSummary,
  approval1ExactWording,
  consentCopyFor,
  type Approval1Documents,
  type ConsentCopy,
} from "./consentCopy.js";

/**
 * ADR-0043 D2 / #846 part A step 2: the adult's consent, recorded at sign-up.
 *
 * One rule for the whole module: **the server decides what the copy was, the client only says which version
 * it showed**. The hash and the document version are read from the copy table `GET /v1/consent-copy` serves
 * (#875), never from the request, so a client cannot mint a proof of text nobody was shown.
 */
export const TERMS_PURPOSE = "terms_privacy";
/** ADR-0043 box 2: the AI-training opt-in. Offered only while `CONSENT_AI_IMPROVEMENT_VISIBLE=true` (#1305 F1). */
export const AI_IMPROVEMENT_PURPOSE = "ai_improvement";
export const SIGNUP_SURFACE = "app_signup";
/** Surface for an existing parent accepting a revised Approval 1 version (#1371). */
export const REACCEPT_SURFACE = "app_reaccept";
/** Independent lifecycle event type for Approval 1 — never implies or creates Approval 2 (#1371). */
export const APPROVAL_1_EVENT_TYPE = "approval_1";
/** Honest authentication provenance at sign-up before email verification completes (#1371). */
export const AUTH_EVENT_REGISTRATION_UNVERIFIED = "registration_unverified_email";
/** Honest authentication provenance on an authenticated parent session (re-accept / settings). */
export const AUTH_EVENT_AUTHENTICATED_SESSION = "authenticated_session";

export interface SignupConsents {
  termsPrivacy: boolean;
  textVersion: string;
  locale: string;
  /**
   * ADR-0043 box 2. While its switch is off it is parked (counsel's amendment A2/A8) and `true` is refused,
   * because no build offers the text. While it is on, `true` records a second row; `false` or absent never does.
   */
  aiImprovement?: boolean;
  marketingEmail?: boolean;
}

export type ConsentRefusal =
  | "terms_not_accepted"
  | "consent_text_outdated"
  | "consent_purpose_not_offered";

export interface ConsentEventFields {
  textVersion: string;
  textHash: string;
  locale: string;
  documentVersion: string | null;
  eventType: string | null;
  documentHashes: Approval1Documents | null;
  exactWording: string;
  authorityConfirmed: boolean | null;
}

export interface ConsentRecordContext {
  authEvent?: string | null;
  region?: string | null;
}

/**
 * Resolve what a sign-up claims to have accepted against the copy the server serves *now*.
 *
 * - `termsPrivacy` not exactly `true` → `terms_not_accepted`: the box is the account's legal basis.
 * - a `textVersion` that is not the one served → `consent_text_outdated`: the app refetches the copy and
 *   asks again. A retired version fails here too, which is the point of versioning the text.
 * - a parked purpose sent as `true` → `consent_purpose_not_offered`: nobody was shown that wording. Marketing
 *   is always parked; `ai_improvement` is parked unless `CONSENT_AI_IMPROVEMENT_VISIBLE=true`.
 * - `aiImprovement: true` with the switch on → a second set of fields, for the box-2 row, from box 2's own
 *   entry in the same served copy (its own hash, and the locale its text was actually served in).
 */
export function consentEventFor(
  input: SignupConsents,
  env: NodeJS.ProcessEnv = process.env,
):
  | { ok: true; fields: ConsentEventFields; aiImprovement: ConsentEventFields | null }
  | { ok: false; reason: ConsentRefusal } {
  if (input.termsPrivacy !== true) return { ok: false, reason: "terms_not_accepted" };
  const aiOffered = aiImprovementVisible(env);
  if ((input.aiImprovement === true && !aiOffered) || input.marketingEmail === true) {
    return { ok: false, reason: "consent_purpose_not_offered" };
  }
  const copy = consentCopyFor(input.locale, env);
  if (input.textVersion !== copy.textVersion) {
    return { ok: false, reason: "consent_text_outdated" };
  }
  const fields = fieldsFor(copy, TERMS_PURPOSE);
  if (!fields) return { ok: false, reason: "consent_text_outdated" };
  let aiImprovement: ConsentEventFields | null = null;
  if (input.aiImprovement === true) {
    aiImprovement = fieldsFor(copy, AI_IMPROVEMENT_PURPOSE);
    if (!aiImprovement) return { ok: false, reason: "consent_purpose_not_offered" };
  }
  return { ok: true, fields, aiImprovement };
}

/**
 * The proof fields for one purpose of a served copy, or null when that copy does not carry the purpose.
 * Everything comes from the copy the server serves, never from the request.
 */
function fieldsFor(copy: ConsentCopy, key: typeof TERMS_PURPOSE | typeof AI_IMPROVEMENT_PURPOSE): ConsentEventFields | null {
  const purpose = copy.purposes.find((entry) => entry.key === key);
  if (!purpose) return null;
  if (key === TERMS_PURPOSE && copy.approval1) {
    const a1 = copy.approval1;
    return {
      textVersion: a1.textVersion,
      textHash: a1.textHash,
      locale: a1.locale,
      documentVersion: copy.documentVersion ?? approval1DocumentVersionSummary(a1.documents),
      eventType: APPROVAL_1_EVENT_TYPE,
      documentHashes: a1.documents,
      exactWording: approval1ExactWording(a1),
      authorityConfirmed: true,
    };
  }
  return {
    textVersion: copy.textVersion,
    // The hash of the text this locale was served, not of anything the request carried.
    textHash: purpose.textHash,
    // Box 2 can be served in English to an Arabic request while its translation is missing; the row then
    // says `en`, so its locale and its hash describe the same text (Ahmed's N1 on #878).
    locale: "locale" in purpose ? purpose.locale : copy.locale,
    // The ADR allows null until the published page versions are frozen; the copy table carries it the
    // moment it exists, and this line needs no change then.
    documentVersion: copy.documentVersion ?? null,
    eventType: key === TERMS_PURPOSE ? APPROVAL_1_EVENT_TYPE : null,
    documentHashes: null,
    exactWording: purpose.text,
    authorityConfirmed: key === TERMS_PURPOSE ? true : null,
  };
}

/**
 * Write the sign-up row(s). Takes a transaction client so the account and its acceptance rows commit together:
 * an account that exists without its row is exactly the state ADR-0043 forbids. Box 2's row, when the parent
 * ticked it, goes through the same client, so a failed insert of either rolls the account back.
 */
export async function recordSignupConsent(
  tx: Prisma.TransactionClient,
  parentId: string,
  fields: ConsentEventFields,
  clientVersion: string | null,
  aiImprovement: ConsentEventFields | null = null,
  context: ConsentRecordContext = {},
): Promise<void> {
  const rows: Array<[string, ConsentEventFields]> = [[TERMS_PURPOSE, fields]];
  if (aiImprovement) rows.push([AI_IMPROVEMENT_PURPOSE, aiImprovement]);
  const authEvent = context.authEvent ?? AUTH_EVENT_REGISTRATION_UNVERIFIED;
  const region = context.region ?? null;
  for (const [purpose, row] of rows) {
    await tx.parentConsentEvent.create({
      data: {
        parentId,
        purpose,
        action: "granted",
        textVersion: row.textVersion,
        documentVersion: row.documentVersion,
        locale: row.locale,
        textHash: row.textHash,
        surface: SIGNUP_SURFACE,
        clientVersion,
        eventType: row.eventType,
        documentHashes: row.documentHashes ? (row.documentHashes as unknown as Prisma.InputJsonValue) : Prisma.JsonNull,
        exactWording: row.exactWording,
        authEvent,
        authorityConfirmed: row.authorityConfirmed,
        region,
      },
    });
  }
}

export interface CurrentConsent {
  granted: boolean;
  at: Date;
  textVersion: string;
}

/**
 * D2's **only** reader: what this parent currently holds, per purpose.
 *
 * Newest row wins, because a later act supersedes an earlier one; nothing else in the codebase may read the
 * table directly, so a second interpretation of "held" cannot drift.
 */
export async function currentConsents(parentId: string): Promise<Record<string, CurrentConsent>> {
  const rows = await prisma.parentConsentEvent.findMany({
    where: { parentId },
    orderBy: { createdAt: "desc" },
    select: { purpose: true, action: true, textVersion: true, createdAt: true },
  });
  const out: Record<string, CurrentConsent> = {};
  for (const row of rows) {
    if (out[row.purpose]) continue;
    out[row.purpose] = { granted: row.action === "granted", at: row.createdAt, textVersion: row.textVersion };
  }
  return out;
}

/** What a write asks for: one purpose, granted or withdrawn, at a version the parent was shown. */
export interface ConsentWrite {
  purpose: string;
  granted: boolean;
  textVersion: string;
  locale: string;
}

export type ConsentWriteRefusal =
  | "unknown_purpose"
  | "consent_text_outdated"
  | "terms_withdrawal_is_account_deletion"
  | "consent_purpose_not_offered";

/**
 * The purposes this build can record: box 1 always, box 2 while `CONSENT_AI_IMPROVEMENT_VISIBLE=true`.
 * A parked purpose stays known so a write is refused by name rather than as an unknown purpose.
 */
export function offeredPurposes(env: NodeJS.ProcessEnv = process.env): string[] {
  return aiImprovementVisible(env) ? [TERMS_PURPOSE, AI_IMPROVEMENT_PURPOSE] : [TERMS_PURPOSE];
}
const KNOWN_PURPOSES = [TERMS_PURPOSE, AI_IMPROVEMENT_PURPOSE, "marketing_email"] as const;

/**
 * ADR-0043 D3/D5/D8: whether a write may be recorded, and with what proof.
 *
 * - an unknown purpose is a caller bug, not a choice;
 * - `terms_privacy` is required to hold an account, so withdrawing it is account deletion (ADR-0043 D3),
 *   not a write this route can make;
 * - a parked purpose is refused for a new grant while its switch is off. `marketing_email` has no switch;
 *   `ai_improvement` grants need its switch, but an existing AI grant must remain withdrawable after the
 *   switch turns off so #1314's purge still runs.
 */
export function consentWriteFor(
  input: ConsentWrite,
  env: NodeJS.ProcessEnv = process.env,
): { ok: true; fields: ConsentEventFields; action: "granted" | "withdrawn" } | { ok: false; reason: ConsentWriteRefusal } {
  if (!(KNOWN_PURPOSES as readonly string[]).includes(input.purpose)) return { ok: false, reason: "unknown_purpose" };
  const aiWithdrawal = input.purpose === AI_IMPROVEMENT_PURPOSE && !input.granted;
  if (!aiWithdrawal && !offeredPurposes(env).includes(input.purpose)) return { ok: false, reason: "consent_purpose_not_offered" };
  if (input.purpose === TERMS_PURPOSE && !input.granted) {
    return { ok: false, reason: "terms_withdrawal_is_account_deletion" };
  }
  const copy = consentCopyFor(input.locale, aiWithdrawal ? { ...env, CONSENT_AI_IMPROVEMENT_VISIBLE: "true" } : env);
  if (input.textVersion !== copy.textVersion) {
    return { ok: false, reason: "consent_text_outdated" };
  }
  const fields = fieldsFor(copy, input.purpose as typeof TERMS_PURPOSE | typeof AI_IMPROVEMENT_PURPOSE);
  if (!fields) return { ok: false, reason: "consent_text_outdated" };
  return { ok: true, action: input.granted ? "granted" : "withdrawn", fields };
}

/** One row of the parent's own consent history (a data-subject answer, ADR-0043 D3). */
export async function consentHistory(parentId: string) {
  const rows = await prisma.parentConsentEvent.findMany({
    where: { parentId },
    orderBy: { createdAt: "desc" },
    select: { purpose: true, action: true, textVersion: true, locale: true, surface: true, createdAt: true },
  });
  return rows.map((row) => ({
    purpose: row.purpose,
    action: row.action,
    textVersion: row.textVersion,
    locale: row.locale,
    surface: row.surface,
    at: row.createdAt,
  }));
}

/**
 * Append one row for a write that comes from the app rather than sign-up.
 *
 * It writes on its own (the module `prisma`), not inside a caller's transaction: an app tick is a single
 * append, and there is no account being created beside it that would have to roll back with it. Sign-up is
 * the case that needs a transaction, and it uses [recordSignupConsent] with the caller's client.
 * Same table and same proof either way; only `surface` differs, so a reader can tell where a tick happened.
 */
export async function recordConsent(
  parentId: string,
  input: ConsentWrite,
  fields: ConsentEventFields,
  action: "granted" | "withdrawn",
  surface: string,
  clientVersion: string | null,
  client: Pick<Prisma.TransactionClient, "parentConsentEvent"> = prisma,
  context: ConsentRecordContext = {},
): Promise<{ recorded: boolean }> {
  // Ahmed's N1 on #886: a loop on one account would otherwise append one identical row per request, up to
  // the global rate limit. A repeat of the newest state for that purpose is not a new consent act — the ADR
  // asks for one row per tick or untick, and repeating a tick is not another tick.
  const newest = await client.parentConsentEvent.findFirst({
    where: { parentId, purpose: input.purpose },
    orderBy: { createdAt: "desc" },
    select: { action: true, textVersion: true, locale: true },
  });
  if (newest && newest.action === action && newest.textVersion === fields.textVersion && newest.locale === fields.locale) {
    return { recorded: false };
  }
  await client.parentConsentEvent.create({
    data: {
      parentId,
      purpose: input.purpose,
      action,
      textVersion: fields.textVersion,
      documentVersion: fields.documentVersion,
      locale: fields.locale,
      textHash: fields.textHash,
      surface,
      clientVersion,
      eventType: fields.eventType,
      documentHashes: fields.documentHashes ? (fields.documentHashes as unknown as Prisma.InputJsonValue) : Prisma.JsonNull,
      exactWording: fields.exactWording,
      authEvent: context.authEvent ?? AUTH_EVENT_AUTHENTICATED_SESSION,
      authorityConfirmed: action === "granted" ? fields.authorityConfirmed : null,
      region: context.region ?? null,
    },
  });
  return { recorded: true };
}
