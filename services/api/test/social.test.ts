import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createHash, createHmac, randomBytes } from "node:crypto";
import { signV2 } from "../src/lib/internalAuth.js";
import { decryptForFamily, encryptForFamily } from "@familyshield/crypto";
import { localDay, socialRoutes } from "../src/routes/social.js";
import { DEFAULT_RULESET } from "../src/lib/defaultRules.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { reportsRoutes } from "../src/routes/reports.js";
import { CHILD_REF } from "../src/middleware/requireFamily.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";
import { expectKeyedAlertBody } from "./alertBody.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const SECRET = "test-internal-secret";
const VAULT_KEY = Buffer.alloc(32, 7).toString("base64");
const CHILD = { id: "child-1", familyId: "fam-1", birthYear: 2012, family: { timezone: "Asia/Dubai" } };
const FLAGGED_TEXT = "seriously you should kill yourself";

const sign = (raw: string) => createHmac("sha256", SECRET).update(raw).digest("hex");

const aiOk = (body: unknown) =>
  vi.fn(async () => ({ ok: true, json: async () => body })) as unknown as typeof fetch;

/** Post a validly-signed scan request. */
function postScan(app: Awaited<ReturnType<typeof buildApp>>, body: Record<string, unknown>) {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST",
    url: "/v1/social/scan",
    headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
    payload: raw,
  });
}

const scanBody = (overrides: Record<string, unknown> = {}) => ({
  childId: CHILD.id,
  app: "whatsapp",
  contact: "bully-1",
  text: FLAGGED_TEXT,
  ...overrides,
});

/** In-memory NX-capable SET implementation for throttle tests. */
const throttleStore = new Map<string, string>();

function mockThrottleSet() {
  const set = getRedis().set as unknown as {
    mockImplementation: (fn: (key: string, value: string, ...rest: unknown[]) => Promise<string | null>) => void;
  };
  set.mockImplementation((key, value, ...rest) => {
    if (rest.includes("NX")) {
      if (throttleStore.has(key)) return Promise.resolve(null);
      throttleStore.set(key, value);
      return Promise.resolve("OK");
    }
    return Promise.resolve("OK");
  });
}

const familyAlertPublishes = () =>
  MockRedis.instances.flatMap((r) => r.publish.mock.calls).filter(
    ([channel, msg]) => channel === "family:fam-1:events" && JSON.parse(msg as string).type === "alert",
  );

