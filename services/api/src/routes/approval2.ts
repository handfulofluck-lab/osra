import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { requireParent } from "../middleware/requireFamily.js";
import type { ParentSessionClaims } from "../lib/sessions.js";
import { approval2CopyFor } from "../lib/approval2Copy.js";
import {
  APPROVAL2_SURFACES,
  approval2Offered,
  approval2History,
  approval2Revision,
  currentApproval2State,
  recordApproval2Choice,
} from "../lib/approval2Consent.js";
import { consentCopyFor } from "../lib/consentCopy.js";
import { aiLearningCollectionReleased } from "../lib/marketGate.js";
import { AI_IMPROVEMENT_PURPOSE, currentConsents } from "../lib/parentConsent.js";
import { TRAINING_INTAKE_PATH_AVAILABLE } from "../lib/trainingIntakeGate.js";

/**
 * #1373 (Legal Pack WP3, Schedule 3.4 / 3.6 / 3.7):
 * Independent Approval 2 (Optional Expanded AI Model Learning Consent) routes mounted under `/v1/me`.
 *
 * - `GET  /v1/me/consents/approval2`         — verbatim Screen B copy + parent's current Approval 2 state
 * - `POST /v1/me/consents/approval2`         — append a `consent` / `decline` / `withdraw` event
 * - `POST /v1/me/consents/approval2/withdraw` — take every yes back: no text version, no tick, no update, no confirmed
 *   address needed. An app that is too old for everything else can still send it (`lib/clientHeader.ts`).
 * - `GET  /v1/me/consents/approval2/history` — append-only Approval 2 audit history for this parent
 *
 * Declining or withdrawing never alters Approval 1 (`terms_privacy`) or unrelated core features.
 * `trainingIntakeAvailable` is permanently `false` (E-04: no training intake path exists).
 */

type AuthedUser = ParentSessionClaims & { sub: string; familyId: string };

const QuerySchema = z.object({
  childId: z.string().min(1).max(64).optional(),
  locale: z.string().min(2).max(16).optional(),
});

const WriteApproval2Schema = z.object({
  action: z.enum(["consent", "decline", "withdraw"]),
  noticeVersion: z.string().min(1).max(64),
  revision: z.string().min(1).max(64).optional(),
  locale: z.string().min(2).max(16).optional(),
  checkboxChecked: z.boolean().optional(),
  childId: z.string().min(1).max(64).nullable().optional(),
  surface: z.enum(APPROVAL2_SURFACES).default("settings_privacy_ai_learning"),
  requiresEnhancedVerification: z.boolean().optional(),
});

/** Everything is optional, and an unknown language falls back: nothing in the body may stand between a parent and "off". */
const WithdrawSchema = z.object({
  locale: z.string().min(2).max(16).optional().catch(undefined),
}).catch({});

