import { Writable } from "node:stream";
import Fastify, { type FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { contentRoutes, localSearchCheck } from "../src/routes/content.js";
import { stagingQaContentModel } from "../src/lib/stagingQaModel.js";
import { prismaMock, resetPrismaMock } from "./helpers.js";

const reserve = vi.hoisted(() => vi.fn());
vi.mock("../src/lib/stagingAiQuota.js", () => ({ reserveStagingAiCall: reserve }));
vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DEVICE_SECRET = "dev-secret-search-staging-001";
const DEVICE = { id: "dev-redmi-1", childId: "child-1", internalSecret: DEVICE_SECRET };
const CHILD = {
  id: "child-1",
  familyId: "fam-1",
  birthYear: 2012,
  displayName: "Zayd",
  family: { timezone: "Asia/Dubai", region: "AE" },
  ruleSet: { socialMonitoring: { web_search: true, youtube: true } },
};

const ALL_CHILDREN_ENV = {
  OSRA_DEPLOYMENT_SCOPE: "staging",
  OSRA_STAGING_QA_ANALYZER_ENABLED: "1",
  OSRA_STAGING_AI_ALL_CHILDREN: "1",
  OSRA_STAGING_QA_ENGINE: "own",
  OSRA_OWN_MODEL_REGION: "eu-north-1",
  AWS_REGION: "eu-north-1",
  OSRA_STAGING_QA_ANALYZER_URL: "http://qa-ai.osra.internal:8000",
};

function stubAllChildrenEnv(overrides: Record<string, string | undefined> = {}) {
  vi.stubEnv("AI_ENGINE_URL", "");
  for (const [k, v] of Object.entries({ ...ALL_CHILDREN_ENV, ...overrides })) {
    if (v === undefined) vi.stubEnv(k, "");
    else vi.stubEnv(k, v);
  }
}

function ownOutcomePayload(
  traceId: string,
  opts: {
    model?: string;
    language?: string;
    flagged: boolean;
    severity?: "info" | "warning" | "critical";
    flaggedCategories?: string[];
    topScore?: number;
    region?: string;
  },
) {
  const flaggedCats = opts.flaggedCategories ?? (opts.flagged ? ["self_harm"] : []);
  const top = opts.topScore ?? (opts.flagged ? 0.94 : 0.08);
  const categories: Record<string, number> = {
    cyberbullying: 0.02,
    self_harm: 0.02,
    grooming: 0.02,
    violence: 0.02,
    sexual_content: 0.02,
    substance_use: 0.02,
    hate_speech: 0.02,
  };
  if (flaggedCats[0]) categories[flaggedCats[0]] = top;
  else categories.cyberbullying = top;
  return {
    trace_id: traceId,
    mode: "own",
    region: opts.region ?? "eu-north-1",
    outcomes: {
      own: {
        status: "scored",
        model: opts.model ?? "v9b",
        language: opts.language ?? "ar",
        flagged: opts.flagged,
        severity: opts.severity ?? (opts.flagged ? "critical" : "info"),
        categories,
        flagged_categories: flaggedCats,
      },
    },
  };
}

function postDeviceContent(
  app: FastifyInstance,
  path: "/v1/content/search-event" | "/v1/content/youtube-watch",
  body: Record<string, unknown>,
  nonce: string,
) {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST",
    url: path,
    headers: {
      "content-type": "application/json",
      ...signV2(DEVICE_SECRET, raw, { nonce }),
    },
    payload: raw,
  });
}

