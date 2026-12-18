import { beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

type PushedCapture = { id: string; seq: unknown; acknowledged: boolean };
type PublishedCapture = {
  familyId: string;
  type: string;
  payload: Record<string, unknown>;
};

const pushes: PushedCapture[] = [];
const events: PublishedCapture[] = [];

vi.mock("../src/lib/push/notify.js", () => ({
  notifyParentsOfAlert: vi.fn(
    async (_familyId: string, alert: { id: string; acknowledged?: boolean; metadata: Record<string, unknown> }) => {
      pushes.push({
        id: alert.id,
        seq: alert.metadata?.pushDeliverySeq,
        acknowledged: Boolean(alert.acknowledged),
      });
    },
  ),
}));

vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: vi.fn(
    async (familyId: string, event: { type: string; payload?: unknown }) => {
      events.push({
        familyId,
        type: event.type,
        payload:
          event.payload && typeof event.payload === "object"
            ? { ...(event.payload as Record<string, unknown>) }
            : {},
      });
    },
  ),
}));

const { blockedBudgetName, recordBlockedAttempt } = await import("../src/lib/blockedAttemptWindow.js");
const { runBlockedAttemptSummarySweep } = await import("../src/jobs/blockedAttemptSummary.js");
const { socialPushBudgetKey } = await import("../src/lib/socialAlertWindow.js");
const { getRedis } = await import("../src/redis.js");

type Row = {
  id: string;
  childId: string;
  deviceId: string | null;
  category: string;
  dedupeKey: string | null;
  attemptCount: number;
  metadata: Record<string, unknown>;
  createdAt: Date;
  acknowledged: boolean;
  heldDuringSetup: boolean;
  severity: string;
  title: string;
  body: string;
  child?: { familyId: string; displayName: string };
  accessRequestResolution?: { alertId: string } | null;
  timeRequestResolution?: { alertId: string } | null;
};

let clock = Date.parse("2026-11-26T18:00:00.000Z");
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
    const dk = where.dedupeKey as string | { startsWith: string };
    const match = rows.filter(
      (r) =>
        r.childId === (where.childId ?? r.childId) &&
        r.category === where.category &&
        (where.acknowledged === undefined || r.acknowledged === where.acknowledged) &&
        (typeof dk === "string" ? r.dedupeKey === dk : r.dedupeKey?.startsWith(dk.startsWith)),
    );
    return match.sort((x, y) => y.createdAt.getTime() - x.createdAt.getTime())[0] ?? null;
  });
  a.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const row = { id: `a${rows.length + 1}`, acknowledged: false, createdAt: new Date(nowMs), ...data } as Row;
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
        attemptCount: number;
        accessRequestResolution?: { is: null };
        timeRequestResolution?: { is: null };
        acknowledged?: boolean;
      };
      data: Partial<Row>;
    }) => {
      const row = rows.find(
        (r) =>
          r.id === where.id &&
          r.attemptCount === where.attemptCount &&
          (where.acknowledged === undefined || r.acknowledged === where.acknowledged) &&
          !(where.accessRequestResolution?.is === null && r.accessRequestResolution) &&
          !(where.timeRequestResolution?.is === null && r.timeRequestResolution),
      );
      if (!row) return { count: 0 };
      Object.assign(row, data);
      return { count: 1 };
    },
  );
  a.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
    const row = rows.find((r) => r.id === where.id);
    return row ? { ...row, metadata: { ...row.metadata } } : null;
  });
  a.findMany.mockImplementation(async ({ where }: { where?: Record<string, unknown> } = {}) =>
    rows
      .filter((r) => !(where && "accessRequestResolution" in where && r.accessRequestResolution))
      .filter((r) => !(where && "timeRequestResolution" in where && r.timeRequestResolution))
      .map((r) => ({
        ...r,
        metadata: { ...r.metadata },
        child: { familyId: "fam-1", displayName: "Kid" },
        accessRequestResolution: r.accessRequestResolution ?? null,
        timeRequestResolution: r.timeRequestResolution ?? null,
      }))
      .sort((x, y) => y.createdAt.getTime() - x.createdAt.getTime()),
  );
}

