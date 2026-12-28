import type { FastifyReply } from "fastify";
import { prisma } from "../db.js";
import { recentSecurityChange } from "./securityChange.js";

/**
 * After a completed reset of two-step verification (ADR-0031) that parent waits 24 hours before they can remove a
 * device, delete a child, or delete the family or their own account. Karim agreed to it on 28 December 2026 (#617).
 * They also can't send an invitation in this time.
 * Only the reset starts this wait, not a new password or a recovery code. Another parent who may do these things
 * doesn't wait. SOS, alerts, Lock, Unlock and location never ask here.
 */
export async function waitAfterReset(parentId: string): Promise<Date | null> {
  const last = await prisma.mfaResetRequest.findFirst({
    where: { parentId, state: "completed" },
    orderBy: { completedAt: "desc" },
    select: { completedAt: true },
  });
  return recentSecurityChange(last?.completedAt);
}

/** Answers 409 with the time and returns true while the wait lasts. Call it after the password and the code are right. */
export async function refusedAfterReset(parentId: string, reply: FastifyReply): Promise<boolean> {
  const until = await waitAfterReset(parentId);
  if (until) await reply.code(409).send({ error: "recent_two_step_reset", retryAt: until.toISOString() });
  return until !== null;
}
