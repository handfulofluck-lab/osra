import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { contentRoutes } from "../src/routes/content.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { encryptSnippet } from "../src/lib/snippetVault.js";
import { getRedis } from "../src/redis.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider } from "../src/lib/push/types.js";
import { safeSearchEngineKey, scrubRealtimeEvent, withoutSearchUrl } from "../src/lib/searchAlertPublic.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const SECRET = "test-internal-secret";
const CHILD = { id: "child-1", familyId: "fam-1", birthYear: 2012, displayName: "Omar" };

function postSearchEvent(app: Awaited<ReturnType<typeof buildApp>>, body: Record<string, unknown>) {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST",
    url: "/v1/content/search-event",
    headers: {
      "content-type": "application/json",
      ...signV2(SECRET, raw, { caller: "ai-engine" }),
    },
    payload: raw,
  });
}

function wireInMemoryRedis(redis: MockRedis): Map<string, string> {
  const kv = new Map<string, string>();
  redis.set.mockImplementation(async (key: unknown, value: unknown, ...rest: unknown[]) => {
    const k = String(key);
    const hasNx = rest.some((r) => String(r).toUpperCase() === "NX");
    if (hasNx && kv.has(k)) return null;
    kv.set(k, String(value));
    return "OK";
  });
  redis.get.mockImplementation(async (key: unknown) => kv.get(String(key)) ?? null);
  redis.del.mockImplementation(async (...keys: unknown[]) => {
    let n = 0;
    for (const k of keys) if (kv.delete(String(k))) n += 1;
    return n;
  });
  return kv;
}


/**
 * osra-security#123 (Codex review of #1561): a flagged search's full URL (which can hold the query) never
 * reaches alert metadata, the generic alert list or a realtime frame; the engine is a known key only.
 */