describe("social routes", () => {
  beforeEach(() => {
    resetPrismaMock();
    // Publish events now go through the shared lazy singleton (review API-4 fix),
    // so reset call history instead of dropping the instance registry.
    for (const r of MockRedis.instances) r.publish.mockClear();
    throttleStore.clear();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = VAULT_KEY;
    process.env.AI_ENGINE_URL = "http://ai-engine:8000";
    mockThrottleSet();
  });

  afterEach(() => {
    vi.unstubAllGlobals();
    vi.unstubAllEnvs();
  });

  it.each([
    { exploratory: false, crossApp: false, appKey: "whatsapp", source: "notification" },
    { exploratory: true, crossApp: false, appKey: "whatsapp", source: "notification" },
    { exploratory: true, crossApp: true, appKey: "discord", source: "screen" },
    { exploratory: true, crossApp: true, appKey: "messenger", source: "notification" },
  ])("writes a model-only alert for the configured app and source %j", async ({ exploratory, crossApp, appKey, source }) => {
    const fixture = "The group wants to leave one classmate out of every lunch table.";
    const sample = exploratory ? "They agreed to leave one classmate out every day." : fixture;
    const benign = "The window is open.";
    const deviceId = "qa-device-fixture";
    const syntheticKey = randomBytes(32).toString("hex");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "staging");
    vi.stubEnv("OSRA_STAGING_QA_ANALYZER_ENABLED", "1");
    vi.stubEnv("OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT", exploratory ? "1" : "0");
    vi.stubEnv("OSRA_STAGING_QA_ANDROID_SOURCES", crossApp ? "1" : "0");
    vi.stubEnv("OSRA_STAGING_QA_DEVICE_ID", deviceId);
    vi.stubEnv("OSRA_STAGING_QA_CHILD_ID", CHILD.id);
    vi.stubEnv("OSRA_STAGING_QA_EXPIRES_AT", new Date(Date.now() + 15 * 60 * 1000).toISOString());
    vi.stubEnv("OSRA_STAGING_QA_FIXTURE_SHA256", createHash("sha256").update(fixture).digest("hex"));
    vi.stubEnv("OSRA_STAGING_QA_ANALYZER_URL", "http://ai-engine.osra-qa.internal:8000");
    const analyze = vi.fn(async (_url: URL, options: RequestInit) => {
      const request = JSON.parse(String(options.body)) as { text: string; trace_id: string };
      return { ok: true, json: async () => ({
        trace_id: request.trace_id, model: "openai.gpt-oss-20b-1:0", region: "eu-central-1",
        flagged: request.text !== benign, severity: request.text === benign ? "info" : "warning",
        categories: request.text === benign ? { safe: 1 } : { cyberbullying: 0.9, safe: 0.1 },
      }) };
    });
    vi.stubGlobal("fetch", analyze);
    prismaMock.device.findUnique.mockResolvedValue({ id: deviceId, childId: CHILD.id, internalSecret: syntheticKey });
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: { [appKey]: true } } });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "synthetic-event" });
    prismaMock.alert.create.mockResolvedValue({ id: "synthetic-alert" });
    const app = await buildApp(socialRoutes, "/v1/social");
    const scan = (body: Record<string, unknown>) => {
      const raw = JSON.stringify({ deviceId, items: [scanBody({ deviceId, app: appKey, source, ...body })] });
      return app.inject({ method: "POST", url: "/v1/social/scan",
        headers: { "content-type": "application/json", ...signV2(syntheticKey, raw) }, payload: raw });
    };
    try {
      const harmless = await scan({ text: benign });
      expect(harmless.statusCode).toBe(200);
      expect(harmless.json().results[0]).toMatchObject({ flagged: false });
      expect(prismaMock.alert.create).not.toHaveBeenCalled();
      expect(analyze).toHaveBeenCalledTimes(exploratory ? 1 : 0);

      const res = await scan({ text: sample });
      expect(res.statusCode).toBe(200);
      expect(res.json().results[0]).toMatchObject({ flagged: true, concernTypes: ["cyberbullying"] });
      expect(analyze).toHaveBeenCalledTimes(exploratory ? 2 : 1);
      const [url, options] = analyze.mock.calls[exploratory ? 1 : 0];
      expect(url.href).toBe("http://ai-engine.osra-qa.internal:8000/analyze/staging-qa");
      expect(options.redirect).toBe("error");
      expect(JSON.parse(String(options.body))).toEqual({ text: sample, trace_id: expect.any(String) });
      expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
      if (crossApp) {
        expect(prismaMock.child.findUnique).toHaveBeenCalledWith({
          where: { id: CHILD.id },
          include: { family: { select: { timezone: true, region: true, timezoneSource: true } }, ruleSet: { select: { socialMonitoring: true } } },
        });
        prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: { [appKey]: false } } });
        const disabled = await scan({ text: sample });
        expect(disabled.statusCode).toBe(200);
        expect(disabled.json().results[0]).toEqual({ ok: false, reason: "social_monitoring_disabled" });
        expect(analyze).toHaveBeenCalledTimes(2);
      }
    } finally {
      await app.close();
    }
  });

  it("scans the first message with the new child's saved defaults and no prior rules save (#1142)", async () => {
    // Mutant: DEFAULT_RULESET.socialMonitoring = {} suppresses the staging analyzer and event.
    const deviceId = "qa-first-message-device";
    const syntheticKey = randomBytes(32).toString("hex");
    const text = "A synthetic first message with no local keyword.";
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "staging");
    vi.stubEnv("OSRA_STAGING_QA_ANALYZER_ENABLED", "1");
    vi.stubEnv("OSRA_STAGING_QA_ANDROID_SOURCES", "1");
    vi.stubEnv("OSRA_STAGING_QA_DEVICE_ID", deviceId);
    vi.stubEnv("OSRA_STAGING_QA_CHILD_ID", CHILD.id);
    vi.stubEnv("OSRA_STAGING_QA_FIXTURE_SHA256", createHash("sha256").update(text).digest("hex"));
    vi.stubEnv("OSRA_STAGING_QA_EXPIRES_AT", new Date(Date.now() + 600_000).toISOString());
    vi.stubEnv("OSRA_STAGING_QA_ANALYZER_URL", "http://qa.internal");
    const analyze = vi.fn(async (_url: URL, options: RequestInit) => {
      const request = JSON.parse(String(options.body)) as { trace_id: string };
      return {
        ok: true,
        json: async () => ({
          trace_id: request.trace_id, model: "openai.gpt-oss-20b-1:0", region: "eu-central-1",
          flagged: true, severity: "warning", categories: { cyberbullying: 0.9 },
        }),
      };
    });
    vi.stubGlobal("fetch", analyze);
    prismaMock.device.findUnique.mockResolvedValue({ id: deviceId, childId: CHILD.id, internalSecret: syntheticKey });
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: DEFAULT_RULESET.socialMonitoring } });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "first-message-event" });
    prismaMock.alert.create.mockResolvedValue({ id: "first-message-alert" });
    const app = await buildApp(socialRoutes, "/v1/social");
    const raw = JSON.stringify({ deviceId, items: [scanBody({ deviceId, text, source: "notification" })] });
    const res = await app.inject({
      method: "POST", url: "/v1/social/scan",
      headers: { "content-type": "application/json", ...signV2(syntheticKey, raw) }, payload: raw,
    });

    expect(res.statusCode).toBe(200);
    expect(res.json().results[0]).toMatchObject({ flagged: true });
    expect(analyze).toHaveBeenCalledTimes(1);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("records selected staging providers separately and creates one attributable alert", async () => {
    // Mutants: generic 0.5 thresholds lose the calibrated own flag; raw scores, text or language leak into receipts.
    for (const redis of MockRedis.instances) {
      redis.set.mockClear();
      redis.eval.mockClear();
    }
    const deviceId = "fixture-provider-device";
    const secret = randomBytes(32).toString("hex");
    const text = "A synthetic test phrase without local keywords.";
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "staging");
    vi.stubEnv("OSRA_STAGING_QA_ANALYZER_ENABLED", "1");
    vi.stubEnv("OSRA_STAGING_QA_ENGINE", "both");
    vi.stubEnv("OSRA_STAGING_QA_DEVICE_ID", deviceId);
    vi.stubEnv("OSRA_STAGING_QA_CHILD_ID", CHILD.id);
    vi.stubEnv("OSRA_STAGING_QA_FIXTURE_SHA256", createHash("sha256").update(text).digest("hex"));
    vi.stubEnv("OSRA_STAGING_QA_EXPIRES_AT", new Date(Date.now() + 600_000).toISOString());
    vi.stubEnv("OSRA_STAGING_QA_ANALYZER_URL", "http://qa.internal");
    const scores = { cyberbullying: 0.8, self_harm: 0.41, grooming: 0, violence: 0, sexual_content: 0, substance_use: 0, hate_speech: 0 };
    const bedrock = { status: "scored", model: "openai.gpt-oss-20b-1:0", flagged: true, severity: "critical",
      categories: { ...scores, safe: 0.1 }, flagged_categories: ["cyberbullying"] };
    const own = { status: "scored", model: "v9b", flagged: true, severity: "warning", language: "ar",
      categories: scores, flagged_categories: ["self_harm"] };
    const unavailable = { status: "unavailable", reason: "timeout" };
    const benign = { ...own, flagged: false, severity: "info", flagged_categories: [] };
    const responses = [{ bedrock, own }, { bedrock: unavailable, own: benign },
      { bedrock: unavailable, own }, { bedrock: unavailable, own: unavailable }];
    const fetcher = vi.fn(async (_url: URL, options: RequestInit) => {
      const body = JSON.parse(String(options.body));
      return { ok: true, json: async () => ({ trace_id: body.trace_id, region: "eu-central-1", mode: "both", outcomes: responses.shift() }) };
    });
    vi.stubGlobal("fetch", fetcher);
    prismaMock.device.findUnique.mockResolvedValue({ id: deviceId, childId: CHILD.id, internalSecret: secret });
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.socialEvent.create.mockResolvedValue({ id: "fixture-event" });
    prismaMock.alert.create.mockResolvedValue({ id: "fixture-alert" });
    const app = await buildApp(socialRoutes, "/v1/social");
    const send = async (sample: string) => {
      const raw = JSON.stringify(scanBody({ deviceId, text: sample, source: "notification" }));
      return app.inject({ method: "POST", url: "/v1/social/scan",
        headers: { "content-type": "application/json", ...signV2(secret, raw) }, payload: raw });
    };
    try {
      expect((await send(text)).json()).toEqual({ flagged: true, severity: "critical", concernTypes: ["cyberbullying", "self_harm"] });
      expect(JSON.parse(String(fetcher.mock.calls[0][1].body))).toEqual({ text, trace_id: expect.any(String), include_provider_outcomes: true });
      const attribution = { bedrock: { status: "scored", model: bedrock.model, flagged: true, categories: { cyberbullying: 0.8 }, flagged_categories: ["cyberbullying"] },
        own: { status: "scored", model: own.model, flagged: true, categories: { self_harm: 0.41 }, flagged_categories: ["self_harm"] } };
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
      expect(prismaMock.alert.create.mock.calls[0][0].data.metadata.providerOutcomes).toEqual(attribution);
      const receipt = (n: number) => prismaMock.stagingScanOutcome.create.mock.calls[n][0].data;
      expect(receipt(0)).toEqual({ childId: CHILD.id, socialEventId: "fixture-event", traceId: expect.any(String), providers: attribution });
      expect(prismaMock.socialEvent.create.mock.calls[0][0].data).toMatchObject({
        modelVersion: "v9b", lang: "ar", topCategory: "self_harm", topScore: 0.41, cutoff: null, path: "own", severity: "critical",
      });
      expect((await send(text)).json()).toMatchObject({ flagged: false });
      expect(receipt(1).providers).toEqual({ bedrock: unavailable, own: { status: "scored", model: "v9b", flagged: false, flagged_categories: [], categories: {} } });
      expect((await send(text)).json()).toMatchObject({ flagged: true, concernTypes: ["self_harm"] });
      expect(receipt(2).providers).toEqual({ bedrock: unavailable, own: attribution.own });
      expect((await send(text)).json()).toMatchObject({ flagged: false });
      expect(receipt(3).providers).toEqual({ bedrock: unavailable, own: unavailable });
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1); // same-app throttle spans scans
      expect((await send("Unapproved synthetic fixture.")).json()).toMatchObject({ flagged: false });
      expect(fetcher).toHaveBeenCalledTimes(4);
      expect(prismaMock.stagingScanOutcome.create).toHaveBeenCalledTimes(4);
      fetcher.mockRejectedValueOnce(new DOMException("timed out", "TimeoutError"));
      expect((await send(text)).json()).toMatchObject({ flagged: false });
      expect(receipt(4).providers).toEqual({ bedrock: unavailable, own: unavailable });
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
      // Exercise the actual fetch signal on the scoped own-only route, including an earlier approval expiry.
      vi.stubEnv("OSRA_STAGING_QA_ENGINE", "own");
      const timer = vi.spyOn(AbortSignal, "timeout");
      try {
        fetcher.mockRejectedValueOnce(new DOMException("timed out", "TimeoutError"));
        await send(text);
        expect(timer).toHaveBeenCalledWith(10000);
        expect(receipt(5).providers).toEqual({ own: unavailable });
        timer.mockClear();
        vi.stubEnv("OSRA_STAGING_QA_EXPIRES_AT", new Date(Date.now() + 1500).toISOString());
        fetcher.mockRejectedValueOnce(new DOMException("timed out", "TimeoutError"));
        await send(text);
        const capped = timer.mock.calls[0][0];
        expect(capped).toBeGreaterThan(0);
        expect(capped).toBeLessThanOrEqual(1500);
      } finally {
        timer.mockRestore();
      }
      // An approved Stockholm CPU verdict reaches the stored scan and the parent's alert metadata.
      vi.stubEnv("OSRA_STAGING_QA_EXPIRES_AT", new Date(Date.now() + 60_000).toISOString());
      throttleStore.clear();
      let ownResult = own;
      vi.stubGlobal("fetch", vi.fn(async (_url: URL, options: RequestInit) => ({
        ok: true,
        json: async () => ({ trace_id: JSON.parse(String(options.body)).trace_id,
          region: "eu-north-1", mode: "own", outcomes: { own: ownResult } }),
      })));
      expect((await send(text)).json()).toMatchObject({ flagged: true });
      expect(receipt(7).providers.own).toMatchObject({ region: "eu-north-1", flagged: true });
      expect(prismaMock.alert.create.mock.calls.at(-1)![0].data.metadata.providerOutcomes.own).toEqual(receipt(7).providers.own);
      const alertCount = prismaMock.alert.create.mock.calls.length;
      ownResult = benign;
      expect((await send(text)).json()).toMatchObject({ flagged: false });
      expect(receipt(8).providers.own).toMatchObject({ region: "eu-north-1", flagged: false });
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(alertCount);
      const redisPayloads = MockRedis.instances.flatMap((redis) => [...redis.set.mock.calls, ...redis.eval.mock.calls]);
      expect(JSON.stringify(redisPayloads)).not.toContain('"language"');
    } finally {
      await app.close();
    }
  });

  it("returns {flagged:false} for clean text and writes no alert or vault row", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 0.95 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);

    const res = await postScan(app, scanBody({ text: "want to play soccer later?" }));
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ flagged: false, severity: "info", concernTypes: [] });
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("counts each scan against the family's own day (#890 cost accounting)", async () => {
    // The pricing debate needs "measured cost per family"; this row is what makes it a query. The counters
    // are per family-local day, because a UTC date would move a Dubai family's evening into tomorrow.
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.family.findUnique.mockResolvedValue({ timezone: "Asia/Dubai" });

    await postScan(app, scanBody({ text: "want to play soccer later?" }));

    expect(prismaMock.aiScanUsage.upsert).toHaveBeenCalledTimes(1);
    const call = prismaMock.aiScanUsage.upsert.mock.calls[0][0] as {
      where: { familyId_day: { familyId: string; day: string } };
      create: { scans: number; aiCalls: number };
      update: Record<string, unknown>;
    };
    expect(call.where.familyId_day.familyId).toBe("fam-1");
    expect(call.where.familyId_day.day).toMatch(/^\d{4}-\d{2}-\d{2}$/);
    expect(call.create).toMatchObject({ scans: 1, aiCalls: 1 });
    expect(call.update).toEqual({ scans: { increment: 1 }, aiCalls: { increment: 1 } });
    await app.close();
  });

  it("a scan the engine never answered is a scan but not a model call (#890)", async () => {
    // The fallback path is free: counting it as an AI call would overstate every family's bill, and the
    // whole point of the counter is to be the number a price is set from.
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", vi.fn(async () => { throw new Error("ECONNREFUSED"); }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.family.findUnique.mockResolvedValue({ timezone: "UTC" });

    await postScan(app, scanBody({ text: "want to play soccer later?" }));

    const call = prismaMock.aiScanUsage.upsert.mock.calls[0][0] as {
      create: { scans: number; aiCalls: number };
      update: Record<string, unknown>;
    };
    expect(call.create).toMatchObject({ scans: 1, aiCalls: 0 });
    // The mutant — always incrementing aiCalls — would bill a family for an engine that never ran.
    expect(call.update).toEqual({ scans: { increment: 1 } });
    await app.close();
  });

  it("a broken counter cannot fail the scan or lose the alert (#897 review, u5)", async () => {
    // The route is the child-safety path: a scan that 500s is a message never classified and an alert never
    // raised. The counter is allowed to fail; the verdict and the alert are not. Mutant: let the counter's
    // error escape (or move the write above the verdict) and this row goes red.
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.socialEvent.create.mockResolvedValue({ id: "se-1" });
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });
    prismaMock.aiScanUsage.upsert.mockRejectedValue(new Error("counter down"));

    const res = await postScan(app, scanBody());

    expect(res.statusCode).toBe(200);
    // #938 B3: the union keeps the higher severity. The text hits the local self-harm list, which is
    // critical by policy, so the model's "warning" no longer downgrades it.
    expect(res.json()).toMatchObject({ flagged: true, severity: "critical" });
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    // One retry on the way out, and still no throw: a unique-index race is not a scan failure either.
    expect(prismaMock.aiScanUsage.upsert).toHaveBeenCalledTimes(2);
    await app.close();
  });

  it("persists the flagged line's direction on a single scan (#1708)", async () => {
    // Mutant: omit direction from eventData or infer it from source.
    const app = await buildApp(socialRoutes, "/v1/social");
    try {
      vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { cyberbullying: 0.9 } }));
      prismaMock.child.findUnique.mockResolvedValue(CHILD);
      const response = await postScan(app, scanBody({
        text: "A synthetic flagged line",
        source: "screen",
        direction: "outbound",
      }));
      expect(response.statusCode).toBe(200);
      expect(response.json()).toMatchObject({ flagged: true });
      expect(prismaMock.socialEvent.create).toHaveBeenCalledWith(expect.objectContaining({
        data: expect.objectContaining({ direction: "outbound" }),
      }));
    } finally {
      await app.close();
    }
  });

  it("the day key is the family's zone, and a broken zone falls back to UTC (#897 review, u4/u9)", () => {
    // 21:30 UTC is 01:30 the next day in Dubai. A UTC key would file that scan under yesterday, and a
    // monthly figure would drift by a day per family without anyone seeing it. Tested on the pure function
    // rather than through the route: fake timers stall the rate limiter's own timers, and the property under
    // test is the arithmetic, not the transport.
    expect(localDay(new Date("2026-11-17T21:30:00Z"), "Asia/Dubai")).toBe("2026-11-18");
    expect(localDay(new Date("2026-11-17T21:30:00Z"), "UTC")).toBe("2026-11-17");
    // A zone the database should never hold: fall back to UTC, do not throw inside the scan path.
    expect(() => localDay(new Date("2026-11-17T21:30:00Z"), "Mars/Olympus")).not.toThrow();
    expect(localDay(new Date("2026-11-17T21:30:00Z"), "Mars/Olympus")).toBe("2026-11-17");
  });

  it("the counter's day is the family's, taken from the child row the route already read", async () => {
    // The route-level half of the same claim: the key written for a Dubai family is the Dubai day, and the
    // zone came from the query that already ran (no second family lookup on the scan path).
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);

    await postScan(app, scanBody({ text: "want to play soccer later?" }));

    const call = prismaMock.aiScanUsage.upsert.mock.calls[0][0] as { where: { familyId_day: { day: string } } };
    expect(call.where.familyId_day.day).toBe(localDay(new Date(), "Asia/Dubai"));
    expect(prismaMock.family.findUnique).not.toHaveBeenCalled();
    await app.close();
  });

  it("a scan whose engine call timed out is still a model attempt (#897 review, point a)", async () => {
    // A request that reached the engine and ran past the 5 s timeout was paid for; recording it as a free
    // local-pattern scan under-counts every family, which is the unsafe direction for a cost floor.
    const app = await buildApp(socialRoutes, "/v1/social");
    const timeout = Object.assign(new Error("timed out"), { name: "TimeoutError" });
    vi.stubGlobal("fetch", vi.fn(async () => { throw timeout; }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);

    await postScan(app, scanBody({ text: "want to play soccer later?" }));

    const call = prismaMock.aiScanUsage.upsert.mock.calls[0][0] as { create: { scans: number; aiCalls: number } };
    expect(call.create).toMatchObject({ scans: 1, aiCalls: 1 });
    await app.close();
  });

  it("flags risky text: vault row holds only ciphertext, alert has no preview snippet", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({
      flagged: true, severity: "warning", categories: { self_harm: 0.8, safe: 0.2 },
      model_version: "actual-checkpoint-v12", language: "en", cutoff: 0.6, path: "own",
    }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.socialEvent.create.mockResolvedValue({ id: "se-1" });
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const res = await postScan(app, scanBody());
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ flagged: true, severity: "critical", concernTypes: ["self_harm"] });

    // The vault row stores the AES-GCM payload — plaintext must never appear.
    const cipher = prismaMock.socialEvent.create.mock.calls[0][0] as {
      data: { previewCipher: string; severity: string; concernTypes: string[]; app: string; contact: string; childId: string };
    };
    expect(cipher.data).toMatchObject({
      childId: CHILD.id, app: "whatsapp", contact: "bully-1", severity: "critical", concernTypes: ["self_harm"],
      modelVersion: "actual-checkpoint-v12", lang: "en", topCategory: "self_harm", topScore: 0.8, cutoff: 0.6, path: "own",
    });
    expect(cipher.data.previewCipher).not.toContain(FLAGGED_TEXT);
    const payload = JSON.parse(cipher.data.previewCipher) as Parameters<typeof decryptForFamily>[0];
    expect(decryptForFamily(payload, VAULT_KEY)).toBe(FLAGGED_TEXT);

    // The alert metadata carries app/contact/concernTypes and localization values — no snippet.
    const alertData = prismaMock.alert.create.mock.calls[0][0] as { data: Record<string, unknown> };
    expect(alertData.data.category).toBe("social_concern");
    expect(alertData.data.metadata).toMatchObject({
      app: "whatsapp",
      contact: "bully-1",
      concernTypes: ["self_harm"],
      latestSourceEventId: "se-1",
      flaggedCount: 1,
      pushedCount: 1,
      pushedSeverity: "critical",
      summaryPending: false,
      summaryPushed: false,
      bodyKey: "alertBodySocialConcern",
      bodyParams: { app: "whatsapp", contact: "bully-1" },
    });
    expect(typeof (alertData.data.metadata as Record<string, unknown>).latestAt).toBe("string");
    expect(typeof (alertData.data.metadata as Record<string, unknown>).contactKey).toBe("string");
    expectKeyedAlertBody(alertData.data, "alertBodySocialConcern", { app: "whatsapp", contact: "bully-1" });
    expect(alertData.data.metadata).not.toHaveProperty("preview");

    // The family realtime channel received the alert.
    expect(familyAlertPublishes().length).toBe(1);
    await app.close();
  });

  it("keeps an uncertain contact scannable and marks its event and alert", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.socialEvent.create.mockResolvedValue({ id: "se-uncertain" });
    prismaMock.alert.create.mockResolvedValue({ id: "a-uncertain" });

    const res = await postScan(app, scanBody({ contact: "Best effort chat", contactUncertain: true }));

    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ flagged: true });
    expect(prismaMock.socialEvent.create.mock.calls[0][0].data).toMatchObject({
      contact: "Best effort chat",
      contactUncertain: true,
    });
    const alert = prismaMock.alert.create.mock.calls[0][0].data;
    expect(alert.metadata).toMatchObject({ contactUncertain: true });
    await app.close();
  });

  it("a scan with no contact carries no contact param, so the app never renders a placeholder (Fable n4)", async () => {
    // The English body says "A contact"; the PARAM must not. If the producer filled the param with the
    // English placeholder, a parent reading Arabic would see an English sentence fragment inside it.
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-nc" });
    prismaMock.alert.create.mockResolvedValue({ id: "a-nc" });

    const res = await postScan(app, scanBody({ contact: "" }));
    expect(res.statusCode).toBe(200);

    const alertData = (prismaMock.alert.create.mock.calls[0][0] as { data: Record<string, unknown> }).data;
    expect((alertData.metadata as { bodyParams: unknown }).bodyParams).toEqual({ app: "whatsapp" });
    expect((alertData.metadata as { bodyParams: Record<string, unknown> }).bodyParams).not.toHaveProperty("contact");
    await app.close();
  });

  it("truncates vault snippets to 240 characters before encrypting", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const long = "x".repeat(600);
    const res = await postScan(app, scanBody({ text: long }));
    expect(res.statusCode).toBe(200);
    const cipher = (prismaMock.socialEvent.create.mock.calls[0][0] as { data: { previewCipher: string } }).data;
    const payload = JSON.parse(cipher.previewCipher) as Parameters<typeof decryptForFamily>[0];
    expect(decryptForFamily(payload, VAULT_KEY)).toBe(long.slice(0, 240));
    await app.close();
  });

  it("stores a long message cut between whole characters and marks", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    // Mutant: a plain slice stores "[pho" at the end.
    const res = await postScan(app, scanBody({ text: `${"x".repeat(236)}[phone] and more` }));
    expect(res.statusCode).toBe(200);
    const stored = (prismaMock.socialEvent.create.mock.calls[0][0] as { data: { previewCipher: string } }).data;
    const payload = JSON.parse(stored.previewCipher) as Parameters<typeof decryptForFamily>[0];
    expect(decryptForFamily(payload, VAULT_KEY)).toBe("x".repeat(236));
    await app.close();
  });

  it("fails open to a local keyword check when the AI engine is down", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", vi.fn(async () => { throw new Error("ECONNREFUSED"); }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const res = await postScan(app, scanBody());
    expect(res.statusCode).toBe(200);
    expect(res.json().flagged).toBe(true);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledWith(
      expect.objectContaining({ data: expect.objectContaining({
        concernTypes: expect.arrayContaining(["self_harm"]), path: "rules", modelVersion: null, lang: null, topCategory: "self_harm", cutoff: null,
      }) }),
    );
    expect(prismaMock.alert.create).toHaveBeenCalled();
    await app.close();
  });

  // #863: the child sent Arabic insults and drug words over WhatsApp and nothing reached the parent.
  // These rows pin the two halves of the fix: the local list now reads Arabic, and a local hit survives a
  // model answer of "not flagged" instead of being suppressed by it.
  it("the local fallback reads Arabic insults, drug words and self-harm phrasing (#863)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", vi.fn(async () => { throw new Error("ECONNREFUSED"); }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const cases: Array<[string, string]> = [
      ["غبي وما أحد يحبك", "cyberbullying"],
      ["أريد أن أموت", "self_harm"],
      ["عندي حشيش في الشارع", "substance_use"],
      ["he offered me weed after school", "substance_use"],
    ];
    for (const [text, concern] of cases) {
      prismaMock.socialEvent.create.mockClear();
      const res = await postScan(app, scanBody({ text }));
      expect(res.statusCode).toBe(200);
      expect(res.json().flagged, text).toBe(true);
      expect(prismaMock.socialEvent.create).toHaveBeenCalledWith(
        expect.objectContaining({ data: expect.objectContaining({ concernTypes: expect.arrayContaining([concern]) }) }),
      );
    }
    await app.close();
  });

  it("a local hit is not suppressed by a model that answered \"not flagged\" (#863)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    // The engine is reachable and says safe — the rules layer did exactly this for Arabic.
    vi.stubGlobal("fetch", aiOk({
      flagged: false, severity: "info", categories: { safe: 0.99, cyberbullying: 0.4 },
      model_version: "actual-checkpoint-v12", language: "ar", cutoff: 0.6, path: "own",
    }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const res = await postScan(app, scanBody({ text: "أريد أن أموت" }));
    expect(res.statusCode).toBe(200);
    expect(res.json().flagged).toBe(true);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledWith(expect.objectContaining({
      data: expect.objectContaining({
        modelVersion: "actual-checkpoint-v12", lang: "ar", cutoff: 0.6,
        topCategory: "self_harm", topScore: null, path: "rules",
      }),
    }));
    expect(prismaMock.alert.create).toHaveBeenCalled();
    await app.close();
  });

  // Antigravity's #938 B2: token boundaries. Each of these is a real word whose stem appears in the
  // Arabic list, and each once raised a false drug or bullying alert to a parent.
  it("Arabic stems do not fire inside ordinary words (#938 B2)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 0.99 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const benign = [
      "فيبدأ الدرس بعد الجرس",
      "قميص خمري جديد",
      "نشاهد مباراة رغبي الليلة",
    ];
    for (const text of benign) {
      prismaMock.socialEvent.create.mockClear();
      const res = await postScan(app, scanBody({ text }));
      expect(res.statusCode).toBe(200);
      expect(res.json().flagged, text).toBe(false);
      expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    }
    await app.close();
  });

  it("a mixed message keeps the critical concern the model missed (#938 B3)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    // The model sees the English insult and stops there; the Arabic clause is a self-harm statement.
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { cyberbullying: 0.9, safe: 0.1 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const text = "you loser, أريد أن أموت";
    const res = await postScan(app, scanBody({ text }));
    expect(res.statusCode).toBe(200);
    expect(res.json().flagged).toBe(true);
    expect(res.json().severity).toBe("critical");
    expect(res.json().concernTypes).toEqual(expect.arrayContaining(["cyberbullying", "self_harm"]));
    await app.close();
  });

  it("throttles repeat alerts per app within 10 minutes but always writes the vault row", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.8, safe: 0.2 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const first = await postScan(app, scanBody({ text: "first kill yourself" }));
    expect(first.json().flagged).toBe(true);
    const second = await postScan(app, scanBody({ text: "second kill yourself" }));
    expect(second.json().flagged).toBe(true);

    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(2);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(familyAlertPublishes().length).toBe(1);
    await app.close();
  });

  it("uses the gaming_chat category for Discord messages", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { cyberbullying: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });

    const res = await postScan(app, scanBody({ app: "discord" }));
    expect(res.statusCode).toBe(200);
    expect((prismaMock.alert.create.mock.calls[0][0] as { data: { category: string } }).data.category).toBe("gaming_chat");
    await app.close();
  });

  it("stores a scan whose contact is null as an unknown contact instead of rejecting it (#1050)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: true, severity: "warning", categories: { cyberbullying: 0.9 } }));
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.alert.create.mockResolvedValue({ id: "a-1" });
    const res = await postScan(app, scanBody({ contact: null }));
    expect(res.statusCode).toBe(200);
    // The capture must still reach the vault: before this fix a null contact failed schema validation and the
    // whole message was dropped (no vault row, no alert, nothing for a parent to review).
    const eventData = prismaMock.socialEvent.create.mock.calls[0][0] as { data: { contact: string } };
    expect(eventData.data.contact).toBe("");
    await app.close();
  });

  it("rejects a scan without a valid HMAC signature (401)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const res = await app.inject({ method: "POST", url: "/v1/social/scan", payload: scanBody() });
    expect(res.statusCode).toBe(401);
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects a well-signed scan with an invalid payload (400)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const raw = JSON.stringify({ childId: CHILD.id, app: "whatsapp" }); // missing text
    const res = await app.inject({
      method: "POST",
      url: "/v1/social/scan",
      headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(400);
    await app.close();
  });

  it("returns 404 for a well-signed scan naming an unknown child", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 1 } }));
    prismaMock.child.findUnique.mockResolvedValue(null);
    const res = await postScan(app, scanBody());
    expect(res.statusCode).toBe(404);
    expect(res.json().error).toBe("child_not_found");
    await app.close();
  });

  /**
   * #490: an agent sends a flush as one `{ items: [...] }` request. Each item is answered on its own,
   * in order, so one bad item doesn't drop the others; more than SCAN_BATCH_MAX (6) is a 400.
   */
  describe("batched scans (#490)", () => {
    const flaggedAi = () => aiOk({ flagged: true, severity: "warning", categories: { self_harm: 0.8, safe: 0.2 } });

    it("scans an array body and answers each item in order", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      vi.stubGlobal("fetch", flaggedAi());
      prismaMock.child.findUnique.mockResolvedValue(CHILD);
      const res = await postScan(app, { items: [scanBody({ text: "one kill yourself" }), scanBody({ text: "two kill yourself" })] });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual({
        results: [
          { ok: true, flagged: true, severity: "critical", concernTypes: ["self_harm"] },
          { ok: true, flagged: true, severity: "critical", concernTypes: ["self_harm"] },
        ],
      });
      expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(2);
      await app.close();
    });

    it("keeps each flagged line's direction independently, including unknown (#1708)", async () => {
      // Mutants: borrow direction across items, assume inbound, or reject missing/unknown metadata.
      const app = await buildApp(socialRoutes, "/v1/social");
      try {
        vi.stubGlobal("fetch", flaggedAi());
        prismaMock.child.findUnique.mockResolvedValue(CHILD);
        const res = await postScan(app, { items: [
          scanBody({ contact: "fixture-in", direction: "inbound" }),
          scanBody({ contact: "fixture-out", direction: "outbound" }),
          scanBody({ contact: "fixture-legacy", source: "notification" }),
          scanBody({ contact: "fixture-null", direction: null }),
          scanBody({ contact: "fixture-other", direction: "unknown" }),
        ] });
        expect(res.statusCode).toBe(200);
        expect(res.json().results.map((item: { flagged?: boolean }) => item.flagged)).toEqual([true, true, true, true, true]);
        const events = prismaMock.socialEvent.create.mock.calls.map(([call]) =>
          (call as { data: { contact: string; direction: string | null } }).data);
        expect(Object.fromEntries(events.map(({ contact, direction }) => [contact, direction]))).toEqual({
          "fixture-in": "inbound",
          "fixture-out": "outbound",
          "fixture-legacy": null,
          "fixture-null": null,
          "fixture-other": null,
        });
      } finally {
        await app.close();
      }
    });

    it("takes exactly 6 items and refuses 7 as a whole", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 1 } }));
      prismaMock.child.findUnique.mockResolvedValue(CHILD);
      const six = await postScan(app, { items: Array.from({ length: 6 }, (_, i) => scanBody({ text: `hello ${i}` })) });
      expect(six.statusCode).toBe(200);
      expect(six.json().results).toHaveLength(6);
      const seven = await postScan(app, { items: Array.from({ length: 7 }, (_, i) => scanBody({ text: `hello ${i}` })) });
      expect(seven.statusCode).toBe(400);
      expect(seven.json()).not.toHaveProperty("results");
      await app.close();
    });

    it("a failing item 2 is reported on its own; items 1 and 3 are stored", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      vi.stubGlobal("fetch", flaggedAi());
      prismaMock.child.findUnique.mockImplementation((async (args: { where: { id: string } }) =>
        args.where.id === CHILD.id ? CHILD : null) as never);
      const res = await postScan(app, {
        items: [
          scanBody({ text: "one kill yourself" }),
          scanBody({ childId: "child-unknown", text: "two kill yourself" }),
          scanBody({ text: "three kill yourself" }),
        ],
      });
      expect(res.statusCode).toBe(200);
      const results = res.json().results as Array<Record<string, unknown>>;
      expect(results.map((r) => r.ok)).toEqual([true, false, true]);
      expect(results[1]).toEqual({ ok: false, reason: "child_not_found" });
      expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(2);
      const stored = prismaMock.socialEvent.create.mock.calls.map((c) => (c[0] as { data: { childId: string } }).data.childId);
      expect(stored).toEqual([CHILD.id, CHILD.id]);
      await app.close();
    });

    it("an invalid item is reported as invalid_item without failing the batch", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 1 } }));
      prismaMock.child.findUnique.mockResolvedValue(CHILD);
      const res = await postScan(app, { items: [{ childId: CHILD.id, app: "whatsapp" }, scanBody({ text: "hi" })] });
      expect(res.statusCode).toBe(200);
      expect(res.json().results).toEqual([
        { ok: false, reason: "invalid_item" },
        { ok: true, flagged: false, severity: "info", concernTypes: [] },
      ]);
      await app.close();
    });

    it("scans the items concurrently, so a slow AI engine costs one wait, not six (#498 review)", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      const DELAY_MS = 300;
      vi.stubGlobal("fetch", vi.fn(async () => {
        await new Promise((resolve) => setTimeout(resolve, DELAY_MS));
        return { ok: true, json: async () => ({ flagged: false, severity: "info", categories: { safe: 1 } }) };
      }) as unknown as typeof fetch);
      prismaMock.child.findUnique.mockResolvedValue(CHILD);
      const started = Date.now();
      const res = await postScan(app, { items: Array.from({ length: 6 }, (_, i) => scanBody({ text: `hello ${i}` })) });
      const elapsed = Date.now() - started;
      expect(res.statusCode).toBe(200);
      expect(res.json().results).toHaveLength(6);
      // Serial would take 6 × 300 ms; concurrent takes about one delay.
      expect(elapsed).toBeLessThan(2 * DELAY_MS);
      await app.close();
    });

    it("the single-item body older agents send still works, unchanged", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      vi.stubGlobal("fetch", flaggedAi());
      prismaMock.child.findUnique.mockResolvedValue(CHILD);
      const res = await postScan(app, scanBody());
      expect(res.statusCode).toBe(200);
      // #938 B3: the union keeps the higher severity, so the local self-harm hit makes this critical.
      expect(res.json()).toEqual({ flagged: true, severity: "critical", concernTypes: ["self_harm"] });
      expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
      await app.close();
    });

    /**
     * Per-device v2 HMAC regression coverage for #967 (tracked in osra-security#46):
     * `postScan` above signs with the global service secret (`caller: "ai-engine"`), which bypasses
     * per-device secret lookup in `authenticateInternalRequest`. These four cases exercise the real
     * child-agent wire path (per-device `internalSecret`, no `x-familyshield-caller`, no `x-device-id`).
     *
     * Mutants killed:
     * - Removing root `deviceId` from the batch envelope turns case 1 into 401 `invalid_signature` (proven in case 2).
     * - Removing the `device.childId !== childId` or `deviceId !== device.id` check in `scanOne` lets the
     *   foreign items in case 3 pass instead of returning `cross_child_forbidden` / `device_mismatch`.
     */
    describe("per-device v2 HMAC batch authentication (#967)", () => {
      const DEVICE_SECRET = "test-device-a-hmac-secret";
      const DEVICE_A = { id: "dev-a", childId: CHILD.id, internalSecret: DEVICE_SECRET };

      function mockPairedDevice() {
        prismaMock.device.findUnique.mockImplementation((async (args: { where: { id: string } }) =>
          args.where.id === DEVICE_A.id ? DEVICE_A : null) as never);
      }

      it("accepts the #967 root-deviceId batch envelope signed with the device's own secret", async () => {
        const app = await buildApp(socialRoutes, "/v1/social");
        mockPairedDevice();
        vi.stubGlobal("fetch", flaggedAi());
        prismaMock.child.findUnique.mockResolvedValue(CHILD);
        const raw = JSON.stringify({
          deviceId: DEVICE_A.id,
          items: [scanBody({ deviceId: DEVICE_A.id, source: "notification" })],
        });
        const res = await app.inject({
          method: "POST",
          url: "/v1/social/scan",
          headers: { "content-type": "application/json", ...signV2(DEVICE_SECRET, raw) },
          payload: raw,
        });
        expect(res.statusCode).toBe(200);
        expect(res.json()).toEqual({
          results: [{ ok: true, flagged: true, severity: "critical", concernTypes: ["self_harm"] }],
        });
        await app.close();
      });

      it("rejects a batch without root deviceId under per-device v2 HMAC with 401 invalid_signature", async () => {
        const app = await buildApp(socialRoutes, "/v1/social");
        mockPairedDevice();
        const raw = JSON.stringify({
          items: [scanBody({ deviceId: DEVICE_A.id, source: "notification" })],
        });
        const res = await app.inject({
          method: "POST",
          url: "/v1/social/scan",
          headers: { "content-type": "application/json", ...signV2(DEVICE_SECRET, raw) },
          payload: raw,
        });
        expect(res.statusCode).toBe(401);
        expect(res.json()).toEqual({ error: "invalid_signature", reason: "invalid_signature" });
        await app.close();
      });

      it("refuses foreign childId and foreign deviceId items inside a valid device-A batch without dropping valid items", async () => {
        const app = await buildApp(socialRoutes, "/v1/social");
        mockPairedDevice();
        const fetchMock = aiOk({ flagged: false, severity: "info", categories: { safe: 1 } });
        vi.stubGlobal("fetch", fetchMock);
        prismaMock.child.findUnique.mockResolvedValue(CHILD);
        const raw = JSON.stringify({
          deviceId: DEVICE_A.id,
          items: [
            scanBody({ deviceId: DEVICE_A.id, text: "benign message" }),
            scanBody({ childId: "child-other", deviceId: DEVICE_A.id, text: "foreign child" }),
            scanBody({ deviceId: "dev-other", text: "foreign device" }),
          ],
        });
        const res = await app.inject({
          method: "POST",
          url: "/v1/social/scan",
          headers: { "content-type": "application/json", ...signV2(DEVICE_SECRET, raw) },
          payload: raw,
        });
        expect(res.statusCode).toBe(200);
        expect(res.json()).toEqual({
          results: [
            { ok: true, flagged: false, severity: "info", concernTypes: [] },
            { ok: false, reason: "cross_child_forbidden" },
            { ok: false, reason: "device_mismatch" },
          ],
        });
        // Codex (#970 7062553658): rejected entries must never invoke the analyzer or create stored side effects.
        expect(fetchMock).toHaveBeenCalledTimes(1);
        expect(JSON.parse(String(fetchMock.mock.calls[0]?.[1]?.body ?? "{}"))).toMatchObject({
          text: "benign message",
        });
        expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
        expect(prismaMock.alert.create).not.toHaveBeenCalled();
        await app.close();
      });

      it("preserves single-item compatibility under per-device v2 HMAC", async () => {
        const app = await buildApp(socialRoutes, "/v1/social");
        mockPairedDevice();
        vi.stubGlobal("fetch", aiOk({ flagged: false, severity: "info", categories: { safe: 1 } }));
        prismaMock.child.findUnique.mockResolvedValue(CHILD);
        const raw = JSON.stringify(scanBody({ deviceId: DEVICE_A.id, text: "benign single" }));
        const res = await app.inject({
          method: "POST",
          url: "/v1/social/scan",
          headers: { "content-type": "application/json", ...signV2(DEVICE_SECRET, raw) },
          payload: raw,
        });
        expect(res.statusCode).toBe(200);
        expect(res.json()).toEqual({ flagged: false, severity: "info", concernTypes: [] });
        await app.close();
      });
    });
  });

  describe("parent feedback (#1065)", () => {
    const event = {
      id: "se-feedback",
      childId: CHILD.id,
      app: "whatsapp",
      contact: "c-1",
      severity: "critical",
      modelVersion: "v9b",
      lang: "ar",
      topCategory: "self_harm",
      topScore: 0.41,
      cutoff: null,
      path: "own",
      child: { familyId: "fam-1" },
    };

    function mockEvent() {
      prismaMock.socialEvent.findUnique.mockResolvedValue(event);
    }

    it("creates one parent vote with the flag-time model snapshot and voter name", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
      let row: Record<string, unknown> | null = null;
      prismaMock.$queryRaw.mockImplementation(async (...values: unknown[]) => {
        const query = String(values[0]);
        if (query.includes('"Parent"') && query.includes("FOR UPDATE")) return [{ id: values[1] }];
        row = {
          id: values[1], socialEventId: values[2], parentId: values[3], verdict: values[4], parent: { displayName: "Parent One" },
          firstVotedAt: values[5], lastChangedAt: values[6], changeCount: 0, modelVersion: values[7],
          topCategory: values[8],
        };
        return [row];
      });
      prismaMock.socialEventFeedback.findUniqueOrThrow.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.findFirst.mockImplementation(async () => row);

      const res = await app.inject({
        method: "POST",
        url: "/v1/social/events/se-feedback/feedback",
        headers: authHeader(app),
        payload: { verdict: "concerning" },
      });

      expect(res.statusCode).toBe(200);
      expect(prismaMock.socialEvent.findUnique).toHaveBeenCalledWith({ where: { id: event.id }, include: { child: CHILD_REF } });
      expect(row).toMatchObject({
        socialEventId: event.id,
        parentId: "parent-1",
        parent: { displayName: "Parent One" },
        verdict: "concerning",
        changeCount: 0,
        modelVersion: "v9b",
        topCategory: "self_harm",
      });
      // D6 (#1375): the event's language, score, cutoff, path and severity never reach the vote.
      const insertCalls = prismaMock.$queryRaw.mock.calls.filter((call) =>
        String(call[0]).includes('INSERT INTO "SocialEventFeedback"'),
      );
      expect(insertCalls).toHaveLength(1);
      expect(insertCalls[0]).toHaveLength(9);
      expect(insertCalls[0]![0].join("")).toContain('WHERE "SocialEventFeedback"."verdict" <> EXCLUDED."verdict"');
      expect(res.json().feedback).toMatchObject({ verdict: "concerning", parentDisplayName: "Parent One", changeCount: 0 });
      expect(res.json().latestFeedback).toEqual(res.json().feedback);
      await app.close();
    });

    it("keeps concurrent identical first POSTs idempotent", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
      let row: Record<string, unknown> | null = null;
      prismaMock.$queryRaw.mockImplementation(async (...values: unknown[]) => {
        await Promise.resolve();
        const query = String(values[0]);
        if (query.includes('"Parent"') && query.includes("FOR UPDATE")) return [{ id: values[1] }];
        if (row) return [];
        row = {
          id: values[1], socialEventId: values[2], parentId: values[3], verdict: values[4], parent: { displayName: "Parent One" },
          firstVotedAt: values[5], lastChangedAt: values[6], changeCount: 0,
        };
        return [row];
      });
      prismaMock.socialEventFeedback.findUniqueOrThrow.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.findFirst.mockImplementation(async () => row);
      const post = () => app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app), payload: { verdict: "concerning" },
      });

      const [first, second] = await Promise.all([post(), post()]);

      expect(first.statusCode).toBe(200);
      expect(second.statusCode).toBe(200);
      const insertCalls = prismaMock.$queryRaw.mock.calls.filter((call) =>
        String(call[0]).includes('INSERT INTO "SocialEventFeedback"'),
      );
      expect(insertCalls).toHaveLength(2);
      expect(row).toMatchObject({ verdict: "concerning", changeCount: 0 });
      expect(first.json().feedback).toEqual(second.json().feedback);
      expect(first.json().latestFeedback).toEqual(first.json().feedback);
      await app.close();
    });

    it("applies different concurrent first verdicts instead of losing one", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
      let row: Record<string, unknown> | null = null;
      prismaMock.$queryRaw.mockImplementation(async (...values: unknown[]) => {
        await Promise.resolve();
        const query = String(values[0]);
        if (query.includes('"Parent"') && query.includes("FOR UPDATE")) return [{ id: values[1] }];
        const verdict = values[4] as string;
        if (row?.verdict === verdict) return [];
        row = row
          ? { ...row, verdict, lastChangedAt: values[6], changeCount: 1 }
          : { id: values[1], socialEventId: values[2], parentId: values[3], verdict, parent: { displayName: "Parent One" }, firstVotedAt: values[5], lastChangedAt: values[6], changeCount: 0 };
        return [row];
      });
      prismaMock.socialEventFeedback.findUniqueOrThrow.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.findFirst.mockImplementation(async () => row);
      const post = (verdict: string) => app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app), payload: { verdict },
      });

      const [concerning, notConcerning] = await Promise.all([post("concerning"), post("not_concerning")]);

      expect(concerning.statusCode).toBe(200);
      expect(notConcerning.statusCode).toBe(200);
      expect(["concerning", "not_concerning"]).toContain(row?.verdict);
      expect(row?.changeCount).toBe(1);
      expect(concerning.json().feedback.verdict).toBe("concerning");
      expect(notConcerning.json().feedback.verdict).toBe("not_concerning");
      expect(concerning.json().latestFeedback).not.toBeNull();
      expect(notConcerning.json().latestFeedback).not.toBeNull();
      await app.close();
    });

    it("keeps concurrent changes from an existing vote idempotent", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      const initial = {
        id: "vote-1", socialEventId: event.id, parentId: "parent-1", verdict: "concerning", parent: { displayName: "Parent One" },
        firstVotedAt: new Date("2026-11-01T00:00:00Z"), lastChangedAt: new Date("2026-11-01T00:00:00Z"), changeCount: 0,
      };
      let row: Record<string, unknown> = { ...initial };
      prismaMock.socialEventFeedback.findUnique.mockResolvedValue(initial);
      prismaMock.$queryRaw.mockImplementation(async (...values: unknown[]) => {
        const query = String(values[0]);
        if (query.includes('"Parent"') && query.includes('FOR UPDATE')) return [{ id: values[1] }];
        const verdict = values[4] as string;
        if (row.verdict === verdict) return [];
        row = { ...row, verdict, lastChangedAt: values[6], changeCount: Number(row.changeCount) + 1 };
        return [row];
      });
      prismaMock.socialEventFeedback.findUniqueOrThrow.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.findFirst.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
        row = { ...row, ...data, changeCount: Number(row.changeCount) + 1 };
        return row;
      });
      const post = () => app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app), payload: { verdict: "not_concerning" },
      });

      const [first, second] = await Promise.all([post(), post()]);

      expect(first.statusCode).toBe(200);
      expect(second.statusCode).toBe(200);
      expect(row).toMatchObject({ verdict: "not_concerning", changeCount: 1 });
      expect(first.json().feedback.changeCount).toBe(1);
      expect(second.json().feedback.changeCount).toBe(1);
      expect(first.json().latestFeedback).toEqual(first.json().feedback);
      expect(second.json().latestFeedback).toEqual(second.json().feedback);
      expect(prismaMock.socialEventFeedback.update).not.toHaveBeenCalled();
      await app.close();
    });

    it("changes a vote, replays it without another change, and withdraws idempotently", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      let row: Record<string, unknown> | null = null;
      prismaMock.socialEventFeedback.findUnique.mockImplementation(async () => row);
      prismaMock.$queryRaw.mockImplementation(async (...values: unknown[]) => {
        const query = String(values[0]);
        if (query.includes('"Parent"') && query.includes('FOR UPDATE')) return [{ id: values[1] }];
        const verdict = values[4] as string;
        if (row?.verdict === verdict) return [];
        row = row
          ? { ...row, verdict, lastChangedAt: values[6], changeCount: 1 }
          : { id: values[1], socialEventId: values[2], parentId: values[3], verdict, parent: { displayName: "Parent One" }, firstVotedAt: values[5], lastChangedAt: values[6], changeCount: 0 };
        return [row];
      });
      prismaMock.socialEventFeedback.findUniqueOrThrow.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.findFirst.mockImplementation(async () => row);
      prismaMock.socialEventFeedback.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
        row = {
          ...row,
          ...data,
          changeCount: typeof data.changeCount === "object"
            ? Number(row?.changeCount) + Number((data.changeCount as { increment: number }).increment)
            : data.changeCount,
        };
        return row;
      });
      prismaMock.socialEventFeedback.deleteMany.mockImplementation(async () => {
        const count = row ? 1 : 0;
        row = null;
        return { count };
      });
      const post = (verdict: string) => app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app), payload: { verdict },
      });

      const first = await post("concerning");
      expect(first.statusCode).toBe(200);
      const firstChangedAt = first.json().feedback.lastChangedAt;
      const replay = await post("concerning");
      expect(replay.statusCode).toBe(200);
      expect(replay.json().feedback.lastChangedAt).toBe(firstChangedAt);
      expect(prismaMock.socialEventFeedback.update).not.toHaveBeenCalled();

      const changed = await post("not_concerning");
      expect(changed.json().feedback).toMatchObject({ verdict: "not_concerning", changeCount: 1, parentDisplayName: "Parent One" });
      expect(prismaMock.socialEventFeedback.update).not.toHaveBeenCalled();

      for (let attempt = 0; attempt < 2; attempt += 1) {
        const withdrawn = await app.inject({ method: "DELETE", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app) });
        expect(withdrawn.statusCode).toBe(200);
        expect(withdrawn.json()).toEqual({ feedback: null, latestFeedback: null });
      }
      expect(row).toBeNull();
      expect(prismaMock.socialEventFeedback.deleteMany).toHaveBeenCalledTimes(2);
      await app.close();
    });

    it("returns own and latest feedback for two parents and preserves the other vote after withdrawal", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      let clock = 1_000;
      let rows: Array<Record<string, unknown>> = [];
      const find = (parentId: string) => rows.find((row) => row.parentId === parentId) ?? null;
      const latest = () => [...rows].sort((a, b) => Number(new Date(b.lastChangedAt as string)) - Number(new Date(a.lastChangedAt as string)))[0] ?? null;
      prismaMock.parent.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => ({
        id: where.id, familyId: "fam-1", displayName: where.id === "parent-1" ? "Parent One" : "Parent Two", role: "owner", permissions: [],
      }));
      prismaMock.socialEventFeedback.findUnique.mockImplementation(async ({ where }: { where: { socialEventId_parentId: { parentId: string } } }) => find(where.socialEventId_parentId.parentId));
      prismaMock.socialEventFeedback.findUniqueOrThrow.mockImplementation(async ({ where }: { where: { socialEventId_parentId: { parentId: string } } }) => find(where.socialEventId_parentId.parentId));
      prismaMock.socialEventFeedback.findFirst.mockImplementation(async () => latest());
      prismaMock.$queryRaw.mockImplementation(async (...values: unknown[]) => {
        if (String(values[0]).includes('"Parent"') && String(values[0]).includes('FOR UPDATE')) return [{ id: values[1] }];
        const parentId = values[3] as string;
        const verdict = values[4] as string;
        const previous = find(parentId);
        if (previous?.verdict === verdict) return [];
        const row = previous
          ? { ...previous, verdict, lastChangedAt: new Date(clock += 1000), changeCount: Number(previous.changeCount) + 1 }
          : { id: values[1], socialEventId: values[2], parentId, verdict, parent: { displayName: parentId === "parent-1" ? "Parent One" : "Parent Two" }, firstVotedAt: values[5], lastChangedAt: new Date(clock += 1000), changeCount: 0 };
        rows = [...rows.filter((item) => item.parentId !== parentId), row];
        return [row];
      });
      prismaMock.socialEventFeedback.update.mockImplementation(async ({ where, data }: { where: { socialEventId_parentId: { parentId: string } }; data: Record<string, unknown> }) => {
        const previous = find(where.socialEventId_parentId.parentId)!;
        const row = { ...previous, ...data, lastChangedAt: new Date(clock += 1000), changeCount: Number(previous.changeCount) + 1 };
        rows = [...rows.filter((item) => item.parentId !== row.parentId), row];
        return row;
      });
      prismaMock.socialEventFeedback.deleteMany.mockImplementation(async ({ where }: { where: { parentId: string } }) => {
        rows = rows.filter((row) => row.parentId !== where.parentId);
        return { count: 1 };
      });
      const post = (parentId: string, verdict: string) => app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app, "fam-1", parentId), payload: { verdict },
      });
      const withdraw = (parentId: string) => app.inject({
        method: "DELETE", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app, "fam-1", parentId),
      });

      const first = await post("parent-1", "concerning");
      expect(first.json().feedback.parentDisplayName).toBe("Parent One");
      expect(first.json().latestFeedback.parentDisplayName).toBe("Parent One");
      const same = await post("parent-2", "concerning");
      expect(same.json().feedback.parentDisplayName).toBe("Parent Two");
      expect(same.json().latestFeedback.parentDisplayName).toBe("Parent Two");
      const different = await post("parent-2", "not_concerning");
      expect(different.json().feedback).toMatchObject({ verdict: "not_concerning", changeCount: 1 });
      expect(different.json().latestFeedback.parentDisplayName).toBe("Parent Two");
      const replay = await post("parent-1", "concerning");
      expect(replay.json().feedback.parentDisplayName).toBe("Parent One");
      expect(replay.json().latestFeedback.parentDisplayName).toBe("Parent Two");

      const cleared = await withdraw("parent-1");
      expect(cleared.json()).toEqual({ feedback: null, latestFeedback: expect.objectContaining({ parentDisplayName: "Parent Two", verdict: "not_concerning" }) });
      expect((await withdraw("parent-2")).json()).toEqual({ feedback: null, latestFeedback: null });
      await app.close();
    });

    it("reads the current parent display name through the relation, not a stale copied name (#1113)", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", displayName: "Current parent", role: "owner", permissions: [] });
      const row = {
        id: "vote-1", socialEventId: "se-feedback", parentId: "parent-1", verdict: "concerning",
        parent: { displayName: "Current parent" },
        firstVotedAt: new Date("2026-01-01T00:00:00Z"), lastChangedAt: new Date("2026-01-01T00:00:00Z"), changeCount: 0,
      };
      prismaMock.socialEventFeedback.findUnique.mockResolvedValue(row);
      prismaMock.socialEventFeedback.findFirst.mockResolvedValue(row);

      const res = await app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback",
        headers: authHeader(app, "fam-1", "parent-1"), payload: { verdict: "concerning" },
      });

      expect(res.statusCode).toBe(200);
      expect(res.json().feedback.parentDisplayName).toBe("Current parent");
      expect(res.json().latestFeedback.parentDisplayName).toBe("Current parent");
      expect(prismaMock.socialEventFeedback.findFirst).toHaveBeenCalledWith({
        where: { socialEventId: "se-feedback" },
        orderBy: { lastChangedAt: "desc" },
        include: { parent: { select: { displayName: true } } },
      });
      await app.close();
    });

    it("is parent-only and refuses a foreign family's event before writing", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      const url = "/v1/social/events/se-feedback/feedback";
      expect((await app.inject({ method: "POST", url, payload: { verdict: "concerning" } })).statusCode).toBe(401);
      expect((await app.inject({ method: "POST", url, headers: deviceHeader(app), payload: { verdict: "concerning" } })).statusCode).toBe(403);
      prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-2", familyId: "fam-2", displayName: "Other", role: "owner", permissions: [] });
      const foreign = await app.inject({ method: "POST", url, headers: authHeader(app, "fam-2", "parent-2"), payload: { verdict: "concerning" } });
      expect(foreign.statusCode).toBe(403);
      expect(prismaMock.socialEventFeedback.create).not.toHaveBeenCalled();
      expect(prismaMock.$queryRaw).not.toHaveBeenCalled();
      expect(prismaMock.socialEventFeedback.update).not.toHaveBeenCalled();
      await app.close();
    });

    it("requires the social permission for guardian feedback writes", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      prismaMock.parent.findUnique.mockResolvedValue({
        id: "parent-1", familyId: "fam-1", displayName: "Guardian", role: "guardian", permissions: [],
      });
      const url = "/v1/social/events/se-feedback/feedback";
      for (const method of ["POST", "DELETE"] as const) {
        const res = await app.inject({ method, url, headers: authHeader(app), payload: { verdict: "concerning" } });
        expect(res.statusCode).toBe(403);
        expect(res.json()).toEqual({ error: "permission_required", permission: "social" });
      }
      expect(prismaMock.socialEventFeedback.create).not.toHaveBeenCalled();
      expect(prismaMock.$queryRaw).not.toHaveBeenCalled();
      expect(prismaMock.socialEventFeedback.deleteMany).not.toHaveBeenCalled();
      await app.close();
    });

    it("rejects an unknown verdict without writing", async () => {
      const app = await buildApp(socialRoutes, "/v1/social");
      mockEvent();
      const res = await app.inject({
        method: "POST", url: "/v1/social/events/se-feedback/feedback", headers: authHeader(app), payload: { verdict: "unsafe" },
      });
      expect(res.statusCode).toBe(400);
      expect(prismaMock.socialEventFeedback.findUnique).not.toHaveBeenCalled();
      await app.close();
    });
  });

  it("lists vault events decrypted, newest first, with filters", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const previewCipher = JSON.stringify(encryptForFamily("are you alone tonight?", VAULT_KEY));
    prismaMock.socialEvent.findMany.mockResolvedValue([
      { id: "se-1", app: "whatsapp", contact: "c-1", severity: "critical", contactUncertain: true, previewCipher, concernTypes: ["grooming"], createdAt: "2026-09-16T10:00:00Z",
        feedback: [
          { parentId: "parent-2", verdict: "not_concerning", parent: { displayName: "Parent Two" }, firstVotedAt: "2026-09-16T10:01:00Z", lastChangedAt: "2026-09-16T10:03:00Z", changeCount: 2 },
          { parentId: "parent-1", verdict: "concerning", parent: { displayName: "Parent One" }, firstVotedAt: "2026-09-16T10:00:00Z", lastChangedAt: "2026-09-16T10:02:00Z", changeCount: 0 },
        ] },
      { id: "se-2", app: "whatsapp", contact: "c-2", severity: "critical", previewCipher, concernTypes: ["grooming"], createdAt: "2026-09-16T09:00:00Z", feedback: [] },
    ]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/social/events?childId=child-1&app=whatsapp&severity=critical&limit=10",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.socialEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { childId: "child-1", app: "whatsapp", severity: "critical" },
        orderBy: [{ createdAt: "desc" }, { id: "desc" }],
        take: 10,
        include: { feedback: { orderBy: { lastChangedAt: "desc" }, include: { parent: { select: { displayName: true } } } } },
      }),
    );
    const item = res.json().items[0];
    expect(item.preview).toBe("are you alone tonight?");
    expect(item).toMatchObject({ id: "se-1", app: "whatsapp", contact: "c-1", severity: "critical", contactUncertain: true, concernTypes: ["grooming"] });
    expect(item.latestFeedback).toEqual({ verdict: "not_concerning", parentDisplayName: "Parent Two", firstVotedAt: "2026-09-16T10:01:00Z", lastChangedAt: "2026-09-16T10:03:00Z", changeCount: 2 });
    expect(item.ownFeedback).toEqual({ verdict: "concerning", parentDisplayName: "Parent One", firstVotedAt: "2026-09-16T10:00:00Z", lastChangedAt: "2026-09-16T10:02:00Z", changeCount: 0 });
    expect(res.json().items[1].contactUncertain).toBe(false);
    // An older event with no direction still returns its preview and an explicit null.
    expect(res.json().items[1]).toMatchObject({ preview: "are you alone tonight?", flaggedDirection: null });
    expect(res.json().items[1].latestFeedback).toBeNull();
    expect(res.json().items[1].ownFeedback).toBeNull();
    await app.close();
  });

  it("looks up the exact vault event for the child without substituting a different event", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const previewCipher = JSON.stringify(encryptForFamily("A synthetic event preview", VAULT_KEY));
    const events = [
      { id: "se-newer", childId: CHILD.id, direction: "inbound", createdAt: "2026-09-16T10:00:00Z" },
      { id: "se-other-child", childId: "child-2", createdAt: "2026-09-16T09:30:00Z" },
      { id: "se-target", childId: CHILD.id, direction: "outbound", createdAt: "2026-09-16T09:00:00Z" },
    ].map((event) => ({ ...event, app: "whatsapp", contact: "c-1", severity: "warning", previewCipher, concernTypes: [] }));
    prismaMock.socialEvent.findMany.mockImplementation(async ({ where, take }) => events
      .filter((event) => (where.childId === undefined || event.childId === where.childId)
        && (where.id === undefined || event.id === where.id))
      .slice(0, take));

    const get = (eventId: string) => app.inject({
      method: "GET",
      url: `/v1/social/events?childId=${CHILD.id}&eventId=${eventId}&limit=1`,
      headers: authHeader(app),
    });

    const target = await get("se-target");
    expect(target.statusCode).toBe(200);
    // Mutant: omit flaggedDirection or get it from a newer event in the same conversation.
    expect(target.json().items).toMatchObject([{ id: "se-target", flaggedDirection: "outbound" }]);
    expect(prismaMock.socialEvent.findMany).toHaveBeenLastCalledWith(expect.objectContaining({
      where: { childId: CHILD.id, id: "se-target" },
      take: 1,
    }));

    for (const eventId of ["se-other-child", "se-missing"]) {
      const response = await get(eventId);
      expect(response.statusCode).toBe(200);
      expect(response.json()).toEqual({ items: [] });
    }

    expect((await get("")).statusCode).toBe(400);
    await app.close();
  });

  // Mutant: ignoring `eventIds` in GET /v1/social/events either leaks unlinked events (`se-unrelated`)
  // or fails to pass `id: { in: [...] }` scoped to `childId` (#1349).
  it("resolves explicit grouped eventIds for the same child only and rejects oversize/empty lists (#1349)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const previewCipher = JSON.stringify(encryptForFamily("Grouped excerpt", VAULT_KEY));
    const events = [
      { id: "se-unrelated", childId: CHILD.id, createdAt: "2026-12-02T10:05:00Z" },
      { id: "se-g2", childId: CHILD.id, createdAt: "2026-12-02T10:02:00Z" },
      { id: "se-other-child", childId: "child-2", createdAt: "2026-12-02T10:01:00Z" },
      { id: "se-g1", childId: CHILD.id, createdAt: "2026-12-02T10:00:00Z" },
    ].map((event) => ({ ...event, app: "whatsapp", contact: "c-1", severity: "warning", previewCipher, concernTypes: [] }));

    prismaMock.socialEvent.findMany.mockImplementation((async ({ where, take }: {
      where: { childId?: string; id?: string | { in: string[] } };
      take?: number;
    }) => events
      .filter((event) => {
        if (where.childId !== undefined && event.childId !== where.childId) return false;
        if (typeof where.id === "string") return event.id === where.id;
        if (where.id && typeof where.id === "object" && "in" in where.id) {
          return where.id.in.includes(event.id);
        }
        return true;
      })
      .slice(0, take)) as never);

    const res = await app.inject({
      method: "GET",
      url: `/v1/social/events?childId=${CHILD.id}&eventIds=se-g1,se-g2,se-other-child&limit=10`,
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().items.map((e: { id: string }) => e.id)).toEqual(["se-g2", "se-g1"]);
    expect(prismaMock.socialEvent.findMany).toHaveBeenLastCalledWith(expect.objectContaining({
      where: { childId: CHILD.id, id: { in: ["se-g1", "se-g2", "se-other-child"] } },
      take: 10,
    }));

    // Empty eventIds or > 25 IDs must be rejected with 400.
    const emptyRes = await app.inject({
      method: "GET",
      url: `/v1/social/events?childId=${CHILD.id}&eventIds=`,
      headers: authHeader(app),
    });
    expect(emptyRes.statusCode).toBe(400);

    const tooMany = Array.from({ length: 26 }, (_, i) => `se-${i}`).join(",");
    const oversizeRes = await app.inject({
      method: "GET",
      url: `/v1/social/events?childId=${CHILD.id}&eventIds=${tooMany}`,
      headers: authHeader(app),
    });
    expect(oversizeRes.statusCode).toBe(400);
    await app.close();
  });

  // Mutant 1: removing `{ id: "desc" }` fails the all-tied permutation loop below.
  // Mutant 2: putting `{ id: "desc" }` ahead of `{ createdAt: "desc" }` fails the newer-low-ID check below.
  it("orders tied-timestamp vault events deterministically by id desc before limit while keeping createdAt primary (#1946)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    const previewCipher = JSON.stringify(encryptForFamily("Tied cutoff event", VAULT_KEY));
    const makeRow = (id: string, iso: string) => ({
      id,
      childId: CHILD.id,
      app: "whatsapp",
      contact: "c-1",
      severity: "warning",
      previewCipher,
      concernTypes: ["cyberbullying"],
      createdAt: new Date(iso),
      feedback: [],
    });

    let storedRows: ReturnType<typeof makeRow>[] = [];
    prismaMock.socialEvent.findMany.mockImplementation((async ({ where, orderBy, take }: {
      where?: { childId?: string; id?: string | { in: string[] } };
      orderBy?: Array<Record<string, "asc" | "desc">> | Record<string, "asc" | "desc">;
      take?: number;
    }) => {
      const specs = Array.isArray(orderBy) ? orderBy : orderBy ? [orderBy] : [];
      const filtered = storedRows.filter((row) => where?.childId === undefined || row.childId === where.childId);
      const sorted = [...filtered].sort((a, b) => {
        for (const spec of specs) {
          const [field, dir] = Object.entries(spec)[0]!;
          const av = (a as Record<string, unknown>)[field];
          const bv = (b as Record<string, unknown>)[field];
          const cmp = av instanceof Date && bv instanceof Date
            ? av.getTime() - bv.getTime()
            : String(av).localeCompare(String(bv));
          if (cmp !== 0) return dir === "desc" ? -cmp : cmp;
        }
        return 0;
      });
      return typeof take === "number" ? sorted.slice(0, take) : sorted;
    }) as never);

    // 1. All-tied timestamps across all six storage permutations at limit=2 -> must always return [se-c, se-b].
    const tiedAt = "2026-12-02T10:00:00.000Z";
    const permutations = [
      ["se-a", "se-b", "se-c"],
      ["se-a", "se-c", "se-b"],
      ["se-b", "se-a", "se-c"],
      ["se-b", "se-c", "se-a"],
      ["se-c", "se-a", "se-b"],
      ["se-c", "se-b", "se-a"],
    ];
    for (const order of permutations) {
      storedRows = order.map((id) => makeRow(id, tiedAt));
      const res = await app.inject({
        method: "GET",
        url: `/v1/social/events?childId=${CHILD.id}&limit=2`,
        headers: authHeader(app),
      });
      expect(res.statusCode).toBe(200);
      expect(res.json().items.map((e: { id: string }) => e.id)).toEqual(["se-c", "se-b"]);
    }

    // 2. Newer row with a lower ID plus three older tied rows at limit=2 -> createdAt still outranks id,
    //    and limit is applied after sorting (so se-a wins even when stored last).
    const newerAt = "2026-12-02T10:01:00.000Z";
    const mixedOrders = [
      [makeRow("se-b", tiedAt), makeRow("se-c", tiedAt), makeRow("se-d", tiedAt), makeRow("se-a", newerAt)],
      [makeRow("se-d", tiedAt), makeRow("se-c", tiedAt), makeRow("se-b", tiedAt), makeRow("se-a", newerAt)],
      [makeRow("se-a", newerAt), makeRow("se-b", tiedAt), makeRow("se-c", tiedAt), makeRow("se-d", tiedAt)],
    ];
    for (const rows of mixedOrders) {
      storedRows = rows;
      const res = await app.inject({
        method: "GET",
        url: `/v1/social/events?childId=${CHILD.id}&limit=2`,
        headers: authHeader(app),
      });
      expect(res.statusCode).toBe(200);
      expect(res.json().items.map((e: { id: string }) => e.id)).toEqual(["se-a", "se-d"]);
    }

    await app.close();
  });

  it("requires a parent JWT for the vault (401 without, 403 for device tokens, 403 cross-family)", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const noAuth = await app.inject({ method: "GET", url: "/v1/social/events?childId=child-1" });
    expect(noAuth.statusCode).toBe(401);

    const device = await app.inject({ method: "GET", url: "/v1/social/events?childId=child-1", headers: deviceHeader(app) });
    expect(device.statusCode).toBe(403);

    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, familyId: "fam-2" });
    const foreign = await app.inject({ method: "GET", url: "/v1/social/events?childId=child-1", headers: authHeader(app) });
    expect(foreign.statusCode).toBe(403);
    expect(prismaMock.socialEvent.findMany).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("activity ingest and reports", () => {
  beforeEach(() => {
    resetPrismaMock();
    process.env.VAULT_KEY = VAULT_KEY;
  });

  it("ingests an activity batch with a device JWT (202) and persists via createMany", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
    prismaMock.child.findUnique.mockResolvedValue({ family: { region: "OTHER", timezone: "UTC", timezoneSource: "default" }, ruleSet: { socialMonitoring: { call_text_list: true } } });
    // #841: an unblocked url is kept only with the site-name flag on; with it off this batch would be
    // reduced to the call row, which `site-names.test.ts` asserts separately.
    vi.stubEnv("SITE_NAMES_ENABLED", "true");

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [
          { type: "url", payload: { url: "https://example.com" } },
          { ts: "2026-09-16T10:00:00.000Z", type: "call", payload: { number: "+201001234567", direction: "in" } },
        ],
      },
    });
    expect(res.statusCode).toBe(202);
    const data = (prismaMock.activityEvent.createMany.mock.calls[0][0] as { data: Array<Record<string, unknown>> }).data;
    expect(data).toHaveLength(2);
    expect(data[0]).toMatchObject({ childId: "child-1", deviceId: "dev-1", type: "url", payload: { url: "example.com", domain: "example.com", blocked: false } });
    expect(data[0].ts).toBeInstanceOf(Date);
    expect(data[1]).toMatchObject({ type: "call" });
    vi.unstubAllEnvs();
    await app.close();
  });

  it("rejects batches over 500 events and unknown event types (400)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });

    const tooMany = Array.from({ length: 501 }, () => ({ type: "url", payload: {} }));
    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: { events: tooMany },
    });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("blocks ingest for a device outside the family (403)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-2" } });
    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app, { deviceId: "dev-1", childId: "child-1", familyId: "fam-1" }),
      payload: { events: [{ type: "url", payload: {} }] },
    });
    expect(res.statusCode).toBe(403);
    expect(prismaMock.activityEvent.createMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("lists activity reports filtered by type, scoped to the family, default limit 200", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.activityEvent.findMany.mockResolvedValue([{ id: "ae-1", type: "call" }]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/activity?childId=child-1&type=call",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.activityEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({ childId: "child-1", type: "call" }),
        orderBy: { ts: "desc" },
        take: 200,
      }),
    );
    expect(res.json().items).toEqual([{ id: "ae-1", type: "call" }]);
    await app.close();
  });

  it("#830: the activity report accepts type=lock_period", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.activityEvent.findMany.mockResolvedValue([{ id: "lp-1", type: "lock_period" }]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/reports/activity?childId=child-1&type=lock_period",
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.activityEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ where: expect.objectContaining({ childId: "child-1", type: "lock_period" }) }),
    );
    expect(res.json().items).toEqual([{ id: "lp-1", type: "lock_period" }]);
    await app.close();
  });

  it("passes from/to bounds into the activity report query", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    await app.inject({
      method: "GET",
      url: "/v1/reports/activity?childId=child-1&from=2026-09-01T00:00:00.000Z&to=2026-09-16T00:00:00.000Z",
      headers: authHeader(app),
    });
    const arg = prismaMock.activityEvent.findMany.mock.calls[0][0] as { where: { ts: { gte: Date; lte: Date } } };
    expect(arg.where.ts.gte).toBeInstanceOf(Date);
    expect(arg.where.ts.lte).toBeInstanceOf(Date);
    await app.close();
  });

  it("requires a parent JWT for reports (401 without, 403 cross-family)", async () => {
    const app = await buildApp(reportsRoutes, "/v1/reports");
    const noAuth = await app.inject({ method: "GET", url: "/v1/reports/activity?childId=child-1" });
    expect(noAuth.statusCode).toBe(401);

    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, familyId: "fam-2" });
    const foreign = await app.inject({ method: "GET", url: "/v1/reports/activity?childId=child-1", headers: authHeader(app) });
    expect(foreign.statusCode).toBe(403);
    expect(prismaMock.activityEvent.findMany).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("rules passthrough: socialMonitoring + contactAllowlist", () => {
  const validRuleSet = {
    screenTime: {
      dailyLimitMinutes: 180,
      weekendLimitMinutes: 300,
      bedtimeStart: "21:00",
      bedtimeEnd: "07:00",
      schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
    },
    webFilter: { blockedCategories: ["pornography"], allowedDomains: [], blockedDomains: [], safeSearchEnforced: true },
    appRules: [],
    routines: [],
    socialMonitoring: { whatsapp: true, tiktok: false },
    contactAllowlist: ["+15551234567", "+201001234567"],
  };

  const flatRow = {
    id: "rs-1",
    childId: "child-1",
    dailyLimitMinutes: 180,
    weekendLimitMinutes: 300,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    schoolHoursStart: "08:00",
    schoolHoursEnd: "15:00",
    schoolDays: [1, 2, 3, 4, 5],
    blockedCategories: ["pornography"],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
    appRules: [],
    routines: [],
    alwaysAllowedApps: [],
    bonusMinutesToday: 0,
    socialMonitoring: { whatsapp: true, tiktok: false },
    contactAllowlist: ["+15551234567", "+201001234567"],
    updatedAt: "2026-09-16T10:00:00.000Z",
  };

  beforeEach(() => {
    resetPrismaMock();
  });

  it("round-trips socialMonitoring and contactAllowlist through PUT", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.ruleSet.upsert.mockResolvedValue(flatRow);
    prismaMock.device.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "PUT",
      url: "/v1/rules/child-1",
      headers: authHeader(app),
      payload: validRuleSet,
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().socialMonitoring).toEqual({ whatsapp: true, tiktok: false });
    expect(res.json().contactAllowlist).toEqual(["+15551234567", "+201001234567"]);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        create: expect.objectContaining({
          socialMonitoring: { whatsapp: true, tiktok: false },
          contactAllowlist: ["+15551234567", "+201001234567"],
        }),
        update: expect.objectContaining({ socialMonitoring: { whatsapp: true, tiktok: false } }),
      }),
    );
    await app.close();
  });

  it("defaults the new fields when a legacy ruleset payload omits them", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.ruleSet.upsert.mockResolvedValue(flatRow);
    prismaMock.device.findMany.mockResolvedValue([]);

    const { socialMonitoring: _sm, contactAllowlist: _ca, ...legacy } = validRuleSet;
    const res = await app.inject({
      method: "PUT",
      url: "/v1/rules/child-1",
      headers: authHeader(app),
      payload: legacy,
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        create: expect.objectContaining({ socialMonitoring: {}, contactAllowlist: [] }),
      }),
    );
    await app.close();
  });

  it("deep-merges socialMonitoring and contactAllowlist on PATCH", async () => {
    const app = await buildApp(rulesRoutes, "/v1/rules");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.ruleSet.upsert.mockResolvedValue(flatRow);
    prismaMock.device.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "PATCH",
      url: "/v1/rules/child-1",
      headers: authHeader(app),
      payload: { socialMonitoring: { discord: true } },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        update: expect.objectContaining({ socialMonitoring: { discord: true } }),
      }),
    );
    await app.close();
  });
});

