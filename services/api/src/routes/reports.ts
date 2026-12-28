import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { guardianPermissions, requireFamily, requireGuardianRead, requireParent } from "../middleware/requireFamily.js";
import { computeWellbeingScore, currentIsoWeek, summarizeChildActivity } from "../lib/activitySummary.js";
import { buildChildInsights } from "../lib/insightsV2.js";
import { readFamilyUsageCalendar, usageSeriesReport, webHistory } from "../lib/usageModel.js";
import { siteNamesEnabled } from "../lib/siteNames.js";

const ActivityReportQuerySchema = z.object({
  childId: z.string().min(1),
  from: z.string().datetime().optional(),
  to: z.string().datetime().optional(),
  type: z.enum(["url", "app_usage", "call", "sms", "lock_period"]).optional(),
  limit: z.coerce.number().int().min(1).max(1000).default(200),
});

const SummaryQuerySchema = z.object({
  childId: z.string().min(1),
  days: z.coerce.number().int().min(1).max(90).default(7),
});

const UsageQuerySchema = z.object({
  childId: z.string().min(1),
  days: z.coerce.number().int().min(1).max(366).default(7),
});

const WebQuerySchema = z.object({
  childId: z.string().min(1),
  days: z.coerce.number().int().min(1).max(90).default(7),
  limit: z.coerce.number().int().min(1).max(1000).default(200),
  blocked: z.enum(["true", "false"]).optional(),
  domain: z.string().min(1).max(253).optional(),
});

const WellbeingQuerySchema = z.object({
  week: z.string().regex(/^\d{4}-W\d{2}$/).optional(),
});

export async function reportsRoutes(app: FastifyInstance) {
  /** Persisted device activity for a child, newest first, family-scoped (#4). */
  app.get("/activity", { preHandler: [requireParent, requireGuardianRead("social"), requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = ActivityReportQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const q = parsed.data;
    const siteNames = siteNamesEnabled();
    const rows = await prisma.activityEvent.findMany({
      where: {
        childId: q.childId,
        ...(q.type ? { type: q.type } : {}),
        // Claude's finding-5 ruling, read side (Fable's blocker C): while the flag is off **no** `url`
        // row is returned, blocked or not. A row written before the gate existed must not leak here.
        ...(siteNames ? {} : { NOT: { type: "url" } }),
        ...(q.from || q.to
          ? { ts: { ...(q.from ? { gte: new Date(q.from) } : {}), ...(q.to ? { lte: new Date(q.to) } : {}) } }
          : {}),
      },
      orderBy: { ts: "desc" },
      take: q.limit,
    });
    return { items: rows };
  });

  /** Aggregated window summary: app minutes, top apps, urls, blocked domains, calls/SMS (#4). */
  app.get("/summary", { preHandler: [requireParent, requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = SummaryQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const summary = await summarizeChildActivity(parsed.data.childId, parsed.data.days, { siteNames: siteNamesEnabled() });
    // ADR-0014 amendment, decision 5's exception: the counts stay for every family adult, but domain
    // names are browsing content, and `GET /v1/reports/web?blocked=true` already refuses a guardian
    // without `social`. The same reader must not get them here instead.
    const perms = await guardianPermissions(req);
    const body: Record<string, unknown> = { ...summary };
    if (perms !== null && !perms.includes("social")) delete body.topBlockedDomains;
    return { childId: parsed.data.childId, days: parsed.data.days, ...body };
  });

  /**
   * Insights v2 (#1305 item 14): per-category rollups, per-app usage, daily trend line,
   * daily + per-app limit rings, and chronological timeline for a child.
   */
  app.get("/insights", { preHandler: [requireParent, requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = SummaryQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const perms = await guardianPermissions(req);
    const includeSocial = perms === null || perms.includes("social");
    return buildChildInsights(parsed.data.childId, parsed.data.days, {
      siteNames: siteNamesEnabled(),
      includeSocial,
    });
  });

  /**
   * Phase 2c: per-day screen time from the durable rollup (`AppUsageDaily`), oldest first, with the
   * per-app split — the data behind the parent app's daily/weekly trend charts. Does not touch Redis.
   */
  app.get("/usage", { preHandler: [requireParent, requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = UsageQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const calendar = await readFamilyUsageCalendar(parsed.data.childId);
    const { series: days, archiveTail, archiveOverlaps, totalMinutes } = await usageSeriesReport(
      parsed.data.childId,
      parsed.data.days,
      new Date(),
      calendar,
    );
    return {
      childId: parsed.data.childId,
      days: parsed.data.days,
      totalMinutes,
      series: days,
      archiveOverlaps,
      ...(archiveTail ? { archiveTail } : {}),
    };
  });

  /** Phase 2c: browsing history from `WebVisit`, newest first, filterable by blocked/domain. */
  app.get("/web", { preHandler: [requireParent, requireGuardianRead("social"), requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = WebQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const q = parsed.data;
    // Under the ruling there is no address to show while the flag is off — no visit, blocked or not
    // (Fable's blocker C). The blocked attempt reaches the parent through its alert, as a count.
    // Same shape as the normal reply: the parent app reads `childId` and `days`, and an off state must
    // look like an empty list, not a malformed one (Fable, point 3).
    if (!siteNamesEnabled()) return { childId: q.childId, days: q.days, items: [] };
    const items = await webHistory(q.childId, q.days, q.limit, {
      blockedOnly: q.blocked === "true",
      domain: q.domain,
    });
    return { childId: q.childId, days: q.days, items };
  });

  /** Computed 0-100 wellbeing score for the trailing week, with penalty breakdown (#28). */
  app.get("/wellbeing/:childId", { preHandler: [requireParent, requireFamily({ param: "childId", model: "child" })] }, async (req, reply) => {
    const parsed = WellbeingQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const { childId } = req.params as { childId: string };
    const week = parsed.data.week ?? currentIsoWeek();
    return computeWellbeingScore(childId, week);
  });
}
