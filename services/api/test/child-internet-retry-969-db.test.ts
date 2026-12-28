import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { requireDataUrl, resolvePrismaCli } from "./prisma-test-urls.js";

/**
 * #969 write follow-up: opt-in synthetic PostgreSQL rows for locks and monotonic ordering.
 * Runs only with a dedicated loopback trust-only osra_test_* URL (OSRA_TEST_DATABASE_URL), in a
 * unique schema owned by this run; no shared database, no real data.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = requireDataUrl(databaseUrl);
const SCHEMA = `retry_969_${process.pid.toString(36)}_${Date.now().toString(36)}_${Math.floor(Math.random() * 0xffffff)
  .toString(36)
  .padStart(4, "0")}`;
if (!/^[a-z0-9_]+$/.test(SCHEMA) || SCHEMA.length > 63) throw new Error("invalid test schema name");
const schemaUrl = target
  ? (() => {
      const u = new URL(target.toString());
      u.searchParams.set("schema", SCHEMA);
      return u.toString();
    })()
  : "";
process.env.K31_RETRY_969_SCHEMA = SCHEMA;

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", process.env.K31_RETRY_969_SCHEMA ?? "retry_969_missing");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("../src/redis.js", () => ({
  publishJson: vi.fn(async () => undefined),
  getRedis: () => ({ del: vi.fn(async () => 1), set: vi.fn(async () => "OK") }),
}));
vi.mock("../src/lib/push/notify.js", () => ({
  wakeDeviceDetached: vi.fn(),
  wakeRevokedDeviceDetached: vi.fn(),
}));

const { PrismaClient } = await import("@prisma/client");
const { prisma } = await import("../src/db.js");
const { latestChildInternet, requestChildInternet } = await import("../src/lib/childInternet.js");
const { enqueueDeviceCommand } = await import("../src/lib/deviceCommands.js");

const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const describeDatabase = target ? describe.sequential : describe.skip;

async function migrateDeploy() {
  await execFileAsync(process.execPath, [resolvePrismaCli(), "migrate", "deploy"], {
    cwd: apiRoot,
    env: { ...process.env, DATABASE_URL: schemaUrl },
    maxBuffer: 8 * 1024 * 1024,
  });
}

async function seedChild(label: string, paired = 1) {
  const rows = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
    `INSERT INTO "Family" ("name","region") VALUES ($1,'EU') RETURNING "id"`,
    `Family ${label}`,
  );
  const familyId = rows[0].id;
  const children = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
    `INSERT INTO "Child" ("familyId","displayName","birthYear") VALUES ($1,'Child',2015) RETURNING "id"`,
    familyId,
  );
  const childId = children[0].id;
  const deviceIds: string[] = [];
  for (let i = 0; i < paired; i++) {
    const devices = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
      `INSERT INTO "Device" ("childId","platform","model","osVersion","pairedAt") VALUES ($1,'android','Test','14',CURRENT_TIMESTAMP) RETURNING "id"`,
      childId,
    );
    deviceIds.push(devices[0].id);
  }
  return { familyId, childId, deviceIds };
}

let otherClient: InstanceType<typeof PrismaClient> | undefined;
let owned = false;

describeDatabase("#969 conditional retry locks and ordering on PostgreSQL", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    owned = true;
    await migrateDeploy();
    otherClient = new PrismaClient({ datasources: { db: { url: schemaUrl } } });
  }, 180_000);

  afterAll(async () => {
    try {
      if (owned) await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    } finally {
      if (otherClient) await otherClient.$disconnect();
      await prisma.$disconnect();
    }
  }, 60_000);

  it("group and per-device writers produce strictly increasing timestamps and the group exceeds every target's latest", async () => {
    const seed = await seedChild("Ordering", 2);
    const base = new Date("2026-12-15T20:00:00.000Z").getTime();
    const first = await requestChildInternet(seed.childId, true, undefined, { now: () => base + 1000 });
    expect(first.kind).toBe("created");
    let receipt = await latestChildInternet(seed.childId);
    const firstCommands = await prisma.deviceCommand.findMany({
      where: { deviceId: { in: seed.deviceIds }, type: "pause_internet" },
      orderBy: { createdAt: "asc" },
    });
    expect(firstCommands.map((c) => c.createdAt.getTime())).toEqual([base + 1000, base + 1000]);

    await enqueueDeviceCommand(seed.deviceIds[0], "pause_internet", {}, { requestedBy: "parent-1", now: () => base - 50_000 });
    const afterPerDevice = await prisma.deviceCommand.findMany({
      where: { deviceId: seed.deviceIds[0], type: "pause_internet" },
      orderBy: { createdAt: "desc" },
    });
    expect(afterPerDevice[0].createdAt.getTime()).toBe(base + 1001);

    const backwards = await requestChildInternet(seed.childId, true, undefined, { now: () => base - 99_999 });
    expect(backwards.kind).toBe("created");
    const newestGroup = await prisma.childInternetOperation.findUnique({ where: { childId: seed.childId } });
    expect(newestGroup!.requestedAt.getTime()).toBe(base + 1002);
    receipt = await latestChildInternet(seed.childId);
    expect(receipt!.internetRequest.generation).toBe(2);
  });

  it("a stale retry is serialized behind the child lock: roster change while waiting gives 409-kind stale and no new rows", async () => {
    const seed = await seedChild("RosterRace", 1);
    const fresh = await requestChildInternet(seed.childId, true, undefined, { now: () => Date.now() });
    expect(fresh.kind).toBe("created");
    const op = await prisma.childInternetOperation.findUnique({ where: { childId: seed.childId } });
    const commandId = (op!.targets as Array<{ commandId: string }>)[0].commandId;
    await prisma.deviceCommand.update({ where: { id: commandId }, data: { status: "failed" } });
    const commandCountBefore = await prisma.deviceCommand.count({ where: { deviceId: seed.deviceIds[0] } });

    let settled = false;
    let retryPromise: Promise<Awaited<ReturnType<typeof requestChildInternet>>> | undefined;
    await otherClient!.$transaction(async (tx) => {
      await tx.$queryRawUnsafe(`SELECT id FROM "Child" WHERE id = $1 FOR UPDATE`, seed.childId);
      retryPromise = requestChildInternet(seed.childId, true, undefined, {
        retryOf: { requestId: op!.id, generation: op!.generation },
      }).then((result) => {
        settled = true;
        return result;
      });
      await new Promise((resolve) => setTimeout(resolve, 250));
      expect(settled).toBe(false);
      await tx.$executeRawUnsafe(
        `INSERT INTO "Device" ("childId","platform","model","osVersion","pairedAt") VALUES ($1,'android','New','14',CURRENT_TIMESTAMP)`,
        seed.childId,
      );
    });
    const result = await retryPromise!;
    expect(result.kind).toBe("stale");
    expect(await prisma.deviceCommand.count({ where: { deviceId: seed.deviceIds[0] } })).toBe(commandCountBefore);
    expect(await prisma.childInternetOperation.findUnique({ where: { childId: seed.childId } })).toMatchObject({
      id: op!.id,
      generation: op!.generation,
    });
  });

  it("a per-device internet enqueue waits on the child lock and refuses after the device is unpaired while waiting", async () => {
    const seed = await seedChild("DeviceRace", 1);
    let enqueuePromise: Promise<unknown> | undefined;
    await otherClient!.$transaction(async (tx) => {
      await tx.$queryRawUnsafe(`SELECT id FROM "Child" WHERE id = $1 FOR UPDATE`, seed.childId);
      enqueuePromise = enqueueDeviceCommand(seed.deviceIds[0], "pause_internet", {}, {
        requestedBy: "parent-1",
        now: () => Date.now(),
      });
      await new Promise((resolve) => setTimeout(resolve, 250));
      await tx.$executeRawUnsafe(`UPDATE "Device" SET "pairedAt" = NULL WHERE "id" = $1`, seed.deviceIds[0]);
    });
    await expect(enqueuePromise!).rejects.toMatchObject({ code: "device_not_paired", statusCode: 409 });
    expect(await prisma.deviceCommand.count({ where: { deviceId: seed.deviceIds[0], type: "pause_internet" } })).toBe(0);
  });

  it("reject-all returns stale with no writes and leaves the operation and commands unchanged", async () => {
    const seed = await seedChild("RejectAll", 1);
    await requestChildInternet(seed.childId, true, undefined, { now: () => Date.now() });
    const op = await prisma.childInternetOperation.findUnique({ where: { childId: seed.childId } });
    const commandId = (op!.targets as Array<{ commandId: string }>)[0].commandId;
    await prisma.deviceCommand.update({ where: { id: commandId }, data: { status: "failed" } });
    const countBefore = await prisma.deviceCommand.count({ where: { deviceId: seed.deviceIds[0] } });
    process.env.INTERNET_CONDITIONAL_RETRY_REJECT_ALL = "1";
    try {
      const result = await requestChildInternet(seed.childId, true, undefined, {
        retryOf: { requestId: op!.id, generation: op!.generation },
      });
      expect(result.kind).toBe("stale");
    } finally {
      delete process.env.INTERNET_CONDITIONAL_RETRY_REJECT_ALL;
    }
    expect(await prisma.deviceCommand.count({ where: { deviceId: seed.deviceIds[0] } })).toBe(countBefore);
    expect((await prisma.childInternetOperation.findUnique({ where: { childId: seed.childId } }))!.generation).toBe(1);
  });
});