/**
 * #1531 + osra-security#121: the vote's mute kind depends on the ingestion source, not on how the contact
 * happens to read. A permanent sender mute is only for the authenticated SMS source; a chat contact whose
 * display name looks like a business id stays on the seven-day template policy.
 */
describe("sender mute from a vote (#1531, osra-security#121)", () => {
  const smsEvent = {
    id: "se-sms-mute",
    childId: "child-1",
    app: "sms",
    contact: "BATELCO",
    severity: "warning",
    concernTypes: ["cyberbullying"],
    templateHash: "tpl-1",
    modelVersion: "v9b",
    lang: "en",
    topCategory: "cyberbullying",
    topScore: 0.4,
    cutoff: null,
    path: "own",
    child: { familyId: "fam-1" },
    contactUncertain: false,
  };

  const chatEvent = { ...smsEvent, id: "se-chat-mute", app: "whatsapp", contact: "BATELCO" };

  beforeEach(() => {
    resetPrismaMock();
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
    prismaMock.socialSenderMute.upsert.mockResolvedValue({ id: "mute-1" });
    const feedbackRow = {
      id: "f-1", socialEventId: "se", parentId: "parent-1", verdict: "not_concerning", parent: { displayName: "Parent One" },
      firstVotedAt: new Date(), lastChangedAt: new Date(), changeCount: 0,
      modelVersion: "v9b", lang: "en", topCategory: "cyberbullying", topScore: 0.4, cutoff: null, path: "own", severity: "warning",
    };
    prismaMock.$queryRaw.mockImplementation(async () => [feedbackRow]);
    prismaMock.socialEventFeedback.findUniqueOrThrow.mockResolvedValue(feedbackRow);
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(feedbackRow);
  });

  async function vote(event: Record<string, unknown>, verdict: "not_concerning" | "concerning") {
    const app = await buildApp(socialRoutes, "/v1/social");
    prismaMock.socialEvent.findUnique.mockResolvedValue(event);
    return app.inject({
      method: "POST",
      url: `/v1/social/events/${String(event.id)}/feedback`,
      headers: { ...authHeader(app) },
      payload: { verdict },
    });
  }

  it("an SMS sender that reads like a business id is muted as a business sender", async () => {
    const res = await vote(smsEvent, "not_concerning");
    expect(res.statusCode).toBe(200);
    const args = prismaMock.socialSenderMute.upsert.mock.calls[0]?.[0] as { create: Record<string, unknown> };
    expect(args.create.kind).toBe("business");
    expect(args.create.expiresAt).toBeNull();
  });

  it("the same display name on a chat app stays on the seven-day template policy", async () => {
    const res = await vote(chatEvent, "not_concerning");
    expect(res.statusCode).toBe(200);
    const args = prismaMock.socialSenderMute.upsert.mock.calls[0]?.[0] as { create: Record<string, unknown> };
    expect(args.create.kind).toBe("person");
    expect(args.create.templateHash).toBe("tpl-1");
    expect(args.create.expiresAt).not.toBeNull();
  });

  it("a chat vote on an event with no stored template writes no mute at all", async () => {
    const res = await vote({ ...chatEvent, templateHash: "" }, "not_concerning");
    expect(res.statusCode).toBe(200);
    expect(prismaMock.socialSenderMute.upsert).not.toHaveBeenCalled();
  });

  // #1531 follow-up: the parent line can only tell the truth if the response says what the vote did.
  it("reports sender_muted after a business sender is muted", async () => {
    const res = await vote(smsEvent, "not_concerning");
    expect(res.statusCode).toBe(200);
    expect(res.json().mute).toEqual({ kind: "sender_muted" });
  });

  it("reports template_suppressed after a person's template is muted", async () => {
    const res = await vote(chatEvent, "not_concerning");
    expect(res.statusCode).toBe(200);
    expect(res.json().mute).toEqual({ kind: "template_suppressed" });
  });

  it("reports no_mute when the vote wrote nothing, never a mute that does not exist", async () => {
    const res = await vote({ ...chatEvent, templateHash: "" }, "not_concerning");
    expect(res.statusCode).toBe(200);
    expect(res.json().mute).toEqual({ kind: "no_mute" });
  });

  it("reports null on a concerning vote, which undoes a mute rather than creating one", async () => {
    const res = await vote(smsEvent, "concerning");
    expect(res.statusCode).toBe(200);
    expect(res.json().mute).toBeNull();
  });

  // Codex review of #1569: a saved event can have an empty sender label. The vote wrote no mute, so the
  // response must say no_mute rather than reusing null, which is reserved for the undo path.
  it("reports no_mute when the event has no sender label at all", async () => {
    const res = await vote({ ...smsEvent, contact: "" }, "not_concerning");
    expect(res.statusCode).toBe(200);
    expect(res.json().mute).toEqual({ kind: "no_mute" });
    expect(prismaMock.socialSenderMute.upsert).not.toHaveBeenCalled();
  });
});
