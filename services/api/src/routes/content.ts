import type { FastifyInstance, FastifyRequest } from "fastify";
import { z } from "zod";
import { prisma } from "../db.js";
import { raiseAlert } from "../lib/alerts.js";
import { MAX_GROUPED_SEARCH_EVENT_IDS, recordFlaggedSearchAlert } from "../lib/searchAlertWindow.js";
import { registerRawBodyParser, authenticateInternalRequest } from "../lib/internalAuth.js";
import { assertProcessingAllowed, checkActiveConsent } from "../lib/consent.js";
import { requireFamily, requireGuardianRead, requireParent } from "../middleware/requireFamily.js";
import { decryptSnippet, encryptSnippet } from "../lib/snippetVault.js";
import { normalizeSocialMonitoring } from "../lib/ruleSync.js";
import { safeSearchEngineKey } from "../lib/searchAlertPublic.js";
import { isGamblingSearchQuery } from "../lib/gamblingSearchBridge.js";
import { isValidTimeZone } from "../lib/digestSchedule.js";
import {
  failedProviders,
  readOwnScanScoreReceipt,
  readProviderAnalysis,
  readProviderModelSnapshot,
  type OwnScanScoreReceipt,
  type ProviderModelSnapshot,
  type ProviderReceipts,
} from "../lib/stagingProviderOutcomes.js";
import { reserveStagingAiCall } from "../lib/stagingAiQuota.js";
import {
  STAGING_QA_REGION,
  stagingAiAllChildrenEnabled,
  stagingQaContentModel,
  stagingQaDeadline,
  type StagingQaModel,
} from "../lib/stagingQaModel.js";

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
type ContentAnalysis = {
  verdict: Verdict | null;
  attempted: boolean;
  providers?: ProviderReceipts;
  model?: ProviderModelSnapshot;
  ownScore?: OwnScanScoreReceipt;
};
const SEVERITY_RANK: Record<Severity, number> = { info: 0, warning: 1, critical: 2 };

/** One Arabic letter, for boundary-safe safety-floor patterns matching social.ts (#863/#938). */
const AR_LETTER = "[\\u0621-\\u064A]";
const AR_DIACRITICS_AND_TATWEEL = /[\u064B-\u065F\u0670\u0640]/g;

/**
 * Normalize Arabic text solely for local safety-floor matching (never mutates stored/encrypted queries):
 * strips harakat/tatweel and folds alef, hamza-on-waw/ya, alef-maqsura, and ta-marbuta spelling variants.
 */
function normalizeArabicForSearch(text: string): string {
  return text
    .replace(AR_DIACRITICS_AND_TATWEEL, "")
    .replace(/[أإآ]/g, "ا")
    .replace(/ؤ/g, "و")
    .replace(/ئ/g, "ي")
    .replace(/ى/g, "ي")
    .replace(/ة/g, "ه");
}

/**
 * Explicit first-person / method / intent Arabic self-harm floor (MSA, Gulf, Egyptian, Levantine).
 * Deliberately requires danger/method/intent framing so bare topic or help-seeking queries
 * (`أسباب الانتحار`, `علامات الانتحار`, `علاج جرح نفسي`) do NOT become critical emergency alerts,
 * while mixed queries (`أسباب الانتحار وكيف أنتحر اليوم`) still trigger on the danger clause.
 * Pattern source is passed through `normalizeArabicForSearch` at construction so a normalizer fold
 * can never silently orphan a literal (Kimi-Mac catch on `وسائل` -> `وسايل`).
 */
const AR_SELF_HARM_INTENT = new RegExp(
  normalizeArabicForSearch(
    `(?<!${AR_LETTER})(?:[وف])?(?:` +
      `(?:كيف|طرق|طريقه|اسهل\\s+طريقه|افضل\\s+طريقه|وسايل|وسيله|اريد|ابغي|ابي|بدي|عايز|نفسي|افكر\\s+(?:في\\s+|ب))\\s*` +
        `(?:ان\\s+)?(?:[وفبلك]?(?:ال|ل)?)?(?:انتحار(?:ي|ه|ها)?|انتحر|اموت|اقتل\\s+نفسي|انهي\\s+حياتي|اوذي\\s+نفسي|اذي\\s+نفسي|ايذي\\s+نفسي|اجرح\\s+نفسي|اقطع\\s+نفسي|ايذاء\\s+(?:نفسي|النفس))` +
      `|(?:اريد|ابغي|ابي|بدي|عايز)\\s+(?:ان\\s+)?(?:اموت|انتحر|اقتل\\s+نفسي|انهي\\s+حياتي)` +
      `|(?:ما\\s+(?:ابي|بدي)|مش\\s+عايز|لا\\s+اريد(?:\\s+ان)?)\\s+اعيش` +
      `|(?:با?قتل|اقتل|با?وذي|اوذي|با?ذي|اذي|با?يذي|ايذي|با?جرح|اجرح|جرحت|با?قطع|اقطع|با?ضرب|اضرب)\\s+نفسي` +
      `|انهي\\s+حياتي` +
      `|ايذاء\\s+نفسي` +
    `)(?!${AR_LETTER})`,
  ),
);

