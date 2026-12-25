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
      expect(responses.map((res) => res.statusCode)).toEqual(Array(10).fill(201));
      const firstIds = new Set(responses.map((res) => res.json().ping.id));
      expect(firstIds.size).toBe(1);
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

      // Pre-migration rows keep unknown arrival. A retry uses the retained row and doesn't
      // backfill or replace it. Untimed submissions still remain separate observations.
      const historical = await prisma.locationPing.create({
        data: { ...point, childId: child.id, deviceId: first.id, timestamp: new Date("2026-12-01T10:00:00Z") },
      });
      const retryHistorical = await upload(first.id, historical.timestamp.toISOString());
      expect(retryHistorical.statusCode).toBe(201);
      expect(retryHistorical.json().ping).toMatchObject({ id: historical.id, receivedAt: null });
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
      // Mutants: judge the crossing outside the lock or on every copy (more than one alert); answer fewer
      // ids than positions (the phone cannot tell what was stored).
      const responses = await Promise.all([upload(), upload(), upload()]);
      expect(responses.map((res) => res.statusCode)).toEqual([201, 201, 201]);
      for (const res of responses) {
        const ids = res.json().pings.map((row: { id: string }) => row.id);
        expect(ids).toHaveLength(500);
        expect(ids[499]).toBe(ids[7]);
        expect(new Set(ids).size).toBe(499);
      }
      expect(await prisma.locationPing.count({ where: { deviceId: device.id } })).toBe(499);
      expect(await prisma.alert.count({ where: { deviceId: device.id, category: "geofence" } })).toBe(1);
    } finally {
      await app.close();
    }
  }, 20_000);

  it("keeps position and alert together: when the alert cannot be stored, the retry raises it", async () => {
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
      await prisma.$executeRawUnsafe(`ALTER TABLE "location_1867"."Alert" ADD CONSTRAINT "fixture_refuses" CHECK (title <> 'Entered Library') NOT VALID`);
      expect((await upload(1, "2026-12-01T10:05:00.000Z")).statusCode).toBe(503);
      expect(await prisma.locationPing.count({ where: { deviceId: device.id } })).toBe(1);
      expect(await prisma.alert.count({ where: { deviceId: device.id } })).toBe(0);
      await prisma.$executeRawUnsafe(`ALTER TABLE "location_1867"."Alert" DROP CONSTRAINT "fixture_refuses"`);
      expect((await upload(1, "2026-12-01T10:05:00.000Z")).statusCode).toBe(201);
      expect(await prisma.alert.count({ where: { deviceId: device.id, category: "geofence" } })).toBe(2);
    } finally {
      await app.close();
    }
  }, 20_000);
});
