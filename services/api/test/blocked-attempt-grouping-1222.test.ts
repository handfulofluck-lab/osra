import { beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
const pushes: Array<{ id: string; seq: unknown }> = [];
const pushedPayloads: string[] = [];
vi.mock("../src/lib/push/notify.js", () => ({
  notifyParentsOfAlert: vi.fn(async (_familyId: string, alert: { id: string; metadata: Record<string, unknown> }) => {
    pushes.push({ id: alert.id, seq: alert.metadata?.pushDeliverySeq });
    pushedPayloads.push(JSON.stringify(alert));
  }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const { blockedGroupPrefix, blockedSubject, recordBlockedAttempt } = await import("../src/lib/blockedAttemptWindow.js");
const { runBlockedAttemptSummarySweep } = await import("../src/jobs/blockedAttemptSummary.js");
const { getRedis } = await import("../src/redis.js");
const { alertsRoutes } = await import("../src/routes/alerts.js");

type Row = {
  id: string; childId: string; deviceId: string | null; category: string; dedupeKey: string | null;
  attemptCount: number; metadata: Record<string, unknown>; createdAt: Date; acknowledged: boolean;
  heldDuringSetup: boolean; severity: string; title: string; body: string;
  child?: { familyId: string; displayName: string };
  accessRequestResolution?: { alertId: string } | null;
  timeRequestResolution?: { alertId: string } | null;
};

let clock = Date.parse("2026-11-26T18:00:00.000Z");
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
  // Compare-and-delete (SOCIAL_PENDING_RELEASE_SCRIPT): delete KEYS[1] only while it still holds ARGV[1].
  redis.eval = vi.fn(async (_script: string, _n: number, key: string, token: string) => {
    if (live(key)?.v !== token) return 0;
    kv.delete(key);
    return 1;
  });
}

let nowMs = clock;
function installPrisma() {
  const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
  a.findFirst.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => {
    const dk = where.dedupeKey as string | { startsWith: string };
    const match = rows.filter((r) => r.childId === (where.childId ?? r.childId) && r.category === where.category &&
      (where.acknowledged === undefined || r.acknowledged === where.acknowledged) &&
      (typeof dk === "string" ? r.dedupeKey === dk : r.dedupeKey?.startsWith(dk.startsWith)));
    return match.sort((x, y) => y.createdAt.getTime() - x.createdAt.getTime())[0] ?? null;
  });
  a.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const row = { id: `a${rows.length + 1}`, acknowledged: false, createdAt: new Date(nowMs), ...data } as Row;
    rows.push(row);
    return row;
  });
  a.updateMany.mockImplementation(async ({ where, data }: { where: { id: string; attemptCount: number; accessRequestResolution?: { is: null }; timeRequestResolution?: { is: null }; acknowledged?: boolean }; data: Partial<Row> }) => {
    const row = rows.find((r) =>
      r.id === where.id &&
      r.attemptCount === where.attemptCount &&
      (where.acknowledged === undefined || r.acknowledged === where.acknowledged) &&
      !(where.accessRequestResolution?.is === null && r.accessRequestResolution) &&
      !(where.timeRequestResolution?.is === null && r.timeRequestResolution));
    if (!row) return { count: 0 };
    Object.assign(row, data);
    return { count: 1 };
  });
  a.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => rows.find((r) => r.id === where.id) ?? null);
  a.findMany.mockImplementation(async ({ where }: { where?: Record<string, any> } = {}) =>
    rows
      .filter((r) => !(where?.accessRequestResolution?.is === null && r.accessRequestResolution))
      .filter((r) => !(where?.timeRequestResolution?.is === null && r.timeRequestResolution))
      .map((r) => ({
        ...r,
        child: { familyId: "fam-1", displayName: "Kid" },
        accessRequestResolution: r.accessRequestResolution ?? null,
        timeRequestResolution: r.timeRequestResolution ?? null,
      }))
      .sort((x, y) => y.createdAt.getTime() - x.createdAt.getTime()));
}

function attempt(category: "web_threat" | "app_blocked", minutes: number, extra: Partial<Parameters<typeof recordBlockedAttempt>[0]> = {}) {
  nowMs = at(minutes).getTime();
  return recordBlockedAttempt({
    childId: "child-1", familyId: "fam-1", childName: "Kid", deviceId: "dev-1", timeZone: "Asia/Qatar",
    category, severity: "info", title: "Blocked", body: "Blocked",
    metadata: category === "app_blocked" ? { packageId: "com.zhiliaoapp.musically", appName: "TikTok" } : { reason: "blocked_domain" },
    siteNames: false, now: at(minutes), env, ...extra,
  });
}

