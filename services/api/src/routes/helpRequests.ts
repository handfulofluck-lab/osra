import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { isUniqueViolation } from "../lib/alerts.js";
import { assertProcessingAllowed } from "../lib/consent.js";
import {
  claimHelpRequestSlot,
  cleanHelpMessage,
  HELP_REQUEST_MAX_LENGTH,
  HELP_REQUEST_ROLES,
  helpRequestCutoff,
  helpRequestDeleteAfter,
  helpRequestsEnabled,
  helpRequestRecipients,
  messageLength,
  notifyHelpRequest,
  recipientsKey,
} from "../lib/helpRequests.js";
import { authenticateInternalRequest, registerRawBodyParser } from "../lib/internalAuth.js";
import { decryptSnippet, encryptSnippet } from "../lib/snippetVault.js";
import { requireAuth, requireParent } from "../middleware/requireFamily.js";

/** Room for a long message in any script plus the ids; anything larger is refused before it is parsed. */
const SEND_BODY_LIMIT = 16_384;

const SendSchema = z
  .object({
    childId: z.string().min(1).max(64),
    deviceId: z.string().min(1).max(64),
    /** Made by the phone for each tap on Send, so a repeated request can't create a second message. */
    clientRequestId: z.string().uuid(),
    recipientsKey: z.string().regex(/^[0-9a-f]{64}$/),
    message: z.string(),
  })
  .strict();

const TakeBackSchema = z
  .object({
    childId: z.string().min(1).max(64),
    deviceId: z.string().min(1).max(64),
    requestId: z.string().min(1).max(64),
  })
  .strict();

type ParentUser = { sub: string; familyId: string };

/** The signing device, or `null` after the refusal was sent. Only the child's own phone passes. */
async function signedDevice(
  req: FastifyRequest,
  reply: FastifyReply,
  body: { childId: string; deviceId: string },
): Promise<{ id: string; childId: string } | null> {
  const auth = await authenticateInternalRequest(
    (req as { rawBody?: string }).rawBody,
    req.headers["x-familyshield-signature"],
    req.headers as Record<string, string | string[] | undefined>,
  );
  if (!auth.valid) {
    await reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    return null;
  }
  // The service secret signs for ai-engine. No service may speak for a child here.
  if (!auth.device || auth.device.id !== body.deviceId) {
    await reply.code(403).send({ error: "device_only" });
    return null;
  }
  if (auth.device.childId !== body.childId) {
    await reply.code(403).send({ error: "cross_child_forbidden" });
    return null;
  }
  return auth.device;
}

/**
 * The database's answer, not the token's: a co-parent who was removed or made a guardian a moment ago
 * still holds a signed token, and must not read one more message with it.
 */
async function mayReadHelpRequests(user: ParentUser): Promise<boolean> {
  const row = await prisma.parent.findUnique({ where: { id: user.sub }, select: { familyId: true, role: true } });
  return row !== null && row.familyId === user.familyId && HELP_REQUEST_ROLES.includes(row.role);
}

