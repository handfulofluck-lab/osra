import type { FastifyBaseLogger, FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { appPublicUrl, getEmailSender } from "./email/index.js";
import { mfaResetNoticeEmail, normalizeEmailLocale, type Locale, type MfaResetStage } from "./email/templates.js";
import { MFA_RESET_WINDOW_GRACE_MS, resetEndsAt } from "./mfaReset.js";
import { pushTargetsOf, sendResetPush, type PushTarget } from "./mfaResetPush.js";
import { buildResetPushMessage } from "./push/messages.js";
import { primaryLanguageOf } from "./otp/index.js";

/**
 * ADR-0031 decision 4, #2397: the emails about a reset of two-step verification. They go to the parent it is about
 * and to every other owner and co-parent of the family: when the wait starts, a day before it ends, and at the end.
 *
 * The route starts them and never waits for them. The expiry job sends the reminder, and sends again what failed.
 * One Redis key per request, stage and parent keeps an email from going out twice, also with several servers:
 * a short claim while it is being sent, a long one once it was. Without Redis nothing goes out until it is back.
 */

/** Signs the cancel link's token, valid until `until`: as long as the request can still be finished. */
export type SignCancelToken = (parentId: string, requestId: string, until: Date) => string;

/** The routes and the job hold the app's key, this file doesn't. */
export const cancelTokenSigner = (sign: (payload: { sub: string; purpose: string; requestId: string; exp: number }) => string): SignCancelToken =>
  (parentId, requestId, until) => sign({ sub: parentId, purpose: "mfa_reset_cancel", requestId, exp: Math.ceil(until.getTime() / 1000) });

export const cancelResetLink = (token: string) => `${appPublicUrl()}/mfa/reset/cancel?token=${encodeURIComponent(token)}`;

const DAY_MS = 24 * 60 * 60 * 1000;
const SENDING_TTL_SECONDS = 10 * 60;
/** Longer than any stage below is looked at. */
const SENT_TTL_SECONDS = 10 * 24 * 60 * 60;

const noticeKey = (requestId: string, stage: MfaResetStage, parentId: string) => `mfa:reset:notice:${requestId}:${stage}:${parentId}`;

/**
 * The language for an email to this parent: the app's language on this request, else the one stored with the newest
 * consent record, else English and Arabic together. Never fails the send.
 */
export async function parentEmailLocale(parentId: string, req?: FastifyRequest): Promise<Locale> {
  const header = req?.headers["accept-language"];
  const fromHeader = normalizeEmailLocale(primaryLanguageOf(header));
  if (fromHeader !== "both") return fromHeader;
  try {
    const row = await prisma.parentConsentEvent.findFirst({
      where: { parentId },
      orderBy: { createdAt: "desc" },
      select: { locale: true },
    });
    return normalizeEmailLocale(primaryLanguageOf(row?.locale));
  } catch {
    return "both";
  }
}

type Log = Pick<FastifyBaseLogger, "error">;

/** Send one stage to everybody who hasn't got it yet. Returns how many emails went out. */
export async function sendResetNotices(requestId: string, stage: MfaResetStage, sign: SignCancelToken, log: Log): Promise<number> {
  const request = await prisma.mfaResetRequest.findUnique({ where: { id: requestId } });
  // Read again here: a request that was cancelled in the meantime gets no notice.
  if (!request || request.state !== (stage === "done" ? "completed" : "witness_passed")) return 0;
  const at = stage === "done" ? request.completedAt : request.windowEndsAt;
  if (!at) return 0;
  const [family, parents] = await Promise.all([
    prisma.family.findUnique({ where: { id: request.familyId }, select: { timezone: true } }),
    prisma.parent.findMany({
      where: { OR: [{ id: request.parentId }, { familyId: request.familyId, role: { in: ["owner", "co-parent"] } }] },
      select: { id: true, email: true, displayName: true },
    }),
  ]);
  const about = parents.find((parent) => parent.id === request.parentId);
  if (!about) return 0;
  const cancelLink = cancelResetLink(sign(request.parentId, request.id, resetEndsAt(request.windowEndsAt ?? at)));

  // Beside the emails, so that a push service that hangs holds up none of them.
  for (const parent of parents) if (parent.id !== about.id) track(pushToOtherParent(request.id, stage, parent.id, log), log);

  let sentCount = 0;
  for (const parent of parents) {
    const key = noticeKey(request.id, stage, parent.id);
    try {
      if ((await getRedis().set(key, "sending", "EX", SENDING_TTL_SECONDS, "NX")) !== "OK") continue;
      const message = mfaResetNoticeEmail(
        parent.email,
        { stage, about: parent.id === about.id ? null : about.displayName, at, timeZone: family?.timezone, daysToFinish: MFA_RESET_WINDOW_GRACE_MS / DAY_MS, cancelLink },
        await parentEmailLocale(parent.id),
      );
      const result = await getEmailSender()
        .send(message)
        .catch((err: unknown) => ({ ok: false as const, reason: (err as Error)?.name ?? "threw", retryable: true }));
      if (result.ok) sentCount += 1;
      else log.error({ requestId, stage, reason: result.reason }, "[mfa-reset] notice email failed");
      // An address the provider will never take isn't tried again every five minutes.
      if (result.ok || !result.retryable) await getRedis().set(key, "sent", "EX", SENT_TTL_SECONDS);
      else await getRedis().del(key);
    } catch (err) {
      log.error({ requestId, stage, err }, "[mfa-reset] notice not sent; the job tries again");
    }
  }
  return sentCount;
}

/** One push per stage to another owner or co-parent. Tried again by the job only when no phone took it. */
async function pushToOtherParent(requestId: string, stage: MfaResetStage, parentId: string, log: Log): Promise<void> {
  const key = `${noticeKey(requestId, stage, parentId)}:push`;
  if ((await getRedis().set(key, "sending", "EX", SENDING_TTL_SECONDS, "NX")) !== "OK") return;
  const targets = await pushTargetsOf(prisma, parentId);
  const taken = targets.length === 0 ? 0 : await sendResetPush(targets, buildResetPushMessage(stage, await parentEmailLocale(parentId)), log);
  if (taken > 0 || targets.length === 0) await getRedis().set(key, "sent", "EX", SENT_TTL_SECONDS);
  else await getRedis().del(key);
}

/**
 * The one push to the phones of the parent it is about, when the wait starts. Those phones leave the push list with the
 * sign-out, so the caller read them before that and holds them in memory only. Never tried again.
 */
export function startOwnResetPush(parentId: string, targets: PushTarget[], log: Log): void {
  if (targets.length === 0) return;
  track(parentEmailLocale(parentId).then((locale) => sendResetPush(targets, buildResetPushMessage("own", locale), log)), log);
}

const inFlight = new Set<Promise<unknown>>();

function track(started: Promise<unknown>, log: Log): void {
  const work: Promise<unknown> = started
    .catch((err: unknown) => log.error({ err }, "[mfa-reset] notices failed"))
    .finally(() => inFlight.delete(work));
  inFlight.add(work);
}

/** For the routes: the answer never waits for the emails and never fails because of them. */
export function startResetNotices(requestId: string, stage: MfaResetStage, sign: SignCancelToken, log: Log): void {
  track(sendResetNotices(requestId, stage, sign, log), log);
}

/** For tests: wait for what the routes started. */
export async function settleResetNotices(): Promise<void> {
  // What was started can start more: the pushes beside the emails.
  while (inFlight.size > 0) await Promise.allSettled([...inFlight]);
}

/** The job's part: every notice that is due now and hasn't gone out. */
export async function sendDueResetNotices(sign: SignCancelToken, now: Date = new Date(), log: Log = consoleLog): Promise<number> {
  const inADay = new Date(now.getTime() + DAY_MS);
  const [waiting, lastDay, done] = await Promise.all([
    prisma.mfaResetRequest.findMany({ where: { state: "witness_passed", windowEndsAt: { gt: inADay } }, select: { id: true } }),
    prisma.mfaResetRequest.findMany({ where: { state: "witness_passed", windowEndsAt: { gt: now, lte: inADay } }, select: { id: true } }),
    prisma.mfaResetRequest.findMany({ where: { state: "completed", completedAt: { gt: new Date(now.getTime() - DAY_MS) } }, select: { id: true } }),
  ]);
  let sent = 0;
  for (const { id } of waiting) sent += await sendResetNotices(id, "started", sign, log);
  for (const { id } of lastDay) sent += await sendResetNotices(id, "reminder", sign, log);
  for (const { id } of done) sent += await sendResetNotices(id, "done", sign, log);
  return sent;
}

const consoleLog: Log = { error: ((detail: unknown, message?: string) => console.error(message, detail)) as Log["error"] };
