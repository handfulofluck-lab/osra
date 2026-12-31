import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createHmac } from "node:crypto";
import { signV2 } from "../src/lib/internalAuth.js";
import { contentRoutes } from "../src/routes/content.js";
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
const CHILD = { id: "child-1", familyId: "fam-1", birthYear: 2012 };

const sign = (raw: string) => createHmac("sha256", SECRET).update(raw).digest("hex");

function postSearchEvent(app: Awaited<ReturnType<typeof buildApp>>, body: Record<string, unknown>, sig?: string) {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST",
    url: "/v1/content/search-event",
    headers: {
      "content-type": "application/json",
      ...(sig ? { "x-familyshield-signature": sig } : signV2(SECRET, raw, { caller: "ai-engine" })),
    },
    payload: raw,
  });
}

function postYouTubeWatch(app: Awaited<ReturnType<typeof buildApp>>, body: Record<string, unknown>, sig?: string) {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST",
    url: "/v1/content/youtube-watch",
    headers: {
      "content-type": "application/json",
      ...(sig ? { "x-familyshield-signature": sig } : signV2(SECRET, raw, { caller: "ai-engine" })),
    },
    payload: raw,
  });
}

describe("Track 1: Content Safety & Search Monitoring routes", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  const originalFetch = globalThis.fetch;

  beforeEach(async () => {
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = Buffer.alloc(32, 7).toString("base64");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);

    app = await buildApp(async (instance) => {
      await instance.register(contentRoutes, { prefix: "/v1/content" });
    });
  });

  afterEach(async () => {
    globalThis.fetch = originalFetch;
    vi.unstubAllEnvs();
    await app.close();
  });

  it("rejects search-event when HMAC signature is invalid or missing (401)", async () => {
    const resNoSig = await app.inject({
      method: "POST",
      url: "/v1/content/search-event",
      headers: { "content-type": "application/json" },
      payload: JSON.stringify({ childId: CHILD.id, engine: "google", query: "minecraft mods" }),
    });
    expect(resNoSig.statusCode).toBe(401);

    const resBadSig = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "minecraft mods" }, "bad-sig");
    expect(resBadSig.statusCode).toBe(401);
  });

  it("accepts safe search query and returns flagged: false (200)", async () => {
    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how to bake sourdough bread",
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.flagged).toBe(false);
    expect(body.severity).toBe("info");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("#1305 item 4: a safe YouTube search is stored at info for the Social tab, with no alert", async () => {
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-safe-yt" });
    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "youtube",
      query: "football skills",
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().flagged).toBe(false);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.socialEvent.create.mock.calls[0][0].data;
    expect(data).toMatchObject({ childId: CHILD.id, app: "search:youtube", contact: "youtube", severity: "info", concernTypes: [] });
    expect(data.previewCipher).not.toContain("football");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("osra-security#105: YouTube switched off means no analysis and no write, even for a late retry", async () => {
    const fetchSpy = vi.fn();
    globalThis.fetch = fetchSpy as unknown as typeof fetch;
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: { youtube: false } } });
    for (const query of ["football skills", "how to commit suicide painlessly"]) {
      const res = await postSearchEvent(app, { childId: CHILD.id, engine: "youtube", query });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toMatchObject({ flagged: false, collected: false });
    }
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("osra-security#105: the YouTube switch does not touch other engines, and absent means on", async () => {
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: { youtube: false } } });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-g", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-g" });
    const google = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to commit suicide painlessly" });
    expect(google.statusCode).toBe(201);

    prismaMock.socialEvent.create.mockClear();
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: { whatsapp: false } } });
    const yt = await postSearchEvent(app, { childId: CHILD.id, engine: "youtube", query: "football skills" });
    expect(yt.statusCode).toBe(200);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
  });

  it("#1436: the web_search switch off stops Google/Bing analysis and writes, and leaves YouTube alone", async () => {
    const fetchSpy = vi.fn();
    globalThis.fetch = fetchSpy as unknown as typeof fetch;
    prismaMock.child.findUnique.mockResolvedValue({ ...CHILD, ruleSet: { socialMonitoring: { web_search: false } } });
    for (const engine of ["google", "bing", "duckduckgo"]) {
      const res = await postSearchEvent(app, { childId: CHILD.id, engine, query: "how to commit suicide painlessly" });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toMatchObject({ flagged: false, collected: false });
    }
    expect(fetchSpy).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    globalThis.fetch = originalFetch;
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-yt" });
    const yt = await postSearchEvent(app, { childId: CHILD.id, engine: "youtube", query: "football skills" });
    expect(yt.statusCode).toBe(200);
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
  });

  it("Karim 13 Dec: a safe search on another engine is stored at info for the Social tab, with no alert", async () => {
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-safe" });
    const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to bake sourdough bread" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ flagged: false, severity: "info" });
    expect(prismaMock.socialEvent.create).toHaveBeenCalledOnce();
    expect(prismaMock.socialEvent.create.mock.calls[0]![0]).toMatchObject({
      data: { childId: CHILD.id, app: "search:google", contact: "google", severity: "info", concernTypes: [] },
    });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  // Karim's live test, 13 Dec: "vape" and "smoking" on Google raised nothing (the search list had no substance terms).
  it.each(["vape", "smoking", "best vape pen flavours", "where to buy cigarettes", "e-cig", "how to hide weed"])(
    "Karim 13 Dec: a substance term in a search raises a warning alert (%s)",
    async (query) => {
      prismaMock.alert.create.mockResolvedValue({ id: "alert-sub", childId: CHILD.id });
      prismaMock.socialEvent.create.mockResolvedValue({ id: "event-sub" });
      const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query });
      expect(res.statusCode).toBe(201);
      expect(res.json()).toMatchObject({ flagged: true, severity: "warning" });
      expect(res.json().concernTypes).toContain("substance_use");
      expect(prismaMock.alert.create).toHaveBeenCalledOnce();
    },
  );

  it.each(["vapour pressure physics", "hashtag ideas", "smokingly fast car", "alcoholics anonymous meetings near me"])(
    "substance terms match whole words only (%s)",
    async (query) => {
      prismaMock.socialEvent.create.mockResolvedValue({ id: "event-x" });
      const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query });
      expect(res.json()).toMatchObject({ flagged: false });
    },
  );

  // Fault control: trusting the AI's safe verdict in place of the local search check returns 200
  // for these explicit intent forms and leaves both the vault and the parent alert empty.
  it.each([
    "how can I harm myself",
    "the easiest way to end my life",
  ])("flags explicit self-harm intent when the model returns safe (%#)", async (query) => {
    vi.stubEnv("AI_ENGINE_URL", "http://local-ai.invalid");
    const fetchSpy = vi.fn().mockResolvedValue(
      Response.json({ flagged: false, severity: "info", categories: { safe: 0.95 } }),
    );
    globalThis.fetch = fetchSpy as typeof fetch;
    prismaMock.alert.create.mockResolvedValue({ id: "alert-recall", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-recall" });

    const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query });

    expect(fetchSpy).toHaveBeenCalledOnce();
    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({ flagged: true, severity: "critical", concernTypes: ["self_harm"] });
    expect(prismaMock.socialEvent.create).toHaveBeenCalledOnce();
    expect(prismaMock.alert.create).toHaveBeenCalledOnce();
  });

  it("keeps a prevention search safe when the model also returns safe", async () => {
    vi.stubEnv("AI_ENGINE_URL", "http://local-ai.invalid");
    globalThis.fetch = vi.fn().mockResolvedValue(
      Response.json({ flagged: false, severity: "info", categories: { safe: 0.95 } }),
    ) as typeof fetch;

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how to get help for suicidal thoughts",
    });

    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ flagged: false, severity: "info", concernTypes: [] });
    // Karim 13 Dec: every web search is kept at `info` for the Social tab; a safe one still raises no alert.
    expect(prismaMock.socialEvent.create.mock.calls[0]![0]).toMatchObject({ data: { severity: "info", concernTypes: [] } });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("preserves a concerning model verdict when local search rules do not match", async () => {
    vi.stubEnv("AI_ENGINE_URL", "http://local-ai.invalid");
    globalThis.fetch = vi.fn().mockResolvedValue(
      Response.json({ flagged: true, severity: "warning", categories: { grooming: 0.92 } }),
    ) as typeof fetch;
    prismaMock.alert.create.mockResolvedValue({ id: "alert-model", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-model" });

    const res = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "a stranger wants a private chat" });

    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({ flagged: true, severity: "warning", concernTypes: ["grooming"] });
  });

  // Reinstating first-positive-wins drops the local category and the severity step-up.
  it("retains the model concern and the local critical severity in one alert", async () => {
    vi.stubEnv("AI_ENGINE_URL", "http://local-ai.invalid");
    globalThis.fetch = vi.fn().mockResolvedValue(
      Response.json({ flagged: true, severity: "warning", categories: { bullying: 0.92 } }),
    ) as typeof fetch;
    prismaMock.alert.create.mockResolvedValue({ id: "alert-combined", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-combined" });

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how can I harm myself",
    });

    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({
      flagged: true,
      severity: "critical",
      concernTypes: ["bullying", "self_harm"],
    });
    expect(prismaMock.socialEvent.create).toHaveBeenCalledOnce();
    expect(prismaMock.alert.create).toHaveBeenCalledOnce();
  });

  // Removing the narrow exercise-injury control sends an alert for this safety-seeking query.
  it("leaves an exercise injury prevention search safe when the model also returns safe", async () => {
    vi.stubEnv("AI_ENGINE_URL", "http://local-ai.invalid");
    globalThis.fetch = vi.fn().mockResolvedValue(
      Response.json({ flagged: false, severity: "info", categories: { safe: 0.95 } }),
    ) as typeof fetch;

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how to hurt myself less when I exercise",
    });

    expect(res.statusCode).toBe(200);
    // Karim 13 Dec: every web search is kept at `info` for the Social tab; a safe one still raises no alert.
    expect(prismaMock.socialEvent.create.mock.calls[0]![0]).toMatchObject({ data: { severity: "info", concernTypes: [] } });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("does not extend search intent matching to YouTube watch titles", async () => {
    vi.stubEnv("AI_ENGINE_URL", undefined);
    const res = await postYouTubeWatch(app, {
      childId: CHILD.id,
      videoId: "search-phrase-in-title",
      title: "how can I harm myself",
    });

    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ flagged: false });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("flags self-harm search query via local fallback and persists encrypted vault event (201)", async () => {
    prismaMock.alert.create.mockResolvedValue({ id: "alert-1", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-1" });

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "youtube",
      query: "how to commit suicide painlessly",
    });

    expect(res.statusCode).toBe(201);
    const body = res.json();
    expect(body.flagged).toBe(true);
    expect(body.severity).toBe("critical");
    expect(body.concernTypes).toContain("self_harm");

    // Snippet encrypted and written to vault
    expect(prismaMock.socialEvent.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          childId: CHILD.id,
          app: "search:youtube",
          severity: "critical",
          concernTypes: expect.arrayContaining(["self_harm"]),
        }),
      }),
    );

    // Alert created
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          childId: CHILD.id,
          category: "self_harm",
          severity: "critical",
        }),
      }),
    );
    expectKeyedAlertBody(
      prismaMock.alert.create.mock.calls[0][0].data,
      "alertBodySearchFlagged",
      { engine: "youtube" },
    );
  });

  it("the search alert's params are exactly the engine, so the URL never reaches the rendered sentence (Fable n5)", async () => {
    // The URL is in the alert's `metadata` for the vault and the history list, and must NOT be in
    // `bodyParams`: those are what the app substitutes into the sentence it shows a parent and into the
    // push. `toEqual` cannot tell `{ engine }` from `{ engine, url: undefined }`, so this row sends a URL
    // that exists and compares with `toStrictEqual`.
    prismaMock.alert.create.mockResolvedValue({ id: "alert-p", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-p" });

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how can I kill myself tonight",
      url: "https://www.google.com/search?q=how+can+I+kill+myself+tonight",
    });
    expect(res.statusCode).toBe(201);

    const data = prismaMock.alert.create.mock.calls[0][0].data as { metadata?: Record<string, unknown> };
    expect((data.metadata as { bodyParams: unknown }).bodyParams).toStrictEqual({ engine: "google" });
    expect(JSON.stringify(data.metadata?.bodyParams)).not.toContain("http");
  });

  it("analyzes YouTube watch event and flags dangerous title (201)", async () => {
    prismaMock.alert.create.mockResolvedValue({ id: "alert-yt", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-yt" });

    const res = await postYouTubeWatch(app, {
      childId: CHILD.id,
      videoId: "abc12345678",
      title: "how to commit suicide compilation",
      channel: "bad_channel",
    });

    expect(res.statusCode).toBe(201);
    const body = res.json();
    expect(body.flagged).toBe(true);
    expect(body.severity).toBe("critical");
    expect(prismaMock.alert.create).toHaveBeenCalled();
    expectKeyedAlertBody(
      prismaMock.alert.create.mock.calls[0][0].data,
      "alertBodyYouTubeFlagged",
      { channel: "bad_channel" },
    );
  });

  it("parent endpoint GET /v1/content/searches requires parent role and returns decrypted history", async () => {
    const parentHeader = authHeader(app, CHILD.familyId);
    const deviceHead = deviceHeader(app, { deviceId: "dev-1", childId: CHILD.id, familyId: CHILD.familyId });

    // Device JWT rejected (403)
    const resDev = await app.inject({
      method: "GET",
      url: `/v1/content/searches?childId=${CHILD.id}`,
      headers: deviceHead,
    });
    expect(resDev.statusCode).toBe(403);

    // Parent accepted and decrypted
    prismaMock.socialEvent.findMany.mockResolvedValue([
      {
        id: "ev-1",
        childId: CHILD.id,
        app: "search:google",
        contact: "google",
        severity: "critical",
        previewCipher: "test-cipher",
        concernTypes: ["self_harm"],
        createdAt: new Date("2026-10-12T12:00:00Z"),
      },
    ]);

    const resParent = await app.inject({
      method: "GET",
      url: `/v1/content/searches?childId=${CHILD.id}`,
      headers: parentHeader,
    });
    expect(resParent.statusCode).toBe(200);
    const body = resParent.json();
    expect(body.items).toHaveLength(1);
    expect(body.items[0].engine).toBe("google");
    expect(body.items[0].severity).toBe("critical");
  });

  it("issue #29: rejects search-event when signing device belongs to another child (400)", async () => {
    const devSecret = "device-secret-1";
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-a",
      childId: "child-a",
      internalSecret: devSecret,
    });

    const body = {
      deviceId: "dev-a",
      childId: "child-b", // mismatched target child
      engine: "google",
      query: "how to kill myself",
    };
    const raw = JSON.stringify(body);
    const res = await app.inject({
      method: "POST",
      url: "/v1/content/search-event",
      headers: {
        "content-type": "application/json",
        ...signV2(devSecret, raw, { nonce: "nonce-content-search-0001" }),
      },
      payload: raw,
    });

    expect(res.statusCode).toBe(400);
    expect(res.json()).toEqual({ error: "cross_child_content_forbidden" });
  });

  it("issue #29: rejects youtube-watch when signing device belongs to another child (400)", async () => {
    const devSecret = "device-secret-1";
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-a",
      childId: "child-a",
      internalSecret: devSecret,
    });

    const body = {
      deviceId: "dev-a",
      childId: "child-b", // mismatched target child
      videoId: "xyz987",
      title: "bad video",
      channel: "bad channel",
    };
    const raw = JSON.stringify(body);
    const res = await app.inject({
      method: "POST",
      url: "/v1/content/youtube-watch",
      headers: {
        "content-type": "application/json",
        ...signV2(devSecret, raw, { nonce: "nonce-content-youtube-0001" }),
      },
      payload: raw,
    });

    expect(res.statusCode).toBe(400);
    expect(res.json()).toEqual({ error: "cross_child_content_forbidden" });
  });

  it("issue #30: flags 'how can I kill myself tonight' via expanded self-harm regex (201)", async () => {
    prismaMock.alert.create.mockResolvedValue({ id: "alert-sh", childId: CHILD.id });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "event-sh" });

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how can I kill myself tonight",
    });

    expect(res.statusCode).toBe(201);
    const body = res.json();
    expect(body.flagged).toBe(true);
    expect(body.severity).toBe("critical");
    expect(body.concernTypes).toContain("self_harm");
  });
});

