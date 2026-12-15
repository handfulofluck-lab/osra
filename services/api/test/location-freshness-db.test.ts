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
});
