import { execFile } from "node:child_process";
import { randomBytes, randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { PrismaClient } from "@prisma/client";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #2100 (8204376022): `createClient()` in `services/api/src/db.ts` opens every Postgres connection with session
 * `TimeZone=UTC`, whatever the database's own `timezone` says, while preserving existing `options` (such as
 * `lock_timeout=5s`). Failover replacements (`replacePrismaPool()`) go the same way.
 *
 * Uses a dedicated temporary database on the loopback, trust-only `OSRA_TEST_DATABASE_URL` server with
 * `ALTER DATABASE ... SET TimeZone TO 'Asia/Dubai'` so parallel DB tests on `osra_test_*` are never disturbed.
 *
 * Mutant: remove `withUtcSessionTimeZone(...)` from `createClient()` in `services/api/src/db.ts`.
 * Every test below fails red on the `Asia/Dubai` database:
 * - `SHOW TimeZone` answers `Asia/Dubai` instead of `UTC` (both initial and after failover);
 * - `claimPendingCommands` treats `${now}` as `now - 4h`, wrongly delivering a command expired 2h ago and writing
 *   `deliveredAt` 4 hours in the past;
 * - `runPinReturnWake` treats `${now}` as `now - 4h`, missing a PIN opening due 2h ago and shifting `wokenAt`;
 * - `purgeUploadReceipts` treats `${cutoff}` as `cutoff - 4h`, failing to delete a receipt expired 2h past retention.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (
  target &&
  (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) ||
    target.password)
) {
  throw new Error("The DB session time zone tests require a dedicated, trust-only osra_test_* database on loopback");
}

