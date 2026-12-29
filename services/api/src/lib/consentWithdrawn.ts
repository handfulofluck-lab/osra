import type { FastifyBaseLogger, FastifyRequest } from "fastify";
import { prisma } from "../db.js";
import { raiseAlertOnce } from "./alerts.js";
import { getEmailSender } from "./email/index.js";
import { consentWithdrawnEmail } from "./email/templates.js";
import { parentEmailLocale } from "./mfaResetNotices.js";
import { MAY_READ_ALERTS } from "./push/notify.js";

/**
 * Every parent who may read alerts hears that a child's consent was withdrawn, the one who did it too: without it nothing on that child's
 * devices protects them, and somebody else may be holding that parent's phone.
 *
 * The withdrawal is stored before this starts. The route never waits for it, and a failed message changes nothing.
 */

type Log = Pick<FastifyBaseLogger, "error">;

export interface ConsentWithdrawal { childId: string; familyId: string; parentId: string }

export async function tellConsentWithdrawn({ childId, familyId, parentId }: ConsentWithdrawal, log: Log, req?: FastifyRequest): Promise<void> {
  const [child, parents] = await Promise.all([
    prisma.child.findUnique({ where: { id: childId }, select: { displayName: true } }),
    prisma.parent.findMany({ where: { familyId, ...MAY_READ_ALERTS }, select: { id: true, email: true, displayName: true } }),
  ]);
  const childName = child?.displayName?.trim() || "Your child";
  const who = parents.find((parent) => parent.id === parentId)?.displayName?.trim() || null;

  await Promise.all([
    raiseAlertOnce({
      childId,
      familyId,
      severity: "critical",
      category: "tamper",
      title: `OSRA has stopped for ${childName}`,
      body: `${who ?? "The family owner"} withdrew consent for ${childName}. SOS, alerts, location, rules and Lock stop working on ${childName}'s devices. OSRA collects no new data about ${childName}. Data collected before isn't deleted by this. ${who ?? "The family owner"} can give consent again in the OSRA app, and then OSRA starts again.`,
      ...(who
        ? { bodyKey: "alertBodyConsentWithdrawn" as const, params: { who, childName } }
        : { bodyKey: "alertBodyConsentWithdrawnNoName" as const, params: { childName } }),
      metadata: { type: "consent_withdrawn" },
    }).catch((err: unknown) => log.error({ err, childId }, "[consent] withdrawal alert failed")),
    // A push can get lost.
    ...parents.map(async ({ id, email }) => {
      try {
        const own = id === parentId;
        const message = consentWithdrawnEmail(email, { childName: child?.displayName ?? "", by: own ? "you" : { name: who } }, await parentEmailLocale(id, own ? req : undefined));
        const result = await getEmailSender().send(message);
        if (!result.ok) log.error({ childId, reason: result.reason }, "[consent] withdrawal email failed");
      } catch (err) {
        log.error({ err, childId }, "[consent] withdrawal email failed");
      }
    }),
  ]);
}

const inFlight = new Set<Promise<unknown>>();

/** For the route: started, never waited for. */
export function startConsentWithdrawnNotice(withdrawal: ConsentWithdrawal, log: Log, req?: FastifyRequest): void {
  const work: Promise<unknown> = tellConsentWithdrawn(withdrawal, log, req)
    .catch((err: unknown) => log.error({ err, childId: withdrawal.childId }, "[consent] withdrawal notice failed"))
    .finally(() => inFlight.delete(work));
  inFlight.add(work);
}

/** For tests: wait for what the route started. */
export async function settleConsentWithdrawnNotices(): Promise<void> {
  while (inFlight.size > 0) await Promise.allSettled([...inFlight]);
}
