import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { guardianPermissions, requireFamily, requireGuardianRead, requireParent } from "../middleware/requireFamily.js";
import { computeWellbeingScore, currentIsoWeek, summarizeChildActivity } from "../lib/activitySummary.js";
import { buildChildInsights } from "../lib/insightsV2.js";
import { readFamilyUsageCalendar, usageSeriesReport, webHistory } from "../lib/usageModel.js";
import { blockedSiteNamesEnabled, siteNamesEnabled } from "../lib/siteNames.js";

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
    const blockedSiteNames = blockedSiteNamesEnabled();
    const urlFilter = siteNames
      ? {}
      : blockedSiteNames
        ? q.type === "url"
          ? { payload: { path: ["blocked"], equals: true } }
          : { OR: [{ type: { not: "url" } }, { type: "url", payload: { path: ["blocked"], equals: true } }] }
        : { NOT: { type: "url" } };
    const rows = await prisma.activityEvent.findMany({
      where: {
        childId: q.childId,
        ...(q.type ? { type: q.type } : {}),
        // While both flags are off **no** `url` row is returned. When only `BLOCKED_SITE_NAMES_ENABLED`
        // is on, only blocked `url` rows may be returned; visited (unblocked) sites stay hidden.
        ...urlFilter,
        ...(q.from || q.to
          ? { ts: { ...(q.from ? { gte: new Date(q.from) } : {}), ...(q.to ? { lte: new Date(q.to) } : {}) } }
          : {}),
      },
      orderBy: { ts: "desc" },
      take: q.limit,
    });
    const items = siteNames
      ? rows
      : rows.filter((row) => {
          if (row.type !== "url") return true;
          if (!blockedSiteNames) return false;
          const payload = row.payload as Record<string, unknown> | null;
          return payload?.blocked === true;
        });
    return { items };
  });

  /** Aggregated window summary: app minutes, top apps, urls, blocked domains, calls/SMS (#4). */
  app.get("/summary", { preHandler: [requireParent, requireFamily({ param: "childId", model: "child", source: "query" })] }, async (req, reply) => {
    const parsed = SummaryQuerySchema.safeParse(req.query ?? {});
    if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
    const summary = await summarizeChildActivity(parsed.data.childId, parsed.data.days, {
      siteNames: siteNamesEnabled(),
      blockedSiteNames: blockedSiteNamesEnabled(),
    });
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
      blockedSiteNames: blockedSiteNamesEnabled(),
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
    const siteNames = siteNamesEnabled();
    const blockedSiteNames = blockedSiteNamesEnabled();
    if (!blockedSiteNames) return { childId: q.childId, days: q.days, items: [] };
    if (!siteNames && q.blocked === "false") return { childId: q.childId, days: q.days, items: [] };
    const blockedOnly = !siteNames || q.blocked === "true";
    const rawItems = await webHistory(q.childId, q.days, q.limit, {
      blockedOnly,
      domain: q.domain,
    });
    const items = blockedOnly ? rawItems.filter((row) => row.blocked === true) : rawItems;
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
