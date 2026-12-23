import { createHash } from "node:crypto";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { appPublicUrl, getEmailSender } from "./email/index.js";
import { helpRequestEmail } from "./email/templates.js";
import { notifyParentsOfAlert } from "./push/notify.js";

/**
 * "Ask for help" (#2031, ADR-0081): a child writes a message and sends it to the parents named on the screen.
 *
 * - Off by default (`HELP_REQUESTS_ENABLED=1`). The numbers below were agreed by Karim on 23 Dec 2026, so they are
 *   constants and not settings: changing one is a code change that names a new decision.
 * - The message is never in a push, an email, a log line or an alert row.
 * - No AI reads it.
 */

/** No message is kept longer than 30 days after it was sent, opened or not. */
export const HELP_REQUEST_RETENTION_DAYS = 30;
/** Per message, in characters. */
export const HELP_REQUEST_MAX_LENGTH = 500;
/** Per child. SOS is not counted here and has no such limit. */
export const HELP_REQUEST_MAX_PER_HOUR = 5;
export const HELP_REQUEST_MAX_PER_DAY = 20;
/** Hidden and deleted two hours early, so that the row is gone within the 30 days even if one hourly run fails. */
const RETENTION_MS = HELP_REQUEST_RETENTION_DAYS * 86_400_000 - 2 * 3_600_000;

export function helpRequestsEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.HELP_REQUESTS_ENABLED === "1";
}

/** Requests created before this instant are expired: unreadable at once, deleted by the next hourly run. */
export function helpRequestCutoff(now: Date = new Date()): Date {
  return new Date(now.getTime() - RETENTION_MS);
}

export function helpRequestDeleteAfter(createdAt: Date): Date {
  return new Date(createdAt.getTime() + RETENTION_MS);
}

/**
 * The privacy text says never longer than 30 days, and the 14 days of a backup start when the row is gone. A nightly
 * job alone could keep a row for up to a day more, so the hourly tick calls this too. Safe to run on several servers at once.
 */
export async function purgeExpiredHelpRequests(now: Date = new Date()): Promise<number> {
  return (await prisma.helpRequest.deleteMany({ where: { createdAt: { lte: helpRequestCutoff(now) } } })).count;
}

/** Named roles, not "anyone but a guardian": a role added later must not start reading these by accident. */
export const HELP_REQUEST_ROLES = ["owner", "co-parent"];

/** Whether this parent has a message to read. Never fails: the caller's own answer matters more than this word. */
export async function hasReadableHelpRequests(parentId: string, familyId: string): Promise<boolean> {
  if (!helpRequestsEnabled()) return false;
  try {
    const row = await prisma.helpRequest.findFirst({
      where: { familyId, recipientIds: { has: parentId }, createdAt: { gt: helpRequestCutoff() } },
      select: { id: true },
    });
    if (!row) return false;
    const parent = await prisma.parent.findUnique({ where: { id: parentId }, select: { role: true } });
    return parent !== null && HELP_REQUEST_ROLES.includes(parent.role);
  } catch (err) {
    console.error("[help-requests] could not check for messages", err);
    return false;
  }
}

export interface HelpRequestRecipient {
  id: string;
  displayName: string;
  email: string;
}

/** The parents who will be able to read a request sent now. Never guardians (Ahmed, #2031 answer 5). */
export async function helpRequestRecipients(familyId: string): Promise<HelpRequestRecipient[]> {
  return prisma.parent.findMany({
    where: { familyId, role: { in: HELP_REQUEST_ROLES } },
    select: { id: true, displayName: true, email: true },
    orderBy: [{ createdAt: "asc" }, { id: "asc" }],
  });
}

/**
 * A fingerprint of exactly the people and names the child was shown. The phone sends it back with the
 * message, so a parent who joined, left or was renamed in between refuses the send instead of
 * delivering the message to somebody the child did not see.
 */
export function recipientsKey(recipients: ReadonlyArray<Pick<HelpRequestRecipient, "id" | "displayName">>): string {
  const rows = recipients.map((r) => JSON.stringify([r.id, r.displayName])).sort();
  return createHash("sha256").update(rows.join("\n")).digest("hex");
}

/** Characters as a person counts them closely enough: code points, so an emoji is not two. */
export function messageLength(message: string): number {
  return [...message].length;
}

/** Drops control characters except the line break, then outer white space. */
export function cleanHelpMessage(raw: string): string {
  return raw
    .replace(/\r\n?/g, "\n")
    // eslint-disable-next-line no-control-regex
    .replace(/[\u0000-\u0009\u000b-\u001f\u007f-\u009f]/g, " ")
    .trim();
}

/**
 * Count one request against the child's hour and day. The counters are separate from the rows, so taking a
 * message back does not buy a new one. A Redis failure throws, and the route refuses the send.
 */
export async function claimHelpRequestSlot(
  childId: string,
  now: Date = new Date(),
): Promise<{ ok: true } | { ok: false; retryAfterSeconds: number }> {
  const redis = getRedis();
  const seconds = Math.floor(now.getTime() / 1000);
  for (const [name, size, max] of [
    // The hour first: a request the hour refuses must not use up one of the day's.
    ["h", 3_600, HELP_REQUEST_MAX_PER_HOUR],
    ["d", 86_400, HELP_REQUEST_MAX_PER_DAY],
  ] as const) {
    const window = Math.floor(seconds / size);
    const key = `help-request:${childId}:${name}:${window}`;
    const count = await redis.incr(key);
    if (count === 1) await redis.expire(key, size);
    if (count > max) return { ok: false, retryAfterSeconds: (window + 1) * size - seconds };
  }
  return { ok: true };
}

/**
 * Tell the recipients that there is something to read. The push is the content-free wake every alert uses,
 * and the email names the child but never carries the message. Never throws: the request is already stored.
 */
export async function notifyHelpRequest(input: {
  id: string;
  familyId: string;
  childId: string;
  childName: string;
  recipients: HelpRequestRecipient[];
}): Promise<void> {
  await notifyParentsOfAlert(
    input.familyId,
    { id: input.id, childId: input.childId, severity: "warning", category: "help_request", title: "", body: "" },
    undefined,
    { onlyParentIds: input.recipients.map((r) => r.id) },
  );
  const link = `${appPublicUrl()}/dashboard`;
  let failed = 0;
  await Promise.all(
    input.recipients.map(async (parent) => {
      try {
        const message = helpRequestEmail(parent.email, { childName: input.childName, link });
        message.idempotencyKey = `help-request:${input.id}:${parent.id}`;
        const result = await getEmailSender().send(message);
        if (!result.ok) failed += 1;
      } catch {
        failed += 1;
      }
    }),
  );
  if (failed > 0) console.warn(`[help-request] ${failed} of ${input.recipients.length} emails failed for ${input.id}`);
}
