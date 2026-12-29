import { prisma } from "../db.js";
import { getRedis } from "../redis.js";

/**
 * #2400: a deletion that was asked for without the authenticator ends as soon as somebody who is still signed in uses
 * the account, in the app or by the app itself. `sessionGuardHook` calls `noteAccountUse` for every request with a live
 * session, so a request that is refused (a session that has ended, a wrong token) never counts.
 *
 * The mark in Redis only saves a database query for every request. The request in Postgres is the record, and the job
 * writes the mark again in every round, also after Redis was emptied. The mark lives longer than the longest wait (14
 * days, and another seven when no reminder goes out), so the use is noted also while the job stands still.
 */
const MARK_TTL_SECONDS = 30 * 24 * 60 * 60;
export const accountUseMark = (parentId: string) => `family:wait:unused:${parentId}`;

export async function watchAccountUse(parentId: string): Promise<void> {
  await getRedis().set(accountUseMark(parentId), "1", "EX", MARK_TTL_SECONDS);
}

/** Never throws: the parent's own request goes on. When it fails, the mark stays, and the next request does it. */
export async function noteAccountUse(parentId: string): Promise<void> {
  try {
    if ((await getRedis().get(accountUseMark(parentId))) !== "1") return;
    await prisma.familyDeletionRequest.updateMany({
      where: { parentId, state: "waiting", withoutAuthenticator: true },
      data: { state: "ended_used", outcomeAt: new Date() }, // the job sends the email
    });
    await getRedis().del(accountUseMark(parentId));
  } catch (err) {
    console.error("[family-wait] the use of an account was not noted; its next request does it", err);
  }
}