export async function helpRequestRoutes(app: FastifyInstance) {
  registerRawBodyParser(app);

  app.addHook("onSend", async (_req, reply) => {
    reply.header("Cache-Control", "no-store");
  });

  /** What the child's screen needs before it may offer Send: is it on, who will read it, how long it may be. */
  app.get("/recipients", { preHandler: requireAuth }, async (req, reply) => {
    const user = req.user as { role?: string; deviceId?: string };
    if (user.role !== "device" || !user.deviceId) return reply.code(403).send({ error: "device_role_required" });
    if (!helpRequestsEnabled()) return { enabled: false };
    const device = await prisma.device.findUnique({
      where: { id: user.deviceId },
      select: { child: { select: { familyId: true } } },
    });
    if (!device?.child) return reply.code(404).send({ error: "device_not_found" });
    const recipients = await helpRequestRecipients(device.child.familyId);
    return {
      enabled: recipients.length > 0,
      recipients: recipients.map((r) => ({ displayName: r.displayName })),
      recipientsKey: recipientsKey(recipients),
      maxMessageLength: HELP_REQUEST_MAX_LENGTH,
    };
  });

  /** The child tapped Send. 201 (or 200 for a repeat) means the message is stored, and only that. */
  app.post("/internal", { bodyLimit: SEND_BODY_LIMIT }, async (req, reply) => {
    const parsed = SendSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_request" });
    const body = parsed.data;
    const device = await signedDevice(req, reply, body);
    if (!device) return;
    if (!helpRequestsEnabled()) return reply.code(404).send({ error: "help_requests_off" });

    const child = await prisma.child.findUnique({
      where: { id: body.childId },
      select: { id: true, familyId: true, displayName: true },
    });
    if (!child) return reply.code(404).send({ error: "child_not_found" });
    if (!(await assertProcessingAllowed(child.id, reply))) return;

    const message = cleanHelpMessage(body.message);
    if (message === "") return reply.code(400).send({ error: "message_empty" });
    if (messageLength(message) > HELP_REQUEST_MAX_LENGTH) {
      return reply.code(400).send({ error: "message_too_long", maxMessageLength: HELP_REQUEST_MAX_LENGTH });
    }

    const key = { deviceId_clientRequestId: { deviceId: device.id, clientRequestId: body.clientRequestId } };
    const repeated = await prisma.helpRequest.findUnique({ where: key, select: { id: true, createdAt: true } });
    if (repeated) return reply.code(200).send(repeated);

    const recipients = await helpRequestRecipients(child.familyId);
    if (recipients.length === 0 || recipientsKey(recipients) !== body.recipientsKey) {
      return reply.code(409).send({ error: "recipients_changed" });
    }

    let slot;
    try {
      slot = await claimHelpRequestSlot(child.id);
    } catch (err) {
      req.log.error({ err }, "help request limit store unavailable");
      return reply.code(503).send({ error: "try_again" });
    }
    if (!slot.ok) {
      return reply
        .code(429)
        .header("Retry-After", String(slot.retryAfterSeconds))
        .send({ error: "too_many_help_requests", retryAfterSeconds: slot.retryAfterSeconds });
    }

    let created: { id: string; createdAt: Date };
    try {
      created = await prisma.helpRequest.create({
        data: {
          familyId: child.familyId,
          childId: child.id,
          deviceId: device.id,
          clientRequestId: body.clientRequestId,
          messageEncrypted: encryptSnippet(message),
          recipientIds: recipients.map((r) => r.id),
        },
        select: { id: true, createdAt: true },
      });
    } catch (err) {
      if (!isUniqueViolation(err)) throw err;
      const winner = await prisma.helpRequest.findUnique({ where: key, select: { id: true, createdAt: true } });
      if (!winner) throw err;
      return reply.code(200).send(winner);
    }
    await notifyHelpRequest({
      id: created.id,
      familyId: child.familyId,
      childId: child.id,
      childName: child.displayName,
      recipients,
    });
    return reply.code(201).send(created);
  });

  /**
   * The child takes a message back: the row is deleted. It answers the same when there was nothing left to
   * delete, so a repeat after a lost reply is not an error. It works with the feature off and after consent
   * was withdrawn, because it only ever removes data.
   */
  app.post("/internal/take-back", { bodyLimit: 1024 }, async (req, reply) => {
    const parsed = TakeBackSchema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: "invalid_request" });
    const device = await signedDevice(req, reply, parsed.data);
    if (!device) return;
    await prisma.helpRequest.deleteMany({ where: { id: parsed.data.requestId, childId: device.childId } });
    return { deleted: true };
  });

  /** The parent's list. It carries no message: opening one is a separate, logged read. */
  app.get("/", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as ParentUser;
    if (!(await mayReadHelpRequests(user))) return reply.code(403).send({ error: "role_not_allowed" });
    const rows = await prisma.helpRequest.findMany({
      where: { familyId: user.familyId, recipientIds: { has: user.sub }, createdAt: { gt: helpRequestCutoff() } },
      select: { id: true, childId: true, createdAt: true, child: { select: { displayName: true } } },
      orderBy: { createdAt: "desc" },
      take: 200,
    });
    return {
      items: rows.map((r) => ({
        id: r.id,
        childId: r.childId,
        childName: r.child.displayName,
        createdAt: r.createdAt,
        deleteAfter: helpRequestDeleteAfter(r.createdAt),
      })),
    };
  });

  /** One message. Another family, a parent who was not named, a deleted and an expired one all answer 404. */
  app.get("/:id", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as ParentUser;
    if (!(await mayReadHelpRequests(user))) return reply.code(403).send({ error: "role_not_allowed" });
    const { id } = req.params as { id: string };
    const row = await prisma.helpRequest.findFirst({
      where: { id, familyId: user.familyId, recipientIds: { has: user.sub }, createdAt: { gt: helpRequestCutoff() } },
      select: { id: true, childId: true, createdAt: true, messageEncrypted: true, child: { select: { displayName: true } } },
    });
    if (!row) return reply.code(404).send({ error: "help_request_not_found" });
    const message = decryptSnippet(row.messageEncrypted);
    if (message === "") {
      req.log.error({ helpRequestId: row.id }, "help request could not be decrypted");
      return reply.code(500).send({ error: "help_request_unreadable" });
    }
    req.log.info({ helpRequestId: row.id, parentId: user.sub }, "help request read");
    return {
      id: row.id,
      childId: row.childId,
      childName: row.child.displayName,
      createdAt: row.createdAt,
      deleteAfter: helpRequestDeleteAfter(row.createdAt),
      message,
    };
  });

  /** "Delete now", for every parent at once. */
  app.delete("/:id", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as ParentUser;
    if (!(await mayReadHelpRequests(user))) return reply.code(403).send({ error: "role_not_allowed" });
    const { id } = req.params as { id: string };
    const { count } = await prisma.helpRequest.deleteMany({
      where: { id, familyId: user.familyId, recipientIds: { has: user.sub } },
    });
    if (count === 0) return reply.code(404).send({ error: "help_request_not_found" });
    return { deleted: true };
  });
}
