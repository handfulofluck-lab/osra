import { beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const pushes: Array<{ id: string; seq: unknown; payload: string }> = [];
vi.mock("../src/lib/push/notify.js", () => ({
  notifyParentsOfAlert: vi.fn(async (_familyId: string, alert: { id: string; metadata: Record<string, unknown> }) => {
    pushes.push({ id: alert.id, seq: alert.metadata?.pushDeliverySeq, payload: JSON.stringify(alert) });
  }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const { canonicalWebSubject, recordBlockedAttempt } = await import("../src/lib/blockedAttemptWindow.js");
const { reconcileAccessRequests } = await import("../src/lib/accessRequests.js");
const { runBlockedAttemptSummarySweep } = await import("../src/jobs/blockedAttemptSummary.js");
const { getRedis } = await import("../src/redis.js");
const { alertsRoutes } = await import("../src/routes/alerts.js");

type Row = {
  id: string;
  childId: string;
  familyId?: string;
  deviceId: string | null;
  category: string;
  dedupeKey: string | null;
  attemptCount: number;
  metadata: Record<string, unknown>;
  createdAt: Date;
  lastActivityAt: Date;
  acknowledged: boolean;
  heldDuringSetup: boolean;
  severity: string;
  title: string;
  body: string;
  child?: { familyId: string; displayName: string };
  accessRequestResolution?: { alertId: string } | null;
  timeRequestResolution?: { alertId: string } | null;
};

const SECRET = "test-internal-hmac-secret-32chars!!";
let clock = Date.parse("2026-12-29T06:00:00.000Z"); // 10:00 in Asia/Dubai
let nowMs = clock;
let rows: Row[] = [];
const kv = new Map<string, { v: string; exp: number }>();
const env = { NODE_ENV: "test" } as NodeJS.ProcessEnv;
const at = (minutes: number) => new Date(clock + minutes * 60_000);

function installRedis(now: () => number) {
  const redis = getRedis() as unknown as Record<string, unknown>;
  const live = (k: string) => {
    const e = kv.get(k);
    if (e && e.exp <= now()) kv.delete(k);
    return kv.get(k);
  };
  redis.get = vi.fn(async (k: string) => live(k)?.v ?? null);
  redis.set = vi.fn(async (k: string, v: string, ...args: unknown[]) => {
    const exIdx = args.indexOf("EX");
    const ttl = exIdx >= 0 ? Number(args[exIdx + 1]) : 1e9;
    const exists = live(k) !== undefined;
    if (args.includes("NX") && exists) return null;
    if (args.includes("XX") && !exists) return null;
    kv.set(k, { v, exp: now() + ttl * 1000 });
    return "OK";
  });
  redis.del = vi.fn(async (...keys: string[]) => keys.reduce((n, k) => n + (kv.delete(k) ? 1 : 0), 0));
  redis.eval = vi.fn(async (_script: string, _n: number, key: string, token: string) => {
    if (live(key)?.v !== token) return 0;
    kv.delete(key);
    return 1;
  });
}

function installPrisma() {
  const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
  a.findFirst.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => {
    const dk = where.dedupeKey as string | { startsWith: string } | undefined;
    const match = rows.filter((r) => {
      if (where.childId !== undefined && r.childId !== where.childId) return false;
      if (where.deviceId !== undefined && r.deviceId !== where.deviceId) return false;
      if (where.category !== undefined && r.category !== where.category) return false;
      if (where.acknowledged !== undefined && r.acknowledged !== where.acknowledged) return false;
      if (where.heldDuringSetup !== undefined && r.heldDuringSetup !== where.heldDuringSetup) return false;
      if (typeof dk === "string" && r.dedupeKey !== dk) return false;
      if (dk && typeof dk === "object" && "startsWith" in dk && !r.dedupeKey?.startsWith(dk.startsWith)) return false;
      return true;
    });
    return match.sort((x, y) => y.createdAt.getTime() - x.createdAt.getTime())[0] ?? null;
  });
  a.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const dk = (data.dedupeKey as string | undefined) ?? null;
    const dev = (data.deviceId as string | undefined) ?? null;
    const cat = data.category as string;
    if (dk && rows.some((r) => r.deviceId === dev && r.category === cat && r.dedupeKey === dk)) {
      throw Object.assign(new Error("Unique constraint failed"), { code: "P2002" });
    }
    const createdAt = new Date(nowMs);
    const row: Row = {
      id: `a${rows.length + 1}`,
      childId: data.childId as string,
      familyId: data.familyId as string | undefined,
      deviceId: dev,
      category: cat,
      dedupeKey: dk,
      attemptCount: (data.attemptCount as number | undefined) ?? 1,
      metadata: (data.metadata as Record<string, unknown> | undefined) ?? {},
      createdAt,
      lastActivityAt: createdAt,
      acknowledged: false,
      heldDuringSetup: Boolean(data.heldDuringSetup),
      severity: (data.severity as string) ?? "info",
      title: (data.title as string) ?? "Blocked site",
      body: (data.body as string) ?? "Blocked",
    };
    rows.push(row);
    return row;
  });
  a.updateMany.mockImplementation(
    async ({
      where,
      data,
    }: {
      where: {
        id: string;
        attemptCount?: number | { lt: number };
        accessRequestResolution?: { is: null };
        timeRequestResolution?: { is: null };
        acknowledged?: boolean;
      };
      data: Partial<Row>;
    }) => {
      const row = rows.find((r) => {
        if (r.id !== where.id) return false;
        if (typeof where.attemptCount === "number" && r.attemptCount !== where.attemptCount) return false;
        if (where.attemptCount && typeof where.attemptCount === "object" && !(r.attemptCount < where.attemptCount.lt)) {
          return false;
        }
        if (where.acknowledged !== undefined && r.acknowledged !== where.acknowledged) return false;
        if (where.accessRequestResolution?.is === null && r.accessRequestResolution) return false;
        if (where.timeRequestResolution?.is === null && r.timeRequestResolution) return false;
        return true;
      });
      if (!row) return { count: 0 };
      Object.assign(row, data);
      return { count: 1 };
    },
  );
  a.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => rows.find((r) => r.id === where.id) ?? null);
  a.findMany.mockImplementation(async ({ where }: { where?: Record<string, any> } = {}) => {
    const minActivity = where?.lastActivityAt?.gte as Date | undefined;
    const minCreated = where?.createdAt?.gte as Date | undefined;
    return rows
      .filter((r) => !minActivity || r.lastActivityAt.getTime() >= minActivity.getTime())
      .filter((r) => !minCreated || r.createdAt.getTime() >= minCreated.getTime())
      .filter((r) => !(where?.accessRequestResolution?.is === null && r.accessRequestResolution))
      .filter((r) => !(where?.timeRequestResolution?.is === null && r.timeRequestResolution))
      .map((r) => ({
        ...r,
        child: { familyId: "fam-1", displayName: "Maya" },
        accessRequestResolution: r.accessRequestResolution ?? null,
        timeRequestResolution: r.timeRequestResolution ?? null,
      }))
      .sort((x, y) => y.lastActivityAt.getTime() - x.lastActivityAt.getTime());
  });
}

function webAttempt(
  minutes: number,
  domain: string,
  extra: Partial<Parameters<typeof recordBlockedAttempt>[0]> = {},
) {
  nowMs = at(minutes).getTime();
  return recordBlockedAttempt({
    childId: "child-1",
    familyId: "fam-1",
    childName: "Maya",
    deviceId: "dev-1",
    timeZone: "Asia/Dubai",
    category: "web_threat",
    severity: "info",
    title: "Blocked site",
    body: "Blocked",
    metadata: { domain, reason: "blocked_domain" },
    siteNames: true,
    blockedDomains: ["youtube.com"],
    now: at(minutes),
    env,
    ...extra,
  });
}

describe("#2519 one alert card per blocked site and family-local day", () => {
  beforeEach(() => {
    resetPrismaMock();
    rows = [];
    pushes.length = 0;
    kv.clear();
    clock = Date.parse("2026-12-29T06:00:00.000Z"); // 10:00 Asia/Dubai
    nowMs = clock;
    installRedis(() => nowMs);
    installPrisma();
  });

  it("canonicalizes subdomains to the longest matching rule in either rule order and refuses dotless rules", () => {
    // Both rule orders (Codex #8179253222).
    const orderA = ["example.com", "media.example.com"];
    const orderB = ["media.example.com", "example.com"];
    expect(canonicalWebSubject({ domain: "cdn.media.example.com" }, true, orderA)).toBe("media.example.com");
    expect(canonicalWebSubject({ domain: "cdn.media.example.com" }, true, orderB)).toBe("media.example.com");
    expect(canonicalWebSubject({ domain: "www.example.com" }, true, orderA)).toBe("example.com");
    expect(canonicalWebSubject({ domain: "www.example.com" }, true, orderB)).toBe("example.com");

    // Dotless rules refused in both blockedDomains and metadata.reason (Ahmed #8179556339).
    expect(canonicalWebSubject({ domain: "m.youtube.com", reason: "blocked_domain:com" }, true, ["com"])).toBe("m.youtube.com");

    // App-derived blocked domain fallback when active blockedDomains has no match (Codex + Ahmed).
    expect(canonicalWebSubject({ domain: "m.youtube.com", reason: "blocked_domain:youtube.com" }, true, [])).toBe("youtube.com");
    // Unrelated reason cannot spoof another site.
    expect(canonicalWebSubject({ domain: "m.youtube.com", reason: "blocked_domain:other.com" }, true, [])).toBe("m.youtube.com");

    // Category / unmatched domain keeps queried host.
    expect(canonicalWebSubject({ domain: "sub.casino.example", reason: "category:gambling" }, true, ["youtube.com"])).toBe(
      "sub.casino.example",
    );
  });

  it("folds www., m., and bare hits across hours into one day card without adding a 4th site-name field", async () => {
    await webAttempt(0, "www.youtube.com");
    rows[0].acknowledged = true;
    await webAttempt(25, "m.youtube.com");
    await webAttempt(240, "youtube.com");

    expect(rows).toHaveLength(1);
    expect(rows[0].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
    expect(rows[0].attemptCount).toBe(3);
    expect(rows[0].acknowledged).toBe(false);
    expect(rows[0].lastActivityAt).toEqual(at(240));
    expect(rows[0].metadata.domain).toBe("youtube.com");
    // No 4th metadata field holding a site name beyond domain, reason, attempts[].site (Ahmed point 6).
    const keys = Object.keys(rows[0].metadata).filter((k) => !["domain", "reason", "bodyKey", "bodyParams", "latestAt", "blockGroup", "pushDeliveryId", "pushDeliverySeq", "pushDeliveries"].includes(k));
    expect(keys).toEqual([]);
    const attempts = (rows[0].metadata.blockGroup as { attempts: Array<{ site?: string; at: string }> }).attempts;
    expect(attempts.map((e) => e.site)).toEqual(["youtube.com", "youtube.com", "youtube.com"]);
    expect(pushes).toHaveLength(3);
  });

  it("keeps Asia/Dubai 03:59->04:01 local (UTC midnight) on one card and splits 23:59->00:01 local (Codex)", async () => {
    // 2026-12-28T23:59:00Z = 2026-12-29 03:59 Asia/Dubai; +2m = 04:01 Asia/Dubai (same local day).
    clock = Date.parse("2026-12-28T23:59:00.000Z");
    await webAttempt(0, "www.youtube.com");
    await webAttempt(2, "m.youtube.com");
    expect(rows).toHaveLength(1);
    expect(rows[0].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
    expect(rows[0].attemptCount).toBe(2);

    // 2026-12-29T19:59:00Z = 2026-12-29 23:59 Asia/Dubai; +2m = 2026-12-30 00:01 Asia/Dubai (new local day).
    rows = [];
    kv.clear();
    clock = Date.parse("2026-12-29T19:59:00.000Z");
    await webAttempt(0, "www.youtube.com");
    await webAttempt(2, "m.youtube.com");
    expect(rows).toHaveLength(2);
    expect(rows[0].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
    expect(rows[1].dedupeKey).toBe("grp:web:youtube.com:2026-12-30:");
  });

  it("folds simultaneous www./m. hits on the same device into one card cleanly once (Ahmed point 1)", async () => {
    // Force both concurrent calls to see openRow() === null before either inserts, so the fixed day key
    // P2002 unique constraint settles the race and the loser loops to fold cleanly into the winner.
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const realFindFirst = a.findFirst.getMockImplementation()!;
    let initialMisses = 0;
    a.findFirst.mockImplementation(async (args: { where: Record<string, unknown> }) => {
      const dk = args.where.dedupeKey;
      if (initialMisses < 4 && (typeof dk === "string" ? dk === "grp:web:youtube.com:2026-12-29:" : true) && rows.length === 0) {
        initialMisses += 1;
        return null;
      }
      return realFindFirst(args);
    });

    const [r1, r2] = await Promise.all([
      webAttempt(0, "www.youtube.com"),
      webAttempt(0, "m.youtube.com"),
    ]);
    expect([r1.created, r2.created].sort()).toEqual([false, true]);
    expect(rows).toHaveLength(1);
    expect(rows[0].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
    expect(rows[0].attemptCount).toBe(2);
  });

  it("folds simultaneous www./m. hits from two devices of the same child into one day card (Codex 8187210027)", async () => {
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const realFindFirst = a.findFirst.getMockImplementation()!;
    let initialMisses = 0;
    a.findFirst.mockImplementation(async (args: { where: Record<string, unknown> }) => {
      const dk = args.where.dedupeKey;
      if (initialMisses < 4 && (typeof dk === "string" ? dk === "grp:web:youtube.com:2026-12-29:" : true) && rows.length === 0) {
        initialMisses += 1;
        return null;
      }
      return realFindFirst(args);
    });

    const [r1, r2] = await Promise.all([
      webAttempt(0, "www.youtube.com", { deviceId: "dev-phone" }),
      webAttempt(0, "m.youtube.com", { deviceId: "dev-tablet" }),
    ]);
    expect([r1.created, r2.created].sort()).toEqual([false, true]);
    expect(rows).toHaveLength(1);
    expect(rows[0].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
    expect(rows[0].attemptCount).toBe(2);
    expect(prismaMock.$transaction).toHaveBeenCalled();
    expect(prismaMock.$executeRaw).toHaveBeenCalled();
  });

  it("folds hits from two devices of the same child into one day card (Ahmed point 1)", async () => {
    await webAttempt(0, "www.youtube.com", { deviceId: "dev-phone" });
    await webAttempt(45, "m.youtube.com", { deviceId: "dev-tablet" });

    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(2);
    expect(rows[0].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
  });

  it("never touches an unanswered or answered request card (Lead point 2)", async () => {
    const reqId = "11111111-2222-4333-8444-555555555555";
    await webAttempt(0, "youtube.com", {
      title: "Access requested",
      metadata: { domain: "youtube.com", requestType: "access", requestId: reqId },
    });
    // Also plant a legacy grp:-prefixed answered request row to verify the explicit guard.
    rows.push({
      id: "legacy-req",
      childId: "child-1",
      deviceId: "dev-1",
      category: "web_threat",
      dedupeKey: "grp:web:youtube.com:2026-12-29:1700000000000",
      attemptCount: 1,
      metadata: {
        domain: "youtube.com",
        requestType: "access",
        requestId: "22222222-2222-4333-8444-555555555555",
        blockGroup: { kind: "web", day: "2026-12-29", firstAt: at(0).toISOString(), latestAt: at(0).toISOString(), pushedCount: 1, summaryPending: false },
      },
      createdAt: at(1),
      lastActivityAt: at(1),
      acknowledged: true,
      heldDuringSetup: false,
      severity: "info",
      title: "Access requested",
      body: "Request",
      accessRequestResolution: { alertId: "legacy-req" },
    });

    await webAttempt(5, "m.youtube.com");
    await webAttempt(30, "www.youtube.com");

    expect(rows).toHaveLength(3);
    expect(rows[0].metadata).toMatchObject({ requestType: "access", requestId: reqId });
    expect(rows[0].attemptCount).toBe(1);
    expect(rows[1].acknowledged).toBe(true);
    expect(rows[1].attemptCount).toBe(1);
    expect(rows[2].dedupeKey).toBe("grp:web:youtube.com:2026-12-29:");
    expect(rows[2].attemptCount).toBe(2);
    expect(rows[2].metadata).not.toHaveProperty("requestType");
  });

  it("keeps an access request without a usable requestId off the day card so later tries are never lost (Ahmed 8181525170)", async () => {
    await webAttempt(0, "www.youtube.com");
    await webAttempt(1, "youtube.com", {
      title: "Access requested",
      metadata: { domain: "youtube.com", requestType: "access" },
    });
    await webAttempt(2, "youtube.com", {
      title: "Access requested",
      metadata: { domain: "youtube.com", requestType: "access", requestId: "not-a-uuid" },
    });
    for (const m of [3, 4, 5, 6]) {
      await webAttempt(m, "m.youtube.com");
    }

    const plainCard = rows.find((r) => r.dedupeKey === "grp:web:youtube.com:2026-12-29:")!;
    const reqCards = rows.filter((r) => r.dedupeKey?.startsWith("request:child-1:web:youtube.com:access:"));
    expect(plainCard).toBeDefined();
    expect(plainCard.metadata).not.toHaveProperty("requestType");
    expect(plainCard.attemptCount).toBe(5); // initial try + 4 later tries
    expect(reqCards).toHaveLength(1); // second request within window folds into its own request row
    expect(reqCards[0].metadata).toMatchObject({ requestType: "access" });
  });

  it("opens a fallback day card and counts all later tries if the fixed day key is held by an unusable row (Ahmed 8181525170)", async () => {
    // Plant an unusable row occupying the exact fixed day key.
    rows.push({
      id: "poisoned-fixed-key",
      childId: "child-1",
      deviceId: "dev-1",
      category: "web_threat",
      dedupeKey: "grp:web:youtube.com:2026-12-29:",
      attemptCount: 1,
      metadata: {
        domain: "youtube.com",
        requestType: "access",
        blockGroup: { kind: "web", day: "2026-12-29", firstAt: at(0).toISOString(), latestAt: at(0).toISOString(), pushedCount: 1, summaryPending: false },
      },
      createdAt: at(0),
      lastActivityAt: at(0),
      acknowledged: false,
      heldDuringSetup: false,
      severity: "info",
      title: "Access requested",
      body: "Request",
    });

    for (const m of [5, 10, 20, 40]) {
      await webAttempt(m, "m.youtube.com");
    }

    const poisoned = rows.find((r) => r.id === "poisoned-fixed-key")!;
    const fallback = rows.find((r) => r.id !== "poisoned-fixed-key")!;
    expect(rows).toHaveLength(2);
    expect(poisoned.attemptCount).toBe(1);
    expect(poisoned.metadata).toMatchObject({ requestType: "access" });
    expect(fallback.dedupeKey).toMatch(/^grp:web:youtube\.com:2026-12-29:\d+$/);
    expect(fallback.attemptCount).toBe(4);
    expect(fallback.metadata).not.toHaveProperty("requestType");
  });

  it("keeps the exact requested subdomain on web access requests and resolves it on parent allow while grouping ordinary tries under the rule (Codex 8181848396 / Ahmed 8182138295)", async () => {
    const reqId = "11111111-2222-4333-8444-555555555556";
    // Ordinary attempt on m.example.com under rule example.com -> grouped under example.com.
    await webAttempt(0, "m.example.com", {
      blockedDomains: ["example.com"],
      metadata: { domain: "m.example.com", host: "m.example.com", reason: "blocked_domain:example.com" },
    });
    // Access request for m.example.com under rule example.com -> keeps exact m.example.com.
    await webAttempt(1, "m.example.com", {
      blockedDomains: ["example.com"],
      title: "Access requested",
      metadata: {
        domain: "m.example.com",
        host: "m.example.com",
        reason: "blocked_domain:example.com",
        requestType: "access",
        requestId: reqId,
      },
    });
    // With siteNames off, access request keeps hostless privacy (no domain/host added).
    const hiddenReqId = "11111111-2222-4333-8444-555555555557";
    await webAttempt(2, "m.example.com", {
      siteNames: false,
      blockedDomains: ["example.com"],
      title: "Access requested",
      metadata: { reason: "blocked_domain", requestType: "access", requestId: hiddenReqId },
    });

    const plainCard = rows.find((r) => r.dedupeKey === "grp:web:example.com:2026-12-29:")!;
    const reqRow = rows.find((r) => r.dedupeKey === `request:child-1:web:m.example.com:${reqId}:`)!;
    const hiddenReqRow = rows.find((r) => r.dedupeKey === `request:child-1:web::${hiddenReqId}:`)!;
    expect(plainCard).toBeDefined();
    expect(plainCard.metadata.domain).toBe("example.com");
    expect(plainCard.metadata.host).toBe("example.com");
    expect(reqRow).toBeDefined();
    expect(reqRow.metadata.domain).toBe("m.example.com");
    expect(reqRow.metadata.host).toBe("m.example.com");
    expect(hiddenReqRow).toBeDefined();
    expect(hiddenReqRow.metadata).not.toHaveProperty("domain");
    expect(hiddenReqRow.metadata).not.toHaveProperty("host");

    // Parent allows m.example.com specifically -> reconcileAccessRequests must resolve the request row.
    const resolutions: Array<{ alertId: string; action: string }> = [];
    const tx = {
      alert: {
        findMany: vi.fn(async () =>
          rows.filter((r) => r.childId === "child-1" && !r.acknowledged && !r.heldDuringSetup),
        ),
        update: vi.fn(async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
          const row = rows.find((r) => r.id === where.id)!;
          Object.assign(row, data);
          return row;
        }),
      },
      parent: {
        findUnique: vi.fn(async () => ({ displayName: "Parent One" })),
      },
      accessRequestResolution: {
        create: vi.fn(async ({ data }: { data: { alertId: string; action: string } }) => {
          resolutions.push({ alertId: data.alertId, action: data.action });
          const row = rows.find((r) => r.id === data.alertId)!;
          row.accessRequestResolution = { alertId: data.alertId };
          return data;
        }),
      },
    } as unknown as Parameters<typeof reconcileAccessRequests>[0];

    const resolved = await reconcileAccessRequests(tx, {
      childId: "child-1",
      parentId: "parent-1",
      previous: { allowedDomains: [], blockedDomains: ["example.com"], appRules: [] },
      next: { allowedDomains: ["m.example.com"], blockedDomains: ["example.com"], appRules: [] },
    });

    expect(resolved).toHaveLength(1);
    expect(resolved[0].id).toBe(reqRow.id);
    expect(resolutions).toEqual([{ alertId: reqRow.id, action: "allowed" }]);
    expect(reqRow.acknowledged).toBe(true);
    expect(plainCard.acknowledged).toBe(false);
  });

  it("handles mid-day rule edits cleanly without losing or doubling counts (Lead point 3)", async () => {
    await webAttempt(0, "m.youtube.com", { blockedDomains: ["youtube.com"] });
    // Parent adds m.youtube.com beside youtube.com mid-day.
    await webAttempt(60, "m.youtube.com", { blockedDomains: ["youtube.com", "m.youtube.com"] });
    await webAttempt(90, "www.youtube.com", { blockedDomains: ["youtube.com", "m.youtube.com"] });
    // Parent removes youtube.com and a category block hits sub.youtube.com.
    await webAttempt(120, "sub.youtube.com", {
      blockedDomains: ["m.youtube.com"],
      metadata: { domain: "sub.youtube.com", reason: "category:video" },
    });

    expect(rows).toHaveLength(3);
    expect(rows.map((r) => [r.metadata.domain, r.attemptCount])).toEqual([
      ["youtube.com", 2],
      ["m.youtube.com", 1],
      ["sub.youtube.com", 1],
    ]);
  });

  it("sets summaryDueAt to now + window when lastPushAt is older than windowMs (Ahmed point 2)", async () => {
    // 10:00 push on youtube.com (lastPushAt = 10:00).
    await webAttempt(0, "www.youtube.com");
    // Quiet until 13:57 (budget refreshed): spend all 3 immediate pushes on another site inside the window.
    await webAttempt(237, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com"] });
    await webAttempt(238, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com"] });
    await webAttempt(239, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com"] });
    // 14:00: budget is spent; youtube.com receives a silent hit 4 hours after its lastPushAt.
    await webAttempt(240, "m.youtube.com");

    const yt = rows.find((r) => r.metadata.domain === "youtube.com")!;
    expect(yt.attemptCount).toBe(2);
    expect(yt.metadata.blockGroup).toMatchObject({
      summaryPending: true,
      summaryDueAt: at(250).toISOString(), // 14:10, NOT 10:10
    });

    // Sweep right at 14:00 must NOT fire immediately.
    nowMs = at(240).getTime();
    expect((await runBlockedAttemptSummarySweep(at(240), env)).pushed).toHaveLength(0);
    // Sweep at 14:10 fires once.
    nowMs = at(250).getTime();
    const res = await runBlockedAttemptSummarySweep(at(250), env);
    expect(res.pushed).toEqual([expect.objectContaining({ alertId: yt.id, delta: 1 })]);
  });

  it("summarises a 00:05 day card whose 23:58 try is due at 00:08 next day (Ahmed point 3)", async () => {
    // 2026-12-28T20:05:00Z = 2026-12-29 00:05 Asia/Dubai.
    clock = Date.parse("2026-12-28T20:05:00.000Z");
    await webAttempt(0, "www.youtube.com");
    // 23:55, 23:56, 23:57 spend all 3 budget slots; 23:58 silent try on youtube.com (due at 00:08 next day, 24h03m after createdAt!).
    await webAttempt(23 * 60 + 50, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com"] });
    await webAttempt(23 * 60 + 51, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com"] });
    await webAttempt(23 * 60 + 52, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com"] });
    await webAttempt(23 * 60 + 53, "m.youtube.com");

    const yt = rows.find((r) => r.metadata.domain === "youtube.com")!;
    expect(yt.lastActivityAt).toEqual(at(23 * 60 + 53));

    const sweepAt = at(24 * 60 + 3); // 00:08 next day — >24h after createdAt!
    nowMs = sweepAt.getTime();
    const res = await runBlockedAttemptSummarySweep(sweepAt, env);
    expect(res.pushed).toEqual([expect.objectContaining({ alertId: yt.id, delta: 1 })]);
  });

  it("picks the summary carrier by latest try (latestAt / lastActivityAt), not createdAt (Ahmed point 4)", async () => {
    // 10:00: youtube.com created first.
    await webAttempt(0, "www.youtube.com", { blockedDomains: ["youtube.com", "reddit.com", "x.com"] });
    // 11:00: x.com (x2) + reddit.com spend all 3 budget slots; 11:01 reddit.com gets a silent try (latestAt = 11:01).
    await webAttempt(60, "x.com", { blockedDomains: ["youtube.com", "reddit.com", "x.com"] });
    await webAttempt(60, "x.com", { blockedDomains: ["youtube.com", "reddit.com", "x.com"] });
    await webAttempt(60, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com", "x.com"] });
    await webAttempt(61, "reddit.com", { blockedDomains: ["youtube.com", "reddit.com", "x.com"] });
    // 11:02: older card youtube.com gets a fresher silent try (latestAt = 11:02 > reddit's 11:01).
    await webAttempt(62, "m.youtube.com", { blockedDomains: ["youtube.com", "reddit.com", "x.com"] });

    const yt = rows.find((r) => r.metadata.domain === "youtube.com")!;
    const reddit = rows.find((r) => r.metadata.domain === "reddit.com")!;

    nowMs = at(72).getTime();
    const res = await runBlockedAttemptSummarySweep(at(72), env);
    expect(res.pushed).toHaveLength(1);
    expect(res.pushed[0].alertId).toBe(yt.id);
    expect(res.pushed[0].groupedAlertIds).toEqual([reddit.id]);
  });

  it("keeps one hostless card per family-local day when site names are OFF (Ahmed point 5)", async () => {
    await webAttempt(0, "www.youtube.com", { siteNames: false, metadata: { reason: "blocked_domain" } });
    await webAttempt(180, "reddit.com", { siteNames: false, metadata: { reason: "blocked_domain" } });

    expect(rows).toHaveLength(1);
    expect(rows[0].dedupeKey).toBe("grp:web::2026-12-29:");
    expect(rows[0].attemptCount).toBe(2);
    expect(JSON.stringify(rows[0])).not.toContain("youtube");
    expect(JSON.stringify(rows[0])).not.toContain("reddit");
    expect(pushes.every((p) => !p.payload.includes("youtube") && !p.payload.includes("reddit"))).toBe(true);
  });

  it("route POST /v1/alerts/internal reads RuleSet.blockedDomains and collapses subdomains", async () => {
    process.env.SITE_NAMES_ENABLED = "true";
    process.env.INTERNAL_HMAC_SECRET = SECRET;
    try {
      const app = await buildApp(alertsRoutes, "/v1/alerts");
      prismaMock.child.findUnique.mockResolvedValue({
        id: "child-1",
        familyId: "fam-1",
        displayName: "Maya",
        family: { region: "AE", timezone: "Asia/Dubai", timezoneSource: "device" },
      });
      prismaMock.ruleSet.findUnique.mockResolvedValue({ blockedDomains: ["youtube.com"] });

      const post = (domain: string, attemptCount: number) => {
        const raw = JSON.stringify({
          childId: "child-1",
          deviceId: "dev-1",
          severity: "info",
          category: "web_threat",
          title: "Blocked site",
          body: "Blocked",
          metadata: { domain, reason: "blocked_domain" },
          dedupeKey: `web:${domain}:2026-12-29`,
          attemptCount,
        });
        return app.inject({
          method: "POST",
          url: "/v1/alerts/internal",
          headers: { "content-type": "application/json", ...signV2(SECRET, raw, { caller: "ai-engine" }) },
          payload: raw,
        });
      };

      const r1 = await post("www.youtube.com", 1);
      const r2 = await post("m.youtube.com", 1);
      expect(r1.statusCode).toBe(201);
      expect(r2.statusCode).toBe(200);
      expect(rows).toHaveLength(1);
      expect(rows[0].attemptCount).toBe(2);
      expect(rows[0].metadata.domain).toBe("youtube.com");
      await app.close();
    } finally {
      delete process.env.SITE_NAMES_ENABLED;
      delete process.env.INTERNAL_HMAC_SECRET;
    }
  });
});