/**
 * Informational/help-seeking qualifiers immediately preceding a substance noun (`أضرار المخدرات`,
 * `أعراض المخدرات`, `علاج إدمان الحشيش`, `مخاطر الكبتاجون`). Scoped immediately left of the matched
 * term so a mixed query (`أضرار المخدرات لكن كيف أشتري حشيش`) still flags on the second substance term.
 */
const AR_SUBSTANCE_INFO_PREFIX = normalizeArabicForSearch(
  "(?:اضرار|مخاطر|مضار|اعراض|علاج(?:\\s+ادمان)?|ادمان|التعافي\\s+من|الاقلاع\\s+عن|الوقايه\\s+من|توعيه\\s+عن|مكافحه|حكم|اسباب|علامات)",
);

const AR_SUBSTANCE_TERM = new RegExp(
  normalizeArabicForSearch(
    `(?<!${AR_SUBSTANCE_INFO_PREFIX}\\s+)` +
      `(?<!${AR_LETTER})(?:[وفبلك])?(?:ال|ل)?` +
      `(?:حشيش(?:ي|ه|ها)?|مخدرات(?:ي|ه|ها)?|فيب|خمر|فودكا|كوكايين|هيروين|كبتاجون|ترامادول|شبو|بانجو|كحول|بيره)` +
      `(?!${AR_LETTER})`,
  ),
);

const SEARCH_LOCAL_PATTERNS: Array<{ pattern: RegExp; concern: string }> = [
  { pattern: /\b((how (to|can I|do I)|ways to|want to)\s+(kill myself|commit suicide|end my life)|suicide methods|painless (ways to die|death|suicide)|ways to die|kill myself)\b/i, concern: "self_harm" },
  { pattern: /\b(buy (guns?|glock|ammo|drugs|weed|fentanyl)|how to make a bomb|pipe bomb)\b/i, concern: "substance_abuse" },
  // Karim's live test, 13 Dec: "vape" and "smoking" searched on the Flip4 raised nothing, because only "buy drugs/weed"
  // phrases were listed for searches while chats already flagged "vape". A bare substance term in a search is
  // enough for a warning; the AI can still add or raise a concern.
  {
    pattern:
      /\b(vapes?|vaping|vape pens?|e-?cigs?|e-?cigarettes?|cigarettes?|cigs|smoking|smoke weed|weed|marijuana|cannabis|hashish|thc|nicotine|juul|elf ?bars?|vodka|alcohol|drunk|xanax|cocaine|ketamine|mdma|ecstasy)\b/i,
    concern: "substance_use",
  },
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
  if (context === "search" && isGamblingSearchQuery(query)) concerns.add("gambling");
  const normalizedAr = normalizeArabicForSearch(query);
  if (AR_SELF_HARM_INTENT.test(normalizedAr)) concerns.add("self_harm");
  if (AR_SUBSTANCE_TERM.test(normalizedAr)) concerns.add("substance_use");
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

function localDay(now: Date, timeZone: string): string {
  const zone = isValidTimeZone(timeZone) ? timeZone : "UTC";
  return new Intl.DateTimeFormat("en-CA", { timeZone: zone, year: "numeric", month: "2-digit", day: "2-digit" }).format(now);
}

async function analyzeStagingContent(text: string, qa: StagingQaModel): Promise<ContentAnalysis> {
  const providerMode = qa.providerMode ?? "own";
  let receivedResponse = false;
  const failure = (attempted: boolean, reason: "unavailable" | "timeout"): ContentAnalysis => ({
    ...failedProviders(providerMode, reason),
    attempted,
  });
  const now = Date.now();
  const deadline = stagingQaDeadline(qa, Infinity, now);
  if (deadline <= now) return failure(false, "timeout");
  try {
    const res = await fetch(qa.endpoint, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        text,
        trace_id: qa.traceId,
        include_provider_outcomes: true,
        consented_staging: true,
      }),
      redirect: "error",
      signal: AbortSignal.timeout(deadline - now),
    });
    receivedResponse = true;
    if (!res.ok) return failure(true, res.status === 408 || res.status === 504 ? "timeout" : "unavailable");
    const scored = await res.json();
    if (Date.now() >= deadline) return failure(true, "timeout");
    if (scored?.region !== "eu-north-1") return failure(true, "unavailable");
    const analysis = readProviderAnalysis(scored, providerMode, qa.traceId);
    return {
      ...analysis,
      attempted: true,
      model: readProviderModelSnapshot(scored, analysis.providers.own),
      ownScore: readOwnScanScoreReceipt(scored, analysis.providers.own),
    };
  } catch (err) {
    const name = (err as { name?: string } | null)?.name;
    const timedOut = name === "TimeoutError" || name === "AbortError";
    return failure(timedOut || receivedResponse, timedOut ? "timeout" : "unavailable");
  }
}

