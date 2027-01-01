import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, deviceHeader } from "./helpers.js";

/**
 * Uploads carry a reference to the family's settings period: the whole way on real PostgreSQL, from the parent's own
 * buttons to the stored rows. All data is made up. Runs in its own schema of the loopback, trust-only `osra_test_*`
 * database CI provides.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "consent_period";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The settings period tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (target) target.searchParams.set("schema", SCHEMA);
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const { signV2 } = await import("../src/lib/internalAuth.js");
const { prisma } = await import("../src/db.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { rulesRoutes } = await import("../src/routes/rules.js");
const { socialRoutes } = await import("../src/routes/social.js");
const { locationRoutes } = await import("../src/routes/location.js");
const { alertsRoutes } = await import("../src/routes/alerts.js");
const { deviceRoutes } = await import("../src/routes/devices.js");
const { contentRoutes } = await import("../src/routes/content.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { issueContextReceipt } = await import("../src/lib/socialMessageContext.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const HOUR = 3_600_000;
const ago = (hours: number) => new Date(Date.now() - hours * HOUR);
const ENDED = "consent_period_ended";
const KEY = "device-key-period";

describeDatabase("uploads and the settings period on real PostgreSQL", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let familyId: string;
  let ownerId: string;
  let childId: string;
  let deviceId: string;

  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      shell: process.platform === "win32",
      maxBuffer: 4 * 1024 * 1024,
    });
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  beforeAll(async () => {
    vi.stubEnv("AI_ENGINE_URL", "");
    app = await buildApp(async (instance) => {
      await instance.register(familyRoutes, { prefix: "/v1/family" });
      await instance.register(rulesRoutes, { prefix: "/v1/rules" });
      await instance.register(socialRoutes, { prefix: "/v1/social" });
      await instance.register(locationRoutes, { prefix: "/v1/location" });
      await instance.register(alertsRoutes, { prefix: "/v1/alerts" });
      await instance.register(deviceRoutes, { prefix: "/v1/devices" });
      await instance.register(contentRoutes, { prefix: "/v1/content" });
    }, "");
  });
  afterAll(async () => {
    vi.unstubAllEnvs();
    await app?.close();
  });

  beforeEach(async () => {
    familyId = (await prisma.family.create({ data: { name: "Settings period test", region: "OTHER", timezone: "UTC" } })).id;
    ownerId = (await prisma.parent.create({
      data: { familyId, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    })).id;
    ({ childId, deviceId } = await addChild(ago(72)));
  });

  async function addChild(grantedAt: Date, expiresAt: Date | null = null) {
    const child = await prisma.child.create({ data: { familyId, displayName: "Synthetic", birthYear: 2012 } });
    await prisma.ruleSet.create({ data: { ...defaultRuleSetRow(child.id), socialMonitoring: { call_text_list: true } } });
    await prisma.consentRecord.create({ data: { childId: child.id, parentId: ownerId, method: "sms_plus", jurisdiction: "OTHER", grantedAt, expiresAt } });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test phone", osVersion: "15", internalSecret: KEY, pairedAt: grantedAt },
    });
    return { childId: child.id, deviceId: device.id };
  }

  const parent = () => authHeader(app, familyId, ownerId);
  const phone = () => deviceHeader(app, { deviceId, childId, familyId });
  /** Each withdrawal tells the parents once. That alert is taken away here: the rows below count what the phone sent. */
  const withdraw = async () => {
    expect((await app.inject({ method: "POST", url: `/v1/family/children/${childId}/consent/revoke`, headers: parent() })).statusCode).toBe(200);
    await (await import("../src/lib/consentWithdrawn.js")).settleConsentWithdrawnNotices();
    const told = await prisma.alert.deleteMany({ where: { childId, metadata: { path: ["type"], equals: "consent_withdrawn" } } });
    expect(told.count).toBe(1);
  };
  const grant = async (jurisdiction = "OTHER") =>
    expect((await app.inject({
      method: "POST", url: `/v1/family/children/${childId}/consent`, headers: parent(), payload: { method: "sms_plus", jurisdiction, childAgreed: true },
    })).statusCode).toBe(201);
  const reference = async () => {
    const res = await app.inject({ method: "GET", url: `/v1/rules/${childId}`, headers: phone() });
    expect(res.statusCode).toBe(200);
    return res.json().consentPeriod as string;
  };
  const signedScan = (body: Record<string, unknown>) => {
    const raw = JSON.stringify(body);
    return app.inject({
      method: "POST", url: "/v1/social/scan", payload: raw,
      headers: { "content-type": "application/json", "x-device-id": deviceId, ...signV2(KEY, raw), "x-osra-client": "child-android/1.2.0+2132 (full)" },
    });
  };
  const line = (consentPeriod?: string | null) => ({
    childId, deviceId, app: "whatsapp", contact: "Test sender", text: "you should kill yourself", source: "screen",
    ...(consentPeriod === undefined ? {} : { consentPeriod }),
  });
  const ping = (timestamp: Date | undefined, consentPeriod?: string, lat = 25) => ({ lat, lng: 55, timestamp: timestamp?.toISOString(), consentPeriod });
  const sendPings = (...pings: object[]) =>
    app.inject({ method: "POST", url: "/v1/location/ping", headers: phone(), payload: { childId, deviceId, pings } });
  const call = (ts: Date | undefined, consentPeriod?: string, durationSec = 0) => ({ type: "call", ts: ts?.toISOString(), consentPeriod, payload: { direction: "in", durationSec } });
  const sendEvents = (...events: object[]) =>
    app.inject({ method: "POST", url: `/v1/devices/${deviceId}/activity`, headers: phone(), payload: { events } });
  const usage = (windowId: string, start: Date, consentPeriod?: string) => ({
    windowId, startedAt: start.toISOString(), endedAt: new Date(start.getTime() + 600_000).toISOString(),
    childLocalDate: start.toISOString().slice(0, 10), totalMinutes: 10, consentPeriod,
  });
  const telemetry = (payload: object) =>
    app.inject({ method: "POST", url: `/v1/devices/${deviceId}/telemetry`, headers: phone(), payload });

  it("gives the phone a reference that a renewal keeps and a withdrawal with a new consent changes", async () => {
    const first = await reference();
    expect(first).toMatch(/^[\w-]{43}$/);
    await grant();
    expect(await reference()).toBe(first);
    await withdraw();
    await grant();
    expect(await reference()).not.toBe(first);
    // A parent's own read of the rules doesn't carry it.
    expect((await app.inject({ method: "GET", url: `/v1/rules/${childId}`, headers: parent() })).body).not.toContain("consentPeriod");
  });

  it("refuses a line from before the withdrawal and stores the fresh one of the same upload", async () => {
    const old = await reference();
    await withdraw();
    await grant();
    // The phone has not read the new rules yet: the old reference is still what it sends.
    const res = await signedScan({ items: [line(old), line(await reference()), line(old)] });
    expect(res.statusCode).toBe(200);
    expect(res.json().results).toEqual([{ ok: false, reason: ENDED }, expect.objectContaining({ ok: true, flagged: true }), { ok: false, reason: ENDED }]);
    // Mutant: a check after the write still stores the old line.
    expect(await prisma.socialEvent.count({ where: { childId } })).toBe(1);
    const single = await signedScan(line(old));
    expect(single.statusCode).toBe(403);
    expect(single.json()).toEqual({ error: ENDED });
  });

  it("answers that consent is missing first, before it looks at the reference", async () => {
    const old = await reference();
    await withdraw();
    const res = await signedScan({ items: [line(old)] });
    expect(res.json().results).toEqual([{ ok: false, reason: "parental_consent_required" }]);
    expect((await sendPings(ping(ago(1), old))).statusCode).toBe(428);
    expect((await sendEvents(call(ago(1), old))).statusCode).toBe(428);
  });

  it("refuses another child's reference", async () => {
    const mine = { childId, deviceId };
    ({ childId, deviceId } = await addChild(ago(72)));
    const other = await reference();
    ({ childId, deviceId } = mine);
    expect((await signedScan({ items: [line(other)] })).json().results).toEqual([{ ok: false, reason: ENDED }]);
    expect(await prisma.socialEvent.count({ where: { childId } })).toBe(0);
  });

  it("starts again when consent ran out, and when the family's region changed", async () => {
    ({ childId, deviceId } = await addChild(ago(72), new Date(Date.now() + HOUR)));
    const first = await reference();
    await prisma.consentRecord.updateMany({ where: { childId }, data: { expiresAt: ago(1) } });
    await grant();
    const second = await reference();
    expect(second).not.toBe(first);
    expect((await signedScan({ items: [line(first)] })).json().results).toEqual([{ ok: false, reason: ENDED }]);
    await prisma.family.update({ where: { id: familyId }, data: { region: "EU" } });
    await grant("EU");
    expect(await reference()).not.toBe(second);
    expect((await signedScan({ items: [line(second)] })).json().results).toEqual([{ ok: false, reason: ENDED }]);
    expect(await prisma.socialEvent.count({ where: { childId } })).toBe(0);
  });

  it("gives three references to a family that moves away and back", async () => {
    const move = async (region: string) => {
      await prisma.family.update({ where: { id: familyId }, data: { region } });
      await grant(region);
      return reference();
    };
    const home = await reference();
    const away = await move("EU");
    const back = await move("OTHER");
    expect(new Set([home, away, back]).size).toBe(3);
    const res = await signedScan({ items: [line(home), line(away), line(back)] });
    expect(res.json().results).toEqual([{ ok: false, reason: ENDED }, { ok: false, reason: ENDED }, expect.objectContaining({ ok: true })]);
    // Without a reference, the time decides: a position from home before the move is refused too.
    expect((await sendPings(ping(ago(24)), ping(new Date()))).json()).toMatchObject({ count: 1, refused: 1 });
  });

  it("accepts a line without a reference, as before", async () => {
    await withdraw();
    await grant();
    const res = await signedScan({ items: [line(), line(null)] });
    expect(res.json().results).toEqual([expect.objectContaining({ ok: true }), expect.objectContaining({ ok: true })]);
  });

  it("leaves out positions from the earlier period and stores the others, with a final answer", async () => {
    const old = await reference();
    await withdraw();
    await grant();
    const now = await reference();
    const fresh = new Date();
    const res = await sendPings(ping(ago(2), undefined, 1), ping(fresh, undefined, 2), ping(fresh, old, 3), ping(ago(2), now, 4), ping(undefined, undefined, 5));
    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({ count: 3, refused: 2, refusedReasons: { [ENDED]: 2 } });
    // Mutant: ignoring the reference stores 3 and drops 4, which the counts alone don't show.
    const stored = await prisma.locationPing.findMany({ where: { childId }, orderBy: { lat: "asc" } });
    expect(stored.map((p) => p.lat)).toEqual([2, 4, 5]);
    // Mutant: a 4xx makes the phone send the same positions again.
    const none = await sendPings(ping(ago(3)), ping(ago(2)));
    expect(none.statusCode).toBe(200);
    expect(none.json()).toEqual({ ping: null, pings: [], count: 0, refused: 2, refusedReasons: { [ENDED]: 2 } });
    expect(await prisma.locationPing.count({ where: { childId } })).toBe(3);
  });

  it("sends no place alert for a position from the earlier period", async () => {
    await prisma.geofence.create({ data: { childId, label: "Test place", lat: 25, lng: 55, radiusM: 200 } });
    await prisma.locationPing.create({ data: { childId, deviceId, lat: 26, lng: 56, accuracyM: 5, timestamp: ago(4) } });
    await withdraw();
    await grant();
    await sendPings(ping(ago(2)));
    expect(await prisma.alert.count({ where: { childId } })).toBe(0);
    // The same position from the current period does announce the arrival.
    await sendPings(ping(new Date()));
    expect(await prisma.alert.count({ where: { childId } })).toBe(1);
  });

  it("leaves out activity from the earlier period and stores the rest", async () => {
    const old = await reference();
    await withdraw();
    await grant();
    const fresh = new Date();
    const res = await sendEvents(call(ago(2), undefined, 1), call(fresh, undefined, 2), call(fresh, old, 3), call(ago(2), await reference(), 4), call(undefined, undefined, 5));
    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({ accepted: 3, refused: 2, refusedReasons: { [ENDED]: 2 } });
    const stored = await prisma.activityEvent.findMany({ where: { childId } });
    expect(stored.map((e) => (e.payload as { durationSec: number }).durationSec).sort()).toEqual([2, 4, 5]);
  });

  it("leaves out usage from the earlier period, and never counts the top-level minutes in its place", async () => {
    const old = await reference();
    await prisma.consentRecord.updateMany({ where: { childId }, data: { revokedAt: ago(5) } });
    await prisma.consentRecord.create({ data: { childId, parentId: ownerId, method: "sms_plus", jurisdiction: "OTHER", grantedAt: ago(4) } });
    const res = await telemetry({ totalMinutes: 30, usageWindows: [usage("a", ago(6)), usage("b", ago(2)), usage("c", ago(1), old)] });
    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({ accepted: true, refused: 2, refusedReasons: { [ENDED]: 2 } });
    const stored = () => prisma.usageTelemetryWindow.findMany({ where: { deviceId }, select: { windowId: true } });
    expect(await stored()).toEqual([{ windowId: "b" }]);
    const minutes = async () => JSON.stringify(await prisma.appUsageDaily.findMany({ where: { childId } }));
    const before = await minutes();
    // Mutant: an emptied list falls back to `totalMinutes`, which holds the refused minutes.
    expect((await telemetry({ totalMinutes: 30, usageWindows: [usage("d", ago(6))] })).json()).toMatchObject({ refused: 1 });
    expect(await stored()).toEqual([{ windowId: "b" }]);
    expect(await minutes()).toBe(before);
  });

  it("stores positions, calls and texts once when the phone sends them again after a lost answer", async () => {
    const at = ago(1);
    const pings = [ping(at), ping(new Date(at.getTime() + 1000), undefined, 26)];
    const events = [
      call(at, undefined, 30),
      { type: "sms", ts: at.toISOString(), payload: { number: "+971500000000", bodyPreview: "first" } },
    ];
    expect((await sendPings(...pings)).json().count).toBe(2);
    expect((await sendEvents(...events)).statusCode).toBe(202);
    const again = await sendPings(...pings, ping(at, undefined, 27));
    expect([again.statusCode, again.json().count]).toEqual([201, 1]);
    const onlyOld = await sendPings(...pings);
    expect([onlyOld.statusCode, onlyOld.json()]).toEqual([200, { ping: null, pings: [], count: 0 }]);
    // Same moment, other content: a second text, and a call of another length.
    const more = [call(at, undefined, 31), { type: "sms", ts: at.toISOString(), payload: { number: "+971500000000", bodyPreview: "second" } }];
    expect((await sendEvents(...events, ...more)).statusCode).toBe(202);
    expect((await sendEvents(...events, ...more)).json()).toEqual({ accepted: 4 });
    expect(await prisma.locationPing.count({ where: { childId } })).toBe(3);
    expect(await prisma.activityEvent.count({ where: { childId } })).toBe(4);

    // Another phone of the same child, at the same moment.
    const other = await prisma.device.create({
      data: { childId, platform: "android", model: "Second", osVersion: "15", internalSecret: "other-key", pairedAt: ago(72) },
    });
    const first = deviceId;
    deviceId = other.id;
    expect((await sendPings(pings[0])).json().count).toBe(1);
    expect((await sendEvents(events[0])).statusCode).toBe(202);
    deviceId = first;
    expect(await prisma.activityEvent.count({ where: { childId } })).toBe(5);
  });

  describe("two uploads at the same moment", () => {
    const waiting = async () => {
      const [{ n }] = await prisma.$queryRaw<{ n: number }[]>`
        SELECT count(*)::int AS n FROM pg_stat_activity
        WHERE wait_event_type = 'Lock' AND datname = current_database()`;
      return n;
    };

    /** Nothing can be written to the table until every request waits, for the table or for the other one. Reads go on. */
    async function together<R>(table: "LocationPing" | "ActivityEvent", ...sends: Array<() => PromiseLike<R>>): Promise<R[]> {
      let answers!: Promise<R[]>;
      await prisma.$transaction(async (tx) => {
        await tx.$executeRawUnsafe(`LOCK TABLE "${table}" IN SHARE MODE`);
        answers = Promise.all(sends.map((send) => send()));
        await vi.waitFor(async () => expect(await waiting()).toBeGreaterThanOrEqual(sends.length), { timeout: 4_000, interval: 20 });
      }, { timeout: 6_000 });
      return answers;
    }

    it("stores equal positions once and announces the arrival once", async () => {
      await prisma.geofence.create({ data: { childId, label: "Test place", lat: 25, lng: 55, radiusM: 200 } });
      await sendPings(ping(ago(2), undefined, 26));
      const pings = [ping(ago(1.1), undefined, 26), ping(ago(1))];
      const answers = await together("LocationPing", () => sendPings(...pings), () => sendPings(...pings));
      expect(answers.map((a) => [a.statusCode, a.json().count]).sort()).toEqual([[200, 0], [201, 2]]);
      expect(await prisma.locationPing.count({ where: { childId } })).toBe(3);
      expect(await prisma.alert.count({ where: { childId } })).toBe(1);
    });

    it.each(["default", "parent"])("stores equal calls, texts and used minutes once (time zone: %s)", async (timezoneSource) => {
      await prisma.family.update({ where: { id: familyId }, data: { timezoneSource } });
      const ts = new Date().toISOString();
      const events = [
        call(ago(1), undefined, 30),
        { type: "sms", ts, payload: { number: "+971500000000", bodyPreview: "first" } },
        { type: "app_usage", ts, payload: { app: "com.example.game", minutes: 7 } },
      ];
      const answers = await together("ActivityEvent", () => sendEvents(...events), () => sendEvents(...events));
      expect(answers.map((a) => [a.statusCode, a.json()])).toEqual([[202, { accepted: 3 }], [202, { accepted: 3 }]]);
      expect(await prisma.activityEvent.count({ where: { childId } })).toBe(3);
      const daily = await prisma.appUsageDaily.findMany({ where: { childId } });
      const local = await prisma.appUsageLocalDaily.findMany({ where: { childId } });
      expect([daily.map((d) => d.minutes), local.map((d) => d.activityMinutes)])
        .toEqual(timezoneSource === "default" ? [[7], []] : [[], [7]]);
    });

    it("stores both when they differ, and judges the second one against the first", async () => {
      await prisma.geofence.create({ data: { childId, label: "Test place", lat: 25, lng: 55, radiusM: 200 } });
      await sendPings(ping(ago(3), undefined, 26));
      await together("LocationPing", () => sendPings(ping(ago(2))), () => sendPings(ping(ago(1))));
      expect(await prisma.locationPing.count({ where: { childId } })).toBe(3);
      expect(await prisma.alert.count({ where: { childId } })).toBe(1);
      await together("ActivityEvent", () => sendEvents(call(ago(2))), () => sendEvents(call(ago(1))));
      expect(await prisma.activityEvent.count({ where: { childId } })).toBe(2);
    });

    it("doesn't let one phone wait for another", async () => {
      const mine = deviceId;
      const other = await prisma.device.create({
        data: { childId, platform: "android", model: "Second", osVersion: "15", internalSecret: "other-key", pairedAt: ago(72) },
      });
      let slow!: Promise<{ statusCode: number }[]>;
      await prisma.$transaction(async (tx) => {
        // The second phone's upload stops in the middle: its rows point to a device that is being changed.
        await tx.$executeRaw`SELECT 1 FROM "Device" WHERE id = ${other.id} FOR UPDATE`;
        deviceId = other.id;
        slow = Promise.all([sendPings(ping(ago(1)))]);
        deviceId = mine;
        await vi.waitFor(async () => expect(await waiting()).toBeGreaterThanOrEqual(1), { timeout: 4_000, interval: 20 });
        expect((await sendPings(ping(ago(1)))).statusCode).toBe(201);
        expect((await sendEvents(call(ago(1)))).statusCode).toBe(202);
      }, { timeout: 12_000 });
      expect((await slow)[0].statusCode).toBe(201);
    });

    it("asks the phone to send again when the other upload takes too long", async () => {
      await prisma.$transaction(async (tx) => {
        await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${`device-upload:${deviceId}`}))`;
        const answers = await Promise.all([sendPings(ping(ago(1))), sendEvents(call(ago(1)))]);
        // Mutant: without the database's own limit both wait for as long as the other upload takes.
        expect(answers.map((a) => a.statusCode)).toEqual([503, 503]);
      }, { timeout: 15_000 });
      expect((await sendPings(ping(ago(1)))).statusCode).toBe(201);
    }, 20_000);
  });

  it("keeps every event without a time of its own", async () => {
    await sendEvents(call(undefined), call(undefined));
    await sendEvents(call(undefined));
    expect(await prisma.activityEvent.count({ where: { childId } })).toBe(3);
  });

  it("keeps everything after a renewal without a break, and in a first period with a slow clock", async () => {
    const old = await reference();
    await grant();
    expect((await sendPings(ping(ago(48)), ping(ago(1000)), ping(ago(1), old))).json()).toMatchObject({ count: 3 });
    expect((await sendEvents(call(ago(48)), call(ago(1000)), call(ago(1), old))).json()).toEqual({ accepted: 3 });
    expect((await signedScan({ items: [line(old)] })).json().results).toEqual([expect.objectContaining({ ok: true })]);
  });

  describe("searches, videos, site visits, alerts and message context", () => {
    afterEach(() => {
      vi.unstubAllEnvs();
      vi.stubEnv("AI_ENGINE_URL", "");
    });
    const signed = (url: string, body: Record<string, unknown>) => {
      const raw = JSON.stringify(body);
      return app.inject({
        method: "POST", url, payload: raw,
        headers: { "content-type": "application/json", ...phone(), "x-device-id": deviceId, ...signV2(KEY, raw) },
      });
    };
    const search = (extra: object = {}) => signed("/v1/content/search-event", { childId, deviceId, engine: "google", query: "how to kill myself", ...extra });
    const video = (extra: object = {}) =>
      signed("/v1/content/youtube-watch", { childId, deviceId, videoId: "test-video", title: "how to kill myself", channel: "Test", ...extra });
    const alert = (category: string, extra: object = {}) =>
      signed("/v1/alerts/internal", { childId, deviceId, severity: "warning", category, title: "Test", body: "Test", ...extra });
    const stored = async () => [
      await prisma.socialEvent.count({ where: { childId } }), await prisma.alert.count({ where: { childId } }), await prisma.aiScanUsage.count({ where: { familyId } }),
    ];
    const breakConsent = async () => {
      const before = await reference();
      await withdraw();
      await grant();
      const now = await reference();
      expect(now).not.toBe(before);
      return { before, now };
    };

    it.each([["a search", search], ["a video", video]])("refuses %s from the earlier period before it is looked at", async (_name, send) => {
      const { before, now } = await breakConsent();
      const old = await send({ consentPeriod: before });
      expect([old.statusCode, old.json()]).toEqual([403, { error: ENDED }]);
      expect(await stored()).toEqual([0, 0, 0]);

      expect((await send({ consentPeriod: now })).statusCode).toBe(201);
      expect((await stored()).slice(0, 2)).toEqual([1, 1]);
    });

    it.each([["a search", search], ["a video", video]])("judges %s without a reference by its own time, and accepts it with neither", async (_name, send) => {
      await breakConsent();
      expect((await send({ timestamp: ago(3).toISOString() })).json()).toEqual({ error: ENDED });
      expect(await stored()).toEqual([0, 0, 0]);
      expect((await send({ timestamp: new Date(Date.now() + 1000).toISOString() })).statusCode).toBe(201);
      expect((await send({ timestamp: "not a time" })).statusCode).toBe(201);
      expect((await send({ consentPeriod: null })).statusCode).toBe(201);
      expect((await send()).statusCode).toBe(201);
    });

    it("judges a search without a reference by when the phone read it", async () => {
      await breakConsent();
      expect((await search({ capturedAgoMs: 60 * 60_000 })).json()).toEqual({ error: ENDED });
      expect(await stored()).toEqual([0, 0, 0]);
      expect((await search({ capturedAgoMs: 0 })).statusCode).toBe(201);
    });

    it("lets the reference decide alone, whatever the phone's clock says", async () => {
      const { before, now } = await breakConsent();
      expect((await search({ consentPeriod: now, timestamp: ago(1000).toISOString() })).statusCode).toBe(201);
      expect((await search({ consentPeriod: before, timestamp: new Date().toISOString() })).statusCode).toBe(403);
    });

    it("answers that consent is missing first", async () => {
      const before = await reference();
      await withdraw();
      for (const res of [await search({ consentPeriod: before }), await video({ consentPeriod: before }), await alert("web_threat", { consentPeriod: before })]) {
        expect(res.statusCode).toBe(428);
      }
    });

    it.each(["web_threat", "app_blocked", "helpline_visit", "geofence", "screen_time_exceeded", "app_first_used", "install_request", "unknown_contact"])(
      "refuses a %s alert from the earlier period and raises a fresh one", async (category) => {
        const { before, now } = await breakConsent();
        const old = await alert(category, { consentPeriod: before, dedupeKey: "same-key" });
        expect([old.statusCode, old.json()]).toEqual([403, { error: ENDED }]);
        expect(await prisma.alert.count({ where: { childId } })).toBe(0);
        expect((await alert(category, { consentPeriod: now, dedupeKey: "same-key" })).statusCode).toBeLessThan(300);
        expect((await alert(category)).statusCode).toBeLessThan(300);
        expect(await prisma.alert.count({ where: { childId } })).toBeGreaterThan(0);
      });

    it.each(["sos", "tamper", "vpn_detected", "update_declined"])("never holds back a %s alert, which is about safety or the phone itself", async (category) => {
      const { before } = await breakConsent();
      expect((await alert(category, { consentPeriod: before })).statusCode).toBe(201);
      expect(await prisma.alert.count({ where: { childId, category: category as "sos" } })).toBe(1);
    });

    describe("an alert that the phone captured in the present period under the earlier reference", () => {
      const MIN = 60_000;
      /** The present period began `minutes` ago, after a pause of ten minutes. */
      const renewed = async (minutes: number) => {
        const before = await reference();
        await withdraw();
        await grant();
        const start = new Date(Date.now() - minutes * MIN);
        await prisma.consentRecord.updateMany({ where: { childId, revokedAt: null }, data: { grantedAt: start } });
        await prisma.consentRecord.updateMany({
          where: { childId, revokedAt: { not: null } }, data: { revokedAt: new Date(start.getTime() - 10 * MIN) },
        });
        await prisma.child.update({ where: { id: childId }, data: { protectionRestartedAt: start } });
        return { before, start };
      };
      const send = (category: string, consentPeriod: string, capturedAgoMs?: unknown) =>
        alert(category, { consentPeriod, capturedAgoMs, dedupeKey: crypto.randomUUID(), metadata: category === "helpline_visit" ? { serviceId: "test" } : { packageId: "test.app" } });

      it.each(["helpline_visit", "install_request"])("takes %s two minutes after the start and refuses it a second earlier", async (category) => {
        const { before, start } = await renewed(30);
        const edge = () => Date.now() - start.getTime() - 2 * MIN;
        const early = await send(category, before, edge() + 1000);
        expect([early.statusCode, early.json()]).toEqual([403, { error: ENDED }]);
        // Between the withdrawal and the new consent, and long before.
        expect((await send(category, before, 35 * MIN)).statusCode).toBe(403);
        expect((await send(category, before, 24 * HOUR)).statusCode).toBe(403);
        expect(await prisma.alert.count({ where: { childId } })).toBe(0);
        const late = await send(category, before, edge() - 1000);
        expect(late.statusCode, late.body).toBeLessThan(300);
        expect(await prisma.alert.count({ where: { childId } })).toBe(1);
      });

      it("refuses a visit from before the start that needed a minute and a half on a slow connection", async () => {
        const { before, start } = await renewed(30);
        // Captured a minute before the start. The phone measured, then the request travelled.
        const measured = Date.now() - 90_000 - (start.getTime() - MIN);
        expect((await send("helpline_visit", before, measured)).statusCode).toBe(403);
      });

      it.each([undefined, null, -1, 1.5, "60000", {}, Number.MAX_SAFE_INTEGER, 1e300])("reads %s as no value", async (value) => {
        const { before } = await renewed(30);
        expect((await send("helpline_visit", before, value)).statusCode).toBe(403);
      });

      it.each(["web_threat", "app_blocked", "app_first_used", "unknown_contact", "geofence", "screen_time_exceeded"])(
        "keeps refusing %s, whatever it sends", async (category) => {
          const { before } = await renewed(30);
          expect((await send(category, before, 0)).statusCode).toBe(403);
        },
      );

      it("answers that consent is missing first", async () => {
        const before = await reference();
        await withdraw();
        expect((await send("helpline_visit", before, 0)).statusCode).toBe(428);
      });
    });

    it("doesn't let the reference hold back a ring report", async () => {
      const { before } = await breakConsent();
      const ring = await prisma.deviceCommand.create({ data: { deviceId, type: "ring", expiresAt: new Date(Date.now() + HOUR) } });
      expect((await alert("ring", { consentPeriod: before, metadata: { ringId: ring.id, state: "timed_out" } })).statusCode).toBe(201);
    });

    it("refuses a visit to a suggestive site from the earlier period", async () => {
      vi.stubEnv("SITE_NAMES_ENABLED", "true");
      vi.stubEnv("SUGGESTIVE_SITE_ALERTS_ENABLED", "true");
      const { before, now } = await breakConsent();
      const visit = (consentPeriod?: string | null) => signed(`/v1/devices/${deviceId}/suggestive-site-visit`, { domain: "example.com", consentPeriod });
      const old = await visit(before);
      expect([old.statusCode, old.json()]).toEqual([403, { error: ENDED }]);
      for (const ok of [now, null, undefined]) expect((await visit(ok)).statusCode).toBe(202);
      await withdraw();
      expect((await visit(before)).statusCode).toBe(428);
    });

    it("adds no lines around a message to an event from the earlier period", async () => {
      vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "staging");
      vi.stubEnv("SOCIAL_MESSAGE_CONTEXT_ENABLED", "true");
      const flagged = () => prisma.socialEvent.create({ data: { childId, app: "whatsapp", contact: "Test", severity: "warning", previewCipher: "", concernTypes: [] } });
      const context = (eventId: string, consentPeriod?: string) => signed("/v1/social/context", {
        deviceId, receipt: issueContextReceipt({ eventId, childId, deviceId }), before: [{ direction: "inbound", text: "made-up line" }], consentPeriod,
      });
      const hasLines = async (id: string) => (await prisma.socialEvent.findUniqueOrThrow({ where: { id } })).contextCipher !== null;
      await prisma.ruleSet.update({ where: { childId }, data: { socialMonitoring: { whatsapp: true } } });
      const old = await flagged();
      const { before, now } = await breakConsent();
      const fresh = await flagged();

      for (const [id, ref] of [[old.id, before], [old.id, undefined], [old.id, now], [fresh.id, before]] as const) {
        const res = await context(id, ref);
        expect([res.statusCode, res.json()]).toEqual([403, { error: ENDED }]);
      }
      expect([await hasLines(old.id), await hasLines(fresh.id)]).toEqual([false, false]);
      expect((await context(fresh.id, now)).json()).toMatchObject({ ok: true });
      expect((await context(fresh.id)).statusCode).toBe(200);
      expect(await hasLines(fresh.id)).toBe(true);
    });
  });

  describe("a pause by the age and time zone rule, with consent valid all the time", () => {
    // Made up: 12 years old. Open in Europe, closed as soon as a zone says US.
    const twelve = () => new Date(Date.UTC(new Date().getUTCFullYear() - 12, 0, 1));
    const zone = async (timezone: string, confirmEndsProtection?: boolean) =>
      expect((await app.inject({
        method: "PATCH", url: "/v1/family/me", headers: parent(), payload: { timezone, confirmEndsProtection },
      })).statusCode).toBe(200);
    const close = async () => {
      await zone("America/New_York", true);
      expect((await app.inject({ method: "GET", url: `/v1/rules/${childId}`, headers: phone() })).statusCode).toBe(428);
    };
    const open = () => zone("Europe/Paris");
    const refusedAll = (n: number) => ({ refused: n, refusedReasons: { [ENDED]: n } });

    beforeEach(async () => {
      vi.stubEnv("NODE_ENV", "production");
      vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
      vi.stubEnv("VAULT_KEY", "made-up-key-for-this-test-only-0123456789");
      familyId = (await prisma.family.create({ data: { name: "Pause test", region: "EU", timezone: "Europe/Paris", timezoneSource: "parent" } })).id;
      ownerId = (await prisma.parent.create({
        data: { familyId, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
      })).id;
      ({ childId, deviceId } = await addChild(ago(72)));
      await prisma.child.update({ where: { id: childId }, data: { birthDate: twelve() } });
      await prisma.consentRecord.updateMany({ where: { childId }, data: { jurisdiction: "EU" } });
    });
    afterEach(() => {
      vi.unstubAllEnvs();
      vi.stubEnv("AI_ENGINE_URL", "");
    });

    it("refuses what was collected before and during the pause and accepts what comes after it", async () => {
      const before = await reference();
      await close();
      // While the child is closed nothing is accepted, whatever it carries.
      expect((await sendPings(ping(new Date(), before))).statusCode).toBe(428);
      await open();
      const after = await reference();
      expect(after).not.toBe(before);
      // An offline phone never heard of the pause: what it collected during it carries the reference from before.
      for (const wrongClock of [ago(1000), ago(0), new Date(Date.now() + 1000 * HOUR)]) {
        expect((await sendPings(ping(wrongClock, before), ping(wrongClock, before))).json()).toMatchObject({ count: 0, ...refusedAll(2) });
        expect((await sendEvents(call(wrongClock, before))).json()).toEqual({ accepted: 0, ...refusedAll(1) });
        expect((await sendPings(ping(wrongClock, after))).json()).toMatchObject({ count: 1 });
        expect((await sendEvents(call(wrongClock, after))).json()).toEqual({ accepted: 1 });
      }
      // Without a reference the time decides, as after a withdrawal.
      expect((await sendPings(ping(ago(24)), ping(new Date()))).json()).toMatchObject({ count: 1, ...refusedAll(1) });
    });

    it("gives three references around two pauses, and only the last one counts", async () => {
      const seen = [await reference()];
      for (let i = 0; i < 2; i++) {
        await close();
        await open();
        seen.push(await reference());
      }
      expect(new Set(seen).size).toBe(3);
      expect((await sendPings(...seen.map((r) => ping(new Date(), r)))).json()).toMatchObject({ count: 1, ...refusedAll(2) });
    });

    it("gives one new reference when consent is withdrawn and given again during the pause", async () => {
      const before = await reference();
      await close();
      await withdraw();
      await grant("EU");
      await open();
      const after = await reference();
      expect(after).not.toBe(before);
      expect(await reference()).toBe(after);
      expect((await sendPings(ping(new Date(), before), ping(new Date(), after))).json()).toMatchObject({ count: 1, ...refusedAll(1) });
    });

    it("keeps the reference when the zone changes and the child stays open", async () => {
      const before = await reference();
      await zone("Europe/Berlin");
      expect(await reference()).toBe(before);
    });

    it("doesn't bring an old reference back when a zone or a date hides the birthday that opened the child", async () => {
      const birthday = new Date(Date.now() - 48 * HOUR);
      const born = (years: number) => new Date(Date.UTC(birthday.getUTCFullYear() - years, birthday.getUTCMonth(), birthday.getUTCDate()));
      const hide = {
        zone: () => zone("Europe/Paris"),
        date: async () => expect((await app.inject({
          method: "PATCH", url: `/v1/family/children/${childId}`, headers: parent(), payload: { birthDate: born(15).toISOString().slice(0, 10) },
        })).statusCode).toBe(200),
      };
      for (const [name, act] of Object.entries(hide)) {
        await prisma.family.update({ where: { id: familyId }, data: { timezone: "Europe/Paris" } });
        await prisma.child.update({ where: { id: childId }, data: { birthDate: born(13), protectionRestartedAt: null } });
        const before = await reference();
        // Moved to the US while 12, and turned 13 there: nobody pressed anything.
        await prisma.family.update({ where: { id: familyId }, data: { timezone: "America/New_York" } });
        const opened = await reference();
        expect(opened, name).not.toBe(before);
        await act();
        expect(await reference(), name).toBe(opened);
      }
    });

    it("never holds an SOS back", async () => {
      const before = await reference();
      await close();
      await open();
      const raw = JSON.stringify({
        childId, deviceId, severity: "critical", category: "sos", title: "SOS", body: "Test", consentPeriod: before, metadata: { consentPeriod: before },
      });
      const res = await app.inject({
        method: "POST", url: "/v1/alerts/internal", payload: raw, headers: { "content-type": "application/json", "x-device-id": deviceId, ...signV2(KEY, raw) },
      });
      expect(res.statusCode).toBeLessThan(300);
      expect(await prisma.alert.count({ where: { childId, category: "sos" } })).toBe(1);
    });
  });
});
