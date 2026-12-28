import type { FastifyBaseLogger } from "fastify";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { consentHeldElsewhere } from "./accountDeletion.js";
import { watchAccountUse } from "./accountUse.js";
import { deletionPhone, needsDeletionCode, type DeletionCodeParent } from "./accountDeletionCode.js";
import { appPublicUrl, getEmailSender } from "./email/index.js";
import { familyWaitEmail, familyWaitShortText, type FamilyWaitStage } from "./email/templates.js";
import { SUPPORT_EMAIL, eraseFamilyAndTell } from "./familyDeletedMail.js";
import { familyWitnesses } from "./familyWitnesses.js";
import { MFA_RESET_RETENTION_MS } from "./mfaReset.js";
import { parentEmailLocale } from "./mfaResetNotices.js";
import { pushTargetsOf, sendResetPush, type PushTarget } from "./mfaResetPush.js";
import { buildFamilyWaitPushMessage } from "./push/messages.js";
import { getSmsSender, normalizeE164Phone } from "./sms/index.js";

/**
 * #2400: an owner with the right password and the mailed link, but with nothing else to prove who they are, can have
 * the family deleted after seven days. Karim agreed to it on 28 December 2026.
 *
 *  - It is offered only when there is no other way: no authenticator, no phone for a code, no recovery code, no paired
 *    child device, no other owner or co-parent. The job checks that in every round, before each message and right
 *    before the deletion, and ends the request at once when it isn't so any more or when the password or a second step
 *    changed since.
 *  - Not in the seven days after the password or a second step changed. (OSRA has no way to change the email address.)
 *  - Every signed-in parent of the family sees it in the app and can cancel, and the owner's emails have a cancel link.
 *    Neither asks for a proof. Cancelling and deleting are one conditional update each, so only one of them happens.
 *  - Nothing is deleted before the last reminder to the owner was sent, and 24 hours went by after it. When the server
 *    or the email was down, `deleteAt` moves.
 *  - When another parent has cancelled a request, the next one waits 14 days, and only its owner or support can stop it
 *    (Karim, 28 December 2026). The one after that is a normal one again.
 *  - An only parent whose account has an authenticator they lost can ask for it too, after 14 days (`checkLostWait`, Karim,
 *    28 December 2026): no recovery code, no paired child device, no other parent of any role, and nothing of that
 *    changed in the last 14 days. The first message says that the authenticator is passed over. It ends as soon as
 *    anybody still signed in uses the account (accountUse.ts). It only deletes: nobody gets into an account with it.
 *  - There is no route to start, shorten or finish it for somebody else. Support can stop one (scripts/family-wait-stop.ts).
 */

const HOUR_MS = 60 * 60 * 1000;
const DAY_MS = 24 * HOUR_MS;
export const FAMILY_WAIT_MS = 7 * DAY_MS;
const LONG_WAIT_DAYS = 14;
/** The job looks every five minutes. An hour more, so that the reminder goes out in time and `deleteAt` stays. */
const REMIND_BEFORE_MS = 25 * HOUR_MS;
/** A server that began to delete and hasn't finished after this has stopped. Every step can be done again. */
const CLAIM_MS = HOUR_MS / 2;
const SENDING_TTL_SECONDS = 10 * 60;
const SENT_TTL_SECONDS = 30 * 24 * 60 * 60;

export const FAMILY_WAIT_CANCEL_PURPOSE = "family_deletion_cancel";
/** Signs the token of the cancel link. The routes and the job hold the app's key, this file doesn't. */
export type SignFamilyWait = (payload: { sub: string; purpose: string; requestId: string; exp: number }) => string;

type Log = Pick<FastifyBaseLogger, "error">;
type WaitRequest = NonNullable<Awaited<ReturnType<typeof prisma.familyDeletionRequest.findUnique>>>;
type Owner = DeletionCodeParent & { familyId: string; role: string; lastSecurityChangeAt?: Date | null };

