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
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");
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
  // 3 TikTok attempts spend the #1139 push budget (summaryDueAt=at(12)). TikTok's 4th attempt at m=3
  // queues a due companion (createdAt=at(0), latestAt=at(3), summaryDueAt=at(12), attemptCount=4, seq=3).
  // A Roblox attempt at m=4 queues a newer due row (createdAt=at(4), latestAt=at(4), summaryDueAt=at(14))
  // so primary is newest under both createdAt and latestAt ordering (#2519).
  for (const m of [0, 1, 2, 3]) await attempt("app_blocked", m);
  await attempt("app_blocked", 4, {
    metadata: { packageId: "com.roblox.client", appName: "Roblox" },
  });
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

    // Real subsequent attempt inside an open window still adds exact +1 (not double-counted by summary).
    rows = [];
    pushes.length = 0;
    events.length = 0;
    kv.clear();
    installPrisma();
    for (const m of [0, 1, 2, 8]) await attempt("app_blocked", m);
    nowMs = at(14).getTime();
    await runBlockedAttemptSummarySweep(at(14), env);
    expect(rows[0].attemptCount).toBe(4);
    await attempt("app_blocked", 15);
    expect(rows[0].attemptCount).toBe(5);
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

  async function seedTwoSilentDueRows(): Promise<{ newest: Row; older: Row }> {
    // Spend the 3-push budget on TikTok (pushedCount=3, summaryPending=false so TikTok is NOT due).
    for (const m of [0, 1, 2]) await attempt("app_blocked", m);
    // Two newer ordinary app_blocked rows are both initially silent (pushDeliverySeq=0) and due at at(14).
    await attempt("app_blocked", 3, {
      metadata: { packageId: "com.roblox.client", appName: "Roblox" },
    });
    await attempt("app_blocked", 4, {
      metadata: { packageId: "com.google.android.youtube", appName: "YouTube" },
    });
    expect(rows).toHaveLength(3);
    expect(pushes).toHaveLength(3);
    events.length = 0;
    const older = rows[1];
    const newest = rows[2];
    expect(older.metadata.pushDeliverySeq).toBe(0);
    expect(newest.metadata.pushDeliverySeq).toBe(0);
    return { newest, older };
  }

  it("mixed group (both initially pushDeliverySeq 0): newest acknowledged before read -> older unread row carries push with seq 1", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    newest.acknowledged = true;

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    // Fails on 23d257bc78: acknowledged newest takes pushDeliverySeq=1 while older unread gets grouped with seq=0.
    expect(older.metadata.pushDeliverySeq).toBe(1);
    expect(newest.metadata.pushDeliverySeq).toBe(0);
    expect(newest.metadata.summaryGroupedInto).toBe(older.id);
    expect(newest.acknowledged).toBe(true);
    expect(older.acknowledged).toBe(false);
    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: older.id,
        delta: 2,
        groupedAlertIds: [newest.id],
      }),
    ]);
    expect(pushes.slice(3)).toEqual([{ id: older.id, seq: 1, acknowledged: false }]);
  });

  it("mixed group (older unread already shown seq 3): newest acknowledged before read -> older unread carries push and advances seq 3 -> 4", async () => {
    const { primary: newest, companion: older } = await seedPrimaryAndCompanion();
    expect(older.metadata.pushDeliverySeq).toBe(3);
    expect(newest.metadata.pushDeliverySeq).toBe(0);
    newest.acknowledged = true;

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    // Fails on 23d257bc78: older unread already had seq=3 and gets grouped at seq=3 instead of seq=4.
    expect(older.metadata.pushDeliverySeq).toBe(4);
    expect(newest.metadata.pushDeliverySeq).toBe(0);
    expect(newest.metadata.summaryGroupedInto).toBe(older.id);
    expect(newest.acknowledged).toBe(true);
    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: older.id,
        delta: 2,
        groupedAlertIds: [newest.id],
      }),
    ]);
    expect(pushes.slice(3)).toEqual([{ id: older.id, seq: 4, acknowledged: false }]);
  });

  it.each(["both initially silent (seq 0)", "older unread previously shown (seq 3)"] as const)(
    "mixed group race (%s): newest acknowledged between read and update -> surviving older unread carries fresh delivery seq",
    async (mode) => {
      const pair =
        mode === "both initially silent (seq 0)"
          ? await seedTwoSilentDueRows()
          : await (async () => {
              const seeded = await seedPrimaryAndCompanion();
              return { newest: seeded.primary, older: seeded.companion };
            })();
      const { newest, older } = pair;
      const expectedSeq = mode === "both initially silent (seq 0)" ? 1 : 4;

      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      const read = a.findMany.getMockImplementation()!;
      a.findMany.mockImplementationOnce(async (args: unknown) => {
        const snapshot = await read(args);
        newest.acknowledged = true;
        return snapshot;
      });

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);

      // Sorting before read cannot catch an interleaved ack; fails on 23d257bc78.
      expect(older.metadata.pushDeliverySeq).toBe(expectedSeq);
      expect(newest.metadata.pushDeliverySeq).toBe(0);
      expect(newest.metadata.summaryGroupedInto).toBe(older.id);
      expect(newest.acknowledged).toBe(true);
      expect(older.acknowledged).toBe(false);
      expect(run.pushed).toEqual([
        expect.objectContaining({
          alertId: older.id,
          delta: 2,
          groupedAlertIds: [newest.id],
        }),
      ]);
      expect(pushes.slice(3)).toEqual([{ id: older.id, seq: expectedSeq, acknowledged: false }]);
    },
  );

  it("mixed group control: older only acknowledged -> newest unread carries delivery seq 1, older stays acknowledged", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    older.acknowledged = true;

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(newest.metadata.pushDeliverySeq).toBe(1);
    expect(older.metadata.pushDeliverySeq).toBe(0);
    expect(older.metadata.summaryGroupedInto).toBe(newest.id);
    expect(older.acknowledged).toBe(true);
    expect(newest.acknowledged).toBe(false);
    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: newest.id,
        delta: 2,
        groupedAlertIds: [older.id],
      }),
    ]);
    expect(pushes.slice(3)).toEqual([{ id: newest.id, seq: 1, acknowledged: false }]);
  });

  it("mixed group control: all acknowledged -> newest remains fallback carrier under #1139 policy with both acknowledged", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    newest.acknowledged = true;
    older.acknowledged = true;

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(newest.metadata.pushDeliverySeq).toBe(1);
    expect(older.metadata.summaryGroupedInto).toBe(newest.id);
    expect(newest.acknowledged).toBe(true);
    expect(older.acknowledged).toBe(true);
    expect(events.filter((e) => e.payload.acknowledged === false)).toEqual([]);
    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: newest.id,
        delta: 2,
        groupedAlertIds: [older.id],
      }),
    ]);
    expect(pushes.slice(3)).toEqual([{ id: newest.id, seq: 1, acknowledged: true }]);
  });

  it("pass 2 fallback continues past a resolved/changed candidate to a later eligible acknowledged row", async () => {
    // 1. Concurrent attemptCount change on newest (initially acknowledged) -> older acknowledged carries fallback.
    {
      const { newest, older } = await seedTwoSilentDueRows();
      newest.acknowledged = true;
      older.acknowledged = true;

      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      const read = a.findMany.getMockImplementation()!;
      a.findMany.mockImplementationOnce(async (args: unknown) => {
        const snapshot = await read(args);
        newest.attemptCount += 1;
        return snapshot;
      });

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);

      expect(run.pushed).toEqual([expect.objectContaining({ alertId: older.id, delta: 1 })]);
      expect(pushes.slice(3)).toEqual([{ id: older.id, seq: 1, acknowledged: true }]);
      expect(older.metadata.pushDeliverySeq).toBe(1);
      expect(newest.metadata.blockGroup).toMatchObject({ summaryPending: true });
    }

    // 2. Access request answered between read and write ahead of an eligible acknowledged row -> later row carries fallback.
    {
      rows = [];
      pushes.length = 0;
      events.length = 0;
      kv.clear();
      installPrisma();

      for (const m of [0, 1, 2]) await attempt("app_blocked", m);
      await attempt("app_blocked", 3, {
        metadata: { packageId: "com.roblox.client", appName: "Roblox" },
      });
      await attempt("app_blocked", 4, {
        title: "Access requested",
        metadata: { packageId: "com.google.android.youtube", appName: "YouTube", requestType: "access" },
      });
      const olderOrdinary = rows[1];
      const newerRequest = rows[2];
      olderOrdinary.acknowledged = true;
      events.length = 0;

      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      const read = a.findMany.getMockImplementation()!;
      a.findMany.mockImplementationOnce(async (args: unknown) => {
        const snapshot = await read(args);
        newerRequest.accessRequestResolution = { alertId: newerRequest.id };
        newerRequest.acknowledged = true;
        return snapshot;
      });

      nowMs = at(14).getTime();
      const run = await runBlockedAttemptSummarySweep(at(14), env);

      expect(run.pushed).toEqual([expect.objectContaining({ alertId: olderOrdinary.id, delta: 1 })]);
      expect(pushes.slice(3)).toEqual([{ id: olderOrdinary.id, seq: 1, acknowledged: true }]);
      expect(newerRequest.acknowledged).toBe(true);
      expect(newerRequest.metadata.blockGroup).toMatchObject({ summaryPending: true });
    }
  });

  it("vanished unread middle candidate between acknowledged newest and live older unread picks the live older unread carrier", async () => {
    for (const m of [0, 1, 2]) await attempt("app_blocked", m);
    await attempt("app_blocked", 3, {
      metadata: { packageId: "com.roblox.client", appName: "Roblox" },
    });
    await attempt("app_blocked", 4, {
      metadata: { packageId: "com.google.android.youtube", appName: "YouTube" },
    });
    await attempt("app_blocked", 5, {
      metadata: { packageId: "com.discord", appName: "Discord" },
    });
    const oldestLiveUnread = rows[1];
    const vanishedMiddleUnread = rows[2];
    const newestAcked = rows[3];
    newestAcked.acknowledged = true;
    events.length = 0;

    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    a.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
      if (where.id === vanishedMiddleUnread.id) return null;
      const row = rows.find((r) => r.id === where.id);
      return row ? { ...row, metadata: { ...row.metadata } } : null;
    });

    nowMs = at(16).getTime();
    const run = await runBlockedAttemptSummarySweep(at(16), env);

    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: oldestLiveUnread.id,
        delta: 2,
        groupedAlertIds: [newestAcked.id],
      }),
    ]);
    expect(pushes.slice(3)).toEqual([{ id: oldestLiveUnread.id, seq: 1, acknowledged: false }]);
    expect(oldestLiveUnread.metadata.pushDeliverySeq).toBe(1);
    expect(newestAcked.metadata.summaryGroupedInto).toBe(oldestLiveUnread.id);
    expect(newestAcked.acknowledged).toBe(true);
    expect(events.map((e) => e.payload.id)).toEqual([oldestLiveUnread.id, newestAcked.id]);
  });

  it("timing control: carrier acknowledged after updateMany succeeds and before reread emits single push without a second delivery", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const update = a.updateMany.getMockImplementation()!;
    const callsById = new Map<string, number>();
    a.updateMany.mockImplementation(async (args: { where: { id: string } }) => {
      callsById.set(args.where.id, (callsById.get(args.where.id) ?? 0) + 1);
      const res = await update(args);
      if (args.where.id === newest.id && res.count === 1) {
        newest.acknowledged = true;
      }
      return res;
    });

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: newest.id,
        delta: 2,
        groupedAlertIds: [older.id],
      }),
    ]);
    // Single push recorded; no second delivery is manufactured on older even though newest became read post-write.
    expect(pushes.slice(3)).toEqual([{ id: newest.id, seq: 1, acknowledged: true }]);
    expect(newest.metadata.pushDeliverySeq).toBe(1);
    expect(older.metadata.pushDeliverySeq).toBe(0);
    expect(older.metadata.summaryGroupedInto).toBe(newest.id);
    expect(events.find((e) => e.payload.id === newest.id)?.payload.acknowledged).toBe(true);
    expect(Math.max(...callsById.values())).toBeLessThanOrEqual(2);
  });

  it.each(["updateMany throws", "publishFamilyEvent throws"] as const)(
    "lazy claim: %s on group 1 leaves untouched groups 2 & 3 unclaimed so they dispatch on the next 30s tick",
    async (failureMode) => {
      // Seed 3 independent groups ordered createdAt desc: child-1 (newest), child-2, child-3 (oldest).
      for (const m of [0, 1, 2, 3]) await attempt("app_blocked", m, { childId: "child-3" });
      for (const m of [4, 5, 6, 7]) await attempt("app_blocked", m, { childId: "child-2" });
      for (const m of [8, 9, 10, 11]) await attempt("app_blocked", m, { childId: "child-1" });
      expect(rows).toHaveLength(3);
      const [g3, g2, g1] = rows;
      const pushesBeforeSweep = pushes.length;
      events.length = 0;

      const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
      if (failureMode === "updateMany throws") {
        a.updateMany.mockRejectedValueOnce(new Error("transient db failure"));
      } else {
        vi.mocked(publishFamilyEvent).mockRejectedValueOnce(new Error("transient realtime failure"));
      }

      // Sweep 1 at at(22) fails on group 1 (child-1) inside the 600s window.
      nowMs = at(22).getTime();
      await expect(runBlockedAttemptSummarySweep(at(22), env)).rejects.toThrow(/transient/);

      // Next 30-second tick with the EXACT same Redis kv state and restored dependencies:
      // untouched groups 2 & 3 must still be unclaimed and dispatch immediately.
      nowMs = at(22).getTime() + 30_000;
      const tick2 = await runBlockedAttemptSummarySweep(new Date(nowMs), env);

      expect(tick2.pushed.map((p) => p.alertId)).toEqual([g2.id, g3.id]);
      expect(pushes.slice(pushesBeforeSweep).map((p) => p.id)).toEqual([g2.id, g3.id]);
      expect(g1.metadata.blockGroup).toMatchObject({
        summaryPending: failureMode === "updateMany throws",
      });
      expect(g2.metadata.blockGroup).toMatchObject({ summaryPending: false });
      expect(g3.metadata.blockGroup).toMatchObject({ summaryPending: false });
    },
  );

  it("denied claim on newest unread row leaves it untouched and lets older unread row carry the single push", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    const newestGroup = newest.metadata.blockGroup as { summaryDueAt: string };
    nowMs = at(14).getTime();
    const redis = getRedis();
    await redis.set(`jobs:blocked-summary:${newest.id}:${newestGroup.summaryDueAt}`, "claimed-by-peer", "EX", 600, "NX");

    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(run.pushed).toEqual([
      {
        alertId: older.id,
        childId: "child-1",
        kind: "app",
        delta: 1,
      },
    ]);
    expect(pushes.slice(3)).toEqual([{ id: older.id, seq: 1, acknowledged: false }]);
    expect(older.metadata.pushDeliverySeq).toBe(1);
    expect(newest.metadata.pushDeliverySeq).toBe(0);
    expect(newest.metadata.summaryGroupedInto).toBeUndefined();
    expect(newest.metadata.blockGroup).toMatchObject({ summaryPending: true });
    expect(events.map((e) => e.payload.id)).toEqual([older.id]);
  });

  it("denied claim on a companion leaves the companion ungrouped and excluded from carrier delta", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    const olderGroup = older.metadata.blockGroup as { summaryDueAt: string };
    nowMs = at(14).getTime();
    const redis = getRedis();
    await redis.set(`jobs:blocked-summary:${older.id}:${olderGroup.summaryDueAt}`, "claimed-by-peer", "EX", 600, "NX");

    const run = await runBlockedAttemptSummarySweep(at(14), env);

    expect(run.pushed).toEqual([
      {
        alertId: newest.id,
        childId: "child-1",
        kind: "app",
        delta: 1,
      },
    ]);
    expect(pushes.slice(3)).toEqual([{ id: newest.id, seq: 1, acknowledged: false }]);
    expect(older.metadata.summaryGroupedInto).toBeUndefined();
    expect(older.metadata.blockGroup).toMatchObject({ summaryPending: true });
    expect(events.map((e) => e.payload.id)).toEqual([newest.id]);
  });

  it("all-acknowledged Pass 2 fallback reuses Pass 1 Redis claims without claiming a second time", async () => {
    const { newest, older } = await seedTwoSilentDueRows();
    newest.acknowledged = true;
    older.acknowledged = true;

    const redis = getRedis() as unknown as { set: ReturnType<typeof vi.fn> };
    redis.set.mockClear();

    nowMs = at(14).getTime();
    const run = await runBlockedAttemptSummarySweep(at(14), env);

    const claimCalls = redis.set.mock.calls
      .map((args) => String(args[0]))
      .filter((key) => key.startsWith("jobs:blocked-summary:"));
    expect(claimCalls).toHaveLength(2);
    expect(run.pushed).toEqual([
      expect.objectContaining({
        alertId: newest.id,
        delta: 2,
        groupedAlertIds: [older.id],
      }),
    ]);
  });
});
