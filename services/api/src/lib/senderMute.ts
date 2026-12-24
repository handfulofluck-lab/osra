import { createHmac } from "node:crypto";
import { getContactKeySalt, socialContactKey } from "./socialAlertWindow.js";
import type { Prisma, PrismaClient } from "@prisma/client";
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

/**
 * Scoped undo for DELETE /events/:id/feedback (#1575): removes only the exact mute row that the
 * withdrawn "Not concerning" vote could have created — the business sender mute (`kind: "business"`,
 * `templateHash: ""`) or the single personal template mute (`kind: "person"`, `templateHash`).
 * Explicit "Concerning" votes continue to use `undoVoteMutes` to clear all mutes for the sender.
 */
export async function undoVoteMuteKey(
  input: { childId: string; senderKey: string; app: string; kind: SenderKind; templateHash: string },
  client: Pick<PrismaClient, "socialSenderMute"> = prisma,
): Promise<number> {
  const isBusiness = input.kind === "business";
  if (!isBusiness && input.templateHash.length === 0) return 0;
  const result = await client.socialSenderMute.deleteMany({
    where: {
      childId: input.childId,
      senderKey: input.senderKey,
      app: input.app,
      kind: input.kind,
      templateHash: isBusiness ? "" : input.templateHash,
    },
  });
  return result?.count ?? 0;
}

export type WithdrawFeedbackEvent = {
  id: string;
  childId?: string | null;
  app?: string | null;
  contact?: string | null;
  contactUncertain?: boolean | null;
  senderIsService?: boolean | null;
  templateHash?: string | null;
  concernTypes?: readonly string[] | null;
  severity?: string | null;
};

/**
 * Withdraws one parent's vote and, inside the SAME transaction, removes the exact mute key that the
 * withdrawn "Not concerning" vote could have created whenever no other valid standing "Not concerning"
 * vote still supports that exact key (#1575).
 *
 * Concurrency: acquires a transaction-scoped PostgreSQL advisory lock on `(childId, senderKey, app)`
 * after any per-parent lock, so two parents withdrawing simultaneously cannot each observe the other's
 * uncommitted vote and leave a mute standing.
 *
 * Fail-open toward removing the mute: only an affirmatively verified supporting vote (same child,
 * senderKey, app, kind, templateHash, verdict === "not_concerning", mayMute === true, and strictly
 * within PERSON_TEMPLATE_MUTE_DAYS for private senders) keeps a mute standing.
 */