export async function approval2Routes(app: FastifyInstance) {
  app.get("/consents/approval2", { preHandler: requireParent }, async (req, reply) => {
    const parsed = QuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const childId = parsed.data.childId ?? null;
    if (childId !== null) {
      const child = await prisma.child.findUnique({
        where: { id: childId },
        select: { id: true, familyId: true },
      });
      if (!child || child.familyId !== user.familyId) {
        return reply.code(404).send({ error: "child_not_found" });
      }
    }
    reply.header("cache-control", "no-store");
    const copy = approval2CopyFor(parsed.data.locale);
    // First the revision: a choice made between the two reads refuses a yes instead of letting an old page through.
    const revision = await approval2Revision(user.sub);
    const current = await currentApproval2State(user.sub, childId);
    const parent = await prisma.parent.findUnique({
      where: { id: user.sub },
      select: { role: true, family: { select: { region: true, timezone: true, timezoneSource: true } } },
    });
    const earlier = (await currentConsents(user.sub))[AI_IMPROVEMENT_PURPOSE];
    return {
      // False: the app shows no way to say yes. A parent with an active yes can still withdraw it.
      offered: approval2Offered(parent?.family, parent?.role),
      // False: a yes is saved and waits, and the app says so. Nothing is stored for AI learning yet.
      collecting: aiLearningCollectionReleased(),
      copy,
      current,
      // A yes sends it back: `approval2_changed` when the parent chose something else in the meantime.
      revision,
      // A yes to the retired short box. It is no yes to this text; the app shows it only to turn it off, with
      // `POST /v1/me/consents/approval2/withdraw`, which ends both.
      earlierYes: earlier?.granted ? { textVersion: consentCopyFor(parsed.data.locale, process.env, true).textVersion } : null,
      trainingIntakeAvailable: TRAINING_INTAKE_PATH_AVAILABLE,
    };
  });

  app.post("/consents/approval2", { preHandler: requireParent }, async (req, reply) => {
    const parsed = WriteApproval2Schema.safeParse(req.body);
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const clientVersion = (req as unknown as { client?: { version?: string } }).client?.version ?? null;
    const parent = await prisma.parent.findUnique({ where: { id: user.sub }, select: { role: true } });
    const result = await recordApproval2Choice({
      parentId: user.sub,
      familyId: user.familyId,
      role: parent?.role,
      childId: parsed.data.childId ?? null,
      action: parsed.data.action,
      noticeVersion: parsed.data.noticeVersion,
      revision: parsed.data.revision,
      locale: parsed.data.locale,
      checkboxChecked: parsed.data.checkboxChecked,
      surface: parsed.data.surface,
      clientVersion,
      requiresEnhancedVerification: parsed.data.requiresEnhancedVerification,
    });
    if (!result.ok) {
      return reply.code(result.statusCode).send({ error: result.reason });
    }
    const ev = result.event;
    return reply.code(201).send({
      id: ev.id,
      consentId: ev.consentId,
      eventType: ev.eventType,
      childId: ev.childId,
      state: ev.state,
      noticeVersion: ev.noticeVersion,
      noticeHash: ev.noticeHash,
      locale: ev.locale,
      awsRegion: ev.awsRegion,
      retentionPolicy: ev.retentionPolicy,
      modelRightsDisclosed: ev.modelRightsDisclosed,
      verificationMethod: ev.verificationMethod,
      verificationStatus: ev.verificationStatus,
      intakeStoppedAt: ev.intakeStoppedAt,
      surface: ev.surface,
      at: ev.createdAt,
      trainingIntakeAvailable: TRAINING_INTAKE_PATH_AVAILABLE,
    });
  });

  app.post("/consents/approval2/withdraw", { preHandler: requireParent }, async (req, reply) => {
    const user = req.user as AuthedUser;
    const result = await recordApproval2Choice({
      parentId: user.sub,
      familyId: user.familyId,
      role: null,
      action: "withdraw",
      endsEarlierYes: true,
      locale: WithdrawSchema.parse(req.body ?? {}).locale,
      surface: "settings_privacy_ai_learning",
      clientVersion: (req as unknown as { client?: { version?: string } }).client?.version ?? null,
    });
    if (!result.ok) return reply.code(result.statusCode).send({ error: result.reason });
    return { state: result.event.state, at: result.event.createdAt };
  });

  app.get("/consents/approval2/history", { preHandler: requireParent }, async (req, reply) => {
    const parsed = QuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const user = req.user as AuthedUser;
    const childId = parsed.data.childId;
    if (childId !== undefined) {
      const child = await prisma.child.findUnique({
        where: { id: childId },
        select: { id: true, familyId: true },
      });
      if (!child || child.familyId !== user.familyId) {
        return reply.code(404).send({ error: "child_not_found" });
      }
    }
    const items = await approval2History(user.sub, childId);
    return {
      items,
      trainingIntakeAvailable: TRAINING_INTAKE_PATH_AVAILABLE,
    };
  });
}