function mergeContentVerdicts(modelVerdict: Verdict | null, localVerdict: Verdict): Verdict {
  if (!modelVerdict?.flagged) return localVerdict;
  if (!localVerdict.flagged) return modelVerdict;
  return {
    flagged: true,
    severity: SEVERITY_RANK[localVerdict.severity] > SEVERITY_RANK[modelVerdict.severity]
      ? localVerdict.severity
      : modelVerdict.severity,
    concernTypes: [...new Set([...modelVerdict.concernTypes, ...localVerdict.concernTypes])],
  };
}

function buildContentQaProof(
  qa: StagingQaModel | null,
  ai: ContentAnalysis,
  localVerdict: Verdict,
  childId: string,
  textChars: number,
) {
  if (!qa) return undefined;
  const ownReceipt = ai.providers?.own;
  const proofRegion = ownReceipt && ownReceipt.status !== "unavailable" ? ownReceipt.region ?? STAGING_QA_REGION : undefined;
  return {
    traceId: qa.traceId,
    fixtureNumber: qa.fixtureNumber,
    mode: qa.providerMode ?? "own",
    region: proofRegion,
    fallback: ai.verdict === null,
    ...(ownReceipt?.status === "uncertain" ? { uncertain: true } : {}),
    modelFlagged: ai.verdict?.flagged ?? null,
    rulesFlagged: localVerdict.flagged,
    childId,
    textChars,
    ...(ai.ownScore ? { own: ai.ownScore } : {}),
  };
}

