import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import type { FastifyInstance } from "fastify";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * ADR-0068 (#1912) on a real Postgres: `POST /v2/devices/:id/activity`. The cases follow the contract fixtures F0 to
 * F8 agreed on the issue. Runs on the loopback, trust-only osra_test_* database CI provides, in its own schema.
 * Synthetic families and example.com names only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "activity_v2_1912";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The activity v2 tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "activity_v2_1912");
  url.searchParams.set("connection_limit", "10");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 1, expire: async () => 1, incr: async () => 1 }),
  publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
  setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { authHeader, buildApp, deviceHeader } = await import("./helpers.js");
const { activityV2Schema, purgeActivityReceipts, recordActivityV2 } = await import("../src/lib/activityV2.js");
const { loadConsentPeriod } = await import("../src/lib/consentPeriod.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");
const { activityV2Routes } = await import("../src/routes/activityV2.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const NOW = new Date("2026-12-15T05:01:00.000Z");
const DAY = 86_400_000;
const ZERO = { droppedUrl: 0, droppedLock: 0, expiredUrl: 0, expiredLock: 0 };
const URL_ID = "94017122-4a99-4943-9c59-d58327b63e83";
const LOCK_ID = "4ef68229-8a67-4e83-af9c-261c54b0de7e";
const STALE_ID = "0c7d9a52-3b1e-4f6a-9d2c-8e5f4a1b7c30";
const uuid = (i: number) => `00000000-0000-4000-8000-${String(i).padStart(12, "0")}`;
const visit = (eventId: string, host = "example.com", ts = NOW.toISOString(), blocked = false) =>
  ({ eventId, ts, type: "url", payload: { host, blocked } });
const lock = (eventId: string, over: Record<string, unknown> = {}) => ({
  eventId, ts: "2026-12-15T04:40:00.000Z", type: "lock_period",
  payload: { startedAt: "2026-12-15T04:10:00.000Z", endedAt: "2026-12-15T04:40:00.000Z", attempts: 2, mode: "locked", ...over },
});
/** The request of ADR-0068 §4, word for word. */
const F0 = {
  events: [
    visit(URL_ID, "example.com", "2026-12-15T05:00:00.000Z"),
    lock(LOCK_ID),
    visit(STALE_ID, "example.org", "2026-12-08T05:00:59.999Z", true),
  ],
  counters: { seq: 17, ...ZERO, expiredUrl: 3 },
};

let app: FastifyInstance;
let ids: { family: string; child: string; device: string };

const post = (body: unknown, deviceId = ids.device, headers?: Record<string, string>) => app.inject({
  method: "POST", url: `/v2/devices/${deviceId}/activity`, payload: body as object,
  headers: headers ?? deviceHeader(app, { deviceId: ids.device, childId: ids.child, familyId: ids.family }),
});
const send = async (body: unknown) => {
  const res = await post(body);
  expect(res.statusCode, res.body).toBe(200);
  return res.json();
};
/** One upload at a chosen server time, without the route. */
const at = async (now: Date, ...events: unknown[]) =>
  (await recordActivityV2({ id: ids.device, childId: ids.child }, activityV2Schema.parse({ events }), now)).reply.results;
const state = async () => ({
  raw: await prisma.activityEvent.count({ where: { deviceId: ids.device } }),
  visits: await prisma.webVisit.count({ where: { deviceId: ids.device } }),
  receipts: await prisma.activityEventReceipt.count({ where: { deviceId: ids.device } }),
});
const gap = () => prisma.activityGapCounter.findUnique({ where: { deviceId: ids.device } });
const seedF0 = async () => {
  await prisma.activityEventReceipt.create({
    data: { deviceId: ids.device, eventId: LOCK_ID, outcome: "stored", storedTs: new Date("2026-12-15T04:40:00.000Z") },
  });
  await prisma.activityGapCounter.create({ data: { deviceId: ids.device, lastSeq: 16 } });
};
const outcomes = (reply: { results: Array<{ outcome: string; reason?: string }> }) =>
  reply.results.map((r) => r.reason ?? r.outcome);

describeDatabase("the v2 activity upload (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
    app = await buildApp(activityV2Routes, "/v2/devices");
  }, 120_000);

  beforeEach(async () => {
    vi.useFakeTimers({ toFake: ["Date"], now: NOW });
    vi.stubEnv("ACTIVITY_V2_ENABLED", "1");
    vi.stubEnv("SITE_NAMES_ENABLED", "true");
    const family = await prisma.family.create({ data: { name: "Activity Test", region: "EU" } });
    const owner = await prisma.parent.create({
      data: { familyId: family.id, role: "owner", displayName: "Owner", email: `owner-${family.id}@example.test`, passwordHash: "x" },
    });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    await prisma.consentRecord.create({
      data: { childId: child.id, parentId: owner.id, method: "checkbox_attestation", jurisdiction: "EU" },
    });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "15", pairedAt: NOW },
    });
    ids = { family: family.id, child: child.id, device: device.id };
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllEnvs();
  });

  afterAll(async () => {
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it("F0 and F1: answers the request in the ADR word for word, and its repeat stores nothing more", async () => {
    await seedF0();
    expect(await send(F0)).toEqual({
      accepted: 2,
      results: [
        { eventId: URL_ID, outcome: "stored", storedTs: "2026-12-15T05:00:00.000Z" },
        { eventId: LOCK_ID, outcome: "duplicate", storedTs: "2026-12-15T04:40:00.000Z" },
        { eventId: STALE_ID, outcome: "discarded", reason: "stale" },
      ],
      counters: { seq: 17, outcome: "applied" },
    });
    const after = { raw: 1, visits: 1, receipts: 3 };
    expect(await state()).toEqual(after);
    expect(await prisma.activityEvent.findFirstOrThrow({ where: { deviceId: ids.device } })).toMatchObject({
      childId: ids.child, type: "url", ts: new Date("2026-12-15T05:00:00.000Z"),
      payload: { url: "example.com", domain: "example.com", blocked: false },
    });
    expect(await prisma.webVisit.findFirstOrThrow({ where: { deviceId: ids.device } })).toMatchObject({
      childId: ids.child, domain: "example.com", url: "example.com", blocked: false, ts: new Date("2026-12-15T05:00:00.000Z"),
    });

    const again = await send(F0);
    expect(outcomes(again)).toEqual(["duplicate", "duplicate", "stale"]);
    expect(again.accepted).toBe(2);
    expect(again.counters).toEqual({ seq: 17, outcome: "duplicate" });
    expect(await state()).toEqual(after);
    expect(await gap()).toMatchObject({ lastSeq: 17, expiredUrl: 3n });
  });

  it("F2: two uploads at the same time store every event once", async () => {
    await seedF0();
    const replies = await Promise.all([send(F0), send(F0)]);
    expect(replies.flatMap(outcomes).sort()).toEqual(["duplicate", "duplicate", "duplicate", "stale", "stale", "stored"]);
    expect(replies.map((r) => r.counters.outcome).sort()).toEqual(["applied", "duplicate"]);
    expect(await state()).toEqual({ raw: 1, visits: 1, receipts: 3 });
    expect(await gap()).toMatchObject({ lastSeq: 17, expiredUrl: 3n });
  });

  it("many uploads of the same events in opposite orders neither deadlock nor store twice", async () => {
    const events = Array.from({ length: 500 }, (_, i) => visit(uuid(1000 + i)));
    const replies = await Promise.all(Array.from({ length: 8 }, (_, i) => send({ events: i % 2 ? [...events].reverse() : events })));
    expect(replies.flatMap(outcomes).filter((o) => o === "stored")).toHaveLength(500);
    expect(replies.flatMap(outcomes).filter((o) => o === "duplicate")).toHaveLength(3500);
    expect(await state()).toEqual({ raw: 500, visits: 500, receipts: 500 });
  });

  it("an upload waits for another one that holds its events, whatever order it lists them in", async () => {
    const receipt = (tx: { activityEventReceipt: typeof prisma.activityEventReceipt }, eventId: string) =>
      tx.activityEventReceipt.create({ data: { deviceId: ids.device, eventId, outcome: "stored", storedTs: NOW } });
    let upload: ReturnType<typeof send> | undefined;
    await prisma.$transaction(async (tx) => {
      await receipt(tx, uuid(1));
      upload = send({ events: [visit(uuid(2)), visit(uuid(1))] });
      const waiting = async () => (await prisma.$queryRaw<unknown[]>`SELECT 1 FROM pg_locks WHERE NOT granted AND locktype = 'transactionid'`).length;
      for (let tries = 0; (await waiting()) === 0; tries++) {
        if (tries === 200) throw new Error("the upload never waited");
        await new Promise((resolve) => setTimeout(resolve, 10));
      }
      // Had the upload taken event 2 before it met event 1, the two would now block each other.
      await receipt(tx, uuid(2));
    });
    expect(outcomes(await upload!)).toEqual(["duplicate", "duplicate"]);
    expect(await state()).toEqual({ raw: 0, visits: 0, receipts: 2 });
  });

  it("the same ID in upper case is the same event, and the answer gives it in lower case", async () => {
    await send({ events: [visit(URL_ID)] });
    expect((await send({ events: [visit(URL_ID.toUpperCase())] })).results)
      .toEqual([{ eventId: URL_ID, outcome: "duplicate", storedTs: NOW.toISOString() }]);
    expect(await state()).toEqual({ raw: 1, visits: 1, receipts: 1 });
  });

  it("the same ID from another phone is another event", async () => {
    const other = await prisma.device.create({
      data: { childId: ids.child, platform: "android", model: "Second Phone", osVersion: "15", pairedAt: NOW },
    });
    await send({ events: [visit(URL_ID)] });
    const { reply } = await recordActivityV2({ id: other.id, childId: ids.child }, activityV2Schema.parse({ events: [visit(URL_ID)] }), NOW);
    expect(outcomes(reply)).toEqual(["stored"]);
  });

  it("F3: the time limits are inclusive and no time is ever moved", async () => {
    const cases = [
      ["2026-12-15T05:06:00.000Z", "stored"], ["2026-12-15T05:06:00.001Z", "future"],
      ["2026-12-08T05:01:00.000Z", "stored"], ["2026-12-08T05:00:59.999Z", "stale"],
    ] as const;
    const reply = await send({ events: cases.map(([ts], i) => visit(uuid(30 + i), "example.com", ts)) });
    expect(outcomes(reply)).toEqual(cases.map(([, o]) => o));
    expect(reply.results[0].storedTs).toBe(cases[0][0]);
    expect(reply.results[2].storedTs).toBe(cases[2][0]);
    const raw = await prisma.activityEvent.findMany({ where: { deviceId: ids.device }, orderBy: { ts: "asc" } });
    expect(raw.map((r) => r.ts.toISOString())).toEqual([cases[2][0], cases[0][0]]);
  });

  it("F4: only a bare host name is stored; anything more is refused and never cut down to a name", async () => {
    const bad = [
      "unknown", "UnKnOwN", "UnKnOwN.", "", ".", "example..com", "-example.com", `${"a".repeat(250)}.com`, "https://example.com",
      "example.com/path", "example.com?q=1", "example.com#x", "example.com:443", "user@example.com", "exa mple.com", " example.com",
      "example.com\n", "*.example.com",
    ];
    const reply = await send({ events: [...bad.map((h, i) => visit(uuid(100 + i), h)), visit(uuid(200), "Example.COM.")] });
    expect(outcomes(reply)).toEqual([...bad.map(() => "invalid"), "stored"]);
    expect((await prisma.webVisit.findMany({ where: { deviceId: ids.device } })).map((v) => v.domain)).toEqual(["example.com"]);
    expect(await state()).toEqual({ raw: 1, visits: 1, receipts: bad.length + 1 });
  });

  it("a payload that breaks its rules costs that one event and nothing else", async () => {
    const reply = await send({
      events: [
        { ...visit(uuid(301)), payload: { host: "example.com", blocked: false, url: "https://example.com/private" } },
        { ...visit(uuid(302)), payload: { host: "example.com" } },
        lock(uuid(303), { mode: "other" }), lock(uuid(304), { attempts: -1 }), lock(uuid(305), { note: "x" }),
        lock(uuid(306), { endedAt: null }), lock(uuid(307)), visit(uuid(308)),
      ],
    });
    expect(outcomes(reply)).toEqual(["invalid", "invalid", "invalid", "invalid", "invalid", "stored", "stored", "stored"]);
    const kept = await prisma.activityEvent.findMany({ where: { deviceId: ids.device, type: "lock_period" } });
    expect(kept).toHaveLength(2);
    expect(kept.map((k) => k.payload)).toContainEqual(lock(uuid(307)).payload);
    expect(JSON.stringify(await prisma.activityEventReceipt.findMany({ where: { deviceId: ids.device } }))).not.toContain("example");
  });

  it("a refused event keeps its first reason after the site-name setting changes", async () => {
    vi.stubEnv("SITE_NAMES_ENABLED", "false");
    expect(outcomes(await send({ events: [visit(uuid(41)), lock(uuid(42))] }))).toEqual(["site_disabled", "stored"]);
    expect(await state()).toEqual({ raw: 1, visits: 0, receipts: 2 });
    vi.stubEnv("SITE_NAMES_ENABLED", "true");
    expect((await send({ events: [visit(uuid(41)), visit(uuid(43), "clients3.google.com")] })).results).toEqual([
      { eventId: uuid(41), outcome: "discarded", reason: "site_disabled" },
      { eventId: uuid(43), outcome: "discarded", reason: "excluded" },
    ]);
    expect(await state()).toEqual({ raw: 1, visits: 0, receipts: 3 });
  });

  it("a repeat is answered for 8 days, and one that comes later is never stored a second time", async () => {
    // The latest time an event may carry: five minutes ahead of the server.
    const event = visit(uuid(46), "example.com", new Date(NOW.getTime() + 5 * 60_000).toISOString());
    expect(outcomes({ results: await at(NOW, event) })).toEqual(["stored"]);
    const eighthDay = new Date(NOW.getTime() + 8 * DAY);
    await purgeActivityReceipts(eighthDay);
    expect(outcomes({ results: await at(eighthDay, event) })).toEqual(["duplicate"]);
    const later = new Date(eighthDay.getTime() + 1);
    await purgeActivityReceipts(later);
    expect((await state()).receipts).toBe(0);
    expect(outcomes({ results: await at(later, event) })).toEqual(["stale"]);
    expect(await state()).toEqual({ raw: 1, visits: 1, receipts: 1 });
  });

  it("an event refused as too far ahead can be stored once its receipt is gone and its time has come", async () => {
    const event = visit(uuid(47), "example.com", new Date(NOW.getTime() + 8 * DAY + 2 * 3_600_000).toISOString());
    expect(outcomes({ results: await at(NOW, event) })).toEqual(["future"]);
    const later = new Date(NOW.getTime() + 8 * DAY + 3 * 3_600_000);
    await purgeActivityReceipts(later);
    expect(outcomes({ results: await at(later, event) })).toEqual(["stored"]);
    expect(outcomes({ results: await at(later, event) })).toEqual(["duplicate"]);
    expect(await state()).toEqual({ raw: 1, visits: 1, receipts: 1 });
  });

  it.each(["WebVisit", "ActivityGapCounter"])("F5: when writing %s fails nothing of the upload stays, and the repeat stores all of it", async (table) => {
    await prisma.$executeRawUnsafe(`CREATE FUNCTION "${SCHEMA}".refuse() RETURNS trigger AS $$ BEGIN RAISE EXCEPTION 'synthetic'; END $$ LANGUAGE plpgsql`);
    await prisma.$executeRawUnsafe(`CREATE TRIGGER refuse BEFORE INSERT ON "${SCHEMA}"."${table}" FOR EACH ROW EXECUTE FUNCTION "${SCHEMA}".refuse()`);
    const body = { events: [visit(uuid(52)), lock(uuid(53))], counters: { seq: 1, ...ZERO, droppedUrl: 4 } };
    try {
      const failed = await post(body);
      // Never a 400: the phone counts those against its rows and drops them after eight.
      expect(failed.statusCode).toBe(503);
      expect(failed.json()).toEqual({ error: "temporarily_unavailable" });
      expect(await state()).toEqual({ raw: 0, visits: 0, receipts: 0 });
      expect(await gap()).toBeNull();
    } finally {
      await prisma.$executeRawUnsafe(`DROP TRIGGER refuse ON "${SCHEMA}"."${table}"`);
      await prisma.$executeRawUnsafe(`DROP FUNCTION "${SCHEMA}".refuse()`);
    }
    const reply = await send(body);
    expect(outcomes(reply)).toEqual(["stored", "stored"]);
    expect(reply.counters.outcome).toBe("applied");
    expect(await state()).toEqual({ raw: 2, visits: 1, receipts: 2 });
    expect(await gap()).toMatchObject({ lastSeq: 1, droppedUrl: 4n });
  });

  it("F6: a batch of gap numbers counts once, whatever is repeated or skipped", async () => {
    const run = async (seq: number, over = {}) => recordActivityV2(
      { id: ids.device, childId: ids.child }, activityV2Schema.parse({ counters: { seq, ...ZERO, ...over } }), NOW);
    expect(await run(1, { droppedUrl: 5, droppedLock: 2 })).toEqual({ reply: { accepted: 0, results: [], counters: { seq: 1, outcome: "applied" } } });
    expect((await run(1, { droppedUrl: 5, droppedLock: 2 }))).toMatchObject({ reply: { counters: { outcome: "duplicate" } } });
    const mismatch = await run(1, { droppedUrl: 6, droppedLock: 2 });
    expect(mismatch).toMatchObject({ reply: { counters: { outcome: "duplicate" } }, notice: "activity_counter_delta_mismatch" });
    expect(await run(2, { expiredLock: 1 })).toMatchObject({ reply: { counters: { outcome: "applied" } } });
    expect((await run(2, { expiredLock: 1 })).notice).toBeUndefined();
    expect(await run(4, { expiredUrl: 7 })).toMatchObject({ reply: { counters: { outcome: "applied" } }, notice: "activity_counter_seq_gap" });
    // An older batch that arrives late is not a mismatch: its numbers are no longer kept.
    expect((await run(3, { droppedUrl: 9 })).notice).toBeUndefined();
    expect(await gap()).toMatchObject({ lastSeq: 4, droppedUrl: 5n, droppedLock: 2n, expiredUrl: 7n, expiredLock: 1n });
  });

  it.each([2, 3, 4, 5, 6, 7, 8].flatMap((n) => [[n, true], [n, false]] as const))(
    "F6: %i uploads at once with the same batch number count once (row already there: %s)", async (n, exists) => {
      if (exists) await prisma.activityGapCounter.create({ data: { deviceId: ids.device, lastSeq: 2 } });
      const body = { events: [], counters: { seq: 3, ...ZERO, droppedUrl: 10 } };
      const replies = await Promise.all(Array.from({ length: n }, () => send(body)));
      expect(replies.filter((r) => r.counters.outcome === "applied")).toHaveLength(1);
      expect(await gap()).toMatchObject({ lastSeq: 3, droppedUrl: 10n });
    });

  it("F8: an unusable request is refused whole and writes nothing, its gap numbers included", async () => {
    const counters = { seq: 1, ...ZERO };
    const { eventId: _none, ...noId } = visit(URL_ID);
    const bodies: unknown[] = [
      { events: [noId], counters }, { events: [visit("not-a-uuid")], counters }, {}, { events: [] },
      { events: [visit(URL_ID), visit(URL_ID)], counters }, { events: [visit(URL_ID), visit(URL_ID, "example.org")], counters },
      { events: [visit(URL_ID), visit(URL_ID.toUpperCase(), "example.org")], counters },
      { events: [visit(URL_ID, "example.com", "yesterday")], counters }, { events: [{ ...visit(URL_ID), type: "app_usage" }], counters },
      { events: Array.from({ length: 501 }, (_, i) => visit(uuid(i))), counters },
      { counters: { ...counters, seq: 0 } }, { counters: { ...counters, droppedUrl: -1 } }, { counters: { ...counters, expiredUrl: 1.5 } },
    ];
    for (const body of bodies) expect((await post(body)).statusCode, JSON.stringify(body).slice(0, 120)).toBe(400);
    expect(await state()).toEqual({ raw: 0, visits: 0, receipts: 0 });
    expect(await gap()).toBeNull();
  });

  describe("the settings period", () => {
    const ENDED = "consent_period_ended";
    const reference = async () => (await loadConsentPeriod(ids.child, prisma, NOW))!.reference;
    /** Consent of three days ago, withdrawn two hours ago and given again one hour ago. */
    const breakConsent = async () => {
      const first = await prisma.consentRecord.findFirstOrThrow({ where: { childId: ids.child } });
      const ago = (hours: number) => new Date(NOW.getTime() - hours * 3_600_000);
      await prisma.consentRecord.update({ where: { id: first.id }, data: { grantedAt: ago(72) } });
      const old = await reference();
      await prisma.consentRecord.update({ where: { id: first.id }, data: { revokedAt: ago(2) } });
      await prisma.consentRecord.create({
        data: { childId: ids.child, parentId: first.parentId, method: "checkbox_attestation", jurisdiction: "EU", grantedAt: ago(1) },
      });
      return { old, now: await reference() };
    };
    const HOURS_3 = "2026-12-15T02:01:00.000Z";
    const MINUTES_30 = "2026-12-15T04:31:00.000Z";

    it("refuses what an earlier period collected, whatever the time says, and stores the rest", async () => {
      const { old, now } = await breakConsent();
      expect(old).not.toBe(now);
      const reply = await send({ events: [
        { ...visit(uuid(1), "example.com", MINUTES_30), consentPeriod: old },
        { ...lock(uuid(2)), consentPeriod: old },
        // Collected in this period by a phone whose clock is behind: the reference decides alone.
        { ...visit(uuid(3), "example.com", HOURS_3), consentPeriod: now },
        { ...lock(uuid(4)), consentPeriod: now },
        { ...visit(uuid(5), "example.com", MINUTES_30), consentPeriod: "x".repeat(5000) },
      ] });
      expect(outcomes(reply)).toEqual([ENDED, ENDED, "stored", "stored", ENDED]);
      expect(reply.results[0]).toEqual({ eventId: uuid(1), outcome: "discarded", reason: ENDED });
      expect(reply.accepted).toBe(2);
      expect(await state()).toEqual({ raw: 2, visits: 1, receipts: 5 });
      // A repeat gets the same answer, also when it now carries the right reference.
      expect(outcomes(await send({ events: [{ ...visit(uuid(1), "example.com", MINUTES_30), consentPeriod: now }] }))).toEqual([ENDED]);
      expect(await state()).toMatchObject({ raw: 2, visits: 1 });
    });

    it("goes by the event's time without a reference, and only after a break", async () => {
      expect(outcomes(await send({ events: [visit(uuid(1), "example.com", HOURS_3), { ...visit(uuid(2), "example.com", HOURS_3), consentPeriod: null }] })))
        .toEqual(["stored", "stored"]);
      await breakConsent();
      expect(outcomes(await send({ events: [visit(uuid(3), "example.com", HOURS_3), visit(uuid(4), "example.com", MINUTES_30)] })))
        .toEqual([ENDED, "stored"]);
    });

    it("tells nothing else about an event from an earlier period", async () => {
      const { old } = await breakConsent();
      vi.stubEnv("SITE_NAMES_ENABLED", "");
      const wrong = [visit(uuid(1)), visit(uuid(2), "https://example.com/path"), lock(uuid(3), { mode: "other" }), visit(uuid(4), "example.com", "2026-12-01T05:00:00.000Z")];
      expect(outcomes(await send({ events: wrong.map((e) => ({ ...e, consentPeriod: old })) }))).toEqual([ENDED, ENDED, ENDED, ENDED]);
    });

    it("answers an event that was stored before the withdrawal as stored, so the phone can delete it", async () => {
      const early = visit(uuid(1), "example.com", HOURS_3);
      await send({ events: [early] });
      const { old } = await breakConsent();
      expect(outcomes(await send({ events: [{ ...early, consentPeriod: old }] }))).toEqual(["duplicate"]);
      expect(await state()).toEqual({ raw: 1, visits: 1, receipts: 1 });
    });

    it("still counts the gap numbers when every event is refused", async () => {
      const { old } = await breakConsent();
      const reply = await send({ events: [{ ...visit(uuid(1)), consentPeriod: old }], counters: { seq: 1, ...ZERO, droppedUrl: 2 } });
      expect(reply).toMatchObject({ accepted: 0, counters: { seq: 1, outcome: "applied" } });
      expect(await gap()).toMatchObject({ droppedUrl: 2n });
    });
  });

  it("without consent nothing is written and no earlier answer is given", async () => {
    await send({ events: [visit(URL_ID)] });
    await prisma.consentRecord.updateMany({ where: { childId: ids.child }, data: { revokedAt: NOW } });
    const res = await post({ events: [visit(URL_ID), visit(uuid(2))], counters: { seq: 1, ...ZERO } });
    expect(res.statusCode).toBe(428);
    expect(res.body).not.toContain(URL_ID);
    expect(await state()).toEqual({ raw: 1, visits: 1, receipts: 1 });
    expect(await gap()).toBeNull();
  });

  it("only the phone itself may write its row", async () => {
    const body = { events: [visit(URL_ID)] };
    const sibling = await prisma.device.create({
      data: { childId: ids.child, platform: "android", model: "Second Phone", osVersion: "15", pairedAt: NOW },
    });
    expect((await post(body, sibling.id)).statusCode).toBe(403);
    const parent = await prisma.parent.findFirstOrThrow({ where: { familyId: ids.family } });
    expect((await post(body, ids.device, authHeader(app, ids.family, parent.id))).statusCode).toBe(403);
    expect((await post(body, ids.device, {})).statusCode).toBe(401);
    expect(await prisma.activityEventReceipt.count({ where: { deviceId: { in: [ids.device, sibling.id] } } })).toBe(0);
  });

  it("answers 404 and stores nothing while it is switched off", async () => {
    for (const off of ["", "0", "true"]) {
      vi.stubEnv("ACTIVITY_V2_ENABLED", off);
      expect((await post({ events: [visit(URL_ID)] })).statusCode).toBe(404);
    }
    expect(await state()).toEqual({ raw: 0, visits: 0, receipts: 0 });
  });

  it("the cleanup removes every old receipt over several batches and keeps the rest", async () => {
    const old = new Date(NOW.getTime() - 8 * DAY - 1);
    await prisma.activityEventReceipt.createMany({
      data: Array.from({ length: 7 }, (_, i) => ({
        deviceId: ids.device, eventId: uuid(i), outcome: "discarded", reason: "stale", createdAt: i < 5 ? old : new Date(old.getTime() + 1),
      })),
    });
    await purgeActivityReceipts(NOW, 2);
    expect((await prisma.activityEventReceipt.findMany({ where: { deviceId: ids.device }, orderBy: { eventId: "asc" } })).map((r) => r.eventId))
      .toEqual([uuid(5), uuid(6)]);
  });

  it("receipts and gap numbers go with the child, and with the phone alone", async () => {
    await send({ events: [visit(URL_ID)], counters: { seq: 1, ...ZERO } });
    const second = await prisma.device.create({
      data: { childId: ids.child, platform: "android", model: "Second Phone", osVersion: "15", pairedAt: NOW },
    });
    await recordActivityV2({ id: second.id, childId: ids.child }, activityV2Schema.parse(F0), NOW);
    const left = async (deviceId: string) => [
      await prisma.activityEventReceipt.count({ where: { deviceId } }), await prisma.activityGapCounter.count({ where: { deviceId } }),
    ];
    await prisma.device.delete({ where: { id: second.id } });
    expect(await left(second.id)).toEqual([0, 0]);
    expect(await left(ids.device)).toEqual([1, 1]);
    await eraseChildData(ids.child, 60);
    expect(await left(ids.device)).toEqual([0, 0]);
  });
});
