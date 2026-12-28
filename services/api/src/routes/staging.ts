import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { requireFamily, requireParent, requirePermission } from "../middleware/requireFamily.js";
import { AUTH_RATE_LIMIT } from "../lib/rateLimits.js";
import { markEmailVerifiedForStagingFixture } from "../lib/emailVerification.js";
import { stagingEmailVerificationFixtureEnabled } from "../lib/stagingEmailVerification.js";
import { stagingUpdateChannelEnabled } from "../lib/stagingUpdateChannel.js";

const UpdateChannel = z.object({ channel: z.enum(["stable", "test"]) }).strict();

/**
 * #1319 Task 6: staging-only QA fixtures. Every route here answers a plain 404 unless its switch holds
 * (see `lib/stagingEmailVerification.ts`), so a production server looks exactly as if the route did not
 * exist. server.ts also registers this module only when the switch holds at boot.
 */
export async function stagingRoutes(app: FastifyInstance) {
  app.put("/devices/:id/update-channel", {
    onRequest: async (_req, reply) => {
      if (!stagingUpdateChannelEnabled()) return reply.code(404).send({ error: "not_found" });
    },
    preHandler: [requireParent, requirePermission("devices"), requireFamily({ model: "device", hidePending: true })],
    config: { rateLimit: AUTH_RATE_LIMIT },
  }, async (req, reply) => {
    if (!stagingUpdateChannelEnabled()) return reply.code(404).send({ error: "not_found" });
    const parsed = UpdateChannel.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_update_channel" });
    const { id } = req.params as { id: string };
    const { sub: parentId } = req.user as { sub: string };
    const { device } = req as unknown as { device: { child: { familyId: string } } };
    const { channel } = parsed.data;
    const { count } = await prisma.device.updateMany({
      where: { id, pairedAt: { not: null }, child: { familyId: device.child.familyId } },
      data: { updateChannel: channel === "test" ? "test" : null },
    });
    if (count !== 1) return reply.code(404).send({ error: "not_found" });
    req.log.info({ parentId, deviceId: id, channel }, "staging device update channel selected");
    return reply.code(200).send({ channel });
  });

  app.post("/email-verification/verify", {
    // The switch is checked before authentication, so a disabled server never reveals the route.
    onRequest: async (_req, reply) => {
      if (!stagingEmailVerificationFixtureEnabled()) {
        return reply.code(404).send({ error: "not_found" });
      }
    },
    preHandler: requireParent,
    config: { rateLimit: AUTH_RATE_LIMIT },
  }, async (req, reply) => {
    // Re-checked after authentication, in case the environment changed in between.
    if (!stagingEmailVerificationFixtureEnabled()) return reply.code(404).send({ error: "not_found" });
    // Only the signed-in parent's own account: there is no body and no account selector.
    const { sub } = req.user as { sub: string };
    const result = await markEmailVerifiedForStagingFixture(sub);
    if (result === "missing") return reply.code(401).send({ error: "session_revoked" });
    req.log.warn("staging email verification fixture used");
    return reply.code(200).send({ emailVerified: true });
  });
}