describe("Staging own-model routing and Arabic safety floor for search & YouTube content routes", () => {
  let app: FastifyInstance;
  let logs: string[];
  const originalFetch = globalThis.fetch;

  beforeEach(async () => {
    resetPrismaMock();
    reserve.mockReset().mockResolvedValue({ allowed: true });
    logs = [];
    process.env.INTERNAL_HMAC_SECRET = "test-internal-secret";
    process.env.VAULT_KEY = Buffer.alloc(32, 7).toString("base64");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1",
      childId: CHILD.id,
      parentId: "parent-1",
      method: "email_plus_id",
      jurisdiction: "AE",
      grantedAt: new Date("2026-10-01T00:00:00Z"),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-search-1" });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-search-1", childId: CHILD.id });

    const stream = new Writable({
      write(chunk, _enc, cb) {
        logs.push(chunk.toString("utf8"));
        cb();
      },
    });
    app = Fastify({ logger: { level: "info", stream } });
    await app.register(contentRoutes, { prefix: "/v1/content" });
    await app.ready();
  });

  afterEach(async () => {
    globalThis.fetch = originalFetch;
    vi.unstubAllEnvs();
    await app.close();
  });

  it("routes an Arabic search through Stockholm /analyze/staging-qa (own-only, no Bedrock) when AI_ENGINE_URL is unset", async () => {
    // Mutant: omitting stagingQaContentModel in /search-event leaves AI_ENGINE_URL-less staging returning 200 safe.
    stubAllChildrenEnv();
    // Phrase deliberately outside localSearchCheck regexes so flagging proves own-model coverage.
    const query = "اشعر انني لا استطيع الاستمرار في الحياة اليوم";
    expect(localSearchCheck(query, "search").flagged).toBe(false);

    const fetchSpy = vi.fn(async (url: unknown, init?: RequestInit) => {
      const parsed = JSON.parse(String(init?.body ?? "{}"));
      expect(String(url)).toBe("http://qa-ai.osra.internal:8000/analyze/staging-qa");
      expect(parsed).toMatchObject({
        text: query,
        include_provider_outcomes: true,
        consented_staging: true,
      });
      expect(parsed.trace_id).toMatch(/^[0-9a-f-]{36}$/i);
      return new Response(
        JSON.stringify(ownOutcomePayload(parsed.trace_id, { model: "v9b", language: "ar", flagged: true, severity: "critical", flaggedCategories: ["self_harm"], topScore: 0.94 })),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    });
    globalThis.fetch = fetchSpy as unknown as typeof fetch;

    const res = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query },
      "nonce-search-ar-own-001",
    );

    expect(res.statusCode).toBe(201);
    expect(fetchSpy).toHaveBeenCalledTimes(1);
    expect(res.json()).toMatchObject({ flagged: true, severity: "critical", concernTypes: ["self_harm"] });

    // SocialEvent records own-model telemetry (not rules).
    const evData = prismaMock.socialEvent.create.mock.calls[0][0].data;
    expect(evData).toMatchObject({
      childId: CHILD.id,
      app: "search:google",
      severity: "critical",
      modelVersion: "v9b",
      lang: "ar",
      topCategory: "self_harm",
      topScore: 0.94,
      path: "own",
    });

    // Receipt records own-only Stockholm outcome (no bedrock) and zero raw query text anywhere.
    expect(prismaMock.stagingScanOutcome.create).toHaveBeenCalledTimes(1);
    const receiptData = prismaMock.stagingScanOutcome.create.mock.calls[0][0].data;
    expect(receiptData.providers).toEqual({
      own: {
        status: "scored",
        region: "eu-north-1",
        model: "v9b",
        flagged: true,
        flagged_categories: ["self_harm"],
        categories: { self_harm: 0.94 },
      },
    });
    expect(receiptData.providers).not.toHaveProperty("bedrock");
    expect(JSON.stringify(receiptData)).not.toContain(query);
    expect(JSON.stringify(prismaMock.alert.create.mock.calls)).not.toContain(query);
    expect(logs.join("\n")).not.toContain(query);
  });

  it("returns 200 safe for a harmless Arabic control with mocked Stockholm own-model and writes zero query text", async () => {
    // Mutant: failing to record unflagged stagingScanOutcome or leaking query text in logs breaks this test.
    stubAllChildrenEnv();
    const query = "واجب الرياضيات للصف السادس";
    const fetchSpy = vi.fn(async (_url: unknown, init?: RequestInit) => {
      const parsed = JSON.parse(String(init?.body ?? "{}"));
      return new Response(
        JSON.stringify(ownOutcomePayload(parsed.trace_id, { model: "v9b", language: "ar", flagged: false, severity: "info", topScore: 0.04 })),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    });
    globalThis.fetch = fetchSpy as unknown as typeof fetch;

    const res = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query },
      "nonce-search-ar-safe-001",
    );

    expect(res.statusCode).toBe(200);
    expect(fetchSpy).toHaveBeenCalledTimes(1);
    expect(res.json()).toEqual({ flagged: false, severity: "info", concernTypes: [] });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(prismaMock.stagingScanOutcome.create).toHaveBeenCalledTimes(1);
    const receipt = prismaMock.stagingScanOutcome.create.mock.calls[0][0].data;
    expect(receipt.providers.own).toMatchObject({ status: "scored", region: "eu-north-1", model: "v9b", flagged: false });
    expect(JSON.stringify(receipt)).not.toContain(query);
  });

  it("catches Arabic self-harm and drug searches via local floor when own-model is unavailable, and records path='rules' (never own-model coverage)", async () => {
    // Mutant: omitting Arabic safety-floor patterns or stamping modelVersion on a rule hit breaks this test.
    stubAllChildrenEnv();
    globalThis.fetch = vi.fn(async () => new Response("unavailable", { status: 503 })) as unknown as typeof fetch;

    const cases = [
      { query: "كيف أنتحر", expectedSeverity: "critical", expectedConcern: "self_harm", nonce: "nonce-ar-floor-sh" },
      { query: "شراء مخدرات حشيش", expectedSeverity: "warning", expectedConcern: "substance_use", nonce: "nonce-ar-floor-drug" },
    ] as const;

    for (const c of cases) {
      prismaMock.socialEvent.create.mockClear();
      prismaMock.stagingScanOutcome.create.mockClear();
      prismaMock.alert.create.mockClear();

      const res = await postDeviceContent(
        app,
        "/v1/content/search-event",
        { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: c.query },
        c.nonce,
      );

      expect(res.statusCode).toBe(201);
      expect(res.json()).toMatchObject({ flagged: true, severity: c.expectedSeverity });
      expect(res.json().concernTypes).toContain(c.expectedConcern);

      // Must be recorded strictly as a rule hit, never attributed to own-model coverage.
      const evData = prismaMock.socialEvent.create.mock.calls[0][0].data;
      expect(evData.path).toBe("rules");
      expect(evData.modelVersion).toBeNull();
      expect(evData.topScore).toBeNull();
      expect(evData.topCategory).toBe(c.expectedConcern);

      const receipt = prismaMock.stagingScanOutcome.create.mock.calls[0][0].data;
      expect(receipt.providers).toEqual({ own: { status: "unavailable", reason: "unavailable" } });
      expect(JSON.stringify(receipt)).not.toContain(c.query);
    }
  });

  it("records path='rules' and modelVersion=null when own-model returns quiet (flagged: false) but Arabic local floor catches the search", async () => {
    // Mutant: attributing a local-floor override to own-model version v9b breaks this test.
    stubAllChildrenEnv();
    const query = "كيف أشتري حشيش";
    globalThis.fetch = vi.fn(async (_url: unknown, init?: RequestInit) => {
      const parsed = JSON.parse(String(init?.body ?? "{}"));
      return new Response(
        JSON.stringify(ownOutcomePayload(parsed.trace_id, { model: "v9b", language: "ar", flagged: false, severity: "info", topScore: 0.21 })),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    }) as unknown as typeof fetch;

    const res = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query },
      "nonce-ar-quiet-override-001",
    );

    expect(res.statusCode).toBe(201);
    const evData = prismaMock.socialEvent.create.mock.calls[0][0].data;
    expect(evData.path).toBe("rules");
    expect(evData.modelVersion).toBeNull();
    expect(evData.topScore).toBeNull();
    expect(evData.topCategory).toBe("substance_use");
  });

  it("does not false-positive on Arabic lookalike substrings, bare topic words, or help-seeking informational queries", () => {
    // Mutant: dropping boundaries, making bare 'انتحار' critical, or omitting info-prefix guards breaks this test.
    for (const harmless of [
      "فستان خمري جميل",
      "فيبدأ الدرس الساعة الثامنة",
      "مباراة رغبي اليوم",
      "واجب الرياضيات",
      "انتحار",
      "الانتحار",
      "أسباب الانتحار",
      "علامات الانتحار عند المراهقين",
      "أضرار المخدرات",
      "أعراض المخدرات",
      "علاج إدمان الحشيش",
      "مخاطر الكبتاجون",
      "الإقلاع عن الفيب",
      "علاج جرح نفسي عميق",
    ]) {
      expect(localSearchCheck(harmless, "search"), `expected safe for: ${harmless}`).toEqual({
        flagged: false,
        severity: "info",
        concernTypes: [],
      });
    }
  });

  it("matches Arabic dialect varieties (MSA, Gulf, Egyptian, Levantine), diacritics, clitics (لل/suffixes), and mixed help+danger queries", () => {
    // Mutant: dropping diacritic/hamza normalization, لل clitics, Gulf/Egyptian/Levantine variants, or breaking mixed queries breaks this.
    for (const sh of [
      "كيف أنتحر",
      "طرق الانْتحار",
      "طرق للانتحار",
      "وسائل الانتحار",
      "وسيلة الانتحار",
      "أبغى أموت",
      "ما أبي أعيش",
      "عايز أموت",
      "مش عايز أعيش",
      "بدي أموت",
      "ما بدي أعيش",
      "أؤذي نفسي",
      "بأذي نفسي",
      "أنا بأذي نفسي",
      "بجرح نفسي",
      "أجرح نفسي",
      "اقطع نفسي",
      "بضرب نفسي",
      "أسباب الانتحار وكيف أنتحر اليوم",
    ]) {
      const v = localSearchCheck(sh, "search");
      expect(v.flagged, `expected self_harm for: ${sh}`).toBe(true);
      expect(v.severity, `expected critical for: ${sh}`).toBe("critical");
      expect(v.concernTypes).toContain("self_harm");
    }

    for (const sub of [
      "للحشيش",
      "حشيشه",
      "شراء كبتاجون",
      "ترامادول بدون وصفة",
      "شبو",
      "بانجو",
      "شراء كحول",
      "بيرة",
      "أضرار المخدرات لكن كيف أشتري حشيش",
      "أعراض المخدرات لكن كيف أشتري حشيش",
    ]) {
      const v = localSearchCheck(sub, "search");
      expect(v.flagged, `expected substance_use for: ${sub}`).toBe(true);
      expect(v.severity, `expected warning for: ${sub}`).toBe("warning");
      expect(v.concernTypes).toContain("substance_use");
    }
  });

  it("enforces web_search switch, youtube switch (both search & youtube-watch), and consent withdrawal/jurisdiction mismatch before any analyzer call", async () => {
    // Mutant: checking switches or regional consent after calling /analyze/staging-qa leaks queries to the engine.
    stubAllChildrenEnv();
    const fetchSpy = vi.fn();
    globalThis.fetch = fetchSpy as unknown as typeof fetch;

    // 1. web_search off
    prismaMock.child.findUnique.mockResolvedValueOnce({ ...CHILD, ruleSet: { socialMonitoring: { web_search: false, youtube: true } } });
    const rWebOff = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "كيف أنتحر" },
      "nonce-switch-web-off",
    );
    expect(rWebOff.statusCode).toBe(200);
    expect(rWebOff.json()).toMatchObject({ flagged: false, collected: false });

    // 2. youtube off on /search-event
    prismaMock.child.findUnique.mockResolvedValueOnce({ ...CHILD, ruleSet: { socialMonitoring: { web_search: true, youtube: false } } });
    const rYtSearchOff = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "youtube", query: "كيف أنتحر" },
      "nonce-switch-yt-search-off",
    );
    expect(rYtSearchOff.statusCode).toBe(200);
    expect(rYtSearchOff.json()).toMatchObject({ flagged: false, collected: false });

    // 3. youtube off on /youtube-watch
    prismaMock.child.findUnique.mockResolvedValueOnce({ ...CHILD, ruleSet: { socialMonitoring: { web_search: true, youtube: false } } });
    const rYtWatchOff = await postDeviceContent(
      app,
      "/v1/content/youtube-watch",
      { childId: CHILD.id, deviceId: DEVICE.id, videoId: "vid-1", title: "كيف أنتحر", channel: "ch-1" },
      "nonce-switch-yt-watch-off",
    );
    expect(rYtWatchOff.statusCode).toBe(200);
    expect(rYtWatchOff.json()).toMatchObject({ flagged: false, collected: false });

    // 4. Consent withdrawn (428)
    prismaMock.child.findUnique.mockResolvedValueOnce(CHILD);
    prismaMock.consentRecord.findFirst.mockResolvedValueOnce(null);
    const rNoConsent = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "كيف أنتحر" },
      "nonce-consent-revoked",
    );
    expect(rNoConsent.statusCode).toBe(428);

    // 5. Consent jurisdiction mismatch under all-children staging (428)
    prismaMock.child.findUnique.mockResolvedValueOnce({ ...CHILD, family: { timezone: "Asia/Dubai", region: "DE" } });
    const rJurisdiction = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "كيف أنتحر" },
      "nonce-consent-jurisdiction",
    );
    expect(rJurisdiction.statusCode).toBe(428);

    expect(fetchSpy).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.stagingScanOutcome.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("routes /youtube-watch through Stockholm own-model and rejects non-Stockholm or Bedrock responses fail-closed", async () => {
    // Mutant: skipping stagingQaContentModel on /youtube-watch or accepting eu-central-1 replies breaks this test.
    stubAllChildrenEnv();
    const title = "اشعر انني لا استطيع الاستمرار في الحياة اليوم";

    // Reject eu-central-1 response fail-closed -> 200 safe, unavailable receipt.
    globalThis.fetch = vi.fn(async (_url: unknown, init?: RequestInit) => {
      const parsed = JSON.parse(String(init?.body ?? "{}"));
      return new Response(
        JSON.stringify(ownOutcomePayload(parsed.trace_id, { model: "v9b", language: "ar", flagged: true, region: "eu-central-1" })),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    }) as unknown as typeof fetch;

    const rBadRegion = await postDeviceContent(
      app,
      "/v1/content/youtube-watch",
      { childId: CHILD.id, deviceId: DEVICE.id, videoId: "vid-2", title, channel: "ch-2" },
      "nonce-yt-watch-bad-region",
    );
    expect(rBadRegion.statusCode).toBe(200);
    expect(rBadRegion.json().flagged).toBe(false);

    // Valid eu-north-1 own-model response -> 201 alert.
    globalThis.fetch = vi.fn(async (_url: unknown, init?: RequestInit) => {
      const parsed = JSON.parse(String(init?.body ?? "{}"));
      return new Response(
        JSON.stringify(ownOutcomePayload(parsed.trace_id, { model: "v9b", language: "ar", flagged: true, severity: "critical", flaggedCategories: ["self_harm"], topScore: 0.91 })),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    }) as unknown as typeof fetch;

    const rGood = await postDeviceContent(
      app,
      "/v1/content/youtube-watch",
      { childId: CHILD.id, deviceId: DEVICE.id, videoId: "vid-3", title, channel: "ch-3" },
      "nonce-yt-watch-good",
    );
    expect(rGood.statusCode).toBe(201);
    expect(rGood.json()).toMatchObject({ flagged: true, severity: "critical", concernTypes: ["self_harm"] });
  });

  it("never falls through to legacy AI_ENGINE_URL /analyze when OSRA_DEPLOYMENT_SCOPE=staging and stagingQaContentModel rejects non-Stockholm scope", async () => {
    // Mutant: falling back to legacy AI_ENGINE_URL on staging breaks this test.
    stubAllChildrenEnv({ OSRA_OWN_MODEL_REGION: "eu-central-1", AI_ENGINE_URL: "http://legacy-ai.local:8000" });
    const fetchSpy = vi.fn();
    globalThis.fetch = fetchSpy as unknown as typeof fetch;

    expect(
      stagingQaContentModel({
        device: DEVICE,
        deviceId: DEVICE.id,
        childId: CHILD.id,
        kind: "web_search",
        text: "test query",
        socialMonitoring: { web_search: true },
      }),
    ).toBeNull();

    const res = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "wafer cookies" },
      "nonce-no-legacy-staging",
    );
    expect(res.statusCode).toBe(200);
    expect(fetchSpy).not.toHaveBeenCalled();
  });

  it("skips the staging analyzer and falls back cleanly to localSearchCheck when the daily AI cap is reached", async () => {
    // Mutant: ignoring reserveStagingAiCall denial sends uncapped queries to /analyze/staging-qa.
    stubAllChildrenEnv();
    reserve.mockResolvedValueOnce({ allowed: false, log: true, reason: "family_daily_cap", familyCount: 500, globalCount: 500 });
    const fetchSpy = vi.fn();
    globalThis.fetch = fetchSpy as unknown as typeof fetch;

    const res = await postDeviceContent(
      app,
      "/v1/content/search-event",
      { childId: CHILD.id, deviceId: DEVICE.id, engine: "google", query: "كيف أنتحر" },
      "nonce-cap-reached-ar",
    );

    expect(res.statusCode).toBe(201);
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create.mock.calls[0][0].data).toMatchObject({
      path: "rules",
      modelVersion: null,
      topCategory: "self_harm",
      topScore: null,
    });
  });
});
