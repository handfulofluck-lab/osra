import { randomUUID } from "node:crypto";
import type { FastifyBaseLogger } from "fastify";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { getEmailSender } from "./email/index.js";
import { securityChangeEmail, type Locale, type SecurityChange } from "./email/templates.js";

/**
 * #894: the email after a new authenticator or new recovery codes. It also goes out when the parent did it.
 *
 * The change never waits for it and stands when it fails. What is still to be sent waits in one Redis hash, without
 * an address, and the job tries again every five minutes for a day.
 */
const DUE_KEY = "mfa:change:due";
const RETRY_FOR_MS = 24 * 60 * 60 * 1000;
const SENDING_TTL_SECONDS = 10 * 60;

type Log = Pick<FastifyBaseLogger, "error">;
type Due = { parentId: string; what: SecurityChange; at: string; locale: Locale };

async function deliver(id: string, due: Due, log: Log): Promise<boolean> {
  const redis = getRedis();
  const claim = `mfa:change:sending:${id}`;
  if ((await redis.set(claim, "1", "EX", SENDING_TTL_SECONDS, "NX")) !== "OK") return false;
  const parent = await prisma.parent.findUnique({
    where: { id: due.parentId },
    select: { email: true, family: { select: { timezone: true } } },
  });
  // The account is gone: nobody to tell.
  if (!parent) {
    await redis.hdel(DUE_KEY, id);
    return false;
  }
  const result = await getEmailSender()
    .send(securityChangeEmail(parent.email, { what: due.what, at: new Date(due.at), timeZone: parent.family?.timezone }, due.locale))
    .catch(() => ({ ok: false as const, retryable: true }));
  if (result.ok || !result.retryable) await redis.hdel(DUE_KEY, id);
  else await redis.del(claim);
  if (!result.ok) log.error({ what: due.what }, "[security-change] email failed");
  return result.ok;
}

const inFlight = new Set<Promise<void>>();

/** For the routes: never waits and never fails. */
export function startSecurityChangeNotice(parentId: string, what: SecurityChange, at: Date, locale: Promise<Locale>, log: Log): void {
  const work = (async () => {
    const id = randomUUID();
    const due: Due = { parentId, what, at: at.toISOString(), locale: await locale };
    await getRedis().hset(DUE_KEY, id, JSON.stringify(due));
    await deliver(id, due, log);
  })()
    .catch(() => log.error({ what }, "[security-change] email not sent"))
    .finally(() => inFlight.delete(work));
  inFlight.add(work);
}

/** For tests: wait for what the routes started. */
export async function settleSecurityChangeNotices(): Promise<void> {
  await Promise.allSettled([...inFlight]);
}

/** The job's part: everything that hasn't gone out yet. */
export async function sendDueSecurityChangeNotices(now: Date = new Date(), log: Log = consoleLog): Promise<number> {
  let sent = 0;
  for (const [id, value] of Object.entries(await getRedis().hgetall(DUE_KEY))) {
    const due = JSON.parse(value) as Due;
    if (new Date(due.at).getTime() < now.getTime() - RETRY_FOR_MS) await getRedis().hdel(DUE_KEY, id);
    else if (await deliver(id, due, log)) sent += 1;
  }
  return sent;
}

const consoleLog: Log = { error: ((detail: unknown, message?: string) => console.error(message, detail)) as Log["error"] };
