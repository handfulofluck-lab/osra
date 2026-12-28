import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { contentRoutes } from "../src/routes/content.js";
import { getRedis } from "../src/redis.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushProvider } from "../src/lib/push/types.js";
import { KNOWN_SEARCH_ENGINES, safeSearchEngineKey } from "../src/lib/searchAlertPublic.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const SECRET = "test-internal-secret";
const CHILD = { id: "child-1815", familyId: "fam-1815", birthYear: 2012, displayName: "Omar" };

const NEW_1815_ENGINES = [
  "startpage",
  "google_app",
  "whatsapp",
  "instagram",
  "snapchat",
  "twitter",
  "discord",
  "line",
  "telegram",
  "reddit",
  "messenger",
  "facebook",
  "in_app",
] as const;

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

describe("#1815: expanded fixed-enum search sources", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let redis: MockRedis;

  beforeEach(async () => {
    resetPrismaMock();
    redis = getRedis() as unknown as MockRedis;
    redis.get.mockResolvedValue(null);
    redis.set.mockResolvedValue("OK");
    redis.publish.mockClear();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = Buffer.alloc(32, 7).toString("base64");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([]);
    setPushProviders([{ platform: "android", send: vi.fn(async () => ({ ok: true })) } as PushProvider]);
    app = await buildApp(async (instance) => {
      await instance.register(contentRoutes, { prefix: "/v1/content" });
    }, "");
  });

  afterEach(async () => {
    setPushProviders(null);
    await app.close();
  });

  it("accepts every fixed #1815 engine key without collapsing to web", () => {
    for (const engine of NEW_1815_ENGINES) {
      expect(KNOWN_SEARCH_ENGINES.has(engine)).toBe(true);
      expect(safeSearchEngineKey(engine)).toBe(engine);
      expect(safeSearchEngineKey(` ${engine.toUpperCase()} `)).toBe(engine);
    }
  });

  it("still collapses raw package names and arbitrary strings to web (osra-security#123)", () => {
    expect(safeSearchEngineKey("com.amazon.mShop.android.shopping")).toBe("web");
    expect(safeSearchEngineKey("com.instagram.android")).toBe("web");
    expect(safeSearchEngineKey("com.google.android.googlequicksearchbox")).toBe("web");
    expect(safeSearchEngineKey("com.roblox.client")).toBe("web");
    expect(safeSearchEngineKey("roblox")).toBe("web");
    expect(safeSearchEngineKey("facebook_lite")).toBe("web");
  });

  it("stores and alerts google_app and in_app with exact fixed keys and strips url", async () => {
    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      ruleSet: { socialMonitoring: { web_search: true, in_app_search: true } },
    });
    for (const engine of ["google_app", "instagram", "in_app"] as const) {
      prismaMock.socialEvent.create.mockClear();
      prismaMock.alert.create.mockClear();
      redis.publish.mockClear();
      prismaMock.socialEvent.create.mockResolvedValue({ id: `ev-${engine}` });
      prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
        id: `alert-${engine}`,
        createdAt: new Date(),
        lastActivityAt: new Date(),
        acknowledged: false,
        heldDuringSetup: false,
        ...data,
      }));

      const res = await postSearchEvent(app, {
        childId: CHILD.id,
        engine,
        query: "how to commit suicide",
        url: "https://images.google.com/search?q=how+to+commit+suicide",
      });

      expect(res.statusCode).toBe(201);
      const socialCreate = prismaMock.socialEvent.create.mock.calls[0]?.[0]?.data as Record<string, unknown>;
      expect(socialCreate.app).toBe(`search:${engine}`);
      expect(socialCreate.contact).toBe(engine);
      const alertCreate = prismaMock.alert.create.mock.calls[0]?.[0]?.data as {
        body: string;
        metadata: Record<string, unknown>;
      };
      expect(alertCreate.metadata.engine).toBe(engine);
      expect(alertCreate.metadata.bodyKey).toBe("alertBodySearchFlagged");
      expect(alertCreate.metadata).not.toHaveProperty("url");
      if (engine === "in_app") {
        expect(alertCreate.body).toBe("A concerning search was made inside an app.");
      } else if (engine === "google_app") {
        expect(alertCreate.body).toBe("A concerning search was made in the Google app.");
      }
    }
  });

  it("gates named non-youtube search sources under web_search and in_app under in_app_search", async () => {
    prismaMock.child.findUnique.mockResolvedValue({
      ...CHILD,
      ruleSet: { socialMonitoring: { web_search: false, in_app_search: false, youtube: true } },
    });

    for (const engine of ["google_app", "whatsapp", "instagram", "in_app"] as const) {
      prismaMock.socialEvent.create.mockClear();
      prismaMock.alert.create.mockClear();

      const res = await postSearchEvent(app, {
        childId: CHILD.id,
        engine,
        query: "how to commit suicide",
      });

      expect(res.statusCode).toBe(200);
      expect(res.json()).toMatchObject({ collected: false, flagged: false });
      expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
      expect(prismaMock.alert.create).not.toHaveBeenCalled();
    }
  });
});
