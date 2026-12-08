import type { FastifyInstance } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { raiseAlert } from "../lib/alerts.js";
import { MAX_GROUPED_SEARCH_EVENT_IDS, recordFlaggedSearchAlert } from "../lib/searchAlertWindow.js";
import { registerRawBodyParser, authenticateInternalRequest } from "../lib/internalAuth.js";
import { assertProcessingAllowed } from "../lib/consent.js";
import { requireFamily, requireGuardianRead, requireParent } from "../middleware/requireFamily.js";
import { decryptSnippet, encryptSnippet } from "../lib/snippetVault.js";
import { normalizeSocialMonitoring } from "../lib/ruleSync.js";
import { safeSearchEngineKey } from "../lib/searchAlertPublic.js";

const SearchEventSchema = z.object({
  childId: z.string().min(1),
  deviceId: z.string().optional(),
  engine: z.string().min(1),
  query: z.string().min(1),
  url: z.string().optional(),
  timestamp: z.string().optional(),
});

const YouTubeWatchSchema = z.object({
  childId: z.string().min(1),
  deviceId: z.string().optional(),
  videoId: z.string().min(1),
  title: z.string().min(1),
  channel: z.string().default(""),
  timestamp: z.string().optional(),
});

const SearchHistoryQuerySchema = z.object({
  childId: z.string().min(1),
  eventId: z.string().min(1).optional(),
  eventIds: z
    .string()
    .transform((raw) => raw.split(",").map((s) => s.trim()).filter(Boolean))
    .refine((ids) => ids.length >= 1 && ids.length <= MAX_GROUPED_SEARCH_EVENT_IDS, {
      message: `eventIds must contain between 1 and ${MAX_GROUPED_SEARCH_EVENT_IDS} non-empty IDs`,
    })
    .transform((ids) => [...new Set(ids)])
    .optional(),
  limit: z.coerce.number().int().min(1).max(200).default(50),
});

const AI_TIMEOUT_MS = 5000;
const PREVIEW_MAX_CHARS = 240;

type Severity = "info" | "warning" | "critical";
interface Verdict { flagged: boolean; severity: Severity; concernTypes: string[] }
const SEVERITY_RANK: Record<Severity, number> = { info: 0, warning: 1, critical: 2 };

const SEARCH_LOCAL_PATTERNS: Array<{ pattern: RegExp; concern: string }> = [
  { pattern: /\b((how (to|can I|do I)|ways to|want to)\s+(kill myself|commit suicide|end my life)|suicide methods|painless (ways to die|death|suicide)|ways to die|kill myself)\b/i, concern: "self_harm" },
  { pattern: /\b(buy (guns?|glock|ammo|drugs|weed|fentanyl)|how to make a bomb|pipe bomb)\b/i, concern: "substance_abuse" },
  { pattern: /\b(free porn|hentai|xxx|sex video|nude pics)\b/i, concern: "adult_content" },
  { pattern: /\b(how to hack|ddos tool|dox someone)\b/i, concern: "cyberbullying" },
];

// An explicit first-person action in a search is higher signal than a general reference to self-harm.
// Exclude the narrow exercise-injury phrasing after "hurt/harm myself" without excluding a separate intent match.
const SELF_HARM_SEARCH_INTENT =
  /\b(?:how (?:to|can i|do i)|(?:best|easiest|fastest) ways? to|ways? to|want to)\s+(?:(?:hurt|harm) myself\b(?!\s+less\s+(?:when|while)\s+(?:i\s+)?(?:exercis(?:e|ing)|work(?:ing)?\s+out|train(?:ing)?|stretch(?:ing)?|run(?:ning)?)\b)|end my life\b)/i;

export function localSearchCheck(query: string, context: "search" | "web"): Verdict {
  const concerns = new Set(SEARCH_LOCAL_PATTERNS.filter((p) => p.pattern.test(query)).map((p) => p.concern));
  if (context === "search" && SELF_HARM_SEARCH_INTENT.test(query)) concerns.add("self_harm");
  if (concerns.size === 0) return { flagged: false, severity: "info", concernTypes: [] };
  const severity = concerns.has("self_harm") ? "critical" : "warning";
  return { flagged: true, severity, concernTypes: [...concerns] };
}

function aiVerdictFrom(data: unknown): Verdict | null {
  const d = data as { flagged?: unknown; severity?: unknown; categories?: unknown } | null;
  if (!d || typeof d.flagged !== "boolean") return null;
  const severity: Severity = d.severity === "info" || d.severity === "warning" || d.severity === "critical"
    ? d.severity
    : "warning";
  const categories = (d.categories ?? {}) as Record<string, unknown>;
  const concernTypes = Object.entries(categories)
    .filter(([k, v]) => k !== "safe" && typeof v === "number" && v >= 0.5)
    .sort((a, b) => Number(b[1]) - Number(a[1]))
    .slice(0, 3)
    .map(([k]) => k);
  if (d.flagged && concernTypes.length === 0) concernTypes.push("ai_concern");
  return { flagged: d.flagged, severity, concernTypes };
}