function attempt(
  category: "web_threat" | "app_blocked",
  minutes: number,
  extra: Partial<Parameters<typeof recordBlockedAttempt>[0]> = {},
) {
  nowMs = at(minutes).getTime();
  return recordBlockedAttempt({
    childId: "child-1",
    familyId: "fam-1",
    childName: "Kid",
    deviceId: "dev-1",
    timeZone: "Asia/Qatar",
    category,
    severity: "info",
    title: "Blocked",
    body: "Blocked",
    metadata:
      category === "app_blocked"
        ? { packageId: "com.zhiliaoapp.musically", appName: "TikTok" }
        : { reason: "blocked_domain" },
    siteNames: false,
    now: at(minutes),
    env,
    ...extra,
  });
}

async function seedPrimaryAndCompanion(): Promise<{ primary: Row; companion: Row }> {
  // 3 TikTok attempts spend the #1139 push budget (summaryDueAt=at(12)). A Roblox attempt at m=3 queues
  // a newer due row (createdAt=at(3), summaryDueAt=at(13)) as the primary; TikTok's 4th attempt at m=8
  // keeps companion within the 10-minute window past at(14) while retaining older createdAt=at(0).
  for (const m of [0, 1, 2]) await attempt("app_blocked", m);
  await attempt("app_blocked", 3, {
    metadata: { packageId: "com.roblox.client", appName: "Roblox" },
  });
  await attempt("app_blocked", 8);
  expect(rows).toHaveLength(2);
  expect(pushes).toHaveLength(3);
  events.length = 0;
  return { companion: rows[0], primary: rows[1] };
}

function seedDueAccessRequest(): Promise<Row> {
  return (async () => {
    for (const m of [0, 1, 2]) await attempt("app_blocked", m);
    await attempt("app_blocked", 3, {
      title: "Access requested",
      metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access" },
    });
    expect(rows).toHaveLength(1);
    events.length = 0;
    return rows[0];
  })();
}