describe("#1222 blocked attempts follow the #1139 grouped-alert rule", () => {
  beforeEach(() => {
    resetPrismaMock();
    rows = [];
    pushes.length = 0;
    pushedPayloads.length = 0;
    kv.clear();
    clock = Date.parse("2026-11-26T18:00:00.000Z");
    installRedis(() => nowMs);
    installPrisma();
  });

  it("keeps server-owned localization keys on creation and every grouped update", async () => {
    const forged = {
      packageId: "com.zhiliaoapp.musically", appName: "TikTok",
      bodyKey: "alertBodySearchFlagged", bodyParams: { engine: "forged" },
    };
    await attempt("app_blocked", 0, { metadata: forged });
    expect(rows[0].metadata).toMatchObject({ bodyKey: "alertBodyAppBlocked", bodyParams: {} });

    await attempt("app_blocked", 1, { metadata: forged });
    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(2);
    expect(rows[0].metadata).toMatchObject({ bodyKey: "alertBodyAppBlocked", bodyParams: {} });
    expect(rows[0].metadata.bodyParams).not.toEqual({ engine: "forged" });
  });

  it("a burst of 5 inside 10 minutes: 3 pushes, then one grouped summary", async () => {
    for (const m of [0, 1, 2, 3, 4]) await attempt("app_blocked", m);
    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(5);
    expect(pushes).toHaveLength(3);
    expect(rows[0].metadata.latestAt).toBe(at(4).toISOString());
    expect(rows[0].metadata.blockGroup).toMatchObject({ pushedCount: 3, summaryPending: true, summaryDueAt: at(12).toISOString() });

    nowMs = at(11).getTime();
    expect((await runBlockedAttemptSummarySweep(at(11), env)).pushed).toHaveLength(0);
    nowMs = at(12).getTime();
    const run = await runBlockedAttemptSummarySweep(at(12), env);
    expect(run.pushed).toEqual([expect.objectContaining({ alertId: rows[0].id, delta: 2 })]);
    expect(pushes).toHaveLength(4);
    expect(rows[0].metadata.blockGroup).toMatchObject({ pushedCount: 5, summaryPending: false });
    expect(rows[0].metadata.pushDeliverySeq).toBe(4);
  });

  it("#1433 an answered access request is never summarised and stays acknowledged", async () => {
    // Fail-first: the sweep used to write acknowledged:false on every due row, so a request the parent
    // had already answered came back as a Home card. Mutants: drop the where filter and the loop guard,
    // or keep the summary's un-acknowledge.
    for (const m of [0, 1, 2, 3, 4]) await attempt("app_blocked", m);
    expect(rows).toHaveLength(1);
    expect(rows[0].metadata.blockGroup).toMatchObject({ pushedCount: 3, summaryPending: true, summaryDueAt: at(12).toISOString() });
    // The parent answered the request this alert carried: the resolution is what makes it answered.
    rows[0].accessRequestResolution = { alertId: rows[0].id };
    rows[0].acknowledged = true;
    const pushesBefore = pushes.length;

    nowMs = at(12).getTime();
    const run = await runBlockedAttemptSummarySweep(at(12), env);

    expect(run.pushed).toHaveLength(0);
    expect(pushes).toHaveLength(pushesBefore);
    expect(rows[0].acknowledged).toBe(true);
    // Untouched: no pushedCount, no push delivery fields, the summary stays pending for a row that is not answered.
    expect(rows[0].metadata.blockGroup).toMatchObject({ pushedCount: 3, summaryPending: true });
    expect(rows[0].accessRequestResolution).toEqual({ alertId: rows[0].id });
  });

  it.each(["before read", "before write"] as const)(
    "#1711 a time request answered %s stays read and sends no summary",
    async (when) => {
      const request = {
        title: "Screen time requested",
        metadata: { requestType: "time", reason: "daily_limit", minutes: "60" },
      };
      expect((await attempt("app_blocked", 0, request)).pushed).toBe(true);
      rows[0].acknowledged = true;
      rows[0].timeRequestResolution = { alertId: rows[0].id };

      const second = await attempt("app_blocked", 0.95, request);
      expect(second.created).toBe(true);
      expect(second.pushed).toBe(false);
      expect(rows[1].metadata.blockGroup).toMatchObject({ summaryPending: true });
      const resolveSecond = () => {
        rows[1].acknowledged = true;
        rows[1].timeRequestResolution = { alertId: rows[1].id };
      };

      if (when === "before read") {
        resolveSecond();
      } else {
        // Removing the write guard must fail this case: the snapshot still shows an open request.
        const read = prismaMock.alert.findMany.getMockImplementation()!;
        prismaMock.alert.findMany.mockImplementationOnce(async (args) => {
          const snapshot = await read(args);
          resolveSecond();
          return snapshot;
        });
      }

      nowMs = at(11).getTime();
      const run = await runBlockedAttemptSummarySweep(at(11), env);
      expect(run.pushed).toHaveLength(0);
      expect(pushes).toHaveLength(1);
      expect(rows[1].acknowledged).toBe(true);
      expect(rows[1].metadata.pushDeliverySeq).toBe(0);
    },
  );

  it("#1433 an answer that lands after the sweep's read still wins: no un-acknowledge, no summary", async () => {
    // Codex (23:04): the read filters answered rows, but the parent can answer between the read and the
    // write. The write re-checks the same condition, so a lost race skips the row instead of putting the
    // card back on Home and pushing a summary about a decision already taken.
    for (const m of [0, 1, 2, 3, 4]) await attempt("app_blocked", m);
    expect(rows[0].metadata.blockGroup).toMatchObject({ pushedCount: 3, summaryPending: true });
    const pushesBefore = pushes.length;

    // The answer arrives while the sweep is in flight: after the read, before the write.
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const read = a.findMany.getMockImplementation()!;
    a.findMany.mockImplementationOnce(async (args: unknown) => {
      const readRows = await read(args);
      rows[0].accessRequestResolution = { alertId: rows[0].id };
      rows[0].acknowledged = true;
      return readRows;
    });

    nowMs = at(12).getTime();
    const run = await runBlockedAttemptSummarySweep(at(12), env);

    expect(run.pushed).toHaveLength(0);
    expect(pushes).toHaveLength(pushesBefore);
    expect(rows[0].acknowledged).toBe(true);
    // Nothing was written: the summary stays pending with the counts it had at the read.
    expect(rows[0].metadata.blockGroup).toMatchObject({ pushedCount: 3, summaryPending: true });
  });

  it("Ahmed's row: two blocked-site attempts 10 minutes apart are two alerts, the second one pushed", async () => {
    await attempt("web_threat", 0);
    await attempt("web_threat", 10);
    expect(rows).toHaveLength(2);
    expect(rows.map((r) => r.attemptCount)).toEqual([1, 1]);
    expect(pushes.map((p) => p.id)).toEqual(["a1", "a2"]);
    // Names off: the run key carries no host.
    expect(rows[1].dedupeKey).toMatch(/^grp:web::2026-11-26:\d+$/);
  });

  it("an attempt after the budget is spent starts silent (sequence 0) and is summarised later", async () => {
    for (const m of [0, 1, 2]) await attempt("app_blocked", m);
    await attempt("app_blocked", 3, { metadata: { packageId: "com.roblox.client", appName: "Roblox" } });
    expect(rows).toHaveLength(2);
    expect(pushes).toHaveLength(3);
    expect(rows[1].metadata.pushDeliverySeq).toBe(0);
    expect(rows[1].metadata.blockGroup).toMatchObject({ summaryPending: true, summaryDueAt: at(13).toISOString() });
  });

  it("the day follows the family's zone: midnight UTC does not split a Doha evening, Doha midnight does", async () => {
    clock = Date.parse("2026-11-26T23:55:00.000Z"); // 02:55 in Doha, 27 Nov
    await attempt("app_blocked", 0);
    await attempt("app_blocked", 6); // 00:01 UTC on the 27th: same Doha day, same run
    expect(rows).toHaveLength(1);
    rows = [];
    kv.clear();
    clock = Date.parse("2026-11-26T20:55:00.000Z"); // 23:55 in Doha
    await attempt("app_blocked", 0);
    await attempt("app_blocked", 6); // 00:01 in Doha: a new day, a new row
    expect(rows).toHaveLength(2);
    expect(rows[0].dedupeKey).toContain(":2026-11-26:");
    expect(rows[1].dedupeKey).toContain(":2026-11-27:");
  });

  it("a lost-response retry with the same device count changes nothing", async () => {
    await attempt("app_blocked", 0, { producerKey: "app:com.x:2026-11-26", producerAttemptCount: 1 });
    const again = await attempt("app_blocked", 1, { producerKey: "app:com.x:2026-11-26", producerAttemptCount: 1 });
    expect(again.retry).toBe(true);
    expect(rows[0].attemptCount).toBe(1);
    expect(pushes).toHaveLength(1);
    const next = await attempt("app_blocked", 2, { producerKey: "app:com.x:2026-11-26", producerAttemptCount: 2 });
    expect(next.retry).toBe(false);
    expect(rows[0].attemptCount).toBe(2);
  });

  type Entry = { at: string; site?: string; app?: string };
  const entries = (row: Row) => ((row.metadata.blockGroup as Record<string, unknown>).attempts ?? []) as Entry[];

  it("lists every accepted attempt as its own entry, newest first (lead 00:35: each attempt still listed)", async () => {
    for (const m of [0, 1, 2, 3, 4]) await attempt("app_blocked", m);
    expect(rows).toHaveLength(1);
    expect(entries(rows[0])).toEqual([4, 3, 2, 1, 0].map((m) => ({ at: at(m).toISOString(), app: "TikTok" })));
    // The summary sweep keeps the list.
    nowMs = at(12).getTime();
    await runBlockedAttemptSummarySweep(at(12), env);
    expect(entries(rows[0])).toHaveLength(5);
  });

  it("an entry names the site only when site names are on; names off shows the time alone", async () => {
    await attempt("web_threat", 0, { metadata: { domain: "https://www.example.test/path" }, siteNames: true });
    await attempt("web_threat", 20, { metadata: { domain: "example.test" } });
    expect(entries(rows[0])).toEqual([{ at: at(0).toISOString(), site: "www.example.test" }]);
    expect(entries(rows[1])).toEqual([{ at: at(20).toISOString() }]);
  });

  it("overlapping copies of one attempt count and push once (Codex #1228 finding 1)", async () => {
    const key = { producerKey: "app:com.x:2026-11-26" };
    await attempt("app_blocked", 0, { ...key, producerAttemptCount: 1 });
    const [a, b] = await Promise.all([
      attempt("app_blocked", 1, { ...key, producerAttemptCount: 2 }),
      attempt("app_blocked", 1, { ...key, producerAttemptCount: 2 }),
    ]);
    expect([a.retry, b.retry].sort()).toEqual([false, true]);
    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(2);
    expect(pushes).toHaveLength(2);
    expect(entries(rows[0])).toHaveLength(2);
  });

  it("a failed write releases the claim, so the phone's retry still records the attempt", async () => {
    const key = { producerKey: "app:com.x:2026-11-26" };
    await attempt("app_blocked", 0, { ...key, producerAttemptCount: 1 });
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    a.updateMany.mockRejectedValueOnce(new Error("synthetic write failure"));
    await expect(attempt("app_blocked", 1, { ...key, producerAttemptCount: 2 })).rejects.toThrow("synthetic write failure");
    expect(rows[0].attemptCount).toBe(1);
    const retried = await attempt("app_blocked", 2, { ...key, producerAttemptCount: 2 });
    expect(retried.retry).toBe(false);
    expect(rows[0].attemptCount).toBe(2);
  });

  it("a distinct attempt with a lower device count that arrives later is still counted (Codex #1228 [Sat] point 2)", async () => {
    const key = { producerKey: "app:com.x:2026-11-26" };
    await attempt("app_blocked", 0, { ...key, producerAttemptCount: 1 });
    await attempt("app_blocked", 1, { ...key, producerAttemptCount: 3 }); // count 3 arrives first (reconnect)
    const late = await attempt("app_blocked", 2, { ...key, producerAttemptCount: 2 });
    expect(late.retry).toBe(false);
    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(3);
    expect(entries(rows[0])).toHaveLength(3);
    // The very same attempt again is a retry.
    const again = await attempt("app_blocked", 3, { ...key, producerAttemptCount: 2 });
    expect(again.retry).toBe(true);
    expect(rows[0].attemptCount).toBe(3);
    expect(entries(rows[0])).toHaveLength(3);
  });

  it("keeps a normal app label intact, including the letter s (Codex #1228 [Sat] point 3)", async () => {
    await attempt("app_blocked", 0, { metadata: { packageId: "com.supercell.clashofclans", appName: "Clash  of\tClans s" } });
    await attempt("app_blocked", 20, { metadata: { packageId: "com.snapchat.android", appName: "Snapchat" } });
    expect(entries(rows[0])).toEqual([{ at: at(0).toISOString(), app: "Clash of Clans s" }]);
    expect(entries(rows[1])).toEqual([{ at: at(20).toISOString(), app: "Snapchat" }]);
  });

  it("an earlier attempt that finishes later never moves the group backwards (Codex #1228 finding 2)", async () => {
    await attempt("app_blocked", 0);
    await attempt("app_blocked", 5);
    await attempt("app_blocked", 3); // received at 3, finished after the one received at 5
    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(3);
    expect(rows[0].metadata.latestAt).toBe(at(5).toISOString());
    expect((rows[0].metadata.blockGroup as Record<string, unknown>).latestAt).toBe(at(5).toISOString());
    expect(entries(rows[0]).map((e) => e.at)).toEqual([5, 3, 0].map((m) => at(m).toISOString()));
  });

  it("names off: no stored receipt key, alert field or push names the site (osra-security#88)", async () => {
    // The producer's own key carries the host; the route has already redacted metadata, title and body.
    const site = "secret-site.test";
    const key = { producerKey: `web:www.${site}:2026-11-26` };
    await attempt("web_threat", 0, { ...key, producerAttemptCount: 1 });
    await attempt("web_threat", 1, { ...key, producerAttemptCount: 2 });
    const retry = await attempt("web_threat", 2, { ...key, producerAttemptCount: 2 });
    expect(retry.retry).toBe(true);
    for (let i = 3; i <= 5; i += 1) await attempt("web_threat", i, { ...key, producerAttemptCount: i });
    clock += 30 * 60_000;
    nowMs = clock;
    await runBlockedAttemptSummarySweep(at(0), env);

    expect(rows.length).toBeGreaterThan(0);
    expect(pushes.length).toBeGreaterThan(3); // three pushes and the grouped summary
    expect(kv.size).toBeGreaterThan(0);
    const keys = [...kv.keys()];
    expect(keys.some((k) => k.startsWith("blocked:claim:"))).toBe(true);
    expect(keys.some((k) => k.startsWith("blocked:seen:"))).toBe(true);
    for (const k of keys) {
      expect(k).not.toContain(site);
      expect(k).not.toContain("secret");
    }
    for (const r of rows) expect(JSON.stringify(r)).not.toContain(site);
    for (const p of pushedPayloads) expect(p).not.toContain(site);
  });

  it("the receipt fingerprint is keyed: stable for one secret, different under another, never the raw key", async () => {
    const { blockedProducerFingerprint, blockedSeenKey, blockedClaimKey } = await import("../src/lib/blockedAttemptWindow.js");
    const a = { VAULT_KEY: "k-one", NODE_ENV: "test" } as NodeJS.ProcessEnv;
    const b = { VAULT_KEY: "k-two", NODE_ENV: "test" } as NodeJS.ProcessEnv;
    const fp = blockedProducerFingerprint("dev-1", "web_threat", "web:www.secret-site.test:2026-11-26", a);
    expect(fp).toMatch(/^[0-9a-f]{32}$/);
    expect(blockedProducerFingerprint("dev-1", "web_threat", "web:www.secret-site.test:2026-11-26", a)).toBe(fp);
    expect(blockedProducerFingerprint("dev-1", "web_threat", "web:www.secret-site.test:2026-11-26", b)).not.toBe(fp);
    expect(blockedProducerFingerprint("dev-2", "web_threat", "web:www.secret-site.test:2026-11-26", a)).not.toBe(fp);
    expect(blockedSeenKey("dev-1", "web_threat", "web:www.secret-site.test:2026-11-26", a)).toBe(`blocked:seen:dev-1:web_threat:${fp}`);
    expect(blockedClaimKey("dev-1", "web_threat", "web:www.secret-site.test:2026-11-26", 4, a)).toBe(`blocked:claim:dev-1:web_threat:${fp}:4`);
    expect(() => blockedProducerFingerprint("dev-1", "web_threat", "x", { NODE_ENV: "production" } as NodeJS.ProcessEnv)).toThrow(
      /VAULT_KEY or INTERNAL_HMAC_SECRET/,
    );
  });

  it("#1432 an access request pushes after the blocked-attempt budget is spent, once", async () => {
    // Fail-first: before the fix, the request spent or was refused by the #1222 budget, so the parent who
    // had already seen "tried to open TikTok" was never told the child was asking. Mutants: push through
    // takeSocialPushBudget, or drop the per-request slot so a lost-response retry pushes twice.
    for (const m of [0, 1, 2, 3]) await attempt("app_blocked", m);
    expect(pushes).toHaveLength(3); // the budget is spent: the 4th attempt is silent

    const requestId = "9f4c2f0e-6d3a-4b7e-9a51-2c8e7d1f4b60";
    const request = {
      title: "Access requested",
      body: "Child requested access to com.zhiliaoapp.musically",
      metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId },
    };
    await attempt("app_blocked", 4, request);
    expect(pushes).toHaveLength(4);
    const requestRow = rows.find((r) => r.title === "Access requested")!;
    expect(pushes[3].id).toBe(requestRow.id);
    expect(requestRow.metadata.blockGroup).toMatchObject({ summaryPending: false });
    expect(requestRow.metadata.requestId).toBe(requestId);

    // The same request delivered again must not push again or schedule a summary.
    await attempt("app_blocked", 5, request);
    expect(pushes).toHaveLength(4);
    expect(requestRow.metadata.blockGroup).toMatchObject({ summaryPending: false });
  });

  const timeRequest = {
    title: "Screen time requested",
    body: "Child asked for 15 more minutes of screen time",
    metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "time", reason: "daily_limit", minutes: "15" },
  };

  it("preserves a legacy access request once Keep blocked starts recording the answer", async () => {
    for (const m of [0, 1, 2]) await attempt("app_blocked", m);
    for (const m of [3,4]) await attempt("app_blocked", m, {
      title: "Access requested",
      metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access" },
    });
    expect(rows).toHaveLength(1);
    const row = rows[0];
    row.child = { familyId: "fam-1", displayName: "Kid" };
    expect(row.metadata).toMatchObject({
      requestType: "access",
      blockGroup: { pushedCount: 3, summaryPending: true, summaryDueAt: at(12).toISOString() },
    });

    const alertModel = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    const sweepUpdate = alertModel.updateMany.getMockImplementation()!;
    alertModel.updateMany.mockImplementation(async (args: {where:{acknowledged?:boolean, id:string, attemptCount?:number},data:{acknowledged:boolean}}) => {
      if (args.where.acknowledged === false && args.where.attemptCount === undefined) {
        if (row.id !== args.where.id || row.acknowledged) return { count: 0 };
        row.acknowledged = args.data.acknowledged;
        return { count: 1 };
      }
      return sweepUpdate(args);
    });

    let startResolution!: () => void;
    let allowResolution!: () => void;
    const started = new Promise<void>((resolve) => { startResolution = resolve; });
    const allowed = new Promise<void>((resolve) => { allowResolution = resolve; });
    prismaMock.parent.findUnique.mockResolvedValue({ id:"parent-1", familyId:"fam-1", displayName:"Synthetic", role:"owner", permissions:[] });
    prismaMock.device.findMany.mockResolvedValue([]);
    prismaMock.accessRequestResolution.create.mockImplementation(async () => {
      startResolution();
      await allowed;
      row.accessRequestResolution = { alertId: row.id };
      return row.accessRequestResolution;
    });
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const response = Promise.resolve(app.inject({
      method: "POST",
      url: "/v1/alerts/" + row.id + "/ack",
      headers: authHeader(app, "fam-1", "parent-1"),
    }));
    try {
      const reached = await Promise.race([started.then(()=>"started"), response.then(r=>r.statusCode)]);
      expect(reached).toBe("started");
      expect(row.acknowledged).toBe(true);
      expect(row.accessRequestResolution ?? null).toBeNull();
      nowMs = at(12).getTime();
      const run = await runBlockedAttemptSummarySweep(at(12), env);
      allowResolution();
      expect((await response).statusCode).toBe(200);
      expect({pushes:run.pushed.length, acknowledged:row.acknowledged, resolved:Boolean(row.accessRequestResolution)})
        .toEqual({pushes:0, acknowledged:true, resolved:true});
    } finally {
      allowResolution();
      await response;
      await app.close();
    }
  });

  const accessRequest = (requestId: string) => ({
    title: "Access requested",
    body: "Child requested access to com.zhiliaoapp.musically",
    metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId },
  });

  it("#1432 a more-time request pushes after the blocked-attempt budget is spent, in its own row, with a cooldown", async () => {
    // Fail-first (Ahmed, review 7378405280): a time request has no requestId, so it went through the #1222
    // budget, stayed silent once spent and folded into the plain-attempts row. Mutants: key the request slot
    // on requestId only, drop the cooldown, or route time requests through takeSocialPushBudget.
    for (const m of [0, 1, 2, 3]) await attempt("app_blocked", m);
    expect(pushes).toHaveLength(3);

    const first = await attempt("app_blocked", 4, timeRequest);
    expect(first.pushed).toBe(true);
    expect(pushes).toHaveLength(4);
    expect(rows).toHaveLength(2);
    const plainRow = rows.find((r) => r.title === "Blocked")!;
    const timeRow = rows.find((r) => r.title === "Screen time requested")!;
    expect(plainRow.attemptCount).toBe(4); // the request did not count as a plain attempt
    expect(pushes[3].id).toBe(timeRow.id);
    expect(timeRow.metadata).toMatchObject({ requestType: "time", reason: "daily_limit", minutes: "15" });
    expect(timeRow.metadata.blockGroup).toMatchObject({ summaryPending: false });

    // A second tap inside the cooldown folds into the same row without a second push.
    const again = await attempt("app_blocked", 4.5, timeRequest);
    expect(again.pushed).toBe(false);
    expect(pushes).toHaveLength(4);
    expect(timeRow.attemptCount).toBe(2);
    expect(timeRow.metadata.blockGroup).toMatchObject({ summaryPending: false });

    // After the cooldown the still-waiting child can remind the parent once more.
    const later = await attempt("app_blocked", 6, timeRequest);
    expect(later.pushed).toBe(true);
    expect(pushes).toHaveLength(5);
    expect(rows).toHaveLength(2);
  });

  it("#1432 requests do not spend the plain-attempt budget", async () => {
    // Mutant: take the social budget as well as the request slot.
    await attempt("app_blocked", 0);
    await attempt("app_blocked", 1);
    await attempt("app_blocked", 2, timeRequest);
    await attempt("app_blocked", 3, accessRequest("0b7e2d4c-3f1a-4c8e-9d2b-6a5f4e3c2b1a"));
    expect(pushes).toHaveLength(4);

    // The third plain attempt still has its budget slot; the fourth is the first silent one.
    expect((await attempt("app_blocked", 4)).pushed).toBe(true);
    expect((await attempt("app_blocked", 5)).pushed).toBe(false);
    expect(pushes).toHaveLength(5);
  });

  it("#1432 a request retried after a failed write still pushes", async () => {
    // Mutant: keep the per-request push slot when the row write throws (the retry would then be silent for 24h).
    const request = accessRequest("5d1c9e7a-2b4f-4a6d-8c3e-1f0a9b8c7d6e");
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    a.create.mockRejectedValueOnce(new Error("database unavailable"));
    await expect(attempt("app_blocked", 0, request)).rejects.toThrow("database unavailable");
    expect(pushes).toHaveLength(0);
    expect(rows).toHaveLength(0);

    const retry = await attempt("app_blocked", 0.1, request);
    expect(retry.pushed).toBe(true);
    expect(pushes).toHaveLength(1);
    expect(rows).toHaveLength(1);

    // The same for a time request inside its cooldown.
    a.create.mockRejectedValueOnce(new Error("database unavailable"));
    await expect(attempt("app_blocked", 1, timeRequest)).rejects.toThrow("database unavailable");
    expect((await attempt("app_blocked", 1.1, timeRequest)).pushed).toBe(true);
    expect(pushes).toHaveLength(2);
  });

  it("#1488 a write that outlasts its reservation cannot release a later request's replacement slot", async () => {
    // Codex #1488: request A takes the time-request slot, its write stalls past the cooldown, request B takes
    // the replacement slot and pushes, then A's write fails. Mutant: release with a plain DEL (deletes B's slot,
    // so request C inside B's cooldown pushes a duplicate).
    const a = prismaMock.alert as unknown as Record<string, ReturnType<typeof vi.fn>>;
    let failA: (err: Error) => void = () => undefined;
    a.create.mockImplementationOnce(() => new Promise((_resolve, reject) => { failA = reject; }));
    const first = attempt("app_blocked", 0, timeRequest);
    await new Promise((r) => setTimeout(r, 0));

    const b = await attempt("app_blocked", 2, timeRequest); // > 60 s cooldown later: A's slot has expired
    expect(b.pushed).toBe(true);
    const pushesAfterB = pushes.length;

    failA(new Error("database write timed out"));
    await expect(first).rejects.toThrow("database write timed out");

    const c = await attempt("app_blocked", 2.5, timeRequest); // inside B's cooldown
    expect(c.pushed).toBe(false);
    expect(pushes).toHaveLength(pushesAfterB);
  });

  it("#1432 a request still pushes when Redis is down", async () => {
    // Mutant: treat a Redis error on the request slot as "already pushed".
    const redis = getRedis() as unknown as Record<string, ReturnType<typeof vi.fn>>;
    redis.set.mockRejectedValue(new Error("redis down"));
    expect((await attempt("app_blocked", 0, timeRequest)).pushed).toBe(true);
    expect((await attempt("app_blocked", 1, accessRequest("7a6b5c4d-3e2f-4a1b-8c9d-0e1f2a3b4c5d"))).pushed).toBe(true);
    expect(pushes).toHaveLength(2);
  });

  it("#1299 keeps an ordinary attempt out of a resolved UUID request and leaves that request resolved", async () => {
    // Mutant: select only by child/subject/day, or set acknowledged=false on the resolved request.
    const requestId = "4b59672f-c84f-4a4f-b84e-c9ad264e9521";
    await attempt("app_blocked", 0, {
      title: "Access requested",
      body: "Child requested access to com.zhiliaoapp.musically",
      metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId },
    });
    rows[0].acknowledged = true;

    await attempt("app_blocked", 1);
    await attempt("app_blocked", 2);

    expect(rows).toHaveLength(2);
    expect(rows[0]).toMatchObject({ acknowledged: true, attemptCount: 1, title: "Access requested" });
    expect(rows[0].metadata).toMatchObject({ requestType: "access", requestId });
    expect(rows[1]).toMatchObject({ acknowledged: false, attemptCount: 2, title: "Blocked", body: "Blocked" });
    expect(rows[1].metadata).not.toHaveProperty("requestType");
    expect(rows[1].metadata).not.toHaveProperty("requestId");
  });

  it("#1299 strips an inherited access identity and actionable title when an ordinary attempt updates a legacy group", async () => {
    // Mutant: keep spreading prevMeta without deleting access fields, or leave title='Access requested'
    // (the parent's legacy title fallback would still render request actions).
    const requestId = "e6a19029-e016-475f-b275-e85f026a5f6d";
    rows.push({
      id: "legacy-request", childId: "child-1", deviceId: "dev-1", category: "app_blocked",
      dedupeKey: "grp:app:com.zhiliaoapp.musically:2026-11-26:legacy", attemptCount: 1,
      metadata: {
        packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId,
        latestAt: at(0).toISOString(),
        blockGroup: {
          kind: "app", day: "2026-11-26", firstAt: at(0).toISOString(), latestAt: at(0).toISOString(),
          pushedCount: 1, summaryPending: false, attempts: [{ at: at(0).toISOString(), app: "TikTok" }],
        },
      },
      createdAt: at(0), acknowledged: false, heldDuringSetup: false, severity: "info",
      title: "Access requested", body: "Child requested access to com.zhiliaoapp.musically",
    });

    const result = await attempt("app_blocked", 1);

    expect(result.created).toBe(false);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ attemptCount: 2, title: "Blocked", body: "Blocked" });
    expect(rows[0].metadata).not.toHaveProperty("requestType");
    expect(rows[0].metadata).not.toHaveProperty("requestId");
    expect(rows[0].metadata).toMatchObject({ packageId: "com.zhiliaoapp.musically", appName: "TikTok" });
  });

  it("#1299 does not reopen a resolved request on retry and gives a new UUID a distinct row", async () => {
    // Mutant: omit the acknowledged=false open-row predicate, or omit requestId from the row identity.
    const firstId = "650c1c1c-8b28-4ff0-9739-0f79f268a194";
    const secondId = "db873ca2-75ca-43a7-8559-70e04297c1c8";
    const first = await attempt("app_blocked", 0, {
      title: "Access requested", metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access", requestId: firstId },
    });
    rows[0].acknowledged = true;

    const retry = await attempt("app_blocked", 1, {
      title: "Access requested", metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access", requestId: firstId },
    });
    expect(retry.alert.id).toBe(first.alert.id);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ acknowledged: true, attemptCount: 1 });

    const second = await attempt("app_blocked", 2, {
      title: "Access requested", metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access", requestId: secondId },
    });
    expect(second.created).toBe(true);
    expect(rows).toHaveLength(2);
    expect(rows.map((row) => row.metadata.requestId)).toEqual([firstId, secondId]);
    expect(rows.map((row) => row.attemptCount)).toEqual([1, 1]);
    expect(rows[0].acknowledged).toBe(true);
    expect(rows[1].acknowledged).toBe(false);
  });

  it("#1299 folds an interleaved retry into its own open UUID row", async () => {
    // Mutant: use the newest subject/day row regardless of requestId; the retry then increments request B.
    const firstId = "bd3a5e20-0ec2-4f4a-9209-2a54f2f40853";
    const secondId = "0e47f263-e2ad-4ad3-9152-cecf7a7d6667";
    await attempt("app_blocked", 0, {
      title: "Access requested", metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access", requestId: firstId },
    });
    await attempt("app_blocked", 1, {
      title: "Access requested", metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access", requestId: secondId },
    });
    const retry = await attempt("app_blocked", 2, {
      title: "Access requested", metadata: { packageId: "com.zhiliaoapp.musically", requestType: "access", requestId: firstId },
    });

    expect(retry.created).toBe(false);
    expect(rows).toHaveLength(2);
    const first = rows.find((row) => row.metadata.requestId === firstId)!;
    const second = rows.find((row) => row.metadata.requestId === secondId)!;
    expect(retry.alert.id).toBe(first.id);
    expect(first.attemptCount).toBe(2);
    expect(second.attemptCount).toBe(1);
    expect(first.metadata.latestAt).toBe(at(2).toISOString());
    expect(second.metadata.latestAt).toBe(at(1).toISOString());
  });

  it("#1299 leaves time-request grouping and metadata unchanged", async () => {
    // Control: applying UUID identity to requestType=time would split this pair or add an access identity.
    for (const minute of [0, 1]) {
      await attempt("app_blocked", minute, {
        title: "Screen time requested",
        body: "Child asked for 15 more minutes of screen time",
        metadata: {
          packageId: "com.zhiliaoapp.musically", requestType: "time", reason: "daily_limit", minutes: "15",
        },
      });
    }

    expect(rows).toHaveLength(1);
    expect(rows[0].attemptCount).toBe(2);
    expect(rows[0].metadata).toMatchObject({ requestType: "time", reason: "daily_limit", minutes: "15" });
    expect(rows[0].metadata).not.toHaveProperty("requestId");
  });

  it("#2448 retry after lost reply with same access requestId produces one parent question and one push; a new requestId gets its own", async () => {
    // Codex 8148992116: save first request (simulating reply dropped on client), retry with the same UUID ->
    // 1 parent alert row and 1 push total; then a genuinely new request with a fresh UUID -> 2nd row and 2nd push.
    const firstId = "11111111-2222-4333-8444-555555555551";
    const secondId = "11111111-2222-4333-8444-555555555552";

    const first = await attempt("app_blocked", 0, {
      title: "Access requested",
      metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId: firstId },
    });
    expect(first.created).toBe(true);
    expect(first.pushed).toBe(true);
    expect(rows).toHaveLength(1);
    expect(pushes).toHaveLength(1);

    // Client never saw the 200 reply and retried with the exact same requestId.
    const retry = await attempt("app_blocked", 1, {
      title: "Access requested",
      metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId: firstId },
    });
    expect(retry.created).toBe(false);
    expect(retry.pushed).toBe(false);
    expect(retry.alert.id).toBe(first.alert.id);
    expect(rows).toHaveLength(1);
    expect(pushes).toHaveLength(1);

    // Genuinely new request (fresh UUID after new block / completed decision) gets its own question and push.
    const next = await attempt("app_blocked", 2, {
      title: "Access requested",
      metadata: { packageId: "com.zhiliaoapp.musically", appName: "TikTok", requestType: "access", requestId: secondId },
    });
    expect(next.created).toBe(true);
    expect(next.pushed).toBe(true);
    expect(next.alert.id).not.toBe(first.alert.id);
    expect(rows).toHaveLength(2);
    expect(pushes).toHaveLength(2);
  });

  it("#599 iPhone 'Child asked for access' gets its own request row, cooldown, and childName bodyParams outside the plain budget", async () => {
    // Mutant: omit isIphoneAccessRequest -> folds into plain grp:app::day row, stays silent after budget, and drops bodyParams.childName.
    for (const m of [0, 1, 2, 3]) await attempt("app_blocked", m);
    expect(pushes).toHaveLength(3);

    const iphoneReq = {
      title: "Child asked for access",
      body: 'Child tapped "Request access" on a shield screen.',
      metadata: {},
      childName: "Maya",
      deviceId: "dev-ios-1",
      severity: "warning" as const,
      siteNames: true,
    };
    const first = await attempt("app_blocked", 4, iphoneReq);
    expect(first.created).toBe(true);
    expect(first.pushed).toBe(true);
    expect(pushes).toHaveLength(4);
    expect(rows).toHaveLength(2);
    const iphoneRow = rows.find((r) => r.title === "Child asked for access")!;
    expect(iphoneRow.dedupeKey).toMatch(/^request:child-1:app::iphone-access:/);
    expect(iphoneRow.metadata).toMatchObject({
      bodyKey: "alertBodyIphoneAccessRequest",
      bodyParams: { childName: "Maya" },
      blockGroup: { summaryPending: false },
    });

    // Second tap within 60 s cooldown folds into the same request row without a duplicate push.
    const repeat = await attempt("app_blocked", 4.5, iphoneReq);
    expect(repeat.pushed).toBe(false);
    expect(pushes).toHaveLength(4);
    expect(iphoneRow.attemptCount).toBe(2);
    expect(iphoneRow.metadata).toMatchObject({
      bodyKey: "alertBodyIphoneAccessRequest",
      bodyParams: { childName: "Maya" },
    });

    // After the 60 s cooldown the waiting child can notify the parent again.
    const later = await attempt("app_blocked", 6, iphoneReq);
    expect(later.pushed).toBe(true);
    expect(pushes).toHaveLength(5);
  });
});

describe("#628 what counts as one blocked app", () => {
  const group = (packageId: string) =>
    blockedGroupPrefix("app", blockedSubject("app", { packageId }, true), "2026-12-25");

  // Mutant: a hyphen makes the name unusable, so every such app shares one row and one limit for the day.
  it("keeps two apps with a hyphen apart, also with a long name", () => {
    expect(group("com.example.my-game")).toBe("grp:app:com.example.my-game:2026-12-25:");
    expect(group("com.example.my-game")).not.toBe(group("com.example.my-chat"));
    expect(blockedSubject("app", { packageId: "a".repeat(255) }, true)).toHaveLength(255);
  });

  // Mutant: a colon let through, which would forge the other parts of the group's name.
  it("still takes a name with a space or a colon, or one that is too long, as no name", () => {
    for (const packageId of ["com.example game", "com.example:2026-12-24", "a".repeat(256)]) {
      expect(blockedSubject("app", { packageId }, true)).toBe("");
    }
  });
});