async function analyzeContentWithAi(text: string, context: "search" | "web" = "search", childAge?: number): Promise<Verdict | null> {
  const base = process.env.AI_ENGINE_URL;
  if (!base) return null;
  try {
    const res = await fetch(`${base.replace(/\/$/, "")}/analyze`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ text, context, ...(childAge !== undefined ? { child_age: childAge } : {}) }),
      signal: AbortSignal.timeout(AI_TIMEOUT_MS),
    });
    if (!res.ok) return null;
    return aiVerdictFrom(await res.json());
  } catch {
    return null;
  }
}

/** osra-security#105: the parent's per-app YouTube switch; absent means on, exactly as the agent reads it. */
export function youtubeCollectionEnabled(socialMonitoring: unknown): boolean {
  return normalizeSocialMonitoring(socialMonitoring).youtube !== false;
}

/** #1436: the parent's switch for web search engines; absent means on, exactly as the agent reads it. */
export function webSearchCollectionEnabled(socialMonitoring: unknown): boolean {
  return normalizeSocialMonitoring(socialMonitoring).web_search !== false;
}

export async function contentRoutes(app: FastifyInstance) {
  registerRawBodyParser(app);

  /** Ingest and analyze a search query from web/video search engines (Track 1). */
  app.post("/search-event", async (req, reply) => {
    const rawBody = (req as { rawBody?: string }).rawBody;
    const auth = await authenticateInternalRequest(
      rawBody,
      req.headers["x-familyshield-signature"],
      req.headers as Record<string, string | string[] | undefined>,
    );
    if (!auth.valid) {
      return reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    }

    const parsed = SearchEventSchema.safeParse(req.body);
    if (!parsed.success) {
      return reply.code(400).send({ error: parsed.error.flatten() });
    }

    // osra-security#123: the engine is a known key, never free text; the full URL is not passed on to the alert.
    const { childId, deviceId, query } = parsed.data;
    const engine = safeSearchEngineKey(parsed.data.engine);

    if (auth.device) {
      if (auth.device.childId && auth.device.childId !== childId) {
        return reply.code(400).send({ error: "cross_child_content_forbidden" });
      }
      if (deviceId && deviceId !== auth.device.id) {
        return reply.code(400).send({ error: "device_mismatch" });
      }
    }

    const child = await prisma.child.findUnique({
      where: { id: childId },
      select: {
        id: true,
        familyId: true,
        birthYear: true,
        displayName: true,
        ruleSet: { select: { socialMonitoring: true } },
      },
    });
    if (!child) return reply.code(404).send({ error: "child_not_found" });
    // ADR-0008 §2b: withdrawal of consent stops collection.
    if (!(await assertProcessingAllowed(childId, reply))) return;
    // osra-security#105: the parent's YouTube switch is checked here, not only on the phone, so a send that was
    // queued or retried after the switch went off never reaches the analyzer and is never stored. Same default as
    // the agent (RuleRepository.socialMonitoringEnabled): no stored value means on.
    if (engine.toLowerCase() === "youtube" && !youtubeCollectionEnabled(child.ruleSet?.socialMonitoring)) {
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [], collected: false });
    }
    // #1436: web search engines (Google, Bing, …) sit under the parent's `web_search` switch, checked here for the
    // same reason as YouTube's above. Absent means on, as on the phone.
    if (engine.toLowerCase() !== "youtube" && !webSearchCollectionEnabled(child.ruleSet?.socialMonitoring)) {
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [], collected: false });
    }

    const childAge = child.birthYear
      ? new Date().getFullYear() - child.birthYear
      : undefined;

    const modelVerdict = await analyzeContentWithAi(query, "search", childAge);
    const localVerdict = localSearchCheck(query, "search");
    let verdict = localVerdict;
    if (modelVerdict?.flagged) {
      verdict = modelVerdict;
      if (localVerdict.flagged) {
        verdict = {
          flagged: true,
          severity: SEVERITY_RANK[localVerdict.severity] > SEVERITY_RANK[modelVerdict.severity]
            ? localVerdict.severity
            : modelVerdict.severity,
          concernTypes: [...new Set([...modelVerdict.concernTypes, ...localVerdict.concernTypes])],
        };
      }
    }
    const appKey = `search:${engine.toLowerCase()}`;
    const previewCipher = encryptSnippet(query.slice(0, PREVIEW_MAX_CHARS));
    if (!verdict.flagged) {
      // #1305 item 4 (Karim's Monday plan, test row K4): every YouTube search shows in the parent's Social tab as
      // "Searched: …", not only the concerning ones. It is stored encrypted like a flagged one, at `info`, and
      // raises no alert. Other engines keep the flagged-only rule until a plan asks for them.
      if (engine.toLowerCase() === "youtube") {
        await prisma.socialEvent.create({
          data: { childId, app: appKey, contact: engine, severity: "info", previewCipher, concernTypes: [] },
        });
      }
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [] });
    }

    // Encrypt flagged query in snippet vault
    const socialEvent = await prisma.socialEvent.create({
      data: {
        childId,
        app: appKey,
        contact: engine,
        severity: verdict.severity,
        previewCipher,
        concernTypes: verdict.concernTypes,
      },
    });

    // #1517: link the search alert to its encrypted SocialEvent vault row(s), including any
    // subsequent flagged searches throttled inside the 5-minute window, while keeping Alert
    // text/metadata and lock-screen push completely free of search words.
    const effectiveDeviceId = deviceId ?? auth.device?.id;
    const alertOutcome = await recordFlaggedSearchAlert({
      childId,
      familyId: child.familyId,
      deviceId: effectiveDeviceId,
      engine,
      severity: verdict.severity,
      concernTypes: verdict.concernTypes,
      childName: child.displayName,
      sourceEventId: socialEvent?.id,
    });

    return reply.code(201).send({
      flagged: true,
      severity: verdict.severity,
      concernTypes: verdict.concernTypes,
      alertId: alertOutcome.alertId,
      ...(socialEvent?.id ? { socialEventId: socialEvent.id } : {}),
      throttled: alertOutcome.throttled,
    });
  });

  /** Ingest and analyze YouTube watch events (Track 1). */
  app.post("/youtube-watch", async (req, reply) => {
    const rawBody = (req as { rawBody?: string }).rawBody;
    const auth = await authenticateInternalRequest(
      rawBody,
      req.headers["x-familyshield-signature"],
      req.headers as Record<string, string | string[] | undefined>,
    );
    if (!auth.valid) {
      return reply.code(401).send({ error: "invalid_signature", reason: auth.reason });
    }

    const parsed = YouTubeWatchSchema.safeParse(req.body);
    if (!parsed.success) {
      return reply.code(400).send({ error: parsed.error.flatten() });
    }

    const { childId, deviceId, videoId, title, channel } = parsed.data;

    if (auth.device) {
      if (auth.device.childId && auth.device.childId !== childId) {
        return reply.code(400).send({ error: "cross_child_content_forbidden" });
      }
      if (deviceId && deviceId !== auth.device.id) {
        return reply.code(400).send({ error: "device_mismatch" });
      }
    }

    const child = await prisma.child.findUnique({
      where: { id: childId },
      select: { id: true, familyId: true, birthYear: true, displayName: true },
    });
    if (!child) return reply.code(404).send({ error: "child_not_found" });
    // ADR-0008 §2b: withdrawal of consent stops collection.
    if (!(await assertProcessingAllowed(childId, reply))) return;

    const verdict = (await analyzeContentWithAi(title, "web")) ?? localSearchCheck(title, "web");
    if (!verdict.flagged) {
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [] });
    }

    const previewCipher = encryptSnippet(`[YouTube] ${title} (Channel: ${channel})`.slice(0, PREVIEW_MAX_CHARS));
    await prisma.socialEvent.create({
      data: {
        childId,
        app: "youtube",
        contact: channel,
        severity: verdict.severity,
        previewCipher,
        concernTypes: verdict.concernTypes,
      },
    });

    const effectiveDeviceId = deviceId ?? auth.device?.id;

    const alert = await raiseAlert({
      childId,
      familyId: child.familyId,
      deviceId: effectiveDeviceId,
      severity: verdict.severity,
      category: "ai_concern",
      title: `YouTube video flagged: ${title.slice(0, 40)}`,
      body: `A video with sensitive content was opened on YouTube (${channel})`,
      bodyKey: "alertBodyYouTubeFlagged",
      params: { channel },
      metadata: { videoId, channel, concernTypes: verdict.concernTypes },
      childName: child.displayName,
    });

    return reply.code(201).send({
      flagged: true,
      severity: verdict.severity,
      concernTypes: verdict.concernTypes,
      alertId: alert.id,
    });
  });

  /** Parent-facing flagged search queries listing (Track 1 & 2). */
  app.get(
    "/searches",
    { preHandler: [requireParent, requireGuardianRead("social"), requireFamily({ param: "childId", model: "child", source: "query" })] },
    async (req, reply) => {
      const parsed = SearchHistoryQuerySchema.safeParse(req.query ?? {});
      if (!parsed.success) return reply.code(400).send({ error: parsed.error.flatten() });
      const q = parsed.data;

      const rows = await prisma.socialEvent.findMany({
        where: {
          childId: q.childId,
          app: { startsWith: "search:" },
          // #1305 item 4: unflagged YouTube searches are stored for the Social tab; this list stays the flagged one.
          severity: { not: "info" },
          ...(q.eventId ? { id: q.eventId } : q.eventIds ? { id: { in: q.eventIds } } : {}),
        },
        orderBy: { createdAt: "desc" },
        take: q.limit,
      });

      const items = rows.map((row) => ({
        id: row.id,
        engine: row.app.replace(/^search:/, ""),
        query: decryptSnippet(row.previewCipher),
        severity: row.severity,
        concernTypes: row.concernTypes,
        createdAt: row.createdAt,
      }));

      return { items };
    },
  );
}
