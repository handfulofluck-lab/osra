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
 * Measured behaviour on an `Asia/Dubai` (UTC+4) session when Prisma sends a JS `Date` parameter in raw SQL
 * (`timestamp with time zone`) against a `TIMESTAMP(3)` column without a time zone (`Device."lastSeen"`,
 * `ParentPushToken."lastSeenAt"`):
 * - A raw write lands four hours ahead (`12:00Z` is stored as naive `16:00` and read back as `16:00Z`).
 * - A raw comparison promotes the stored UTC wall-clock digits in `Asia/Dubai`, so the stored instant counts
 *   as four hours earlier (a row seen 22 hours ago counts as 26 hours old and falls out of the 24h bucket).
 *
 * Mutant: remove `withUtcSessionTimeZone(...)` from `createClient()` in `services/api/src/db.ts`.
 * The first three tests fail red on the `Asia/Dubai` database:
 * 1. `SHOW TimeZone` answers `Asia/Dubai` instead of `UTC` (both initial and after failover);
 * 2. `ops/clientVersions.ts` `census()` drops the 22h-old `Device."lastSeen"` and `ParentPushToken."lastSeenAt"`
 *    rows out of `active24h` into `active7d` (26h old);
 * 3. A raw write of `12:00Z` into `Device."lastSeen"` reads back four hours ahead (`16:00Z`).
 *
 * The last three tests (`claimPendingCommands`, `runPinReturnWake`, `claimUpload` + `purgeUploadReceipts`)
 * operate on `@db.Timestamptz(3)` columns, which are already zone-safe; they are kept here as regression checks
 * confirming those flows continue to work normally with `-c TimeZone=UTC` and preserved `options`.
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
  let census: typeof import("../src/ops/clientVersions.js").census;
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

  async function createDevice(
    label: string,
    extra: Partial<{
      clientApp: string;
      clientFlavour: string;
      clientVersion: string;
      clientBuild: number;
      lastSeen: Date;
    }> = {},
  ) {
    const family = await db!.prisma.family.create({ data: { name: `TZ Test ${label}`, region: "AE" } });
    const child = await db!.prisma.child.create({
      data: { familyId: family.id, displayName: `Child ${label}`, birthYear: 2015 },
    });
    const device = await db!.prisma.device.create({
      data: {
        childId: child.id,
        platform: "android",
        model: `Phone ${label}`,
        osVersion: "14",
        ...extra,
      },
    });
    return { family, child, device };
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
    ({ census } = await import("../src/ops/clientVersions.js"));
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

  // Mutant: omit `withUtcSessionTimeZone` in `createClient()` -> both rows count as 26h old (`active24h: 0, active7d: 1`).
  it("counts 22h-old Device.lastSeen and ParentPushToken.lastSeenAt (columns without a zone) as active24h in ops/clientVersions census", async () => {
    const now = new Date("2026-12-30T12:00:00.000Z");
    const seen22hAgo = new Date(now.getTime() - 22 * 3_600_000);

    const { family } = await createDevice("census", {
      clientApp: "child-android",
      clientFlavour: "play",
      clientVersion: "9.9.9-tz",
      clientBuild: 9901,
      lastSeen: seen22hAgo,
    });
    const parent = await db!.prisma.parent.create({
      data: {
        familyId: family.id,
        email: `tz-census-${randomUUID()}@example.test`,
        passwordHash: "synthetic-test-hash",
        displayName: "TZ Parent",
      },
    });
    await db!.prisma.parentPushToken.create({
      data: {
        parentId: parent.id,
        token: `tz-token-${randomUUID()}`,
        platform: "android",
        clientApp: "parent-app",
        clientFlavour: "play",
        clientVersion: "9.9.9-tz",
        clientBuild: 9902,
        lastSeenAt: seen22hAgo,
      },
    });

    // Control on rawClient (Asia/Dubai session): stored UTC wall-clock counts as 4h earlier (26h old -> active7d).
    const dubaiCensus = await census(rawClient!, now);
    expect(dubaiCensus.devices.byBuild.find((r) => r.build === 9901)).toMatchObject({ active24h: 0, active7d: 1, total: 1 });
    expect(dubaiCensus.parentInstalls.byBuild.find((r) => r.build === 9902)).toMatchObject({ active24h: 0, active7d: 1, total: 1 });

    // Server client (UTC session): both 22h-old rows count inside the 24h active bucket.
    const utcCensus = await census(db!.prisma, now);
    expect(utcCensus.devices.byBuild.find((r) => r.build === 9901)).toMatchObject({ active24h: 1, active7d: 0, total: 1 });
    expect(utcCensus.parentInstalls.byBuild.find((r) => r.build === 9902)).toMatchObject({ active24h: 1, active7d: 0, total: 1 });
  });

  // Mutant: omit `withUtcSessionTimeZone` in `createClient()` -> raw write lands 4h ahead (`16:00:00.000Z`).
  it("writes a raw SQL Date into a column without a zone (Device.lastSeen) and reads back the exact UTC instant", async () => {
    const written = new Date("2026-12-30T12:00:00.000Z");
    const { device: dubaiDevice } = await createDevice("raw-write-dubai");
    const { device: utcDevice } = await createDevice("raw-write-utc");

    // Control on rawClient (Asia/Dubai session): writing 12:00Z lands four hours ahead as 16:00Z.
    await rawClient!.$executeRaw`UPDATE "Device" SET "lastSeen" = ${written} WHERE "id" = ${dubaiDevice.id}`;
    const dubaiRow = await db!.prisma.device.findUniqueOrThrow({ where: { id: dubaiDevice.id } });
    expect(dubaiRow.lastSeen.toISOString()).toBe("2026-12-30T16:00:00.000Z");

    // Server client (UTC session): writing 12:00Z stores and reads back 12:00Z.
    await db!.prisma.$executeRaw`UPDATE "Device" SET "lastSeen" = ${written} WHERE "id" = ${utcDevice.id}`;
    const utcRow = await db!.prisma.device.findUniqueOrThrow({ where: { id: utcDevice.id } });
    expect(utcRow.lastSeen.toISOString()).toBe("2026-12-30T12:00:00.000Z");
  });

  // Regression check (`DeviceCommand` columns are `@db.Timestamptz(3)`, so the session zone does not shift them).
  it("regression: expires a waiting command and writes UTC deliveredAt on DeviceCommand (@db.Timestamptz)", async () => {
    const { device } = await createDevice("cmd");
    const nowMs = Date.now();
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
    expect(validRow.deliveredAt!.getTime()).toBeGreaterThanOrEqual(beforeClaim - 5_000);
    expect(validRow.deliveredAt!.getTime()).toBeLessThanOrEqual(afterClaim + 5_000);
  });

  // Regression check (`PinOpening` columns are `@db.Timestamptz(3)`, so the session zone does not shift them).
  it("regression: wakes a due PIN opening and writes exact UTC wokenAt on PinOpening (@db.Timestamptz)", async () => {
    const { device: dueDevice } = await createDevice("pin-due");
    const { device: futureDevice } = await createDevice("pin-future");
    const now = new Date("2026-12-30T12:00:00.000Z");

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

  // Regression check (`UploadReceipt` columns are `@db.Timestamptz(3)`, so the session zone does not shift them).
  it("regression: claims and purges receipts with UTC timestamps on UploadReceipt (@db.Timestamptz)", async () => {
    const { device } = await createDevice("receipt");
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
