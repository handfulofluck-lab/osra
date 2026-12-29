import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { socialRoutes } from "../src/routes/social.js";
import {
  SOCIAL_ALERT_WINDOW_MS,
  SOCIAL_PENDING_ACK_SCRIPT,
  SOCIAL_PENDING_DEFER_SCRIPT,
  SOCIAL_PENDING_PUBLISH_AND_PEEK_SCRIPT,
  SOCIAL_PENDING_RELEASE_SCRIPT,
} from "../src/lib/socialAlertWindow.js";
import { SOCIAL_WINDOW_ROLLOVER_SCRIPT, runSocialAlertSummarySweep } from "../src/jobs/socialAlertSummary.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider } from "../src/lib/push/types.js";
import { getRedis } from "../src/redis.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const SECRET = "test-internal-secret";
const VAULT_KEY = Buffer.alloc(32, 9).toString("base64");
const CHILD = {
  id: "child-1",
  familyId: "fam-1",
  displayName: "Alex",
  birthYear: 2012,
  family: { timezone: "Asia/Dubai" },
};

interface StoredAlert {
  id: string;
  childId: string;
  deviceId: string | null;
  severity: string;
  category: string;
  title: string;
  body: string;
  metadata: Record<string, unknown>;
  attemptCount: number;
  acknowledged: boolean;
  createdAt: Date;
  lastActivityAt: Date;
}

/**
 * #1798: YouTube video/watch content alerts must say "content" instead of "messages"
 * across initial alert, multi-item in-place update, window-close summary push, and
 * legacy rows missing source metadata, while WhatsApp/chat apps retain "message(s)".
 *
 * Mutants killed:
 * - Leaving `socialAlertWindow.ts` hardcoded to `sent a flagged message` / `concerning messages`
 *   for every app fails Tests 1, 2, 4, 5.
 * - Changing chat apps to `content` fails Test 3.
 * - Requiring explicit `source`/`contentKind` metadata without app fallback fails Test 4.
 */
