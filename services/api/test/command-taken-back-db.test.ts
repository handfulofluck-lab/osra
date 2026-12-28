import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp, deviceHeader } from "./helpers.js";

/**
 * A Windows computer takes back its confirmation of a Lock or Pause (`lost`), and gives it again, on real PostgreSQL.
 * All data is made up. Runs in its own schema of the loopback, trust-only `osra_test_*` database CI provides.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "command_taken_back";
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

describeDatabase("a computer takes back a confirmation, on real PostgreSQL", () => {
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

  async function device(platform = "windows") {
    const family = await prisma.family.create({ data: { name: "Taken back test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    return prisma.device.create({
      data: { childId: child.id, platform, model: "Test PC", osVersion: "11", pairedAt: new Date(Date.now() - 100 * HOUR), lastSeen: new Date() },
      include: { child: true },
    });
  }
  type Device = Awaited<ReturnType<typeof device>>;
  const say = async (d: Device, id: string, status: "ok" | "lost") => (await app.inject({
    method: "POST", url: `/v1/devices/${d.id}/commands/${id}/ack`, payload: { status },
    headers: deviceHeader(app, { deviceId: d.id, childId: d.childId, familyId: d.child.familyId }),
  })).statusCode;
  /** Sent by a parent, run and confirmed by the computer. */
  async function confirmed(d: Device, type: string) {
    const { id } = await enqueueDeviceCommand(d.id, type);
    await claimPendingCommands(d.id);
    expect(await say(d, id, "ok")).toBe(200);
    return id;
  }
  const shown = async (d: Device, id: string) => (await listDeviceCommands(d.id)).find((c) => c.id === id)!;
  const makeOlder = (id: string, hours: number) => prisma.deviceCommand.update({
    where: { id }, data: { createdAt: new Date(Date.now() - hours * HOUR), expiresAt: new Date(Date.now() - (hours - 24) * HOUR) },
  });

  /** Mutants: keep `ackedAt`, so the app still names a time of confirmation; send a notification; tell the app nothing. */
  it.each(["lock", "pause"])("a %s reads as not confirmed, and as confirmed again after the next ok", async (type) => {
    const d = await device();
    const id = await confirmed(d, type);
    vi.clearAllMocks();
    expect(await say(d, id, "lost")).toBe(200);
    expect(await shown(d, id)).toMatchObject({ status: "delivered", ackedAt: null });
    expect(await say(d, id, "lost")).toBe(200); // the first answer got lost
    expect(await say(d, id, "ok")).toBe(200);
    expect(await shown(d, id)).toMatchObject({ status: "acked", ackedAt: expect.any(Date) });
    expect(vi.mocked(publishFamilyEvent).mock.calls.map(([, event]) => [event.type, (event.payload as { status?: string }).status]))
      .toEqual([["command_acked", "delivered"], ["command_acked", "delivered"], ["command_acked", "acked"]]);
    expect(notifyParentsOfAlert).not.toHaveBeenCalled();
    expect(await prisma.alert.count({ where: { deviceId: d.id } })).toBe(0);
  });

  /** Mutant: leave its tries as they are -> two minutes later the computer gets the same Lock a second time. */
  it("is never offered a second time", async () => {
    const d = await device();
    const id = await confirmed(d, "lock");
    await say(d, id, "lost");
    await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(Date.now() - HOUR) } });
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
  });

  /** Mutants: let a phone do it; another computer; an Unlock; one that was never confirmed. */
  it("only a Windows computer, only its own, only a confirmed Lock or Pause", async () => {
    for (const platform of ["android", "ios", "macos"]) {
      const phone = await device(platform);
      const id = await confirmed(phone, "lock");
      expect(await say(phone, id, "lost")).toBe(404);
      expect((await shown(phone, id)).status).toBe("acked");
    }
    const [d, other] = [await device(), await device()];
    const waiting = await enqueueDeviceCommand(d.id, "lock");
    expect(await say(d, waiting.id, "lost")).toBe(404);
    await claimPendingCommands(d.id);
    expect(await say(d, waiting.id, "lost")).toBe(404);
    expect(await say(d, waiting.id, "ok")).toBe(200);
    expect(await say(other, waiting.id, "lost")).toBe(404);
    expect((await shown(d, waiting.id)).status).toBe("acked");
    const unlock = await confirmed(d, "unlock");
    expect(await say(d, unlock, "lost")).toBe(404);
    expect((await shown(d, unlock)).status).toBe("acked");
  });

  /** Mutant: take back an older one -> the app shows a Lock on a computer that the parent has opened. */
  it("nothing with a newer command of its pair, sent or confirmed", async () => {
    const d = await device();
    const lock = await confirmed(d, "lock");
    const { id: unlock } = await enqueueDeviceCommand(d.id, "unlock");
    expect(await say(d, lock, "lost")).toBe(404);
    await claimPendingCommands(d.id);
    expect(await say(d, unlock, "ok")).toBe(200);
    expect(await say(d, lock, "lost")).toBe(404);
    // A Pause is a pair of its own.
    const again = await confirmed(d, "lock");
    await confirmed(d, "pause");
    expect(await say(d, again, "lost")).toBe(200);
  });

  /** Mutant: a late ok puts the Lock on top of the Unlock. */
  it.each([["ok", "unlock"], ["unlock", "ok"]])("an Unlock meanwhile wins, %s before %s", async (first) => {
    const d = await device();
    const lock = await confirmed(d, "lock");
    await say(d, lock, "lost");
    const { id: unlock } = await enqueueDeviceCommand(d.id, "unlock");
    expect(await shown(d, lock)).toMatchObject({ status: "expired", result: { reason: "superseded" } });
    expect(await say(d, lock, "lost")).toBe(404);
    expect((await claimPendingCommands(d.id)).map((c) => c.id)).toEqual([unlock]);
    for (const id of first === "ok" ? [lock, unlock] : [unlock, lock]) expect(await say(d, id, "ok")).toBe(200);
    const [newest] = (await listDeviceCommands(d.id)).filter((c) => c.status === "acked");
    expect(newest.id).toBe(unlock);
  });

  /** Mutants: let it run out -> Home offers "Lock" for a locked computer; let every delivered one stand for ever. */
  it("a Lock of 25 hours ago that was taken back still stands, and one that was never confirmed has run out", async () => {
    const d = await device();
    const id = await confirmed(d, "lock");
    await makeOlder(id, 25);
    expect((await shown(d, id)).status).toBe("acked");
    expect(await say(d, id, "lost")).toBe(200);
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
    expect((await shown(d, id)).status).toBe("delivered");
    expect(await say(d, id, "ok")).toBe(200);
    expect((await shown(d, id)).status).toBe("acked");

    const other = await device();
    const { id: ordinary } = await enqueueDeviceCommand(other.id, "lock");
    await claimPendingCommands(other.id);
    await makeOlder(ordinary, 25);
    expect((await shown(other, ordinary)).status).toBe("unconfirmed");
  });

  /** Mutant: take it for a Lock that the PIN screen kept from running -> the computer gets the same Lock a second time. */
  it("a late report of the PIN from before the Lock doesn't offer it again", async () => {
    const d = await device();
    const id = await confirmed(d, "lock");
    await say(d, id, "lost");
    await recordPinUnlock(d, { id: randomUUID(), waitedMs: HOUR }, new Date());
    expect(await shown(d, id)).toMatchObject({ status: "delivered", result: { reason: "taken_back" } });
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
  });

  /** Mutants: take back what the PIN ended; forget that a taken back Lock of yesterday was confirmed once. */
  it.each([1, 25])("the parent PIN ends a Lock of %i hours ago, taken back or not", async (hours) => {
    for (const takenBack of [true, false]) {
      const d = await device();
      const id = await confirmed(d, "lock");
      await makeOlder(id, hours);
      if (takenBack) expect(await say(d, id, "lost")).toBe(200);
      await recordPinUnlock(d, { id: randomUUID(), waitedMs: 0 }, new Date());
      const [newest] = await listDeviceCommands(d.id);
      expect(newest).toMatchObject({ type: "unlock", status: "acked", result: { reason: "parent_pin" } });
      expect(await say(d, id, "lost")).toBe(404);
      await say(d, id, "ok");
      expect((await listDeviceCommands(d.id)).filter((c) => c.status === "acked")[0]).toMatchObject({ type: "unlock" });
    }
  });

  /** Mutant: no common lock -> now and then the Lock reads as waiting on top of nothing, beside an Unlock that did not end it. */
  it("an Unlock at the same moment leaves one clear order", async () => {
    for (let i = 0; i < 10; i++) {
      const d = await device();
      const lock = await confirmed(d, "lock");
      const [code] = await Promise.all([say(d, lock, "lost"), enqueueDeviceCommand(d.id, "unlock")]);
      expect((await shown(d, lock)).status).toBe(code === 200 ? "expired" : "acked");
    }
  });
});
