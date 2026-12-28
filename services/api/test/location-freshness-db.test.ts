import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, deviceHeader } from "./helpers.js";

const schemaUrl = vi.hoisted(() => {
  const source = process.env.OSRA_TEST_DATABASE_URL;
  if (!source) {
    if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1") throw new Error("OSRA_TEST_DATABASE_URL is required");
    return undefined;
  }
  const url = new URL(source);
  if (!["127.0.0.1", "localhost", "[::1]"].includes(url.hostname) ||
      !/^\/osra_test_[a-z0-9_]+$/.test(url.pathname) || url.password) {
    throw new Error("Location tests require a dedicated trust-only osra_test_* database on loopback");
  }
  url.searchParams.set("schema", "location_1867");
  return url.toString();
});

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl ?? "postgresql://127.0.0.1/osra_test_unused" } } }) };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");
const { locationRoutes } = await import("../src/routes/location.js");
const run = promisify(execFile);
const dropSchema = () => prisma.$executeRaw`DROP SCHEMA IF EXISTS "location_1867" CASCADE`;

describe.skipIf(!schemaUrl)("location fix freshness on PostgreSQL (#1867)", () => {
  beforeAll(async () => {
    await dropSchema();
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await run(windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm", ...args] : args, {
        cwd: fileURLToPath(new URL("..", import.meta.url)),
        env: { ...process.env, DATABASE_URL: schemaUrl },
      });
  }, 120_000);

  afterAll(async () => {
    try {
      await dropSchema();
    } finally {
      await prisma.$disconnect();
    }
  });

  it("serializes concurrent retries and keeps the latest position ordered by fix time", async () => {
    const family = await prisma.family.create({ data: { name: "Synthetic location test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic Child", birthYear: 2015 } });
    const parent = await prisma.parent.create({
      data: { familyId: family.id, email: "location-fixture@example.test", passwordHash: "fixture", displayName: "Synthetic Parent" },
    });
    await prisma.consentRecord.create({
      data: { childId: child.id, parentId: parent.id, method: "fixture", jurisdiction: "EU" },
    });
    const makeDevice = () => prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Fixture", osVersion: "14", pairedAt: new Date() },
    });
    const [first, second] = await Promise.all([makeDevice(), makeDevice()]);
    const app = await buildApp(locationRoutes, "/v1/location");
    const point = { lat: 1, lng: 2, accuracyM: 5 };
    const fix = "2026-12-01T10:10:00.000Z";
    const older = "2026-12-01T10:05:00.000Z";
    const upload = (deviceId: string, timestamp?: string) => app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app, { deviceId, childId: child.id, familyId: family.id }),
      payload: { ...point, timestamp },
    });
    try {
      // Mutant: remove the device lock and concurrent requests can insert the same fix twice.
      const responses = await Promise.all(Array.from({ length: 10 }, () => upload(first.id, fix)));
      expect(responses.map((res) => res.statusCode).sort()).toEqual([...Array(9).fill(200), 201]);
      const rows = await prisma.locationPing.findMany({ where: { deviceId: first.id } });
      expect(rows).toHaveLength(1);
      expect(rows[0].receivedAt).toBeInstanceOf(Date);
      expect(rows[0].timestamp).toEqual(new Date(fix));
      expect(publishFamilyEvent).toHaveBeenCalledTimes(1);

      // Same fix time from a different device, then a late older fix from the first, both persist.
      expect((await upload(second.id, fix)).statusCode).toBe(201);
      expect((await upload(first.id, older)).statusCode).toBe(201);
      expect(await prisma.locationPing.count({ where: { childId: child.id } })).toBe(3);
      const latest = await app.inject({
        method: "GET",
        url: `/v1/location/${child.id}/latest`,
        headers: authHeader(app, family.id, parent.id),
      });
      expect(latest.statusCode).toBe(200);
      expect(latest.headers["cache-control"]).toBe("private, no-store");
      expect(latest.json().latest.timestamp).toBe(fix);

      // Pre-migration rows keep unknown arrival. A retry finds the retained row and doesn't
      // backfill or replace it. Untimed submissions still remain separate observations.
      const historical = await prisma.locationPing.create({
        data: { ...point, childId: child.id, deviceId: first.id, timestamp: new Date("2026-12-01T10:00:00Z") },
      });
      const retryHistorical = await upload(first.id, historical.timestamp.toISOString());
      expect([retryHistorical.statusCode, retryHistorical.json().count]).toEqual([200, 0]);
      expect(await prisma.locationPing.findMany({ where: { deviceId: first.id, timestamp: historical.timestamp } }))
        .toMatchObject([{ id: historical.id, receivedAt: null }]);
      const untimed = await Promise.all([upload(first.id), upload(first.id)]);
      expect(untimed.map((res) => res.statusCode)).toEqual([201, 201]);
      expect(untimed[0].json().ping.id).not.toBe(untimed[1].json().ping.id);
    } finally {
      await app.close();
    }
  }, 20_000);

  it("stores the most one upload may carry, and one crossing raises one alert however often it is sent", async () => {
    const family = await prisma.family.create({ data: { name: "Synthetic batch test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic Child", birthYear: 2015 } });
    const parent = await prisma.parent.create({
      data: { familyId: family.id, email: "location-batch@example.test", passwordHash: "fixture", displayName: "Synthetic Parent" },
    });
    await prisma.consentRecord.create({
      data: { childId: child.id, parentId: parent.id, method: "fixture", jurisdiction: "EU" },
    });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Fixture", osVersion: "14", pairedAt: new Date() },
    });
    await prisma.geofence.create({ data: { childId: child.id, label: "School", lat: 1, lng: 2, radiusM: 200 } });
    const app = await buildApp(locationRoutes, "/v1/location");
    const start = Date.parse("2026-12-01T10:00:00.000Z");
    // 499 different minutes and one repeat, newest first as the phone sends them; only the newest is inside.
    const pings = Array.from({ length: 499 }, (_, i) => ({
      lat: i === 0 ? 1 : 1.5, lng: 2, accuracyM: 5, timestamp: new Date(start - i * 60_000).toISOString(),
    }));
    pings.push(pings[7]);
    const upload = () => app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app, { deviceId: device.id, childId: child.id, familyId: family.id }),
      payload: { pings },
    });
    try {
      // Mutants: judge the crossing outside the lock or on every copy (more than one alert); compare only with
      // what is stored (the repeat inside the upload gets a row of its own).
      const responses = await Promise.all([upload(), upload(), upload()]);
      expect(responses.map((res) => [res.statusCode, res.json().count]).sort()).toEqual([[200, 0], [200, 0], [201, 499]]);
      expect(await prisma.locationPing.count({ where: { deviceId: device.id } })).toBe(499);
      expect(await prisma.alert.count({ where: { deviceId: device.id, category: "geofence" } })).toBe(1);
    } finally {
      await app.close();
    }
  }, 20_000);

  it("a temporary fault of the alert undoes the positions too, a lasting one costs only that alert", async () => {
    const family = await prisma.family.create({ data: { name: "Synthetic rollback test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic Child", birthYear: 2015 } });
    const parent = await prisma.parent.create({
      data: { familyId: family.id, email: "location-rollback@example.test", passwordHash: "fixture", displayName: "Synthetic Parent" },
    });
    await prisma.consentRecord.create({
      data: { childId: child.id, parentId: parent.id, method: "fixture", jurisdiction: "EU" },
    });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Fixture", osVersion: "14", pairedAt: new Date() },
    });
    for (const label of ["School", "Library"]) {
      await prisma.geofence.create({ data: { childId: child.id, label, lat: 1, lng: 2, radiusM: 200 } });
    }
    const app = await buildApp(locationRoutes, "/v1/location");
    const upload = (lat: number, timestamp: string) => app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app, { deviceId: device.id, childId: child.id, familyId: family.id }),
      payload: { lat, lng: 2, accuracyM: 5, timestamp },
    });
    try {
      expect((await upload(1.5, "2026-12-01T10:00:00.000Z")).statusCode).toBe(201);
      // Mutants: store the positions before the transaction (the retry finds the arrival known and stays
      // silent); store the alerts outside it (School is announced twice).
      const fault = (sqlState: string) => prisma.$executeRawUnsafe(`CREATE OR REPLACE FUNCTION "location_1867".fixture_refuses()
        RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN IF NEW.title LIKE '% Library' THEN
        RAISE EXCEPTION 'fixture' USING ERRCODE = '${sqlState}'; END IF; RETURN NEW; END $$`);
      await fault("40P01");
      await prisma.$executeRawUnsafe(`CREATE TRIGGER fixture_refuses BEFORE INSERT ON "location_1867"."Alert"
        FOR EACH ROW EXECUTE FUNCTION "location_1867".fixture_refuses()`);
      const titles = async () => (await prisma.alert.findMany({
        where: { deviceId: device.id, category: "geofence" }, orderBy: { title: "asc" },
      })).map((alert) => alert.title);
      expect((await upload(1, "2026-12-01T10:05:00.000Z")).statusCode).toBe(503);
      expect(await prisma.locationPing.count({ where: { deviceId: device.id } })).toBe(1);
      expect(await titles()).toEqual([]);

      // Mutants: throw every fault (503 for good, no position ever again); no savepoint (the transaction stays
      // aborted: 503); one savepoint for all places (School is lost too when it comes first).
      await fault("23514");
      expect((await upload(1, "2026-12-01T10:05:00.000Z")).statusCode).toBe(201);
      expect((await upload(1, "2026-12-01T10:06:00.000Z")).statusCode).toBe(201);
      expect(await prisma.locationPing.count({ where: { deviceId: device.id } })).toBe(3);
      expect(await titles()).toEqual(["Entered School"]);

      await prisma.$executeRawUnsafe(`DROP TRIGGER fixture_refuses ON "location_1867"."Alert"`);
      expect((await upload(1.5, "2026-12-01T10:10:00.000Z")).statusCode).toBe(201);
      expect(await titles()).toEqual(["Entered School", "Left Library", "Left School"]);
    } finally {
      await app.close();
    }
  }, 20_000);

  /** #2230. A phone, a tablet the parent named, and a pairing that was never finished. */
  async function familyWithDevices(tag: string) {
    const family = await prisma.family.create({ data: { name: `Synthetic ${tag}`, region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic Child", birthYear: 2015 } });
    const parent = await prisma.parent.create({
      data: { familyId: family.id, email: `${tag}@example.test`, passwordHash: "fixture", displayName: "Synthetic Parent" },
    });
    await prisma.consentRecord.create({ data: { childId: child.id, parentId: parent.id, method: "fixture", jurisdiction: "EU" } });
    const device = (data: { model: string; displayName?: string; pairedAt: Date | null }) =>
      prisma.device.create({ data: { childId: child.id, platform: "android", osVersion: "14", ...data } });
    const phone = await device({ model: "Phone model", pairedAt: new Date() });
    const pending = await device({ model: "Never finished", pairedAt: null });
    const app = await buildApp(locationRoutes, "/v1/location");
    const upload = (deviceId: string, lat: number, timestamp: string, accuracyM = 5) => app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app, { deviceId, childId: child.id, familyId: family.id }),
      payload: { lat, lng: 2, accuracyM, timestamp },
    });
    return { family, child, parent, device, phone, pending, app, upload };
  }

  // Mutants: one row for the child, not per device; order by arrival; list the unfinished pairing; give a child's phone the list too.
  it("gives a parent the newest position of each device, and a child's phone the answer it always had", async () => {
    const { family, child, parent, device, phone, pending, app, upload } = await familyWithDevices("per-device");
    try {
      const tablet = await device({ model: "Tablet model", pairedAt: new Date() });
      await device({ model: "Silent model", pairedAt: new Date() });
      await upload(tablet.id, 1.3, "2026-12-01T10:20:00.000Z");
      await upload(phone.id, 1.2, "2026-12-01T10:10:00.000Z");
      await upload(phone.id, 1.1, "2026-12-01T10:00:00.000Z");
      await prisma.locationPing.create({
        data: { childId: child.id, deviceId: pending.id, lat: 1, lng: 2, accuracyM: 5, timestamp: new Date("2026-12-01T09:00:00Z") },
      });
      const ask = (headers: Record<string, string>) => app.inject({ method: "GET", url: `/v1/location/${child.id}/latest`, headers });
      const forParent = await ask(authHeader(app, family.id, parent.id));
      expect(forParent.json().latest.deviceId).toBe(tablet.id);
      const byDevice = forParent.json().latestByDevice as { deviceId: string; lat: number }[];
      expect(new Map(byDevice.map((ping) => [ping.deviceId, ping.lat]))).toEqual(new Map([[phone.id, 1.2], [tablet.id, 1.3]]));
      const forPhone = await ask(deviceHeader(app, { deviceId: phone.id, childId: child.id, familyId: family.id }));
      expect(forPhone.statusCode).toBe(200);
      expect(Object.keys(forPhone.json())).toEqual(["latest"]);
    } finally {
      await app.close();
    }
  }, 20_000);

  // Mutants: always name it; never name it; count the unfinished pairing as a second device; the model although the parent gave a name.
  it("names the device in a notice about a place only when the child has more than one", async () => {
    const { child, device, phone, app, upload } = await familyWithDevices("notice");
    try {
      await prisma.geofence.create({ data: { childId: child.id, label: "School", lat: 1, lng: 2, radiusM: 200 } });
      const notices = async () => (await prisma.alert.findMany({ where: { childId: child.id }, orderBy: { createdAt: "asc" } }))
        .map((alert) => [alert.title, (alert.metadata as { bodyParams: { device?: string } }).bodyParams.device]);
      await upload(phone.id, 1.5, "2026-12-01T10:00:00.000Z");
      await upload(phone.id, 1, "2026-12-01T10:05:00.000Z");
      expect(await notices()).toEqual([["Entered School", undefined]]);

      const tablet = await device({ model: "Tablet model", displayName: "Kitchen tablet", pairedAt: new Date() });
      await upload(tablet.id, 1, "2026-12-01T10:10:00.000Z");
      await upload(tablet.id, 1.5, "2026-12-01T10:15:00.000Z");
      await upload(phone.id, 1.5, "2026-12-01T10:20:00.000Z");
      expect((await notices()).slice(1)).toEqual([
        ["Left School · Kitchen tablet", "Kitchen tablet"],
        ["Left School · Phone model", "Phone model"],
      ]);
    } finally {
      await app.close();
    }
  }, 20_000);

  // Mutants: compare with the newest stored position only (the first notice is missing); search all devices of the
  // child; a search of 499 or without a limit; skip the search when the upload is clear; judge a repeat again.
  it("after a long time with only rough positions, the last clear one within 500 counts", async () => {
    const { child, device, phone, app, upload } = await familyWithDevices("rough");
    try {
      await prisma.geofence.create({ data: { childId: child.id, label: "School", lat: 1, lng: 2, radiusM: 200 } });
      const notices = async () => (await prisma.alert.findMany({ where: { childId: child.id }, orderBy: { createdAt: "asc" } }))
        .map((alert) => ({ body: alert.body, params: (alert.metadata as { bodyParams: Record<string, unknown> }).bodyParams }));
      const start = Date.parse("2026-12-01T08:00:00.000Z");
      const minute = (n: number) => new Date(start + n * 60_000).toISOString();
      const rough = (deviceId: string, from: number, count: number) => prisma.locationPing.createMany({
        data: Array.from({ length: count }, (_, i) => ({
          childId: child.id, deviceId, lat: 1.01, lng: 2, accuracyM: 2000, timestamp: new Date(start + (from + i) * 60_000),
        })),
      });

      // School, then 499 rough ones: the clear one is number 500 of the search.
      await upload(phone.id, 1, minute(0));
      await rough(phone.id, 1, 499);
      expect((await upload(phone.id, 1.01, minute(500), 2000)).statusCode).toBe(201);
      expect(await notices()).toEqual([]);
      await prisma.locationPing.deleteMany({ where: { deviceId: phone.id, timestamp: new Date(minute(500)) } });
      expect((await upload(phone.id, 1.5, minute(501))).statusCode).toBe(201);
      const [left, ...more] = await notices();
      expect(more).toEqual([]);
      expect(left.body).toBe('Left School (geofence "School", 200 m radius). Only a rough location for 8 h 21 min before this.');
      expect(left.params).toEqual({ label: "School", radiusM: 200, roughMinutes: 501 });

      // The same upload again, and an older rough one that arrives late: nothing new.
      await upload(phone.id, 1.5, minute(501));
      await upload(phone.id, 1, minute(400), 2000);
      expect(await notices()).toHaveLength(1);

      // 500 rough ones: the next clear position is a first one.
      await rough(phone.id, 502, 500);
      await upload(phone.id, 1, minute(1002));
      expect(await notices()).toHaveLength(1);
      await upload(phone.id, 1.5, minute(1003));
      expect(await notices()).toHaveLength(2);

      // The tablet has never sent a clear position; the phone's don't count for it.
      const tablet = await device({ model: "Tablet model", pairedAt: new Date() });
      await rough(tablet.id, 1004, 1);
      await upload(tablet.id, 1, minute(1005));
      expect(await notices()).toHaveLength(2);
    } finally {
      await app.close();
    }
  }, 20_000);

  it("a place deleted while an upload is judged stops neither the position nor its alert", async () => {
    const family = await prisma.family.create({ data: { name: "Synthetic deleted place", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic Child", birthYear: 2015 } });
    const parent = await prisma.parent.create({
      data: { familyId: family.id, email: "location-deleted@example.test", passwordHash: "fixture", displayName: "Synthetic Parent" },
    });
    await prisma.consentRecord.create({
      data: { childId: child.id, parentId: parent.id, method: "fixture", jurisdiction: "EU" },
    });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Fixture", osVersion: "14", pairedAt: new Date() },
    });
    const place = await prisma.geofence.create({ data: { childId: child.id, label: "School", lat: 1, lng: 2, radiusM: 200 } });
    const app = await buildApp(locationRoutes, "/v1/location");
    const upload = (lat: number, timestamp: string) => app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app, { deviceId: device.id, childId: child.id, familyId: family.id }),
      payload: { lat, lng: 2, accuracyM: 5, timestamp },
    });
    try {
      expect((await upload(1.5, "2026-12-01T10:00:00.000Z")).statusCode).toBe(201);
      // The place goes after the upload has read it and before its alert is written: the trigger runs in between.
      // Mutant: give Alert a foreign key to Geofence (the alert is refused).
      await prisma.$executeRawUnsafe(`CREATE FUNCTION "location_1867".fixture_deletes() RETURNS trigger LANGUAGE plpgsql AS
        $$ BEGIN DELETE FROM "location_1867"."Geofence" WHERE id = '${place.id}'; RETURN NEW; END $$`);
      await prisma.$executeRawUnsafe(`CREATE TRIGGER fixture_deletes BEFORE INSERT ON "location_1867"."Alert"
        FOR EACH ROW EXECUTE FUNCTION "location_1867".fixture_deletes()`);
      expect((await upload(1, "2026-12-01T10:05:00.000Z")).statusCode).toBe(201);
      expect(await prisma.geofence.count({ where: { id: place.id } })).toBe(0);
      expect(await prisma.alert.count({ where: { deviceId: device.id, category: "geofence" } })).toBe(1);
    } finally {
      await prisma.$executeRawUnsafe(`DROP TRIGGER IF EXISTS fixture_deletes ON "location_1867"."Alert"`);
      await app.close();
    }
  }, 20_000);
});
