import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp, deviceHeader } from "./helpers.js";

/**
 * An Android phone takes back its confirmation of a Lock (`lost`) and gives it again, with a rising number (ADR-0095,
 * addition for phones), on real PostgreSQL.
 * All data is made up. Runs in its own schema of the loopback, trust-only `osra_test_*` database CI provides.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "phone_lock_taken_back";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The device command tests require a dedicated, trust-only osra_test_* database on loopback");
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
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<typeof import("../src/lib/push/notify.js")>()),
  wakeDeviceDetached: vi.fn(),
  notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");
const { notifyParentsOfAlert } = await import("../src/lib/push/notify.js");
const { claimPendingCommands, enqueueDeviceCommand, listDeviceCommands } = await import("../src/lib/deviceCommands.js");
const { recordPinUnlock } = await import("../src/lib/pinUnlock.js");
const { deviceRoutes } = await import("../src/routes/devices.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const HOUR = 3_600_000;

describeDatabase("a phone takes back that it confirmed a Lock, on real PostgreSQL", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;

  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      shell: process.platform === "win32",
      maxBuffer: 4 * 1024 * 1024,
    });
    app = await buildApp(deviceRoutes, "/v1/devices");
  }, 120_000);

  afterAll(async () => {
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  beforeEach(() => vi.clearAllMocks());

  async function phone(platform = "android") {
    const family = await prisma.family.create({ data: { name: "Phone test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    return prisma.device.create({
      data: { childId: child.id, platform, model: "Test Phone", osVersion: "14", pairedAt: new Date(Date.now() - 100 * HOUR), lastSeen: new Date() },
      include: { child: true },
    });
  }
  type Phone = Awaited<ReturnType<typeof phone>>;
  const say = async (d: Phone, id: string, status: "ok" | "failed" | "lost", seq?: unknown) => (await app.inject({
    method: "POST", url: `/v1/devices/${d.id}/commands/${id}/ack`, payload: { status, ...(seq === undefined ? {} : { detail: { seq } }) },
    headers: deviceHeader(app, { deviceId: d.id, childId: d.childId, familyId: d.child.familyId }),
  })).statusCode;
  async function confirmed(d: Phone, type = "lock", seq?: number) {
    const { id } = await enqueueDeviceCommand(d.id, type);
    await claimPendingCommands(d.id);
    expect(await say(d, id, "ok", seq)).toBe(200);
    return id;
  }
  const shown = async (d: Phone, id: string) => (await listDeviceCommands(d.id)).find((c) => c.id === id)!;

  /** Mutants: keep `ackedAt`; send a notification; lose the number on the way. */
  it("reads as waiting for the phone, and as confirmed again after the next ok", async () => {
    const d = await phone();
    const id = await confirmed(d);
    vi.clearAllMocks();
    expect(await say(d, id, "lost", 1)).toBe(200);
    expect(await shown(d, id)).toMatchObject({ status: "delivered", ackedAt: null, result: { reason: "taken_back", seq: 1 } });
    expect(await say(d, id, "ok", 2)).toBe(200);
    expect(await shown(d, id)).toMatchObject({ status: "acked", ackedAt: expect.any(Date), result: { seq: 2 } });
    expect(vi.mocked(publishFamilyEvent).mock.calls.map(([, event]) => (event.payload as { status?: string }).status))
      .toEqual(["delivered", "acked"]);
    expect(notifyParentsOfAlert).not.toHaveBeenCalled();
    expect(await prisma.alert.count({ where: { deviceId: d.id } })).toBe(0);
  });

  /** Mutants: compare with `<` instead of `<=`; compare only one of the two answers. */
  it("a late report changes nothing and is answered as done", async () => {
    const d = await phone();
    const id = await confirmed(d);
    for (const [status, seq, reads] of [
      ["lost", 3, "delivered"], ["ok", 2, "delivered"], ["ok", 3, "delivered"], ["lost", 3, "delivered"],
      ["ok", 5, "acked"], ["lost", 4, "acked"], ["lost", 5, "acked"], ["ok", 4, "acked"], ["lost", 6, "delivered"],
    ] as const) {
      expect(await say(d, id, status, seq), `${status} ${seq}`).toBe(200);
      expect((await shown(d, id)).status, `${status} ${seq}`).toBe(reads);
    }
  });

  /** Mutant: keep the first number while the phone still says ok -> a late `lost` in between wins. */
  it("the number goes up although it reads the same, and the app is always told what is stored", async () => {
    const d = await phone();
    const id = await confirmed(d, "lock", 10);
    expect(await say(d, id, "ok", 12)).toBe(200);
    vi.clearAllMocks();
    for (const [status, seq, reads, stored] of [
      ["lost", 11, "acked", 12], ["lost", 13, "delivered", 13], ["lost", 13, "delivered", 13], ["ok", 12, "delivered", 13], ["ok", 14, "acked", 14],
    ] as const) {
      expect(await say(d, id, status, seq)).toBe(200);
      expect(await shown(d, id)).toMatchObject({ status: reads, result: { seq: stored } });
      expect(vi.mocked(publishFamilyEvent).mock.lastCall![1].payload).toMatchObject({ commandId: id, status: reads });
    }
    expect(notifyParentsOfAlert).not.toHaveBeenCalled();
  });

  /** Mutant: refuse every answer to a Lock with a newer Unlock -> the phone of today loses its first one. */
  it("the first ok still counts when the Unlock was already sent, with and without a number", async () => {
    for (const seq of [undefined, 1]) {
      const d = await phone();
      const { id } = await enqueueDeviceCommand(d.id, "lock");
      await claimPendingCommands(d.id);
      await enqueueDeviceCommand(d.id, "unlock");
      expect(await say(d, id, "ok", seq)).toBe(200);
      expect((await shown(d, id)).status).toBe("acked");
    }
  });

  /** Mutant: let the ordinary path confirm every delivered command -> the second copy of the first ok wins over `lost`. */
  it("a late copy of the first ok, which has no number, confirms nothing", async () => {
    const d = await phone();
    const id = await confirmed(d);
    expect(await say(d, id, "lost", 1)).toBe(200);
    expect(await say(d, id, "ok")).toBe(200);
    expect((await shown(d, id)).status).toBe("delivered");
  });

  /** Mutant: read a missing or broken number as the next one. */
  it("a phone with an older app, which sends no number, takes nothing back and is answered as before", async () => {
    const d = await phone();
    const id = await confirmed(d);
    for (const seq of [undefined, 0, -1, 1.5, "2", null, true]) expect(await say(d, id, "lost", seq), String(seq)).toBe(404);
    expect(await say(d, id, "ok")).toBe(404);
    expect((await shown(d, id)).status).toBe("acked");
    const { id: refused } = await enqueueDeviceCommand(d.id, "lock");
    await claimPendingCommands(d.id);
    expect(await say(d, refused, "failed")).toBe(200);
    expect((await shown(d, refused)).status).toBe("failed");
  });

  /** Mutants: Pause too; Unlock too; any phone; another phone's Lock; one that was never confirmed. */
  it("only its own Lock, only one it confirmed, only on Android", async () => {
    const [d, other, iphone] = [await phone(), await phone(), await phone("ios")];
    for (const type of ["pause", "unlock"]) expect(await say(d, await confirmed(d, type), "lost", 1), type).toBe(404);
    expect(await say(iphone, await confirmed(iphone), "lost", 1)).toBe(404);
    const { id } = await enqueueDeviceCommand(d.id, "lock");
    expect(await say(d, id, "lost", 1)).toBe(404);
    await claimPendingCommands(d.id);
    expect(await say(d, id, "lost", 1)).toBe(404);
    expect(await say(d, id, "ok")).toBe(200);
    expect(await say(other, id, "lost", 1)).toBe(404);
    expect(await say(other, id, "ok", 1)).toBe(404);
    expect((await shown(d, id)).status).toBe("acked");
    expect(await say(d, id, "failed", 2)).toBe(404);
  });

  /** Mutant: no look at newer commands -> a late message about the first Lock says something about the phone of now. */
  it("nothing about an older Lock once a newer Lock or Unlock is there", async () => {
    for (const type of ["lock", "unlock"]) {
      const d = await phone();
      const old = await confirmed(d);
      expect(await say(d, old, "lost", 1)).toBe(200);
      const newer = await confirmed(d, type);
      const before = await shown(d, old);
      expect(await say(d, old, "lost", 2)).toBe(404);
      for (const seq of [undefined, 1, 3]) expect(await say(d, old, "ok", seq), `${type}, ok ${seq}`).toBe(404);
      expect(await shown(d, old)).toEqual(before);
      expect((await shown(d, newer)).status).toBe("acked");
    }
  });

  /** Mutants: leave its tries as they are; put it back in the queue after the PIN; let it run out. */
  it("is never handed out again and stays open for an Unlock, also a day later and after a late report of the PIN", async () => {
    const d = await phone();
    const id = await confirmed(d);
    await say(d, id, "lost", 1);
    await recordPinUnlock(d, { id: randomUUID(), waitedMs: HOUR }, new Date());
    await prisma.deviceCommand.update({
      where: { id }, data: { deliveredAt: new Date(Date.now() - 25 * HOUR), expiresAt: new Date(Date.now() - HOUR) },
    });
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
    expect((await shown(d, id)).status).toBe("delivered");
  });

  /** Mutant: no common database lock -> now and then the older report is written last. */
  it("the highest number wins when they arrive at the same moment", async () => {
    for (let i = 0; i < 10; i++) {
      const d = await phone();
      const id = await confirmed(d);
      await Promise.all([say(d, id, "ok", 4), say(d, id, "lost", 5), say(d, id, "ok"), say(d, id, "lost", 3), say(d, id, "ok", 2)]);
      expect(await shown(d, id)).toMatchObject({ status: "delivered", result: { seq: 5 } });
    }
  });
});
