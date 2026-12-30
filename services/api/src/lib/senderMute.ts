import { createHmac } from "node:crypto";
import { getContactKeySalt, socialContactKey } from "./socialAlertWindow.js";
import { writeSocialEventFeedback } from "./socialFeedback.js";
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
  client: Pick<PrismaClient, "socialSenderMute"> = prisma,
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
  client: Pick<PrismaClient, "socialSenderMute"> = prisma,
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

export type SaveFeedbackEvent = WithdrawFeedbackEvent & {
  modelVersion?: string | null;
  topCategory?: string | null;
};

type ResolvedMuteTarget = {
  childId: string;
  appName: string;
  contact: string;
  canTargetMute: boolean;
  kind: SenderKind | null;
  targetTemplateHash: string;
  hasMuteKey: boolean;
  senderKey: string | null;
};

function resolveMuteTarget(event: WithdrawFeedbackEvent, env: NodeJS.ProcessEnv): ResolvedMuteTarget {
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
  return { childId, appName, contact, canTargetMute, kind, targetTemplateHash, hasMuteKey, senderKey };
}

/**
 * Shared transaction-scoped advisory lock for the exact mute key so saving and withdrawing
 * votes serialize in the same lock order (per-parent lock first, exact mute key second).
 */
async function lockExactMuteKey(
  tx: Prisma.TransactionClient,
  target: ResolvedMuteTarget,
): Promise<void> {
  if (!target.hasMuteKey || !target.senderKey || !target.kind || typeof tx.$executeRaw !== "function") {
    return;
  }
  const exactMuteKey = `mute:${target.childId}:${target.appName}:${target.kind}:${target.targetTemplateHash}`;
  await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${exactMuteKey}), hashtext(${target.senderKey}))`;
}

/**
 * Atomically saves a parent's feedback verdict and applies or undoes the matching mute inside ONE
 * transaction under the same lock order as `withdrawFeedbackVote` (per-parent lock first, then
 * exact-mute advisory lock), so concurrent save + withdraw cannot leave a mute without a vote.
 */
export async function saveFeedbackVote(
  input: {
    event: SaveFeedbackEvent;
    parentId: string;
    familyId?: string | null;
    verdict: "concerning" | "not_concerning";
    now?: Date;
    env?: NodeJS.ProcessEnv;
  },
  client: PrismaClient = prisma,
  hooks?: {
    lockParent?: (parentId: string, tx: Prisma.TransactionClient) => Promise<boolean>;
  },
): Promise<{
  feedbackRow: {
    verdict: string;
    parent: { displayName: string | null } | null;
    firstVotedAt: Date | string;
    lastChangedAt: Date | string;
    changeCount: number;
  };
  verdictUnchanged: boolean;
  mute: { kind: "sender_muted" | "template_suppressed" | "no_mute" } | null;
}> {
  const { event, parentId, familyId, verdict } = input;
  const env = input.env ?? process.env;
  const now = input.now ?? new Date();
  const target = resolveMuteTarget(event, env);
  const where = { socialEventId_parentId: { socialEventId: event.id, parentId } };

  return client.$transaction(async (tx) => {
    if (hooks?.lockParent && !(await hooks.lockParent(parentId, tx))) {
      throw new Error("parent_not_found");
    }
    await lockExactMuteKey(tx, target);

    const existing = await tx.socialEventFeedback.findUnique({
      where,
      include: { parent: { select: { displayName: true } } },
    });
    const verdictUnchanged = existing?.verdict === verdict;
    let feedbackRow = existing;
    if (!verdictUnchanged) {
      await writeSocialEventFeedback(
        {
          socialEventId: event.id,
          parentId,
          verdict,
          modelVersion: event.modelVersion ?? null,
          topCategory: event.topCategory ?? null,
        },
        tx,
        now,
      );
      feedbackRow = await tx.socialEventFeedback.findUniqueOrThrow({
        where,
        include: { parent: { select: { displayName: true } } },
      });
    }
    if (!feedbackRow) throw new Error("feedback_write_failed");

    let mute: { kind: "sender_muted" | "template_suppressed" | "no_mute" } | null =
      verdict === "not_concerning" ? { kind: "no_mute" } : null;
    if (target.childId && familyId && target.contact) {
      if (verdict === "not_concerning") {
        if (target.hasMuteKey && target.senderKey && target.kind) {
          const applied = await applyVoteMute(
            {
              familyId,
              childId: target.childId,
              senderKey: target.senderKey,
              kind: target.kind,
              app: target.appName,
              templateHash: target.targetTemplateHash,
              now,
            },
            tx,
          );
          if (applied) mute = { kind: target.kind === "business" ? "sender_muted" : "template_suppressed" };
        }
      } else {
        const undoSenderKey =
          target.senderKey ??
          socialContactKey(target.childId, target.contact, env, event.contactUncertain === true);
        await undoVoteMutes({ childId: target.childId, senderKey: undoSenderKey, app: target.appName }, tx);
      }
    }

    return { feedbackRow, verdictUnchanged, mute };
  });
}

/**
 * Withdraws one parent's vote and, inside the SAME transaction, reconciles the exact mute key that
 * the withdrawn "Not concerning" vote could have created (#1575):
 *
 * - For business mutes: keeps the permanent mute only if another affirmatively verified standing
 *   "Not concerning" vote still supports it, else removes the exact business mute row.
 * - For personal template mutes: finds the newest eligible remaining private vote across BOTH this
 *   event and all other eligible events, and caps the existing personal row's `expiresAt` to the
 *   earlier of its current expiry and `latestRemainingVoteAt + PERSON_TEMPLATE_MUTE_DAYS` (never
 *   extending expiry and never resurrecting a deleted row). Removes the row if no eligible vote
 *   strictly within `PERSON_TEMPLATE_MUTE_DAYS` remains.
 *
 * Concurrency: acquires a transaction-scoped PostgreSQL advisory lock on the exact mute key after
 * any per-parent lock (same lock order as `saveFeedbackVote`), so concurrent saves and withdrawals
 * cannot leave a mute standing without an eligible supporting vote.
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
  const target = resolveMuteTarget(event, env);
  const { childId, appName, kind, targetTemplateHash, hasMuteKey, senderKey } = target;

  return client.$transaction(async (tx) => {
    if (hooks?.lockParent && !(await hooks.lockParent(parentId, tx))) {
      throw new Error("parent_not_found");
    }
    await lockExactMuteKey(tx, target);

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

    if (kind === "business") {
      const remainingOnThisEvent =
        sameEventCanSupport && typeof tx.socialEventFeedback.count === "function"
          ? await tx.socialEventFeedback.count({
              where: {
                socialEventId: event.id,
                verdict: "not_concerning",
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
            socialEvent: {
              childId,
              app: appName,
              ...(isSms ? { senderIsService: true } : {}),
            },
          },
          select: {
            verdict: true,
            socialEvent: {
              select: {
                app: true,
                contact: true,
                contactUncertain: true,
                senderIsService: true,
                severity: true,
                concernTypes: true,
              },
            },
          },
        })) ?? [];
        if (Array.isArray(otherStandingVotes)) {
          stillSupported = otherStandingVotes.some((row) => {
            if (row.verdict !== undefined && row.verdict !== "not_concerning") return false;
            const other = row.socialEvent;
            if (!other || typeof other.contact !== "string" || other.contact.trim().length === 0) return false;
            if (typeof other.severity !== "string" || !Array.isArray(other.concernTypes)) return false;
            if (!mayMute(other.severity, other.concernTypes)) return false;
            if (socialContactKey(childId, other.contact, env, other.contactUncertain === true) !== senderKey) {
              return false;
            }
            if (isSms) {
              return other.senderIsService === true;
            }
            return muteKindForVote(other.app ?? "", other.contact, other.senderIsService) === "business";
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
    }

    // kind === "person": compute the newest eligible remaining private vote across BOTH this event
    // and all other eligible events, then cap the existing personal row to at most
    // latestRemainingVoteAt + PERSON_TEMPLATE_MUTE_DAYS (never extending or resurrecting).
    let latestRemainingVoteAt: Date | null = null;
    const considerVoteAt = (votedAt: unknown) => {
      if (!(votedAt instanceof Date) || !Number.isFinite(votedAt.getTime())) return;
      if (votedAt <= personCutoff) return;
      if (latestRemainingVoteAt === null || votedAt > latestRemainingVoteAt) {
        latestRemainingVoteAt = votedAt;
      }
    };

    if (sameEventCanSupport) {
      if (typeof tx.socialEventFeedback.findFirst === "function") {
        const newestOnThisEvent = await tx.socialEventFeedback.findFirst({
          where: {
            socialEventId: event.id,
            verdict: "not_concerning",
            lastChangedAt: { gt: personCutoff },
          },
          orderBy: { lastChangedAt: "desc" },
          select: { verdict: true, lastChangedAt: true },
        });
        if (
          newestOnThisEvent &&
          (newestOnThisEvent.verdict === undefined || newestOnThisEvent.verdict === "not_concerning")
        ) {
          considerVoteAt(newestOnThisEvent.lastChangedAt);
        }
      } else if (typeof tx.socialEventFeedback.findMany === "function") {
        const sameEventVotes = (await tx.socialEventFeedback.findMany({
          where: {
            socialEventId: event.id,
            verdict: "not_concerning",
            lastChangedAt: { gt: personCutoff },
          },
          select: { verdict: true, lastChangedAt: true },
        })) ?? [];
        if (Array.isArray(sameEventVotes)) {
          for (const row of sameEventVotes) {
            if (row.verdict !== undefined && row.verdict !== "not_concerning") continue;
            considerVoteAt(row.lastChangedAt);
          }
        }
      }
    }

    if (typeof tx.socialEventFeedback.findMany === "function") {
      const otherStandingVotes = (await tx.socialEventFeedback.findMany({
        where: {
          verdict: "not_concerning",
          socialEventId: { not: event.id },
          lastChangedAt: { gt: personCutoff },
          socialEvent: {
            childId,
            app: appName,
            ...(isSms ? { senderIsService: false } : {}),
            templateHash: targetTemplateHash,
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
        for (const row of otherStandingVotes) {
          if (row.verdict !== undefined && row.verdict !== "not_concerning") continue;
          const votedAt = row.lastChangedAt instanceof Date ? row.lastChangedAt : null;
          if (!votedAt || votedAt <= personCutoff) continue;
          const other = row.socialEvent;
          if (!other || typeof other.contact !== "string" || other.contact.trim().length === 0) continue;
          if (typeof other.severity !== "string" || !Array.isArray(other.concernTypes)) continue;
          if (!mayMute(other.severity, other.concernTypes)) continue;
          if (socialContactKey(childId, other.contact, env, other.contactUncertain === true) !== senderKey) {
            continue;
          }
          if (isSms) {
            if (other.senderIsService !== false) continue;
          } else if (muteKindForVote(other.app ?? "", other.contact, other.senderIsService) !== "person") {
            continue;
          }
          if (
            typeof other.templateHash !== "string" ||
            other.templateHash.length === 0 ||
            other.templateHash !== targetTemplateHash
          ) {
            continue;
          }
          considerVoteAt(votedAt);
        }
      }
    }

    if (latestRemainingVoteAt !== null) {
      const maxSupportedExpiresAt = new Date(
        (latestRemainingVoteAt as Date).getTime() + PERSON_TEMPLATE_MUTE_DAYS * 24 * 60 * 60_000,
      );
      if (typeof tx.socialSenderMute.updateMany === "function") {
        await tx.socialSenderMute.updateMany({
          where: {
            childId,
            senderKey,
            app: appName,
            kind: "person",
            templateHash: targetTemplateHash,
            OR: [{ expiresAt: null }, { expiresAt: { gt: maxSupportedExpiresAt } }],
          },
          data: { expiresAt: maxSupportedExpiresAt },
        });
        return { deletedNotConcerning, muteRemoved: 0 };
      }
      if (
        typeof tx.socialSenderMute.findUnique === "function" &&
        typeof tx.socialSenderMute.update === "function"
      ) {
        const existingMute = await tx.socialSenderMute.findUnique({
          where: {
            childId_senderKey_app_templateHash: {
              childId,
              senderKey,
              app: appName,
              templateHash: targetTemplateHash,
            },
          },
          select: { id: true, kind: true, expiresAt: true },
        });
        if (
          existingMute &&
          existingMute.kind === "person" &&
          (existingMute.expiresAt === null || existingMute.expiresAt > maxSupportedExpiresAt)
        ) {
          await tx.socialSenderMute.update({
            where: { id: existingMute.id },
            data: { expiresAt: maxSupportedExpiresAt },
          });
        }
        return { deletedNotConcerning, muteRemoved: 0 };
      }
    }

    const muteRemoved = await undoVoteMuteKey(
      { childId, senderKey, app: appName, kind, templateHash: targetTemplateHash },
      tx,
    );
    return { deletedNotConcerning, muteRemoved };
  });
}