export async function withdrawFeedbackVote(
  input: {
    event: WithdrawFeedbackEvent;
    parentId: string;
    now?: Date;
    env?: NodeJS.ProcessEnv;
  },
  client: PrismaClient = prisma,
  hooks?: {
    lockParent?: (parentId: string, tx: Prisma.TransactionClient) => Promise<boolean>;
    deleteTraining?: (eventId: string, parentId: string, tx: Prisma.TransactionClient) => Promise<unknown>;
  },
): Promise<{ deletedNotConcerning: boolean; muteRemoved: number }> {
  const { event, parentId } = input;
  const env = input.env ?? process.env;
  const now = input.now ?? new Date();
  const childId = event.childId ?? "";
  const appName = event.app ?? "";
  const contact = typeof event.contact === "string" ? event.contact : "";

  const canTargetMute =
    childId.length > 0 &&
    contact.trim().length > 0 &&
    typeof event.severity === "string" &&
    mayMute(event.severity, event.concernTypes ?? []);
  const kind = canTargetMute ? muteKindForVote(appName, contact, event.senderIsService) : null;
  const targetTemplateHash = kind === "business" ? "" : (event.templateHash ?? "");
  const hasMuteKey = kind === "business" || (kind === "person" && targetTemplateHash.length > 0);
  const senderKey = hasMuteKey ? socialContactKey(childId, contact, env, event.contactUncertain === true) : null;

  return client.$transaction(async (tx) => {
    if (hooks?.lockParent && !(await hooks.lockParent(parentId, tx))) {
      throw new Error("parent_not_found");
    }
    if (hasMuteKey && senderKey && kind && typeof tx.$executeRaw === "function") {
      // Serialize concurrent withdrawals targeting the exact same mute key (strict order: parent lock first,
      // then this shared exact-mute advisory lock, before reading or deleting any votes).
      const exactMuteKey = `mute:${childId}:${appName}:${kind}:${targetTemplateHash}`;
      await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${exactMuteKey}), hashtext(${senderKey}))`;
    }

    const ownExisting = typeof tx.socialEventFeedback.findUnique === "function"
      ? await tx.socialEventFeedback.findUnique({
          where: { socialEventId_parentId: { socialEventId: event.id, parentId } },
          select: { verdict: true },
        })
      : null;
    const deletedNotConcerning = ownExisting?.verdict === "not_concerning";
    await tx.socialEventFeedback.deleteMany({ where: { socialEventId: event.id, parentId } });
    if (hooks?.deleteTraining) {
      await hooks.deleteTraining(event.id, parentId, tx);
    }

    if (!deletedNotConcerning || !hasMuteKey || !senderKey || !kind) {
      return { deletedNotConcerning, muteRemoved: 0 };
    }

    const isSms = appName.trim().toLowerCase() === "sms";
    const requiredSmsFlag = kind === "business";
    const personCutoff = new Date(now.getTime() - PERSON_TEMPLATE_MUTE_DAYS * 24 * 60 * 60_000);
    // #1575 (Claude 8022910876, Ahmed 8022446715): on a withdrawal, an SMS event without explicit
    // senderIsService (null) never counts as affirmative support — not even another parent's vote on
    // this same legacy SMS event. Non-SMS chat events keep their existing same-event check.
    const sameEventCanSupport = !isSms || event.senderIsService === requiredSmsFlag;
    const remainingOnThisEvent =
      sameEventCanSupport && typeof tx.socialEventFeedback.count === "function"
        ? await tx.socialEventFeedback.count({
            where: {
              socialEventId: event.id,
              verdict: "not_concerning",
              ...(kind === "person" ? { lastChangedAt: { gt: personCutoff } } : {}),
            },
          })
        : 0;
    if (remainingOnThisEvent > 0) {
      return { deletedNotConcerning, muteRemoved: 0 };
    }

    let stillSupported = false;
    if (typeof tx.socialEventFeedback.findMany === "function") {
      const otherStandingVotes = (await tx.socialEventFeedback.findMany({
        where: {
          verdict: "not_concerning",
          socialEventId: { not: event.id },
          ...(kind === "person" ? { lastChangedAt: { gt: personCutoff } } : {}),
          socialEvent: {
            childId,
            app: appName,
            ...(isSms ? { senderIsService: requiredSmsFlag } : {}),
            ...(kind === "person" ? { templateHash: targetTemplateHash } : {}),
          },
        },
        select: {
          verdict: true,
          lastChangedAt: true,
          socialEvent: {
            select: {
              app: true,
              contact: true,
              contactUncertain: true,
              senderIsService: true,
              severity: true,
              concernTypes: true,
              templateHash: true,
            },
          },
        },
      })) ?? [];
      if (Array.isArray(otherStandingVotes)) {
        stillSupported = otherStandingVotes.some((row) => {
          if (row.verdict !== undefined && row.verdict !== "not_concerning") return false;
          if (kind === "person") {
            const votedAt = row.lastChangedAt instanceof Date ? row.lastChangedAt : null;
            if (!votedAt || votedAt <= personCutoff) return false;
          }
          const other = row.socialEvent;
          if (!other || typeof other.contact !== "string" || other.contact.trim().length === 0) return false;
          if (typeof other.severity !== "string" || !Array.isArray(other.concernTypes)) return false;
          if (!mayMute(other.severity, other.concernTypes)) return false;
          if (socialContactKey(childId, other.contact, env, other.contactUncertain === true) !== senderKey) {
            return false;
          }
          if (isSms) {
            if (other.senderIsService !== requiredSmsFlag) return false;
          } else if (muteKindForVote(other.app ?? "", other.contact, other.senderIsService) !== kind) {
            return false;
          }
          if (kind === "person") {
            return typeof other.templateHash === "string" && other.templateHash.length > 0 && other.templateHash === targetTemplateHash;
          }
          return true;
        });
      }
    }

    if (stillSupported) {
      return { deletedNotConcerning, muteRemoved: 0 };
    }
    const muteRemoved = await undoVoteMuteKey(
      { childId, senderKey, app: appName, kind, templateHash: targetTemplateHash },
      tx,
    );
    return { deletedNotConcerning, muteRemoved };
  });
}