describe("#1973 blockedAttemptSummary must preserve explicit acknowledgement without inventing unread state", () => {
  beforeEach(() => {
    resetPrismaMock();
    rows = [];
    pushes.length = 0;
    events.length = 0;
    kv.clear();
    clock = Date.parse("2026-11-26T18:00:00.000Z");
    nowMs = clock;
    installRedis(() => nowMs);
    installPrisma();
  });

  it("ordinary primary and grouped companion acknowledged before sweep read stay acknowledged", async () => {
    const { primary, companion } = await seedPrimaryAndCompanion();
    primary.acknowledged = true;
    companion.acknowledged = true;

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    // Preserves #1139 grouped delivery policy (1 grouped summary push for primary, companion grouped)
    // while keeping both DB rows acknowledged and never emitting acknowledged=false on realtime events.
    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: primary.id,
        delta: 2,
        groupedAlertIds: [companion.id],
      }),
    ]);
    expect(pushes).toHaveLength(4);
    expect(pushes[3].id).toBe(primary.id);
    expect(pushes[3].seq).toBe(1);
    expect(primary.attemptCount).toBe(1);
    expect(companion.attemptCount).toBe(4);
    expect(companion.metadata.summaryGroupedInto).toBe(primary.id);

    expect(primary.acknowledged).toBe(true);
    expect(companion.acknowledged).toBe(true);
    expect(events.filter((e) => e.payload.acknowledged === false)).toEqual([]);
    expect(pushes[3].acknowledged).toBe(true);
  });

  it.each(["primary", "companion", "both"] as const)(
    "ordinary %s acknowledged between read and update stays acknowledged",
    async (target) => {
      const { primary, companion } = await seedPrimaryAndCompanion();
      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      const read = a.findMany.getMockImplementation()!;
      a.findMany.mockImplementationOnce(async (args: unknown) => {
        const snapshot = await read(args);
        if (target === "primary" || target === "both") primary.acknowledged = true;
        if (target === "companion" || target === "both") companion.acknowledged = true;
        return snapshot;
      });

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);

      expect(run.pushed).toHaveLength(1);
      expect(pushes).toHaveLength(4);
      expect(primary.attemptCount).toBe(1);
      expect(companion.attemptCount).toBe(4);

      if (target === "primary" || target === "both") {
        expect(primary.acknowledged).toBe(true);
        expect(events.filter((e) => e.payload.id === primary.id && e.payload.acknowledged === false)).toEqual([]);
      } else {
        expect(primary.acknowledged).toBe(false);
      }

      if (target === "companion" || target === "both") {
        expect(companion.acknowledged).toBe(true);
        expect(events.filter((e) => e.payload.id === companion.id && e.payload.acknowledged === false)).toEqual([]);
      } else {
        expect(companion.acknowledged).toBe(false);
      }
    },
  );

  it("missing reread never emits an unread event for an acknowledged primary or companion", async () => {
    const { primary, companion } = await seedPrimaryAndCompanion();
    primary.acknowledged = true;
    companion.acknowledged = true;

    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    a.findUnique.mockResolvedValue(null);

    nowMs = at(14).getTime();
    await runBlockedAttemptSummarySweep(at(14), env);

    // Check event emission first so the missing-reread fallback bug surfaces even if DB ack write is removed.
    expect(events.filter((e) => e.payload.acknowledged === false)).toEqual([]);
    expect(pushes.slice(3).filter((p) => p.acknowledged === false)).toEqual([]);
    expect(primary.acknowledged).toBe(true);
    expect(companion.acknowledged).toBe(true);
  });

  it("missing reread never invents an unread event when the row is deleted/unavailable after update", async () => {
    const { primary } = await seedPrimaryAndCompanion();
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const update = a.updateMany.getMockImplementation()!;
    a.updateMany.mockImplementation(async (args: unknown) => {
      const res = await update(args);
      rows = rows.filter((r) => r.id !== primary.id);
      return res;
    });

    nowMs = at(14).getTime();
    await runBlockedAttemptSummarySweep(at(14), env);

    expect(
      events.filter((e) => e.payload.id === primary.id && e.payload.acknowledged === false),
    ).toEqual([]);
  });

  it("control: acknowledgement after updateMany survives via successful reread", async () => {
    const { primary, companion } = await seedPrimaryAndCompanion();
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const update = a.updateMany.getMockImplementation()!;
    a.updateMany.mockImplementationOnce(async (args: unknown) => {
      const res = await update(args);
      primary.acknowledged = true;
      return res;
    });

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(run.pushed).toHaveLength(1);
    expect(primary.acknowledged).toBe(true);
    expect(companion.acknowledged).toBe(false);
    expect(events.find((e) => e.payload.id === primary.id)?.payload.acknowledged).toBe(true);
    expect(pushes[3].acknowledged).toBe(true);
  });

  it("control: unacknowledged primary + companion preserve #1139 single grouped push and exact attemptCount", async () => {
    const { primary, companion } = await seedPrimaryAndCompanion();

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: primary.id,
        delta: 2,
        groupedAlertIds: [companion.id],
      }),
    ]);
    expect(pushes).toHaveLength(4);
    expect(pushes[3]).toEqual({ id: primary.id, seq: 1, acknowledged: false });
    expect(primary.attemptCount).toBe(1);
    expect(companion.attemptCount).toBe(4);
    expect(companion.metadata.summaryGroupedInto).toBe(primary.id);
    expect(events.map((e) => ({ id: e.payload.id, acknowledged: e.payload.acknowledged }))).toEqual([
      { id: primary.id, acknowledged: false },
      { id: companion.id, acknowledged: false },
    ]);

    // Real subsequent attempt still adds exact +1 (not double-counted by summary).
    await attempt("app_blocked", 15);
    expect(companion.attemptCount).toBe(5);
  });

  it("control: answered access request guard preserves acknowledgement before read and between read and write", async () => {
    for (const timing of ["before read", "between read and write"] as const) {
      rows = [];
      pushes.length = 0;
      events.length = 0;
      kv.clear();
      installPrisma();

      const reqRow = await seedDueAccessRequest();
      if (timing === "before read") {
        reqRow.acknowledged = true;
      } else {
        const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
        const read = a.findMany.getMockImplementation()!;
        a.findMany.mockImplementationOnce(async (args: unknown) => {
          const snapshot = await read(args);
          reqRow.acknowledged = true;
          return snapshot;
        });
      }

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);

      expect(run.pushed).toHaveLength(0);
      expect(pushes).toHaveLength(3);
      expect(reqRow.acknowledged).toBe(true);
      expect(reqRow.metadata.blockGroup).toMatchObject({ summaryPending: true });
      expect(events).toEqual([]);
    }
  });

  it("control: concurrent attempt increase aborts stale summary updates across primary, companion, missing reread, and access request", async () => {
    // 1. Primary + companion + missing reread
    {
      const { primary, companion } = await seedPrimaryAndCompanion();
      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      const read = a.findMany.getMockImplementation()!;
      a.findMany.mockImplementationOnce(async (args: unknown) => {
        const snapshot = await read(args);
        primary.attemptCount += 1;
        companion.attemptCount += 1;
        return snapshot;
      });
      a.findUnique.mockResolvedValue(null);

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);
      expect(run.pushed).toHaveLength(0);
      expect(pushes).toHaveLength(3);
      expect(events).toEqual([]);
      expect(primary.metadata.blockGroup).toMatchObject({ summaryPending: true });
      expect(companion.metadata.blockGroup).toMatchObject({ summaryPending: true });
    }

    // 2. Access request
    {
      rows = [];
      pushes.length = 0;
      events.length = 0;
      kv.clear();
      installPrisma();

      const reqRow = await seedDueAccessRequest();
      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      const read = a.findMany.getMockImplementation()!;
      a.findMany.mockImplementationOnce(async (args: unknown) => {
        const snapshot = await read(args);
        reqRow.attemptCount += 1;
        return snapshot;
      });

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);
      expect(run.pushed).toHaveLength(0);
      expect(pushes).toHaveLength(3);
      expect(events).toEqual([]);
      expect(reqRow.metadata.blockGroup).toMatchObject({ summaryPending: true });
    }
  });

  it.each([
    [true, true, true],
    [true, true, false],
    [true, false, true],
    [true, false, false],
    [false, true, true],
    [false, true, false],
    [false, false, true],
    [false, false, false],
  ] as const)(
    "3-row missing reread (%s, %s, %s): next eligible row carries single push, confirmed rows set delta, all-absent skips push and budget hold",
    async (p1, p2, p3) => {
      // Seed 3 ordinary app_blocked rows in child-1:app each with delta=2:
      // TikTok (m=0,1,2 spend 3/3 budget; m=3,4 => delta 2), Roblox (m=5,6 => delta 2), YouTube (m=7,8 => delta 2).
      for (const m of [0, 1, 2, 3, 4]) await attempt("app_blocked", m);
      for (const m of [5, 6]) {
        await attempt("app_blocked", m, {
          metadata: { packageId: "com.roblox.client", appName: "Roblox" },
        });
      }
      for (const m of [7, 8]) {
        await attempt("app_blocked", m, {
          metadata: { packageId: "com.google.android.youtube", appName: "YouTube" },
        });
      }
      expect(rows).toHaveLength(3);
      expect(pushes).toHaveLength(3);
      events.length = 0;

      // Order in sweep (createdAt desc): [YouTube, Roblox, TikTok].
      const ordered = [rows[2], rows[1], rows[0]];
      const present = new Map<string, boolean>([
        [ordered[0].id, p1],
        [ordered[1].id, p2],
        [ordered[2].id, p3],
      ]);

      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      a.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
        if (!present.get(where.id)) return null;
        const row = rows.find((r) => r.id === where.id);
        return row ? { ...row, metadata: { ...row.metadata } } : null;
      });

      // Advance past m=8 budget TTL (at(18)) and all summaryDueAt (latest at(17)) so budget slots are expired before sweep.
      nowMs = at(19).getTime();
      const redis = getRedis();
      const budgetSlotKey = `${socialPushBudgetKey("child-1", blockedBudgetName("app"))}:1`;
      expect(await redis.get(budgetSlotKey)).toBeNull();

      const run = await runBlockedAttemptSummarySweep(at(19), env);
      const live = ordered.filter((r) => present.get(r.id));

      expect(events.map((e) => e.payload.id)).toEqual(live.map((r) => r.id));

      if (live.length === 0) {
        expect(run.pushed).toEqual([]);
        expect(pushes.slice(3)).toEqual([]);
        expect(await redis.get(budgetSlotKey)).toBeNull();
      } else {
        const expectedPrimary = live[0];
        const expectedCompanions = live.slice(1).map((r) => r.id);
        expect(run.pushed).toEqual([
          {
            alertId: expectedPrimary.id,
            childId: "child-1",
            kind: "app",
            delta: 2 * live.length,
            ...(expectedCompanions.length > 0 ? { groupedAlertIds: expectedCompanions } : {}),
          },
        ]);
        expect(pushes.slice(3).map((p) => p.id)).toEqual([expectedPrimary.id]);
        expect(await redis.get(budgetSlotKey)).toBe("1");
      }
    },
  );
});
