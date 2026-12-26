import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { contentRoutes } from "../src/routes/content.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { encryptSnippet } from "../src/lib/snippetVault.js";
import { getRedis } from "../src/redis.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider } from "../src/lib/push/types.js";
import {
  MAX_GROUPED_SEARCH_EVENT_IDS,
  mergeSearchSourceEventIds,
} from "../src/lib/searchAlertWindow.js";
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
 * #1561: the transaction mock holds a FIFO lock from `pg_advisory_xact_lock` to commit, as Postgres does,
 * so overlapping groupings interleave only where the real database would let them.
 */
function installAdvisoryLockMock(): { lockCalls: () => number } {
  let tail: Promise<void> = Promise.resolve();
  let calls = 0;
  prismaMock.$transaction.mockImplementation(async (arg: unknown) => {
    if (typeof arg !== "function") return Promise.all(arg as Promise<unknown>[]);
    let release: (() => void) | null = null;
    const tx = new Proxy(prismaMock as Record<string | symbol, unknown>, {
      get(target, key) {
        if (key !== "$executeRaw") return target[key];
        return async () => {
          calls += 1;
          const prev = tail;
          tail = new Promise<void>((resolve) => { release = resolve; });
          await prev;
          return 1;
        };
      },
    });
    try {
      return await (arg as (t: unknown) => Promise<unknown>)(tx);
    } finally {
      (release as (() => void) | null)?.();
    }
  });
  return { lockCalls: () => calls };
}