export type FamilyWaitCheck = { ok: true } | { ok: false; reason: "other_way"; because: "account" | "family" } | { ok: false; reason: "recent_change"; from: Date };

/** May this parent's family be deleted after the wait? Call it only after the password was right: the answer says what the account has. */
export async function checkFamilyWait(parent: Owner, now = new Date()): Promise<FamilyWaitCheck> {
  const phone = deletionPhone(parent, now);
  if (parent.role !== "owner") return { ok: false, reason: "other_way", because: "family" };
  if (!needsDeletionCode(parent) || phone.ok || phone.reason !== "no_phone") return { ok: false, reason: "other_way", because: "account" };
  const [codes, witnesses] = await Promise.all([
    prisma.parentMfaRecoveryCode.count({ where: { parentId: parent.id, usedAt: null } }),
    familyWitnesses(parent.familyId, parent.id),
  ]);
  if (codes > 0 || witnesses.any) return { ok: false, reason: "other_way", because: codes > 0 ? "account" : "family" };
  const changed = Math.max(parent.lastSecurityChangeAt?.getTime() ?? 0, parent.phoneVerifiedAt ? new Date(parent.phoneVerifiedAt).getTime() : 0);
  if (changed + FAMILY_WAIT_MS > now.getTime()) return { ok: false, reason: "recent_change", from: new Date(changed + FAMILY_WAIT_MS) };
  return { ok: true };
}

/**
 * May this family be deleted after 14 days without the authenticator the account has? `ended_…` says what is in the way, for
 * a request that runs. The page never says it: it would tell a stranger what the account has.
 */
export async function checkLostWait(parent: Owner, now = new Date()): Promise<{ ok: true } | { ok: false; why: "ended_changed" | "ended_family" }> {
  if (parent.role !== "owner") return { ok: false, why: "ended_family" };
  if (!parent.mfaEnabled || !parent.mfaSecret) return { ok: false, why: "ended_changed" };
  const [codes, devices, others, family] = await Promise.all([
    prisma.parentMfaRecoveryCode.count({ where: { parentId: parent.id, usedAt: null } }),
    prisma.device.count({ where: { child: { familyId: parent.familyId }, pairedAt: { not: null } } }),
    prisma.parent.count({ where: { familyId: parent.familyId, id: { not: parent.id } } }),
    prisma.family.findUnique({ where: { id: parent.familyId }, select: { membersChangedAt: true } }),
  ]);
  const changedLately = (at: Date | null | undefined) => !!at && at.getTime() + LONG_WAIT_DAYS * DAY_MS > now.getTime();
  if (codes > 0 || changedLately(parent.lastSecurityChangeAt) || changedLately(parent.phoneVerifiedAt ? new Date(parent.phoneVerifiedAt) : null)) return { ok: false, why: "ended_changed" };
  if (devices > 0 || others > 0 || !family || changedLately(family.membersChangedAt)) return { ok: false, why: "ended_family" };
  return { ok: true };
}

/** Why the server ended it: "ended_used" somebody signed in used the account, "ended_changed" the password or a way to sign in, "ended_family" a device or a parent, "ended" the reminder never went out. */
export type FamilyWaitEnd = "ended" | "ended_changed" | "ended_family" | "ended_used";
/** Nothing was deleted. "cancelled_by_other" and "cancelled_by_support": the owner reads who it was, and nothing about a password. */
const KEPT = ["cancelled", "cancelled_by_other", "cancelled_by_support", "ended", "ended_changed", "ended_family", "ended_used"];
export const isKept = (state: string | undefined): boolean => state !== undefined && KEPT.includes(state);
const isOpen = (request: WaitRequest | null): request is WaitRequest => request?.state === "waiting" || request?.state === "deleting";

/** The wait that runs for this family, if there is one. */
export async function openFamilyWait(familyId: string): Promise<WaitRequest | null> {
  const request = await prisma.familyDeletionRequest.findUnique({ where: { familyId } });
  return isOpen(request) ? request : null;
}

