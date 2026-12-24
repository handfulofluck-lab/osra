import type { FastifyInstance, FastifyRequest } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { settleUsChargesSoon } from "../jobs/usChildCharges.js";
import { agreeToUsConsentNotice, completeUsConsents, openUsConsentNotice, usConsentStatus } from "../lib/usChildConsent.js";
import { requireFamily, requireOwner, requireParent } from "../middleware/requireFamily.js";
import { requireVerifiedEmail } from "../middleware/requireVerifiedEmail.js";

/**
 * #1477: the parent's consent for a US child under 13, under `/v1/family/children/:id/us-consent`. The rules are in
 * `lib/usChildConsent.ts`. Withdrawing is the consent route every child has (`POST /children/:id/consent/revoke`).
 */
const AgreeSchema = z.object({ noticeHash: z.string().regex(/^[0-9a-f]{64}$/), agreed: z.literal(true) });
const REFUSAL_STATUS = { consent_step_unavailable: 409, notice_changed: 409, notice_email_failed: 503 } as const;

type AuthedUser = { sub: string; familyId: string };
const childIdOf = (req: FastifyRequest) => (req.params as { id: string }).id;

async function emailOf(parentId: string): Promise<string> {
  return (await prisma.parent.findUniqueOrThrow({ where: { id: parentId }, select: { email: true } })).email;
}

export async function usConsentRoutes(app: FastifyInstance): Promise<void> {
  const path = "/children/:id/us-consent";
  // The owner consents, because the owner is who the store charges. Only a confirmed address proves that our emails arrive.
  const owner = { preHandler: [requireParent, requireOwner, requireVerifiedEmail, requireFamily({ model: "child" })] };

  /** Where this child's consent stands. Any parent may ask; the app only offers the step to the owner. */
  app.get(path, { preHandler: [requireParent, requireFamily({ model: "child" })] }, async (req) => {
    const status = await usConsentStatus(childIdOf(req));
    if (status.state === "confirming") settleUsChargesSoon((req.user as AuthedUser).familyId);
    return status;
  });

  /** Open the notice: we email it and answer with the text to show. */
  app.post(path, owner, async (req, reply) => {
    const { sub: parentId } = req.user as AuthedUser;
    const opened = await openUsConsentNotice({ childId: childIdOf(req), parentId, email: await emailOf(parentId) });
    if (!opened.ok) return reply.code(REFUSAL_STATUS[opened.error]).send({ error: opened.error });
    const { notice, noticeHash } = opened;
    return { notice, noticeHash };
  });

  /** Agree to the text that was shown. A charge that already covers the family completes the consent at once. */
  app.post(`${path}/agree`, owner, async (req, reply) => {
    const parsed = AgreeSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_body" });
    const { sub: parentId, familyId } = req.user as AuthedUser;
    const childId = childIdOf(req);
    const agreed = await agreeToUsConsentNotice({ childId, parentId, email: await emailOf(parentId), noticeHash: parsed.data.noticeHash });
    if (!agreed.ok) return reply.code(REFUSAL_STATUS[agreed.error]).send({ error: agreed.error });
    await completeUsConsents(familyId);
    return usConsentStatus(childId);
  });
}
