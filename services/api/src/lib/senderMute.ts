import { createHmac } from "node:crypto";
import { getContactKeySalt } from "./socialAlertWindow.js";
import type { PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";

/**
 * #1531 (Claude's ruling, 5 Dec): "Not concerning" must do what a parent expects without hiding danger.
 *
 * - a business sender (short code or alphanumeric sender id) is muted for that child until the parent
 *   undoes it;
 * - a personal number or chat contact suppresses repeat alerts for the same normalised message
 *   template for seven days, and is never muted as a person;
 * - SOS and anything scored critical for self-harm, grooming or sexual content can never be muted.
 *
 * Privacy: the row keys on the same salted contact key the alert window already uses
 * (`socialContactKey`), so no phone number or contact name is ever stored in clear, and the template
 * is a SHA-256 of a normalised form of the text, not the text.
 */

/** Concern types whose critical severity is never muted (ruling point 3). */
export const NEVER_MUTED_CONCERNS: ReadonlySet<string> = new Set([
  "self_harm",
  "grooming",
  "sexual_content",
]);

/** How long a personal/chat template mute lasts (ruling point 2). */
export const PERSON_TEMPLATE_MUTE_DAYS = 7;

export type SenderKind = "business" | "person";

/**
 * Business senders are what operator SMS arrives from: short codes (all digits, 3–6 long) and
 * alphanumeric sender ids (letters plus a digit, or all capitals, no spaces, at most 11 characters).
 * Everything else with a usable identity is a person or a chat contact — deliberately, because wrongly
 * muting a person forever is the worse error of the two.
 */
export function classifySender(contact: string): SenderKind {
  const value = contact.trim();
  if (value.length === 0) return "person";
  // #1575 (Ahmed 8021279852): email-to-SMS gateway addresses ("@") can belong to a person and must never
  // become a permanent business mute even when short and uppercase (e.g. "A@B.CO").
  if (value.includes("@")) return "person";
  // Short codes are 3–6 digits (operator service numbers); a 7+ digit string with no prefix is a
  // local phone number, which belongs to a person and must never be muted as a sender.
  const digitsOnly = /^[0-9]+$/.test(value);
  if (digitsOnly) return value.length <= 6 ? "business" : "person";
  const noSpace = !/\s/.test(value);
  if (!noSpace || value.length > 11) return "person";
  // A mixed letter+digit id ("DHL123") is a sender. A letters-only id is a sender only when it is written
  // as one — all capitals ("BATELCO"). A mixed-case word ("Mum", "Vodafone") is a contact name: wrongly
  // muting a person forever is the worse error, so the weak signal must not be enough.
  const hasDigit = /[0-9]/.test(value);
  const hasLetter = /[A-Za-z]/.test(value);
  if (!hasLetter) return "person";
  if (hasDigit) return "business";
  return value === value.toUpperCase() ? "business" : "person";
}

/**
 * A stable template for "the same kind of message": lowercase, links and numbers removed and
 * whitespace collapsed, so an operator's balance message with a different amount keeps one identity.
 * Returns "" for an empty message, which mutes nothing.
 */
export function normaliseTemplate(text: string): string {
  const normalised = text
    .toLowerCase()
    .replace(/https?:\/\/\S+/g, " ")
    .replace(/[0-9\u0660-\u0669\u06f0-\u06f9]+/g, " ")
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim()
    .replace(/\s+/g, " ");
  return normalised;
}

/**
 * Keyed hash of the normalised template, scoped to one child; "" when there is no usable text.
 *
 * S1 (Ahmed, 5 Dec): an unsalted SHA-256 of a short message is guessable — anyone holding a backup or a
 * replica could confirm a phrase by hashing candidates, and identical messages would match across
 * children. This is HMAC-SHA256 with the server-held contact-key salt and includes the child id, so the
 * stored value is neither reversible nor linkable across children.
 */
export function templateHash(childId: string, text: string, env: NodeJS.ProcessEnv = process.env): string {
  const normalised = normaliseTemplate(text);
  if (normalised.length === 0) return "";
  return createHmac("sha256", getContactKeySalt(env))
    .update(`${childId}\u0000${normalised}`)
    .digest("hex")
    .slice(0, 32);
}

/**
 * Which mute a vote on this event may create.
 *
 * Codex's restricted-queue finding (osra-security#121, 5 Dec): the feedback route classified the displayed
 * contact alone, so a chat contact whose name looks like a sender id ("BATELCO", "DHL123") would be muted
 * as a business sender — indefinitely, across every template — which the #1531 ruling does not allow. A
 * permanent sender mute is only for the authenticated SMS ingestion source (`app === "sms"`); every chat
 * contact stays on the seven-day template policy.
 *
 * #1575 (24 Dec): when the Full phone explicitly reported whether the raw SMS address is a service
 * (`senderIsService` is boolean), that classification wins over the display name in both directions
 * (e.g. "TelcoOne" with `true` -> business; a private number saved as "MOBILECO" with `false` -> person).
 * When omitted/null (older app, or email-to-SMS with `@`), falls back to `classifySender(contact)`.
 */
export function muteKindForVote(
  app: string,
  contact: string,
  senderIsService?: boolean | null,
): SenderKind {
  if (app.trim().toLowerCase() !== "sms") return "person";
  if (typeof senderIsService === "boolean") return senderIsService ? "business" : "person";
  return classifySender(contact);
}

/** True when a vote may create a mute at all (ruling point 3). */
export function mayMute(severity: string, concernTypes: readonly string[]): boolean {
  if (severity === "critical") return false;
  return !concernTypes.some((type) => NEVER_MUTED_CONCERNS.has(type));
}

export type MuteQuery = {
  childId: string;
  senderKey: string;
  app: string;
  templateHash: string;
};

/**
 * The mute that applies to one incoming message, if any: a business mute matches the sender alone, a
 * personal one matches the sender and the template, and an expired row never matches.
 */
export async function findActiveMute(
  query: MuteQuery,
  now: Date = new Date(),
  client: PrismaClient = prisma,
): Promise<{ id: string; kind: string } | null> {
  const rows = (await client.socialSenderMute.findMany({
    where: {
      childId: query.childId,
      senderKey: query.senderKey,
      app: query.app,
      OR: [
        { kind: "business" },
        ...(query.templateHash ? [{ kind: "person", templateHash: query.templateHash }] : []),
      ],
    },
  })) ?? [];
  const live = rows.find((row) => row.expiresAt === null || row.expiresAt > now);
  return live ? { id: live.id, kind: live.kind } : null;
}

export type MuteForVoteInput = {
  familyId: string;
  childId: string;
  senderKey: string;
  kind: SenderKind;
  app: string;
  templateHash: string;
  now?: Date;
};

/**
 * Records the mute a "Not concerning" vote implies. A business sender is muted until undone; a person
 * or chat contact only for this template, for seven days. Re-voting refreshes rather than duplicates.
 *
 * Returns null when the ruling forbids the mute (nothing to write).
 */
export async function applyVoteMute(
  input: MuteForVoteInput,
  client: PrismaClient = prisma,
): Promise<{ id: string } | null> {
  const now = input.now ?? new Date();
  const isBusiness = input.kind === "business";
  // A personal mute is template-scoped: with no usable template there is nothing to suppress.
  if (!isBusiness && input.templateHash.length === 0) return null;
  const expiresAt = isBusiness ? null : new Date(now.getTime() + PERSON_TEMPLATE_MUTE_DAYS * 24 * 60 * 60_000);
  const row = await client.socialSenderMute.upsert({
    where: {
      childId_senderKey_app_templateHash: {
        childId: input.childId,
        senderKey: input.senderKey,
        app: input.app,
        templateHash: isBusiness ? "" : input.templateHash,
      },
    },
    create: {
      familyId: input.familyId,
      childId: input.childId,
      senderKey: input.senderKey,
      kind: input.kind,
      app: input.app,
      templateHash: isBusiness ? "" : input.templateHash,
      expiresAt,
    },
    update: { kind: input.kind, expiresAt },
  });
  return row?.id ? { id: row.id } : null;
}

/**
 * Undo: a later "Concerning" vote removes what the earlier one muted for this sender — the business
 * mute and any template mute of theirs, so the next message from them alerts again.
 */
export async function undoVoteMutes(
  input: { childId: string; senderKey: string; app: string },
  client: PrismaClient = prisma,
): Promise<number> {
  const result = await client.socialSenderMute.deleteMany({
    where: { childId: input.childId, senderKey: input.senderKey, app: input.app },
  });
  return result?.count ?? 0;
}