/** How long the app says that the server ended a request, unless the parent takes the message away. */
const SHOW_ENDED_MS = 7 * DAY_MS;

/** The request the server itself ended lately, for the message in the app. */
export async function endedFamilyWait(familyId: string, now = new Date()): Promise<(WaitRequest & { state: FamilyWaitEnd }) | null> {
  const request = await prisma.familyDeletionRequest.findUnique({ where: { familyId } });
  if (!request?.outcomeAt || !request.state.startsWith("ended") || now.getTime() - request.outcomeAt.getTime() > SHOW_ENDED_MS) return null;
  return request as WaitRequest & { state: FamilyWaitEnd };
}

/** What the next request of this family is like. */
export async function nextFamilyWait(familyId: string): Promise<{ days: number; ownerOnly: boolean }> {
  const last = await prisma.familyDeletionRequest.findUnique({ where: { familyId } });
  return last?.state === "cancelled_by_other" ? { days: LONG_WAIT_DAYS, ownerOnly: true } : { days: FAMILY_WAIT_MS / DAY_MS, ownerOnly: false };
}

/** Start the wait. Without the first email to the owner nothing starts: null. Call it only after `checkFamilyWait`, or after `checkLostWait` with `lost`. */
export async function startFamilyWait(owner: { id: string; familyId: string }, sign: SignFamilyWait, log: Log, lost = false, now = new Date()): Promise<WaitRequest | null> {
  const next = lost ? { days: LONG_WAIT_DAYS, ownerOnly: false, withoutAuthenticator: true } : await nextFamilyWait(owner.familyId);
  let request: WaitRequest;
  try {
    [, request] = await prisma.$transaction([
      prisma.familyDeletionRequest.deleteMany({ where: { familyId: owner.familyId, state: { in: KEPT } } }),
      prisma.familyDeletionRequest.create({
        data: { familyId: owner.familyId, parentId: owner.id, createdAt: now, deleteAt: new Date(now.getTime() + next.days * DAY_MS), ...next },
      }),
    ]);
  } catch (err) {
    // One row for each family: another request was first, and it has sent its own messages.
    const running = await openFamilyWait(owner.familyId);
    if (running) return running;
    throw err;
  }
  if (lost) await watchAccountUse(owner.id);
  const sent = await tell(request, "start", sign, log, "owner").catch(() => 0);
  if (sent === 0) {
    await prisma.familyDeletionRequest.deleteMany({ where: { id: request.id, state: "waiting" } });
    return null;
  }
  track(tell(request, "start", sign, log), log);
  return request;
}

export type FamilyWaitCancel = "cancelled" | "too_late" | "owner_only";

/** Cancel. `by` is the signed-in parent, or missing for the link in the owner's email. Asking twice gives the same answer. "too_late": it is being deleted, or there is no such request any more. "owner_only": another parent can't cancel this one. */
export async function cancelFamilyWait(where: { id: string; familyId: string } | { id: string; parentId: string }, sign: SignFamilyWait, log: Log, by?: string, now = new Date()): Promise<FamilyWaitCancel> {
  const before = await prisma.familyDeletionRequest.findFirst({ where });
  const state = by !== undefined && before?.parentId !== by ? "cancelled_by_other" : "cancelled";
  if (state === "cancelled_by_other" && before?.state === "waiting" && before.ownerOnly) return "owner_only";
  const { count } = await prisma.familyDeletionRequest.updateMany({ where: { ...where, state: "waiting" }, data: { state, outcomeAt: now } });
  const request = await prisma.familyDeletionRequest.findFirst({ where });
  if (count === 1 && request) track(tell(request, state, sign, log), log);
  // One the server ended itself isn't deleted either.
  return isKept(request?.state) ? "cancelled" : "too_late";
}