describe("osra-security#123: search alert metadata boundary", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let redis: MockRedis;
  let kv: Map<string, string>;

  beforeEach(async () => {
    resetPrismaMock();
    redis = getRedis() as unknown as MockRedis;
    kv = wireInMemoryRedis(redis);
    redis.publish.mockClear();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", role: "owner", permissions: [], familyId: CHILD.familyId });
    prismaMock.parentPushToken.findMany.mockResolvedValue([]);
    setPushProviders([{ platform: "android", send: vi.fn(async () => ({ ok: true })) } as PushProvider]);
    app = await buildApp(async (instance) => {
      await instance.register(contentRoutes, { prefix: "/v1/content" });
      await instance.register(alertsRoutes, { prefix: "/v1/alerts" });
    }, "");
  });

  afterEach(async () => {
    setPushProviders(null);
    await app.close();
  });

  const CANARY = "canary-boundary-123";
  const URL_WITH_QUERY = `https://www.google.com/search?q=how+to+hurt+myself+${CANARY}`;

  it("a new search alert stores no URL, and its realtime frame carries none", async () => {
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-b1" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-b1", createdAt: new Date(), lastActivityAt: new Date(), acknowledged: false, heldDuringSetup: false, ...data,
    }));
    const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: `how to commit suicide ${CANARY}`, url: URL_WITH_QUERY });
    expect(res.statusCode).toBe(201);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata: Record<string, unknown> };
    expect(data.metadata).not.toHaveProperty("url");
    expect(JSON.stringify(data)).not.toContain(CANARY);
    for (const [, message] of redis.publish.mock.calls) {
      expect(String(message)).not.toContain(CANARY);
      expect(String(message)).not.toContain("google.com/search");
    }
  });

  it("a grouped update drops the URL an older row still carries", async () => {
    const legacy = {
      id: "alert-legacy-url", childId: CHILD.id, familyId: CHILD.familyId, category: "self_harm", severity: "critical",
      createdAt: new Date(), lastActivityAt: new Date(), acknowledged: false, heldDuringSetup: false, attemptCount: 1,
      metadata: { engine: "google", bodyKey: "alertBodySearchFlagged", url: URL_WITH_QUERY, sourceEventIds: ["ev-old"], flaggedCount: 1 },
    };
    // The 5-minute window is already open on this legacy alert.
    kv.set(`content:search-alert:${CHILD.id}:google`, "alert-legacy-url");
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-b2" });
    prismaMock.alert.findFirst.mockResolvedValue(legacy);
    prismaMock.alert.findMany.mockResolvedValue([legacy]);
    prismaMock.alert.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ ...legacy, ...data }));
    const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: `how to commit suicide ${CANARY}` });
    expect(res.statusCode).toBe(201);
    const update = prismaMock.alert.update.mock.calls[0]?.[0]?.data as { metadata: Record<string, unknown> } | undefined;
    expect(update).toBeDefined();
    expect(update!.metadata).not.toHaveProperty("url");
    expect(JSON.stringify(update)).not.toContain(CANARY);
  });

  it("the generic alert list strips a legacy search URL and keeps everything else", async () => {
    const legacy = {
      id: "alert-list-1", childId: CHILD.id, familyId: CHILD.familyId, category: "self_harm", severity: "critical",
      title: "Search query concern on google", body: "A concerning search was conducted on google",
      createdAt: new Date(), lastActivityAt: new Date(), acknowledged: false, heldDuringSetup: false,
      metadata: { engine: "google", bodyKey: "alertBodySearchFlagged", url: URL_WITH_QUERY, primarySocialEventId: "ev-x", flaggedCount: 2 },
      timeRequestResolution: null, accessRequestResolution: null,
    };
    prismaMock.alert.count.mockResolvedValue(1);
    prismaMock.alert.findMany.mockResolvedValue([legacy]);
    const res = await app.inject({ method: "GET", url: "/v1/alerts", headers: authHeader(app, CHILD.familyId) });
    expect(res.statusCode).toBe(200);
    expect(res.body).not.toContain(CANARY);
    const item = res.json().items[0];
    expect(item.metadata).not.toHaveProperty("url");
    expect(item.metadata).toMatchObject({ engine: "google", primarySocialEventId: "ev-x", flaggedCount: 2 });
  });

  it("Mark as reviewed returns no legacy search URL, on a fresh ack and on a replay", async () => {
    const legacyRow = (acknowledged: boolean) => ({
      id: "alert-ack-123", childId: CHILD.id, familyId: CHILD.familyId, category: "self_harm", severity: "critical",
      title: "Search query concern on google", body: "A concerning search was conducted on google",
      createdAt: new Date(), lastActivityAt: new Date(), acknowledged, heldDuringSetup: false,
      metadata: { engine: "google", bodyKey: "alertBodySearchFlagged", url: URL_WITH_QUERY, flaggedCount: 1 },
      child: { familyId: CHILD.familyId }, timeRequestResolution: null, accessRequestResolution: null,
    });
    // Fresh mark: the stored row still carries the URL.
    prismaMock.alert.findUnique.mockResolvedValue(legacyRow(false));
    prismaMock.alert.update.mockResolvedValue(legacyRow(true));
    const fresh = await app.inject({ method: "POST", url: "/v1/alerts/alert-ack-123/ack", headers: authHeader(app, CHILD.familyId) });
    expect(fresh.statusCode).toBe(200);
    expect(fresh.body).not.toContain(CANARY);
    expect(fresh.json().alert.metadata).toMatchObject({ engine: "google", flaggedCount: 1 });
    expect(fresh.json().alert.metadata).not.toHaveProperty("url");
    // Replay: the row is already reviewed and is returned as stored.
    prismaMock.alert.findUnique.mockResolvedValue(legacyRow(true));
    const replay = await app.inject({ method: "POST", url: "/v1/alerts/alert-ack-123/ack", headers: authHeader(app, CHILD.familyId) });
    expect(replay.statusCode).toBe(200);
    expect(replay.body).not.toContain(CANARY);
    expect(replay.json().alert.metadata).not.toHaveProperty("url");
  });

  it("an unknown engine name from the device is stored as the generic key", async () => {
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-b3" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-b3", createdAt: new Date(), lastActivityAt: new Date(), acknowledged: false, heldDuringSetup: false, ...data,
    }));
    const res = await postSearchEvent(app, { childId: CHILD.id, engine: `evil ${CANARY}`, query: `how to commit suicide ${CANARY}` });
    expect(res.statusCode).toBe(201);
    const data = prismaMock.alert.create.mock.calls[0][0].data;
    expect(JSON.stringify(data)).not.toContain(CANARY);
    expect((data as { metadata: Record<string, unknown> }).metadata.engine).toBe("web");
  });

  it("helpers: engine keys, URL strip only on search alerts, realtime scrub", () => {
    expect(safeSearchEngineKey(" Google ")).toBe("google");
    expect(safeSearchEngineKey("YouTube")).toBe("youtube");
    expect(safeSearchEngineKey("somewhere?q=secret")).toBe("web");
    const search = { id: "a", metadata: { engine: "bing", url: URL_WITH_QUERY } };
    expect(withoutSearchUrl(search).metadata).toEqual({ engine: "bing" });
    const other = { id: "b", metadata: { url: "https://example.com/blocked" } };
    expect(withoutSearchUrl(other)).toBe(other);
    const frame = scrubRealtimeEvent({ type: "alert", payload: search, ts: "t" }) as { payload: { metadata: unknown } };
    expect(frame.payload.metadata).toEqual({ engine: "bing" });
    const nonAlert = { type: "location", payload: { url: "x" } };
    expect(scrubRealtimeEvent(nonAlert)).toBe(nonAlert);
  });
});