describe("YouTube content vs chat message alert wording (#1798)", () => {
  const alerts = new Map<string, StoredAlert>();
  let alertSeq = 0;
  const redisStore = new Map<string, { value: string; expiresAt: number | null }>();
  const redisLists = new Map<string, string[]>();
  const sentPushes: Array<{ platform: string; token: string; message: PushMessage }> = [];

  const isLive = (entry: { expiresAt: number | null } | undefined): boolean =>
    entry !== undefined && (entry.expiresAt === null || entry.expiresAt > Date.now());

  function bindMockRedisClient(redis: ReturnType<typeof getRedis>) {
    const setMock = redis.set as unknown as {
      mockImplementation: (fn: (key: string, value: string, ...rest: unknown[]) => Promise<string | null>) => void;
    };
    const getMock = redis.get as unknown as {
      mockImplementation: (fn: (key: string) => Promise<string | null>) => void;
    };
    const delMock = redis.del as unknown as {
      mockImplementation: (fn: (...keys: string[]) => Promise<number>) => void;
    };
    (redis as unknown as { lrange?: (k: string, s: number, e: number) => Promise<string[]> }).lrange = vi.fn(
      async (k: string) => [...(redisLists.get(k) ?? [])],
    );
    setMock.mockImplementation(async (key, value, ...rest) => {
      const exIdx = rest.indexOf("EX");
      const ttlSeconds = exIdx >= 0 ? Number(rest[exIdx + 1]) : null;
      const expiresAt = ttlSeconds !== null && Number.isFinite(ttlSeconds) ? Date.now() + ttlSeconds * 1000 : null;
      const nx = rest.includes("NX");
      if (nx && isLive(redisStore.get(key))) return null;
      redisStore.set(key, { value, expiresAt });
      return "OK";
    });
    getMock.mockImplementation(async (key) => {
      const entry = redisStore.get(key);
      if (!isLive(entry)) {
        redisStore.delete(key);
        return null;
      }
      return entry!.value;
    });
    delMock.mockImplementation(async (...keys) => {
      let n = 0;
      for (const k of keys) {
        if (redisStore.delete(k)) n += 1;
      }
      return n;
    });
    const evalMock = redis.eval as unknown as {
      mockImplementation: (fn: (script: string, numKeys: number, ...args: string[]) => Promise<unknown>) => void;
    };
    evalMock.mockImplementation(async (script, _numKeys, ...args) => {
      if (script === SOCIAL_WINDOW_ROLLOVER_SCRIPT) {
        const [key, expectedToken, nextPayload, ttlStr] = args;
        const curEntry = redisStore.get(key!);
        const cur = isLive(curEntry) ? curEntry!.value : null;
        if (cur === null || cur.includes(expectedToken!)) {
          const ttlSeconds = Number(ttlStr);
          redisStore.set(key!, {
            value: nextPayload!,
            expiresAt: Number.isFinite(ttlSeconds) ? Date.now() + ttlSeconds * 1000 : null,
          });
          return 1;
        }
        return 0;
      }
      if (script === SOCIAL_PENDING_DEFER_SCRIPT) {
        const [key, deferredKey, sentinel, obsPayload] = args;
        const curEntry = redisStore.get(key!);
        const cur = isLive(curEntry) ? curEntry!.value : null;
        if (cur === sentinel) {
          const list = redisLists.get(deferredKey!) ?? [];
          list.push(obsPayload!);
          redisLists.set(deferredKey!, list);
          return "DEFERRED";
        }
        return cur ?? "";
      }
      if (script === SOCIAL_PENDING_PUBLISH_AND_PEEK_SCRIPT) {
        const [key, deferredKey, payload, ttlStr] = args;
        const ttlSeconds = Number(ttlStr);
        redisStore.set(key!, {
          value: payload!,
          expiresAt: Number.isFinite(ttlSeconds) ? Date.now() + ttlSeconds * 1000 : null,
        });
        return [...(redisLists.get(deferredKey!) ?? [])];
      }
      if (script === SOCIAL_PENDING_ACK_SCRIPT) {
        const [deferredKey, countStr] = args;
        const n = Number(countStr);
        const list = redisLists.get(deferredKey!) ?? [];
        const rest = n > 0 ? list.slice(n) : list;
        if (rest.length === 0) redisLists.delete(deferredKey!);
        else redisLists.set(deferredKey!, rest);
        return rest.length;
      }
      if (script === SOCIAL_PENDING_RELEASE_SCRIPT) {
        const [key, sentinel] = args;
        const curEntry = redisStore.get(key!);
        const cur = isLive(curEntry) ? curEntry!.value : null;
        if (cur === sentinel) {
          redisStore.delete(key!);
          return 1;
        }
        return 0;
      }
      return null;
    });
  }

  function installStores() {
    alerts.clear();
    alertSeq = 0;
    redisStore.clear();
    redisLists.clear();
    sentPushes.length = 0;

    bindMockRedisClient(getRedis());
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.socialEvent.create.mockImplementation((async (args: { data: Record<string, unknown> }) => ({
      id: `se-${Math.random().toString(36).slice(2, 8)}`,
      ...args.data,
    })) as never);
    prismaMock.alert.create.mockImplementation((async (args: { data: Record<string, unknown> }) => {
      alertSeq += 1;
      const row: StoredAlert = {
        id: `alert-${alertSeq}`,
        childId: String(args.data.childId),
        deviceId: (args.data.deviceId as string | undefined) ?? null,
        severity: String(args.data.severity),
        category: String(args.data.category),
        title: String(args.data.title),
        body: String(args.data.body),
        metadata: structuredClone((args.data.metadata ?? {}) as Record<string, unknown>),
        attemptCount: Number(args.data.attemptCount ?? 1),
        acknowledged: false,
        createdAt: new Date(),
        lastActivityAt: args.data.lastActivityAt instanceof Date ? args.data.lastActivityAt : new Date(),
      };
      alerts.set(row.id, row);
      return structuredClone(row);
    }) as never);
    prismaMock.alert.findUnique.mockImplementation((async (args: { where: { id: string } }) => {
      const row = alerts.get(args.where.id);
      return row ? { ...structuredClone(row), child: { familyId: CHILD.familyId } } : null;
    }) as never);
    prismaMock.alert.findMany.mockImplementation((async () =>
      [...alerts.values()].map((row) => ({
        ...structuredClone(row),
        child: { familyId: CHILD.familyId, displayName: CHILD.displayName },
      }))) as never);
    prismaMock.alert.updateMany.mockImplementation((async (args: { where: { id: string; attemptCount?: number; acknowledged?: boolean; metadata?: { equals: unknown } }; data: Record<string, unknown> }) => {
      const existing = alerts.get(args.where.id);
      if (!existing) return { count: 0 };
      if (args.where.attemptCount !== undefined && existing.attemptCount !== args.where.attemptCount) return { count: 0 };
      if (args.where.acknowledged !== undefined && existing.acknowledged !== args.where.acknowledged) return { count: 0 };
      if (args.where.metadata && JSON.stringify(existing.metadata) !== JSON.stringify(args.where.metadata.equals)) return { count: 0 };
      const next: StoredAlert = {
        ...existing,
        ...(args.data.severity !== undefined ? { severity: String(args.data.severity) } : {}),
        ...(args.data.attemptCount !== undefined ? { attemptCount: Number(args.data.attemptCount) } : {}),
        ...(args.data.body !== undefined ? { body: String(args.data.body) } : {}),
        ...(args.data.acknowledged !== undefined ? { acknowledged: Boolean(args.data.acknowledged) } : {}),
        ...(args.data.metadata !== undefined ? { metadata: structuredClone(args.data.metadata as Record<string, unknown>) } : {}),
        ...(args.data.lastActivityAt instanceof Date ? { lastActivityAt: args.data.lastActivityAt } : {}),
      };
      alerts.set(next.id, next);
      return { count: 1 };
    }) as never);
    prismaMock.alert.update.mockImplementation((async (args: { where: { id: string }; data: Record<string, unknown> }) => {
      const existing = alerts.get(args.where.id);
      if (!existing) throw new Error(`Alert ${args.where.id} not found`);
      const next: StoredAlert = {
        ...existing,
        ...(args.data.severity !== undefined ? { severity: String(args.data.severity) } : {}),
        ...(args.data.attemptCount !== undefined ? { attemptCount: Number(args.data.attemptCount) } : {}),
        ...(args.data.body !== undefined ? { body: String(args.data.body) } : {}),
        ...(args.data.acknowledged !== undefined ? { acknowledged: Boolean(args.data.acknowledged) } : {}),
        ...(args.data.metadata !== undefined ? { metadata: structuredClone(args.data.metadata as Record<string, unknown>) } : {}),
        ...(args.data.lastActivityAt instanceof Date ? { lastActivityAt: args.data.lastActivityAt } : {}),
      };
      alerts.set(next.id, next);
      return structuredClone(next);
    }) as never);

    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: CHILD.familyId, pushEnabled: true });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "tok-android", parentId: "parent-1", platform: "android", token: "fcm-tok-android" },
    ]);
    const androidProvider: PushProvider = {
      platform: "android",
      async send(token, message) {
        sentPushes.push({ platform: "android", token, message });
        return { ok: true, messageId: `msg-${sentPushes.length}` };
      },
    };
    setPushProviders([androidProvider]);
  }

  async function postScan(
    appInstance: Awaited<ReturnType<typeof buildApp>>,
    payload: { app: string; contact: string; text: string; source?: "screen" | "notification" | "sms" },
  ) {
    const raw = JSON.stringify({ childId: CHILD.id, ...payload });
    return appInstance.inject({
      method: "POST",
      url: "/v1/social/scan",
      headers: {
        "content-type": "application/json",
        ...signV2(SECRET, raw, { caller: "ai-engine" }),
      },
      payload: raw,
    });
  }

  beforeEach(() => {
    vi.useFakeTimers({ toFake: ["Date"] });
    vi.setSystemTime(new Date("2026-12-13T04:00:00Z"));
    resetPrismaMock();
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    process.env.VAULT_KEY = VAULT_KEY;
    delete process.env.AI_ENGINE_URL;
    delete process.env.SOCIAL_ALERT_PUSH_EVERY_MESSAGE;
    delete process.env.OSRA_DEPLOYMENT_SCOPE;
    delete process.env.OSRA_STAGING_AI_ALL_CHILDREN;
    installStores();
  });

  afterEach(() => {
    setPushProviders(null);
    vi.useRealTimers();
  });

  it("1. single flagged YouTube video + three more videos in the same window + summary push all say 'content', never 'messages'", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");

    // First flagged YouTube video -> initial alert + initial push.
    const r1 = await postScan(app, {
      app: "youtube",
      contact: "CreatorChannel",
      text: "how to hide a vape from parents",
      source: "screen",
    });
    expect(r1.statusCode).toBe(200);
    expect(alerts.size).toBe(1);
    const first = [...alerts.values()][0]!;
    expect(first.body).toBe("Concerning content on YouTube");
    expect(first.body.toLowerCase()).not.toContain("message");
    expect(first.metadata.contentKind).toBe("content");
    expect(first.metadata.source).toBe("screen");
    expect(sentPushes).toHaveLength(1);
    expect(sentPushes[0]!.message.data).toEqual({ w: "1" });

    // Three more in the same ten minutes: two notify, the last one waits (ADR-0091). Content wording throughout.
    for (const part of [1, 2, 3]) {
      vi.advanceTimersByTime(60_000);
      const next = await postScan(app, {
        app: "youtube",
        contact: "CreatorChannel",
        text: `vaping tricks in school bathroom, part ${part}`,
        source: "screen",
      });
      expect(next.statusCode).toBe(200);
    }
    expect(alerts.size).toBe(1);
    const updated = alerts.get(first.id)!;
    expect(updated.attemptCount).toBe(4);
    expect(updated.body).toBe("Concerning content on YouTube");
    expect(updated.body.toLowerCase()).not.toContain("message");
    expect(updated.metadata.contentKind).toBe("content");
    expect(updated.metadata.summaryPending).toBe(true);
    expect(sentPushes).toHaveLength(3);

    // Window closes -> summary sweep fires subsequent summary push and retains content wording.
    vi.advanceTimersByTime(SOCIAL_ALERT_WINDOW_MS + 1_000);
    const sweep = await runSocialAlertSummarySweep(new Date());
    expect(sweep.pushed).toHaveLength(1);
    expect(sentPushes).toHaveLength(4);
    const afterSummary = alerts.get(first.id)!;
    expect(afterSummary.body).toBe("Concerning content on YouTube");
    expect(afterSummary.body.toLowerCase()).not.toContain("message");
    expect(afterSummary.metadata.contentKind).toBe("content");
    expect(afterSummary.metadata.summaryPushed).toBe(true);
  });

  it("2. WhatsApp chats retain 'message(s)' wording for initial alert, three more messages, and summary push", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");

    const r1 = await postScan(app, {
      app: "whatsapp",
      contact: "Classmate",
      text: "buy a vape after school",
      source: "screen",
    });
    expect(r1.statusCode).toBe(200);
    const first = [...alerts.values()][0]!;
    expect(first.body).toBe("Classmate sent a flagged message on whatsapp");
    expect(first.metadata.contentKind).toBe("message");
    expect(sentPushes).toHaveLength(1);

    for (const part of [1, 2, 3]) {
      vi.advanceTimersByTime(60_000);
      const next = await postScan(app, {
        app: "whatsapp",
        contact: "Classmate",
        text: `bring vodka tonight, part ${part}`,
        source: "screen",
      });
      expect(next.statusCode).toBe(200);
    }
    const updated = alerts.get(first.id)!;
    expect(updated.body).toBe("4 concerning messages on whatsapp");
    expect(updated.metadata.contentKind).toBe("message");

    vi.advanceTimersByTime(SOCIAL_ALERT_WINDOW_MS + 1_000);
    const sweep = await runSocialAlertSummarySweep(new Date());
    expect(sweep.pushed).toHaveLength(1);
    expect(alerts.get(first.id)!.body).toBe("4 concerning messages on whatsapp");
  });

  it("3. legacy YouTube alert missing source/contentKind metadata upgrades to content wording on summary sweep while legacy WhatsApp keeps messages", async () => {
    const endedAt = new Date(Date.now() - 5_000).toISOString();
    alerts.set("legacy-yt", {
      id: "legacy-yt",
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "warning",
      category: "social_concern",
      title: "Social concern in youtube",
      body: "2 concerning messages on youtube",
      metadata: {
        app: "youtube",
        contact: "",
        contactKey: "ck-yt",
        concernTypes: ["substance_use"],
        flaggedCount: 2,
        pushedCount: 1,
        pushedSeverity: "warning",
        summaryPending: true,
        summaryPushed: false,
        windowStartedAt: new Date(Date.now() - SOCIAL_ALERT_WINDOW_MS - 5_000).toISOString(),
        windowEndsAt: endedAt,
      },
      attemptCount: 2,
      acknowledged: false,
      createdAt: new Date(Date.now() - SOCIAL_ALERT_WINDOW_MS - 5_000),
      lastActivityAt: new Date(Date.now() - 60_000),
    });
    alerts.set("legacy-wa", {
      id: "legacy-wa",
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "warning",
      category: "social_concern",
      title: "Social concern in whatsapp",
      body: "2 concerning messages on whatsapp",
      metadata: {
        app: "whatsapp",
        contact: "Friend",
        contactKey: "ck-wa",
        concernTypes: ["substance_use"],
        flaggedCount: 2,
        pushedCount: 1,
        pushedSeverity: "warning",
        summaryPending: true,
        summaryPushed: false,
        windowStartedAt: new Date(Date.now() - SOCIAL_ALERT_WINDOW_MS - 5_000).toISOString(),
        windowEndsAt: endedAt,
      },
      attemptCount: 2,
      acknowledged: false,
      createdAt: new Date(Date.now() - SOCIAL_ALERT_WINDOW_MS - 5_000),
      lastActivityAt: new Date(Date.now() - 60_000),
    });

    const sweep = await runSocialAlertSummarySweep(new Date());
    expect(sweep.pushed).toHaveLength(2);

    const yt = alerts.get("legacy-yt")!;
    expect(yt.body).toBe("Concerning content on YouTube");
    expect(yt.metadata.contentKind).toBe("content");

    const wa = alerts.get("legacy-wa")!;
    expect(wa.body).toBe("2 concerning messages on whatsapp");
    expect(wa.metadata.contentKind).toBe("message");
  });

  it("4. YouTube scan with omitted source and empty channel still classifies as content via /v1/social/scan", async () => {
    const app = await buildApp(socialRoutes, "/v1/social");
    const r = await postScan(app, {
      app: "youtube",
      contact: "",
      text: "how to hide a vape from parents",
    });
    expect(r.statusCode).toBe(200);
    const row = [...alerts.values()][0]!;
    expect(row.body).toBe("Concerning content on YouTube");
    expect(row.body.toLowerCase()).not.toContain("message");
    expect(row.metadata.contentKind).toBe("content");
    expect(row.metadata.source).toBeUndefined();
  });
});