/** Support stops a request, for a parent of the family who wrote to us. True when one was waiting. */
export async function stopFamilyWait(id: string, log: Log, now = new Date()): Promise<boolean> {
  const { count } = await prisma.familyDeletionRequest.updateMany({ where: { id, state: "waiting" }, data: { state: "cancelled_by_support", outcomeAt: now } });
  const request = await prisma.familyDeletionRequest.findFirst({ where: { id } });
  // The emails of a stopped request have no link, so there is nothing to sign.
  if (count === 1 && request) await tell(request, "cancelled_by_support", () => "", log);
  return count === 1;
}

type Notice = "start" | "middle" | "late" | Exclude<FamilyWaitStage, "waiting">;
const stageOf = (notice: Notice): FamilyWaitStage => (notice === "start" || notice === "middle" || notice === "late" ? "waiting" : notice);

/** Do it once for this key, also with several servers. A failure that can be tried again frees the key. True when it is done, now or earlier. */
async function once(key: string, work: () => Promise<"done" | "again" | "never">): Promise<boolean> {
  if ((await getRedis().set(key, "sending", "EX", SENDING_TTL_SECONDS, "NX")) !== "OK") return (await getRedis().get(key)) === "done";
  const result = await work().catch(() => "again" as const);
  if (result === "again") await getRedis().del(key);
  else await getRedis().set(key, result, "EX", SENT_TTL_SECONDS);
  return result === "done";
}

/** Send one notice to everybody who hasn't got it yet. Returns how many of the emails have gone out by now. */
async function tell(request: WaitRequest, notice: Notice, sign: SignFamilyWait, log: Log, only?: "owner"): Promise<number> {
  const [family, parents] = await Promise.all([
    prisma.family.findUnique({ where: { id: request.familyId }, select: { timezone: true } }),
    prisma.parent.findMany({ where: { familyId: request.familyId }, select: { id: true, email: true, phoneNumber: true } }),
  ]);
  const key = (what: string, parentId: string) => `family:wait:${what}:${request.id}:${notice}:${parentId}`;
  let emails = 0;
  for (const parent of parents) {
    const isOwner = parent.id === request.parentId;
    if (only && !isOwner) continue;
    const locale = await parentEmailLocale(parent.id);
    const cancelLink = `${appPublicUrl()}/v1/account/delete/cancel?token=${encodeURIComponent(
      sign({ sub: request.parentId, purpose: FAMILY_WAIT_CANCEL_PURPOSE, requestId: request.id, exp: Math.ceil((request.deleteAt.getTime() + 30 * DAY_MS) / 1000) }),
    )}`;
    const mailed = await once(key("mail", parent.id), async () => {
      const result = await getEmailSender().send(
        familyWaitEmail(parent.email, { stage: stageOf(notice), deleteAt: request.deleteAt, timeZone: family?.timezone, cancelLink: isOwner ? cancelLink : null, ownerOnly: request.ownerOnly, supportEmail: SUPPORT_EMAIL, lost: request.withoutAuthenticator ? (notice === "start" ? "first" : "reminder") : undefined }, locale),
      );
      if (result.ok) return "done";
      log.error({ notice, reason: result.reason }, "[family-wait] email failed");
      return result.retryable ? "again" : "never";
    });
    if (mailed) emails += 1;
    if (only || (stageOf(notice) !== "waiting" && notice !== "last")) continue;
    await once(key("push", parent.id), async () => {
      const targets = await pushTargetsOf(prisma, parent.id);
      if (targets.length === 0) return "never";
      return (await sendResetPush(targets, buildFamilyWaitPushMessage(request.ownerOnly && !isOwner ? "soon_owner_only" : "soon", locale), log, "family-wait")) > 0 ? "done" : "again";
    });
    // Also to a number that gets no codes (any more). One try: the wait doesn't depend on it. Without the authenticator
    // it goes out with every reminder.
    const phone = (notice === "start" || request.withoutAuthenticator) && isOwner ? normalizeE164Phone(parent.phoneNumber) : null;
    if (phone) {
      await once(key("sms", parent.id), async () => {
        const result = await getSmsSender().send({ to: phone, body: familyWaitShortText(request.withoutAuthenticator ? "sms_lost" : "sms", locale) });
        if (result.status !== "accepted") log.error({ status: result.status }, "[family-wait] text message not sent");
        return "never";
      });
    }
  }
  return emails;
}