describe("#1517: Flagged-search alert event linking, throttled grouping, text-free push, and vault detail", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let sentPushes: Array<{ platform: string; token: string; message: PushMessage }>;
  let kv: Map<string, string>;

  beforeEach(async () => {
    resetPrismaMock();
    kv = wireInMemoryRedis(getRedis() as unknown as MockRedis);
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      role: "owner",
      permissions: [],
      familyId: CHILD.familyId,
    });
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "tok-and", parentId: "parent-1", token: "fcm-and-1", platform: "android" },
      { id: "tok-ios", parentId: "parent-1", token: "fcm-ios-1", platform: "ios" },
    ]);

    sentPushes = [];
    const makeProvider = (platform: "android" | "ios"): PushProvider => ({
      platform,
      send: vi.fn(async (token: string, message: PushMessage) => {
        sentPushes.push({ platform, token, message });
        return { ok: true };
      }),
    });
    setPushProviders([makeProvider("android"), makeProvider("ios")]);

    app = await buildApp(async (instance) => {
      await instance.register(contentRoutes, { prefix: "/v1/content" });
      await instance.register(alertsRoutes, { prefix: "/v1/alerts" });
    }, "");
  });

  afterEach(async () => {
    setPushProviders(null);
    await app.close();
  });

  it("links the search alert to its encrypted SocialEvent ID and keeps Alert + push 100% free of search words", async () => {
    const query = "how to commit suicide canary-words-1517";
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-search-1" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-search-1",
      createdAt: new Date("2026-12-05T18:00:00Z"),
      lastActivityAt: new Date("2026-12-05T18:00:00Z"),
      acknowledged: false,
      heldDuringSetup: false,
      ...data,
    }));

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query,
    });

    expect(res.statusCode).toBe(201);
    const body = res.json();
    expect(body).toMatchObject({
      flagged: true,
      severity: "critical",
      alertId: "alert-search-1",
      socialEventId: "ev-search-1",
      throttled: false,
    });
    expect(JSON.stringify(body)).not.toContain("canary-words-1517");
    expect(JSON.stringify(body)).not.toContain("previewCipher");

    const alertData = prismaMock.alert.create.mock.calls[0][0].data as {
      title: string;
      body: string;
      category: string;
      metadata: Record<string, unknown>;
    };
    expect(alertData.category).toBe("self_harm");
    expect(alertData.metadata).toMatchObject({
      engine: "google",
      primarySocialEventId: "ev-search-1",
      latestSourceEventId: "ev-search-1",
      sourceEventIds: ["ev-search-1"],
      flaggedCount: 1,
    });
    expectKeyedAlertBody(alertData, "alertBodySearchFlagged", { engine: "google" });

    // Alert row itself must never contain plaintext query words or ciphertext.
    const serializedAlert = JSON.stringify(alertData);
    expect(serializedAlert).not.toContain("canary-words-1517");
    expect(serializedAlert).not.toContain("suicide");
    expect(serializedAlert).not.toContain("previewCipher");

    // Lock-screen pushes (Android + iOS) must remain completely text-free.
    expect(sentPushes.length).toBe(2);
    for (const push of sentPushes) {
      const wire = JSON.stringify(push.message);
      expect(wire).not.toContain("canary-words-1517");
      expect(wire).not.toContain("suicide");
      expect(wire).not.toContain("google");
      expect(wire).not.toContain("Omar");
      expect(wire).not.toContain("ev-search-1");
    }
  });

  it("attaches throttled searches inside the 5-minute window to the SAME alert without re-pushing on same severity", async () => {
    let storedAlert: Record<string, unknown> | null = null;
    prismaMock.socialEvent.create
      .mockResolvedValueOnce({ id: "ev-s1" })
      .mockResolvedValueOnce({ id: "ev-s2" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = {
        id: "alert-s1",
        createdAt: new Date("2026-12-05T18:00:00Z"),
        lastActivityAt: new Date("2026-12-05T18:00:00Z"),
        acknowledged: false,
        heldDuringSetup: false,
        ...data,
      };
      return storedAlert;
    });
    prismaMock.alert.findFirst.mockImplementation(async () => storedAlert);
    prismaMock.alert.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = { ...storedAlert, ...data };
      return storedAlert;
    });

    const first = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "buy weed near me",
    });
    expect(first.statusCode).toBe(201);
    expect(first.json()).toMatchObject({ alertId: "alert-s1", socialEventId: "ev-s1", throttled: false });
    expect(sentPushes.length).toBe(2);

    const second = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how to hack school wifi",
    });
    expect(second.statusCode).toBe(201);
    expect(second.json()).toMatchObject({ alertId: "alert-s1", socialEventId: "ev-s2", throttled: true });

    // Only one Alert row created; second search updated it in place with both opaque event IDs.
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.update).toHaveBeenCalledTimes(1);
    const updatedMeta = (storedAlert?.metadata ?? {}) as Record<string, unknown>;
    expect(updatedMeta.primarySocialEventId).toBe("ev-s1");
    expect(updatedMeta.latestSourceEventId).toBe("ev-s2");
    expect(updatedMeta.sourceEventIds).toEqual(["ev-s1", "ev-s2"]);
    expect(updatedMeta.flaggedCount).toBe(2);
    expect(updatedMeta.concernTypes).toEqual(expect.arrayContaining(["substance_abuse", "cyberbullying"]));
    expect(JSON.stringify(storedAlert)).not.toContain("weed");
    expect(JSON.stringify(storedAlert)).not.toContain("hack");

    // No duplicate push on same-severity throttled search.
    expect(sentPushes.length).toBe(2);
  });

  // Mutants: the time is not stored; the newest is the one that arrived last; one without a time keeps the old one.
  it("says when a search that waited on the phone was made, and the newest one counts, not the last to arrive", async () => {
    vi.useFakeTimers({ toFake: ["Date"], now: new Date("2026-12-26T12:00:00Z") });
    try {
      let storedAlert: Record<string, unknown> | null = null;
      prismaMock.socialEvent.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: `ev-${prismaMock.socialEvent.create.mock.calls.length}`, ...data }));
      prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) =>
        (storedAlert = { id: "alert-t", createdAt: new Date(), lastActivityAt: new Date(), acknowledged: false, heldDuringSetup: false, ...data }));
      prismaMock.alert.findFirst.mockImplementation(async () => storedAlert);
      prismaMock.alert.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => (storedAlert = { ...storedAlert, ...data }));
      const newest = () => (storedAlert?.metadata as Record<string, unknown>).newestMessage;
      const search = (query: string, capturedAgoMs?: unknown) => postSearchEvent(app, { childId: CHILD.id, engine: "google", query, capturedAgoMs });
      const stored = () => prismaMock.socialEvent.create.mock.lastCall![0].data as Record<string, unknown>;
      const HOUR = 60 * 60_000;

      expect((await search("buy weed near me", 2 * HOUR)).statusCode).toBe(201);
      expect(stored().capturedAt).toEqual(new Date("2026-12-26T10:00:00Z"));
      expect(newest()).toEqual({ at: "2026-12-26T10:00:00.000Z", kind: "read" });
      await search("how to hack school wifi", 48 * HOUR);
      expect(newest()).toEqual({ at: "2026-12-26T10:00:00.000Z", kind: "read" });
      await search("how to hack school wifi", 1 * HOUR);
      expect(newest()).toEqual({ at: "2026-12-26T11:00:00.000Z", kind: "read" });

      // A harmless search is stored with its time too.
      expect((await search("weather tomorrow", 3 * HOUR)).statusCode).toBe(200);
      expect(stored()).toMatchObject({ severity: "info", capturedAt: new Date("2026-12-26T09:00:00Z") });

      // An older phone, or a time that can't be right: nobody knows any more which search is the newest.
      for (const unusable of [undefined, null, -1, 1.5, "5", 11 * 24 * HOUR]) {
        expect((await search("weather tomorrow", unusable)).statusCode).toBe(200);
        expect(stored()).not.toHaveProperty("capturedAt");
      }
      await search("how to hack school wifi");
      expect(newest()).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it("escalates severity and category in place on a critical throttled search and sends a text-free push", async () => {
    let storedAlert: Record<string, unknown> | null = null;
    prismaMock.socialEvent.create
      .mockResolvedValueOnce({ id: "ev-w1" })
      .mockResolvedValueOnce({ id: "ev-c2" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = {
        id: "alert-esc",
        createdAt: new Date("2026-12-05T18:00:00Z"),
        lastActivityAt: new Date("2026-12-05T18:00:00Z"),
        acknowledged: false,
        heldDuringSetup: false,
        ...data,
      };
      return storedAlert;
    });
    prismaMock.alert.findFirst.mockImplementation(async () => storedAlert);
    prismaMock.alert.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = { ...storedAlert, ...data };
      return storedAlert;
    });

    await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "buy weed" });
    expect(sentPushes.length).toBe(2);

    const res2 = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how to commit suicide escalated-canary",
    });
    expect(res2.statusCode).toBe(201);
    expect(storedAlert?.severity).toBe("critical");
    expect(storedAlert?.category).toBe("self_harm");
    expect((storedAlert?.metadata as Record<string, unknown>).sourceEventIds).toEqual(["ev-w1", "ev-c2"]);

    // Escalation wakes parent with a text-free push.
    expect(sentPushes.length).toBe(4);
    for (const push of sentPushes) {
      expect(JSON.stringify(push.message)).not.toContain("escalated-canary");
      expect(JSON.stringify(push.message)).not.toContain("suicide");
    }
  });

  it("a matching search while the first alert is still being created joins that alert, not a second one (#1561)", { timeout: 15000 }, async () => {
    const lock = installAdvisoryLockMock();
    // Mutant: falling through to createFreshAlert() on the pending sentinel creates two alerts here.
    let storedAlert: Record<string, unknown> | null = null;
    let releaseCreate!: () => void;
    const createGate = new Promise<void>((resolve) => { releaseCreate = resolve; });
    prismaMock.socialEvent.create
      .mockResolvedValueOnce({ id: "ev-c1" })
      .mockResolvedValueOnce({ id: "ev-c2" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      await createGate;
      storedAlert = {
        id: "alert-c1", createdAt: new Date(), lastActivityAt: new Date(),
        acknowledged: false, heldDuringSetup: false, ...data,
      };
      return storedAlert;
    });
    prismaMock.alert.findFirst.mockImplementation(async () => storedAlert);
    prismaMock.alert.findMany.mockImplementation(async () => (storedAlert ? [storedAlert] : []));
    prismaMock.alert.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = { ...storedAlert, ...data };
      return storedAlert;
    });

    const firstP = postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "buy weed near me" });
    // Let the first request take the window and block inside alert creation.
    for (let i = 0; i < 20 && prismaMock.alert.create.mock.calls.length === 0; i++) {
      await new Promise((r) => setTimeout(r, 10));
    }
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const secondP = postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to hack school wifi" });
    // A slow first write (longer than any fixed wait) must still leave one grouping owner.
    await new Promise((r) => setTimeout(r, 2500));
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    releaseCreate();
    const [first, second] = await Promise.all([firstP, secondP]);

    expect(first.statusCode).toBe(201);
    expect(second.statusCode).toBe(201);
    expect(first.json()).toMatchObject({ alertId: "alert-c1", throttled: false });
    expect(second.json()).toMatchObject({ alertId: "alert-c1", throttled: true });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const meta = (storedAlert?.metadata ?? {}) as Record<string, unknown>;
    expect(meta.sourceEventIds).toEqual(["ev-c1", "ev-c2"]);
    expect(meta.flaggedCount).toBe(2);
    expect(lock.lockCalls()).toBe(2);
  });

  it("concurrent searches grouped into one alert keep every source event (#1561)", async () => {
    const lock = installAdvisoryLockMock();
    // Mutant: an unlocked read-modify-write merge drops one of the two concurrent event ids.
    let storedAlert: Record<string, unknown> | null = null;
    prismaMock.socialEvent.create
      .mockResolvedValueOnce({ id: "ev-m1" })
      .mockResolvedValueOnce({ id: "ev-m2" })
      .mockResolvedValueOnce({ id: "ev-m3" });
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedAlert = {
        id: "alert-m1", createdAt: new Date(), lastActivityAt: new Date(),
        acknowledged: false, heldDuringSetup: false, ...data,
      };
      return storedAlert;
    });
    // Each read returns a snapshot, and each write lands after a delay, as a real database round trip would.
    prismaMock.alert.findFirst.mockImplementation(async () => (storedAlert ? structuredClone(storedAlert) : null));
    prismaMock.alert.findMany.mockImplementation(async () => (storedAlert ? [structuredClone(storedAlert)] : []));
    prismaMock.alert.update.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      await new Promise((r) => setTimeout(r, 40));
      storedAlert = { ...storedAlert, ...data };
      return storedAlert;
    });

    const first = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "buy weed near me" });
    expect(first.statusCode).toBe(201);
    const [b, c] = await Promise.all([
      postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to hack school wifi" }),
      postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to commit suicide" }),
    ]);
    expect(b.statusCode).toBe(201);
    expect(c.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const meta = (storedAlert?.metadata ?? {}) as Record<string, unknown>;
    expect([...(meta.sourceEventIds as string[])].sort()).toEqual(["ev-m1", "ev-m2", "ev-m3"]);
    expect(meta.flaggedCount).toBe(3);
    expect(lock.lockCalls()).toBe(3);
  });

  it("groups on the locking transaction's own client and pages only after commit (#1561)", async () => {
    // Mutants: reading or writing through the shared client misses the transaction's rows; pushing inside the
    // transaction pages a parent for an alert whose commit then fails.
    const txAlert = {
      create: vi.fn(async ({ data }: { data: Record<string, unknown> }) => ({
        id: "alert-tx1", createdAt: new Date(), lastActivityAt: new Date(),
        acknowledged: false, heldDuringSetup: false, ...data,
      })),
      findFirst: vi.fn(async () => null),
      findMany: vi.fn(async () => []),
      update: vi.fn(),
    };
    let failCommit = true;
    prismaMock.$transaction.mockImplementation(async (arg: unknown) => {
      if (typeof arg !== "function") return Promise.all(arg as Promise<unknown>[]);
      // Other interactive transactions (the push fan-out) run on the shared mock as usual.
      let grouping = false;
      const tx = new Proxy(prismaMock as Record<string | symbol, unknown>, {
        get(target, key) {
          if (key === "$executeRaw") return async () => { grouping = true; return 1; };
          if (key === "alert") return txAlert;
          return target[key];
        },
      });
      const result = await (arg as (t: unknown) => Promise<unknown>)(tx);
      if (grouping && failCommit) throw new Error("commit failed");
      return result;
    });
    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-tx1" });

    // Commit fails: the request errors and nobody is paged.
    const failed = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to commit suicide" });
    expect(failed.statusCode).toBe(500);
    expect(sentPushes).toHaveLength(0);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    // Commit succeeds: the alert came from the transaction's client, and the push follows the commit.
    failCommit = false;
    kv.clear();
    const ok = await postSearchEvent(app, { childId: CHILD.id, engine: "google", query: "how to commit suicide" });
    expect(ok.statusCode).toBe(201);
    expect(ok.json()).toMatchObject({ alertId: "alert-tx1", throttled: false });
    expect(txAlert.create).toHaveBeenCalledTimes(2);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(sentPushes.length).toBeGreaterThan(0);
  });

  it("creates a fresh linked alert if the previously throttled alert was deleted", async () => {
    kv.set("content:search-alert:child-1:google", "deleted-alert-id");

    prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-fresh" });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.findMany.mockResolvedValue([]);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-fresh",
      createdAt: new Date(),
      lastActivityAt: new Date(),
      acknowledged: false,
      heldDuringSetup: false,
      ...data,
    }));

    const res = await postSearchEvent(app, {
      childId: CHILD.id,
      engine: "google",
      query: "how to commit suicide",
    });
    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({ alertId: "alert-fresh", socialEventId: "ev-fresh", throttled: false });
    expect(kv.get("content:search-alert:child-1:google")).toBe("alert-fresh");
  });

  it("caps sourceEventIds at 25 while preserving primarySocialEventId at index 0", () => {
    const ids = Array.from({ length: 30 }, (_, i) => `ev-${i + 1}`);
    const merged = mergeSearchSourceEventIds({ primarySocialEventId: "ev-1", sourceEventIds: ids.slice(0, 20) }, ids.slice(20));
    expect(merged).toHaveLength(MAX_GROUPED_SEARCH_EVENT_IDS);
    expect(merged[0]).toBe("ev-1");
    expect(merged[merged.length - 1]).toBe("ev-30");
  });

  it("GET /v1/alerts/:id/searches decrypts linked and throttled search words (EN + AR) scoped to child and search:*", async () => {
    const alertRow = {
      id: "alert-detail-1",
      childId: CHILD.id,
      familyId: CHILD.familyId,
      category: "self_harm",
      severity: "critical",
      heldDuringSetup: false,
      createdAt: new Date("2026-12-05T18:00:00Z"),
      metadata: {
        engine: "google",
        bodyKey: "alertBodySearchFlagged",
        bodyParams: { engine: "google" },
        primarySocialEventId: "ev-1",
        latestSourceEventId: "ev-2",
        sourceEventIds: ["ev-1", "ev-2"],
      },
      child: { familyId: CHILD.familyId },
    };
    prismaMock.alert.findUnique.mockResolvedValue(alertRow);
    prismaMock.socialEvent.findMany.mockResolvedValue([
      {
        id: "ev-2",
        childId: CHILD.id,
        app: "search:google",
        severity: "critical",
        previewCipher: encryptSnippet("كيف أؤذي نفسي"),
        concernTypes: ["self_harm"],
        createdAt: new Date("2026-12-05T18:02:00Z"),
        capturedAt: new Date("2026-12-04T10:00:00Z"),
      },
      {
        id: "ev-1",
        childId: CHILD.id,
        app: "search:google",
        severity: "warning",
        previewCipher: encryptSnippet("how to buy pills online"),
        concernTypes: ["substance_abuse"],
        createdAt: new Date("2026-12-05T18:00:00Z"),
      },
    ]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-detail-1/searches",
      headers: authHeader(app, CHILD.familyId),
    });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.alertId).toBe("alert-detail-1");
    expect(body.engine).toBe("google");
    expect(body.items).toHaveLength(2);
    expect(body.items[0]).toMatchObject({ id: "ev-2", engine: "google", query: "كيف أؤذي نفسي", severity: "critical" });
    expect(body.items.map((i: { capturedAt: string | null }) => i.capturedAt)).toEqual(["2026-12-04T10:00:00.000Z", null]);
    expect(body.items[1]).toMatchObject({ id: "ev-1", engine: "google", query: "how to buy pills online", severity: "warning" });

    // Query must lock childId, id IN linkedIds, app startsWith search:, and severity != info.
    expect(prismaMock.socialEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: {
          childId: CHILD.id,
          id: { in: ["ev-1", "ev-2"] },
          app: { startsWith: "search:" },
          severity: { not: "info" },
        },
      }),
    );
  });

  it("GET /v1/alerts/:id/searches falls back to the 5-minute engine window for legacy pre-#1517 alerts", async () => {
    const createdAt = new Date("2026-12-04T20:00:00Z");
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "alert-legacy",
      childId: CHILD.id,
      familyId: CHILD.familyId,
      category: "self_harm",
      severity: "critical",
      heldDuringSetup: false,
      createdAt,
      metadata: { engine: "google", bodyKey: "alertBodySearchFlagged", bodyParams: { engine: "google" } },
      child: { familyId: CHILD.familyId },
    });
    prismaMock.socialEvent.findMany.mockResolvedValue([
      {
        id: "ev-legacy",
        childId: CHILD.id,
        app: "search:google",
        severity: "critical",
        previewCipher: encryptSnippet("legacy self harm search"),
        concernTypes: ["self_harm"],
        createdAt: new Date("2026-12-04T20:00:01Z"),
      },
    ]);

    const res = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-legacy/searches",
      headers: authHeader(app, CHILD.familyId),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().items[0].query).toBe("legacy self harm search");
    expect(prismaMock.socialEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: expect.objectContaining({
          childId: CHILD.id,
          app: "search:google",
          severity: { not: "info" },
        }),
      }),
    );
  });

  it("enforces R3 auth, guardian alerts+social permissions, family isolation, heldDuringSetup, and non-search isolation", async () => {
    const searchAlert = {
      id: "alert-r3",
      childId: CHILD.id,
      familyId: CHILD.familyId,
      category: "self_harm",
      severity: "critical",
      heldDuringSetup: false,
      createdAt: new Date(),
      metadata: { engine: "google", bodyKey: "alertBodySearchFlagged", sourceEventIds: ["ev-1"] },
      child: { familyId: CHILD.familyId },
    };
    prismaMock.alert.findUnique.mockResolvedValue(searchAlert);
    prismaMock.socialEvent.findMany.mockResolvedValue([]);

    // 1. Unauthenticated -> 401
    expect((await app.inject({ method: "GET", url: "/v1/alerts/alert-r3/searches" })).statusCode).toBe(401);

    // 2. Device JWT -> 403
    expect(
      (
        await app.inject({
          method: "GET",
          url: "/v1/alerts/alert-r3/searches",
          headers: deviceHeader(app, { deviceId: "dev-1", childId: CHILD.id, familyId: CHILD.familyId }),
        })
      ).statusCode,
    ).toBe(403);

    // 3. Guardian with ONLY `alerts` (missing `social`) -> 403 permission_required
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "guardian-1",
      role: "guardian",
      permissions: ["alerts"],
      familyId: CHILD.familyId,
    });
    const noSocial = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-r3/searches",
      headers: authHeader(app, CHILD.familyId, "guardian-1"),
    });
    expect(noSocial.statusCode).toBe(403);

    // 4. Guardian with ONLY `social` (missing `alerts`) -> 403 permission_required
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "guardian-2",
      role: "guardian",
      permissions: ["social"],
      familyId: CHILD.familyId,
    });
    const noAlerts = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-r3/searches",
      headers: authHeader(app, CHILD.familyId, "guardian-2"),
    });
    expect(noAlerts.statusCode).toBe(403);

    // 5. Guardian with BOTH `alerts` and `social` -> 200
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "guardian-3",
      role: "guardian",
      permissions: ["alerts", "social"],
      familyId: CHILD.familyId,
    });
    const bothPerms = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-r3/searches",
      headers: authHeader(app, CHILD.familyId, "guardian-3"),
    });
    expect(bothPerms.statusCode).toBe(200);

    // 6. Cross-family parent -> 403
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "parent-other",
      role: "owner",
      permissions: [],
      familyId: "fam-other",
    });
    const crossFam = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-r3/searches",
      headers: authHeader(app, "fam-other", "parent-other"),
    });
    expect(crossFam.statusCode).toBe(403);

    // 7. heldDuringSetup alert -> 404 (ADR-0047)
    prismaMock.alert.findUnique.mockResolvedValueOnce({ ...searchAlert, heldDuringSetup: true });
    const held = await app.inject({
      method: "GET",
      url: "/v1/alerts/alert-r3/searches",
      headers: authHeader(app, CHILD.familyId),
    });
    expect(held.statusCode).toBe(404);

    // 8. Non-search alert (including a forged engine metadata without server-reserved bodyKey) returns empty items without querying SocialEvent
    for (const forgedMeta of [
      { app: "whatsapp", sourceEventIds: ["ev-chat-1"] },
      { engine: "google", sourceEventIds: ["ev-1"] },
    ]) {
      prismaMock.socialEvent.findMany.mockClear();
      prismaMock.alert.findUnique.mockResolvedValueOnce({
        ...searchAlert,
        category: "ai_concern",
        metadata: forgedMeta,
      });
      const nonSearch = await app.inject({
        method: "GET",
        url: "/v1/alerts/alert-r3/searches",
        headers: authHeader(app, CHILD.familyId),
      });
      expect(nonSearch.statusCode).toBe(200);
      expect(nonSearch.json().items).toEqual([]);
      expect(prismaMock.socialEvent.findMany).not.toHaveBeenCalled();
    }
  });

  it("GET /v1/content/searches filters by eventIds and rejects more than 25 IDs (400)", async () => {
    prismaMock.socialEvent.findMany.mockResolvedValue([
      {
        id: "ev-a",
        childId: CHILD.id,
        app: "search:google",
        severity: "critical",
        previewCipher: encryptSnippet("search words a"),
        concernTypes: ["self_harm"],
        createdAt: new Date("2026-12-05T18:00:00Z"),
        capturedAt: new Date("2026-12-04T10:00:00Z"),
      },
    ]);

    const ok = await app.inject({
      method: "GET",
      url: `/v1/content/searches?childId=${CHILD.id}&eventIds=ev-a,ev-b`,
      headers: authHeader(app, CHILD.familyId),
    });
    expect(ok.statusCode).toBe(200);
    expect(ok.json().items[0]).toMatchObject({ query: "search words a", capturedAt: "2026-12-04T10:00:00.000Z" });
    expect(prismaMock.socialEvent.findMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: {
          childId: CHILD.id,
          app: { startsWith: "search:" },
          severity: { not: "info" },
          id: { in: ["ev-a", "ev-b"] },
        },
      }),
    );

    const tooMany = Array.from({ length: 26 }, (_, i) => `ev-${i}`).join(",");
    const bad = await app.inject({
      method: "GET",
      url: `/v1/content/searches?childId=${CHILD.id}&eventIds=${tooMany}`,
      headers: authHeader(app, CHILD.familyId),
    });
    expect(bad.statusCode).toBe(400);
  });
});