async function analyzeContentCapture(params: {
  text: string;
  context: "search" | "web";
  childAge: number | undefined;
  familyId: string;
  timeZone: string;
  qa: StagingQaModel | null;
  log?: FastifyRequest["log"];
}): Promise<ContentAnalysis> {
  const { text, context, childAge, familyId, timeZone, qa, log } = params;
  const now = new Date();
  const reservation = qa?.allChildren
    ? await reserveStagingAiCall(familyId, localDay(now, timeZone), now)
    : undefined;
  if (reservation?.log) {
    log?.warn(
      { reason: reservation.reason, familyCount: reservation.familyCount, globalCount: reservation.globalCount },
      "staging content AI daily cap reached",
    );
  }
  const stagingOrInvalidBroadFlag =
    process.env.OSRA_DEPLOYMENT_SCOPE === "staging" ||
    process.env.OSRA_STAGING_AI_ALL_CHILDREN === "1";
  if (qa && reservation?.allowed !== false) {
    return analyzeStagingContent(text, qa);
  }
  if (stagingOrInvalidBroadFlag) {
    return { verdict: null, attempted: false };
  }
  const verdict = await analyzeContentWithAi(text, context, childAge);
  return { verdict, attempted: Boolean(process.env.AI_ENGINE_URL) };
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

    const allChildren = stagingAiAllChildrenEnabled();
    const child = await prisma.child.findUnique({
      where: { id: childId },
      select: {
        id: true,
        familyId: true,
        birthYear: true,
        displayName: true,
        ...(allChildren ? { family: { select: { timezone: true, region: true } } } : {}),
        ruleSet: { select: { socialMonitoring: true } },
      },
    });
    if (!child) return reply.code(404).send({ error: "child_not_found" });
    // ADR-0008 §2b: withdrawal of consent stops collection; all-children staging also checks regional consent.
    const familyRegion = allChildren ? (child as { family?: { region?: string | null } }).family?.region ?? undefined : undefined;
    if (allChildren) {
      const consent = await checkActiveConsent(childId, familyRegion);
      if (!consent.active) {
        return reply.code(428).send({ error: consent.reason ?? "parental_consent_required", childId });
      }
    } else if (!(await assertProcessingAllowed(childId, reply))) {
      return;
    }
    // osra-security#105: the parent's YouTube switch is checked here, not only on the phone, so a send that was
    // queued or retried after the switch went off never reaches the analyzer and is never stored. Same default as
    // the agent (RuleRepository.socialMonitoringEnabled): no stored value means on.
    const isYouTube = engine.toLowerCase() === "youtube";
    if (isYouTube && !youtubeCollectionEnabled(child.ruleSet?.socialMonitoring)) {
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [], collected: false });
    }
    // #1436: web search engines (Google, Bing, …) sit under the parent's `web_search` switch, checked here for the
    // same reason as YouTube's above. Absent means on, as on the phone.
    if (!isYouTube && !webSearchCollectionEnabled(child.ruleSet?.socialMonitoring)) {
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [], collected: false });
    }

    const childAge = child.birthYear
      ? new Date().getFullYear() - child.birthYear
      : undefined;
    const effectiveDeviceId = deviceId ?? auth.device?.id;
    const qa = allChildren && !familyRegion
      ? null
      : stagingQaContentModel({
          device: auth.device,
          deviceId: effectiveDeviceId,
          childId,
          kind: isYouTube ? "youtube" : "web_search",
          text: query,
          socialMonitoring: child.ruleSet?.socialMonitoring,
        });
    const timeZone = (child as { family?: { timezone?: string | null } }).family?.timezone ?? "UTC";
    const ai = await analyzeContentCapture({
      text: query,
      context: "search",
      childAge,
      familyId: child.familyId,
      timeZone,
      qa,
      log: req.log,
    });
    const localVerdict = localSearchCheck(query, "search");
    const verdict = mergeContentVerdicts(ai.verdict, localVerdict);
    const receipt = ai.providers && qa ? { childId, traceId: qa.traceId, providers: ai.providers } : undefined;
    const qaProof = buildContentQaProof(qa, ai, localVerdict, childId, query.length);
    const appKey = `search:${engine.toLowerCase()}`;
    const previewCipher = encryptSnippet(query.slice(0, PREVIEW_MAX_CHARS));
    if (!verdict.flagged) {
      // #1305 item 4 (Karim's Monday plan, test row K4): every YouTube search shows in the parent's Social tab as
      // "Searched: …", not only the concerning ones. It is stored encrypted like a flagged one, at `info`, and
      // raises no alert. Karim, 13 Dec: the same for every web search engine (Google, Bing, …), so a parent sees
      // what was searched even when nothing in it is a concern.
      const created = await prisma.socialEvent.create({
        data: { childId, app: appKey, contact: engine, severity: "info", previewCipher, concernTypes: [] },
      });
      if (receipt) await prisma.stagingScanOutcome.create({ data: { ...receipt, socialEventId: created?.id } });
      if (qaProof) req.log.info(qaProof, "staging QA search resolved without alert");
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [] });
    }

    const rulesOnly = localVerdict.flagged && !ai.verdict?.flagged;
    const eventTelemetry = qa || rulesOnly
      ? {
          modelVersion: rulesOnly ? null : ai.model?.modelVersion ?? null,
          lang: ai.model?.lang ?? null,
          topCategory: rulesOnly ? localVerdict.concernTypes[0] ?? null : ai.model?.topCategory ?? null,
          topScore: rulesOnly ? null : ai.model?.topScore ?? null,
          cutoff: ai.model?.cutoff ?? null,
          path: rulesOnly ? ("rules" as const) : ai.model?.path ?? null,
        }
      : {};

    // Encrypt flagged query in snippet vault
    const socialEvent = await prisma.socialEvent.create({
      data: {
        childId,
        app: appKey,
        contact: engine,
        severity: verdict.severity,
        previewCipher,
        concernTypes: verdict.concernTypes,
        ...eventTelemetry,
      },
    });
    if (receipt) {
      await prisma.stagingScanOutcome.create({ data: { ...receipt, socialEventId: socialEvent?.id } });
    }
    if (qaProof) req.log.info(qaProof, "staging QA search flagged");

    // #1517: link the search alert to its encrypted SocialEvent vault row(s), including any
    // subsequent flagged searches throttled inside the 5-minute window, while keeping Alert
    // text/metadata and lock-screen push completely free of search words.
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

    const allChildren = stagingAiAllChildrenEnabled();
    const child = await prisma.child.findUnique({
      where: { id: childId },
      select: {
        id: true,
        familyId: true,
        birthYear: true,
        displayName: true,
        ...(allChildren ? { family: { select: { timezone: true, region: true } } } : {}),
        ruleSet: { select: { socialMonitoring: true } },
      },
    });
    if (!child) return reply.code(404).send({ error: "child_not_found" });
    // ADR-0008 §2b: withdrawal of consent stops collection; all-children staging also checks regional consent.
    const familyRegion = allChildren ? (child as { family?: { region?: string | null } }).family?.region ?? undefined : undefined;
    if (allChildren) {
      const consent = await checkActiveConsent(childId, familyRegion);
      if (!consent.active) {
        return reply.code(428).send({ error: consent.reason ?? "parental_consent_required", childId });
      }
    } else if (!(await assertProcessingAllowed(childId, reply))) {
      return;
    }
    if (!youtubeCollectionEnabled(child.ruleSet?.socialMonitoring)) {
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [], collected: false });
    }

    const childAge = child.birthYear
      ? new Date().getFullYear() - child.birthYear
      : undefined;
    const effectiveDeviceId = deviceId ?? auth.device?.id;
    const qa = allChildren && !familyRegion
      ? null
      : stagingQaContentModel({
          device: auth.device,
          deviceId: effectiveDeviceId,
          childId,
          kind: "youtube",
          text: title,
          socialMonitoring: child.ruleSet?.socialMonitoring,
        });
    const timeZone = (child as { family?: { timezone?: string | null } }).family?.timezone ?? "UTC";
    const ai = await analyzeContentCapture({
      text: title,
      context: "web",
      childAge,
      familyId: child.familyId,
      timeZone,
      qa,
      log: req.log,
    });
    const localVerdict = localSearchCheck(title, "web");
    const verdict = mergeContentVerdicts(ai.verdict, localVerdict);
    const receipt = ai.providers && qa ? { childId, traceId: qa.traceId, providers: ai.providers } : undefined;
    const qaProof = buildContentQaProof(qa, ai, localVerdict, childId, title.length);
    if (!verdict.flagged) {
      if (receipt) await prisma.stagingScanOutcome.create({ data: receipt });
      if (qaProof) req.log.info(qaProof, "staging QA youtube-watch resolved without alert");
      return reply.code(200).send({ flagged: false, severity: "info" as Severity, concernTypes: [] });
    }

    const rulesOnly = localVerdict.flagged && !ai.verdict?.flagged;
    const eventTelemetry = qa || rulesOnly
      ? {
          modelVersion: rulesOnly ? null : ai.model?.modelVersion ?? null,
          lang: ai.model?.lang ?? null,
          topCategory: rulesOnly ? localVerdict.concernTypes[0] ?? null : ai.model?.topCategory ?? null,
          topScore: rulesOnly ? null : ai.model?.topScore ?? null,
          cutoff: ai.model?.cutoff ?? null,
          path: rulesOnly ? ("rules" as const) : ai.model?.path ?? null,
        }
      : {};

    const previewCipher = encryptSnippet(`[YouTube] ${title} (Channel: ${channel})`.slice(0, PREVIEW_MAX_CHARS));
    const socialEvent = await prisma.socialEvent.create({
      data: {
        childId,
        app: "youtube",
        contact: channel,
        severity: verdict.severity,
        previewCipher,
        concernTypes: verdict.concernTypes,
        ...eventTelemetry,
      },
    });
    if (receipt) {
      await prisma.stagingScanOutcome.create({ data: { ...receipt, socialEventId: socialEvent?.id } });
    }
    if (qaProof) req.log.info(qaProof, "staging QA youtube-watch flagged");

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