/** The server ends the request itself. Nothing is deleted. */
async function end(request: WaitRequest, why: FamilyWaitEnd, sign: SignFamilyWait, log: Log, now: Date): Promise<boolean> {
  const { count } = await prisma.familyDeletionRequest.updateMany({ where: { id: request.id, state: "waiting" }, data: { state: why, outcomeAt: now } });
  if (count === 1) await tell(request, why, sign, log);
  return count === 1;
}

/** Does everything still hold? The same rule as at the start, seen from the start: so a later change always ends it, however old it is by now. */
async function judge(request: WaitRequest): Promise<{ why: FamilyWaitEnd } | { why: null; changedAt: Date | null }> {
  const owner = await prisma.parent.findUnique({ where: { id: request.parentId } });
  if (!owner || owner.familyId !== request.familyId) return { why: "ended_family" };
  if (request.withoutAuthenticator) {
    const lost = await checkLostWait(owner, request.createdAt);
    if (!lost.ok) return { why: lost.why };
  }
  const check = request.withoutAuthenticator ? ({ ok: true } as const) : await checkFamilyWait(owner, request.createdAt);
  if (!check.ok) return { why: check.reason === "other_way" && check.because === "family" ? "ended_family" : "ended_changed" };
  const parents = await prisma.parent.findMany({ where: { familyId: request.familyId }, select: { id: true } });
  if ((await consentHeldElsewhere(parents.map((p) => p.id), request.familyId)) > 0) return { why: "ended_family" };
  return { why: null, changedAt: owner.lastSecurityChangeAt };
}

/** The last reminder. It names the time of the deletion, so that time is set first: never less than 24 hours from now. */
async function remind(request: WaitRequest, sign: SignFamilyWait, log: Log, now: Date): Promise<void> {
  // The reminder could not be sent for another seven days. Without it nothing may be deleted, so the request ends.
  if (now.getTime() - request.createdAt.getTime() > request.days * DAY_MS + FAMILY_WAIT_MS) {
    await end(request, "ended", sign, log, now);
    return;
  }
  const deleteAt = new Date(Math.max(request.deleteAt.getTime(), now.getTime() + DAY_MS));
  const { count } = await prisma.familyDeletionRequest.updateMany({ where: { id: request.id, state: "waiting", remindedAt: null }, data: { deleteAt } });
  if (count === 0) return;
  const current = { ...request, deleteAt };
  if ((await tell(current, "last", sign, log, "owner")) === 0) return;
  await prisma.familyDeletionRequest.updateMany({ where: { id: request.id, state: "waiting" }, data: { remindedAt: now } });
  await tell(current, "last", sign, log);
}