vi.mock("../src/redis.js", () => ({ publishJson: vi.fn(async () => undefined) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({
  wakeDeviceDetached: vi.fn(),
  notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const describeDatabase = target ? describe.sequential : describe.skip;
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

describeDatabase("server DB client enforces session TimeZone=UTC on an Asia/Dubai database (#2100, 8204376022)", () => {
  const tempDb = `osra_test_tz_${randomBytes(4).toString("hex")}`;
  const prevDatabaseUrl = process.env.DATABASE_URL;

  let admin: PrismaClient | undefined;
  let rawClient: PrismaClient | undefined;
  let db: typeof import("../src/db.js") | undefined;
  let claimPendingCommands: typeof import("../src/lib/deviceCommands.js").claimPendingCommands;
  let runPinReturnWake: typeof import("../src/jobs/pinReturnWake.js").runPinReturnWake;
  let claimUpload: typeof import("../src/lib/uploadReceipt.js").claimUpload;
  let purgeUploadReceipts: typeof import("../src/lib/uploadReceipt.js").purgeUploadReceipts;
  let UPLOAD_RECEIPT_RETENTION_MS: number;

  const urlFor = (dbName: string, search = "") => {
    const u = new URL(target!.toString());
    u.pathname = `/${dbName}`;
    u.search = search;
    return u.toString();
  };

  async function createDevice(label: string) {
    const family = await db!.prisma.family.create({ data: { name: `TZ Test ${label}`, region: "AE" } });
    const child = await db!.prisma.child.create({
      data: { familyId: family.id, displayName: `Child ${label}`, birthYear: 2015 },
    });
    return db!.prisma.device.create({
      data: { childId: child.id, platform: "android", model: `Phone ${label}`, osVersion: "14" },
    });
  }

  beforeAll(async () => {
    admin = new PrismaClient({ datasources: { db: { url: target!.toString() } } });
    await admin.$executeRawUnsafe(`DROP DATABASE IF EXISTS "${tempDb}" WITH (FORCE)`);
    await admin.$executeRawUnsafe(`CREATE DATABASE "${tempDb}"`);
    await admin.$executeRawUnsafe(`ALTER DATABASE "${tempDb}" SET TimeZone TO 'Asia/Dubai'`);

    const tempUrl = urlFor(tempDb);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    const args = ["exec", "prisma", "migrate", "deploy"];
    const throughCmd = process.platform === "win32";
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      {
        cwd: fileURLToPath(new URL("..", import.meta.url)),
        env: { ...process.env, DATABASE_URL: tempUrl },
        maxBuffer: 4 * 1024 * 1024,
      },
    );

    rawClient = new PrismaClient({ datasources: { db: { url: tempUrl } } });

    // Point the server's real `db.ts` at the Asia/Dubai database with an existing `options` entry (`lock_timeout=5s`).
    process.env.DATABASE_URL = urlFor(tempDb, "?options=-c%20lock_timeout%3D5s");
    db = await import("../src/db.js");
    ({ claimPendingCommands } = await import("../src/lib/deviceCommands.js"));
    ({ runPinReturnWake } = await import("../src/jobs/pinReturnWake.js"));
    ({ claimUpload, purgeUploadReceipts, UPLOAD_RECEIPT_RETENTION_MS } = await import("../src/lib/uploadReceipt.js"));
  }, 120_000);

  afterAll(async () => {
    try {
      await rawClient?.$disconnect().catch(() => undefined);
      await db?.prisma.$disconnect().catch(() => undefined);
      // Let any retired failover pool finish its background disconnect before dropping the database.
      await sleep(250);
      if (admin) {
        await admin.$executeRawUnsafe(`DROP DATABASE IF EXISTS "${tempDb}" WITH (FORCE)`).catch(() => undefined);
        await admin.$disconnect().catch(() => undefined);
      }
    } finally {
      if (prevDatabaseUrl === undefined) delete process.env.DATABASE_URL;
      else process.env.DATABASE_URL = prevDatabaseUrl;
    }
  }, 60_000);

  it("answers UTC on initial and failover pools while preserving existing options, though the database itself is Asia/Dubai", async () => {
    const [rawTz] = await rawClient!.$queryRawUnsafe<Array<{ TimeZone: string }>>("SHOW TimeZone");
    expect(rawTz?.TimeZone).toBe("Asia/Dubai");

    const [tzBefore] = await db!.prisma.$queryRawUnsafe<Array<{ TimeZone: string }>>("SHOW TimeZone");
    const [lockBefore] = await db!.prisma.$queryRawUnsafe<Array<{ lock_timeout: string }>>("SHOW lock_timeout");
    expect(tzBefore?.TimeZone).toBe("UTC");
    expect(lockBefore?.lock_timeout).toBe("5s");

    const tries = await db!.replacePrismaPool({ probeTimeoutMs: 5_000, probePauseMs: 200, retireAfterMs: 100 });
    expect(tries).toBe(1);

    const [tzAfter] = await db!.prisma.$queryRawUnsafe<Array<{ TimeZone: string }>>("SHOW TimeZone");
    const [lockAfter] = await db!.prisma.$queryRawUnsafe<Array<{ lock_timeout: string }>>("SHOW lock_timeout");
    expect(tzAfter?.TimeZone).toBe("UTC");
    expect(lockAfter?.lock_timeout).toBe("5s");
  });

  it("expires a 2h-old waiting command and writes UTC deliveredAt on a valid command", async () => {
    const device = await createDevice("cmd");
    const nowMs = Date.now();
    // Expired 2h ago: on an Asia/Dubai (+4h) session, `${now}` would read as now - 4h and wrongly deliver this row.
    const expired = await db!.prisma.deviceCommand.create({
      data: {
        deviceId: device.id,
        type: "lock",
        status: "pending",
        createdAt: new Date(nowMs - 3 * 3_600_000),
        expiresAt: new Date(nowMs - 2 * 3_600_000),
      },
    });
    const valid = await db!.prisma.deviceCommand.create({
      data: {
        deviceId: device.id,
        type: "ring",
        status: "pending",
        createdAt: new Date(nowMs - 60_000),
        expiresAt: new Date(nowMs + 3_600_000),
      },
    });

    const beforeClaim = Date.now();
    const claimed = await claimPendingCommands(device.id);
    const afterClaim = Date.now();

    expect(claimed.map((c) => c.id)).toEqual([valid.id]);

    const expiredRow = await db!.prisma.deviceCommand.findUniqueOrThrow({ where: { id: expired.id } });
    expect(expiredRow.status).toBe("expired");
    expect(expiredRow.deliveredAt).toBeNull();

    const validRow = await db!.prisma.deviceCommand.findUniqueOrThrow({ where: { id: valid.id } });
    expect(validRow.status).toBe("delivered");
    expect(validRow.deliveredAt).not.toBeNull();
    // On an Asia/Dubai (+4h) session, `deliveredAt` would be shifted 14,400,000 ms behind UTC.
    expect(validRow.deliveredAt!.getTime()).toBeGreaterThanOrEqual(beforeClaim - 5_000);
    expect(validRow.deliveredAt!.getTime()).toBeLessThanOrEqual(afterClaim + 5_000);
  });

  it("finds a PIN opening due 2h ago and writes the exact UTC wokenAt", async () => {
    const dueDevice = await createDevice("pin-due");
    const futureDevice = await createDevice("pin-future");
    const now = new Date("2026-12-30T12:00:00.000Z");

    // Due 2h ago: on an Asia/Dubai (+4h) session, `openUntil <= now - 4h` would be false and miss this row.
    await db!.prisma.pinOpening.create({
      data: {
        deviceId: dueDevice.id,
        reportId: randomUUID(),
        openedAt: new Date(now.getTime() - 3 * 3_600_000),
        openUntil: new Date(now.getTime() - 2 * 3_600_000),
        ended: ["lock"],
      },
    });
    await db!.prisma.pinOpening.create({
      data: {
        deviceId: futureDevice.id,
        reportId: randomUUID(),
        openedAt: new Date(now.getTime() - 15 * 60_000),
        openUntil: new Date(now.getTime() + 2 * 3_600_000),
        ended: ["lock"],
      },
    });

    const woken = await runPinReturnWake(now);
    expect(woken).toContain(dueDevice.id);
    expect(woken).not.toContain(futureDevice.id);

    const dueRow = await db!.prisma.pinOpening.findUniqueOrThrow({ where: { deviceId: dueDevice.id } });
    expect(dueRow.wokenAt?.getTime()).toBe(now.getTime());

    const futureRow = await db!.prisma.pinOpening.findUniqueOrThrow({ where: { deviceId: futureDevice.id } });
    expect(futureRow.wokenAt).toBeNull();
  });

  it("writes a receipt with UTC time and purges a receipt expired 2h past retention", async () => {
    const device = await createDevice("receipt");
    const now = new Date();
    const freshId = randomUUID();
    const expiredId = randomUUID();
    const retainedId = randomUUID();

    const beforeClaim = Date.now();
    const claimResult = await claimUpload({ deviceId: device.id, route: "scan", eventId: freshId }, "a".repeat(64));
    const afterClaim = Date.now();
    expect(claimResult.kind).toBe("run");

    const freshRow = await db!.prisma.uploadReceipt.findUniqueOrThrow({
      where: { deviceId_route_eventId: { deviceId: device.id, route: "scan", eventId: freshId } },
    });
    expect(freshRow.claimedAt.getTime()).toBeGreaterThanOrEqual(beforeClaim - 5_000);
    expect(freshRow.claimedAt.getTime()).toBeLessThanOrEqual(afterClaim + 5_000);

    // 2h past retention: on an Asia/Dubai (+4h) session, `${cutoff}` reads as cutoff - 4h so this row would survive.
    await db!.prisma.uploadReceipt.createMany({
      data: [
        {
          deviceId: device.id,
          route: "scan",
          eventId: expiredId,
          fingerprint: "b".repeat(64),
          claimToken: randomUUID(),
          claimedAt: new Date(now.getTime() - UPLOAD_RECEIPT_RETENTION_MS - 2 * 3_600_000),
          createdAt: new Date(now.getTime() - UPLOAD_RECEIPT_RETENTION_MS - 2 * 3_600_000),
          flagged: false,
        },
        {
          deviceId: device.id,
          route: "scan",
          eventId: retainedId,
          fingerprint: "c".repeat(64),
          claimToken: randomUUID(),
          claimedAt: new Date(now.getTime() - UPLOAD_RECEIPT_RETENTION_MS + 2 * 3_600_000),
          createdAt: new Date(now.getTime() - UPLOAD_RECEIPT_RETENTION_MS + 2 * 3_600_000),
          flagged: false,
        },
      ],
    });

    const deleted = await purgeUploadReceipts(now);
    expect(deleted).toBe(1);

    expect(
      await db!.prisma.uploadReceipt.findUnique({
        where: { deviceId_route_eventId: { deviceId: device.id, route: "scan", eventId: expiredId } },
      }),
    ).toBeNull();
    expect(
      await db!.prisma.uploadReceipt.findUnique({
        where: { deviceId_route_eventId: { deviceId: device.id, route: "scan", eventId: retainedId } },
      }),
    ).not.toBeNull();
    expect(
      await db!.prisma.uploadReceipt.findUnique({
        where: { deviceId_route_eventId: { deviceId: device.id, route: "scan", eventId: freshId } },
      }),
    ).not.toBeNull();
  });
});