/** The seven days are over and `judge` has just said yes: delete the family. */
async function finish(request: WaitRequest, changedAt: Date | null, log: Log, now: Date): Promise<boolean> {
  const parents = await prisma.parent.findMany({ where: { familyId: request.familyId }, select: { id: true } });
  if (request.state === "waiting") {
    // Whoever changes `waiting` first wins, the parent who cancels or this. A change of the account since the check wins too.
    const { count } = await prisma.familyDeletionRequest.updateMany({
      where: {
        id: request.id, state: "waiting", deleteAt: { lte: now }, remindedAt: { not: null },
        parent: { is: { lastSecurityChangeAt: changedAt, mfaSecret: request.withoutAuthenticator ? { not: null } : null } },
      },
      data: { state: "deleting", claimedAt: now },
    });
    if (count === 0) return false;
  } else {
    const { count } = await prisma.familyDeletionRequest.updateMany({ where: { id: request.id, state: "deleting", claimedAt: request.claimedAt }, data: { claimedAt: now } });
    if (count === 0) return false;
  }
  // Read before the deletion takes them away, like the addresses in eraseFamilyAndTell.
  const phones: { targets: PushTarget[]; locale: Awaited<ReturnType<typeof parentEmailLocale>> }[] = [];
  for (const { id } of parents) phones.push({ targets: await pushTargetsOf(prisma, id).catch(() => []), locale: await parentEmailLocale(id) });
  await eraseFamilyAndTell({ id: request.parentId, familyId: request.familyId, from: "web", locale: await parentEmailLocale(request.parentId) }, log);
  for (const { targets, locale } of phones) await sendResetPush(targets, buildFamilyWaitPushMessage("done", locale), log, "family-wait");
  return true;
}

export interface FamilyWaitRun { deleted: number; ended: number; failed: number }

/** The job's part, every five minutes. One family that fails holds up no other. */
export async function runFamilyWaits(sign: SignFamilyWait, now = new Date(), log: Log = consoleLog): Promise<FamilyWaitRun> {
  const run: FamilyWaitRun = { deleted: 0, ended: 0, failed: 0 };
  const requests = await prisma.familyDeletionRequest.findMany({
    where: {
      OR: [
        { state: "waiting" },
        { state: "deleting", claimedAt: { lte: new Date(now.getTime() - CLAIM_MS) } },
        { state: { in: KEPT }, outcomeAt: { gt: new Date(now.getTime() - DAY_MS) } },
      ],
    },
  });
  for (const request of requests) {
    try {
      if (isKept(request.state)) {
        await tell(request, request.state as Notice, sign, log);
        continue;
      }
      if (request.state === "deleting") {
        if (await finish(request, null, log, now)) run.deleted += 1;
        continue;
      }
      if (request.withoutAuthenticator) await watchAccountUse(request.parentId);
      const verdict = await judge(request);
      if (verdict.why !== null) {
        if (await end(request, verdict.why, sign, log, now)) run.ended += 1;
      } else if (request.remindedAt && request.deleteAt <= now) {
        if (await finish(request, verdict.changedAt, log, now)) run.deleted += 1;
      } else if (request.deleteAt.getTime() - now.getTime() <= REMIND_BEFORE_MS) {
        if (request.remindedAt) await tell(request, "last", sign, log);
        else await remind(request, sign, log, now);
      } else if (now.getTime() - request.createdAt.getTime() > SENDING_TTL_SECONDS * 1000) { // before that the route sends them
        const part = (now.getTime() - request.createdAt.getTime()) / (request.days * DAY_MS);
        await tell(request, request.ownerOnly && part >= 0.75 ? "late" : part >= 0.5 ? "middle" : "start", sign, log);
      }
    } catch (err) {
      run.failed += 1;
      log.error({ err, requestId: request.id, state: request.state }, "[family-wait] request not handled; the job tries again");
    }
  }
  await prisma.familyDeletionRequest.deleteMany({ where: { outcomeAt: { lt: new Date(now.getTime() - MFA_RESET_RETENTION_MS) } } });
  return run;
}

const inFlight = new Set<Promise<unknown>>();

function track(started: Promise<unknown>, log: Log): void {
  const work: Promise<unknown> = started
    .catch((err: unknown) => log.error({ err }, "[family-wait] messages failed; the job tries again"))
    .finally(() => inFlight.delete(work));
  inFlight.add(work);
}

/** For tests: wait for what the routes started. */
export async function settleFamilyWaits(): Promise<void> {
  while (inFlight.size > 0) await Promise.allSettled([...inFlight]);
}

const consoleLog: Log = { error: ((detail: unknown, message?: string) => console.error(message, detail)) as Log["error"] };
