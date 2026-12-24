import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import fastifyJwt from "@fastify/jwt";
import Fastify from "fastify";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { deviceHeader } from "./helpers.js";

/**
 * What waits for a phone whose protection has ended, on a real Postgres: each safe command is handed out once, none
 * after its time, and an old Lock never comes back. Same database rules as device-commands-coalesce-db.test.ts.
 * Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "protection_end";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The device command tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "protection_end");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/push/notify.js", async (original) => ({ ...(await original<object>()), wakeDeviceDetached: vi.fn() }));

const { prisma } = await import("../src/db.js");
const { ackDeviceCommand, claimPendingCommands, claimReleaseCommands, enqueueDeviceCommand, enqueueResetPin, expireCommandsBeforeNewStart, expireEndedCommands, listDeviceCommands, peekReleaseCommands } = await import("../src/lib/deviceCommands.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

async function device() {
  const family = await prisma.family.create({ data: { name: "Command Order Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
  return prisma.device.create({ data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", pairedAt: new Date() } });
}

describeDatabase("commands around the end of protection, on real Postgres", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  const types = (commands: { type: string }[]) => commands.map((c) => c.type);
  const later = () => prisma.deviceCommand.updateMany({ data: { deliveredAt: new Date(Date.now() - 10 * 60_000) }, where: { status: "delivered" } });

  it("the five safe kinds are handed out once, in order, and nothing else is", async () => {
    const d = await device();
    const safe = ["unlock", "resume", "resume_internet", "sos_clear", "stop_ring"];
    for (const type of ["locate_now", ...safe, "rules_updated"]) await enqueueDeviceCommand(d.id, type);
    expect(types(await peekReleaseCommands(d.id))).toEqual(safe);
    expect(types(await claimReleaseCommands(d.id))).toEqual(safe);
    await later();
    expect(await claimReleaseCommands(d.id)).toEqual([]);
    const waiting = await prisma.deviceCommand.findMany({ where: { deviceId: d.id, status: "pending" } });
    expect(types(waiting).sort()).toEqual(["locate_now", "rules_updated"]);
  });

  it("two reads at once never hand out the same Unlock twice", async () => {
    const d = await device();
    await enqueueDeviceCommand(d.id, "unlock");
    const answers = await Promise.all(Array.from({ length: 6 }, () => claimReleaseCommands(d.id)));
    expect(answers.flat()).toHaveLength(1);
  });

  it("an Unlock whose time has run out is not sent, and another phone's is not either", async () => {
    const [d, other] = [await device(), await device()];
    await enqueueDeviceCommand(d.id, "unlock", {}, { ttlSeconds: -1 });
    await enqueueDeviceCommand(other.id, "unlock");
    expect(await peekReleaseCommands(d.id)).toEqual([]);
    expect(await claimReleaseCommands(d.id)).toEqual([]);
  });

  it("offline during the end, then a new start and a new Lock: the Lock is the last word", async () => {
    const d = await device();
    await enqueueDeviceCommand(d.id, "lock");
    await expireEndedCommands(d.childId);
    await enqueueDeviceCommand(d.id, "unlock");
    await expireCommandsBeforeNewStart(d.childId);
    await enqueueDeviceCommand(d.id, "lock");
    // The new Lock also ends the Unlock that nobody confirmed (#2024).
    expect(types(await claimPendingCommands(d.id, { ackCapable: true }))).toEqual(["lock"]);
  });

  it("an Unlock handed out during the end is not offered again after a new Lock", async () => {
    const d = await device();
    await enqueueDeviceCommand(d.id, "unlock");
    expect(await claimReleaseCommands(d.id)).toHaveLength(1);
    await expireCommandsBeforeNewStart(d.childId);
    await enqueueDeviceCommand(d.id, "lock");
    await later();
    expect(types(await claimPendingCommands(d.id, { ackCapable: true }))).toEqual(["lock"]);
  });

  it("a Lock stored just after the end does not come back with a new start", async () => {
    const d = await device();
    await expireEndedCommands(d.childId);
    await enqueueDeviceCommand(d.id, "lock");
    await expireCommandsBeforeNewStart(d.childId);
    expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
  });

  // #1108. Mutant: leaving `reset_pin` out of the end lets a PIN chosen before it change the phone after a new start.
  it("a PIN reset ends with the protection: no hash stays, and nothing changes the PIN after a new start", async () => {
    const [waiting, taken, other] = [await device(), await device(), await device()];
    for (const d of [waiting, taken, other]) expect((await enqueueResetPin(d.id, "synthetic-hash", { requestedBy: "p" })).ok).toBe(true);
    expect(types(await claimPendingCommands(taken.id, { ackCapable: true }))).toEqual(["reset_pin"]);
    await later();
    for (const d of [waiting, taken]) {
      await expireEndedCommands(d.childId);
      await expireCommandsBeforeNewStart(d.childId);
      expect(await claimPendingCommands(d.id, { ackCapable: true })).toEqual([]);
    }
    const row = (d: { id: string }) => prisma.deviceCommand.findFirstOrThrow({ where: { deviceId: d.id, type: "reset_pin" } });
    expect((await row(waiting)).payload).toEqual({});
    expect((await row(taken)).payload).toEqual({});
    // Never taken: not delivered. Taken without an answer: the PIN may have changed, so it isn't called undelivered.
    expect((await listDeviceCommands(waiting.id))[0].status).toBe("expired");
    expect((await listDeviceCommands(taken.id))[0].status).toBe("unconfirmed");
    // A late answer still counts, and another child's reset is untouched.
    expect((await ackDeviceCommand(taken.id, (await row(taken)).id, "ok"))?.status).toBe("acked");
    expect((await row(other)).payload).toEqual({ pinHash: "synthetic-hash" });
  });

  // The server is released before the app, so an installed build without `release=1` must not lose the Unlock.
  it("an older build gets the Unlock exactly once, with its next allowed read after consent is given again", async () => {
    const { deviceRoutes } = await import("../src/routes/devices.js");
    const app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    const d = await device();
    const { familyId } = await prisma.child.findUniqueOrThrow({ where: { id: d.childId } });
    const parent = await prisma.parent.create({
      data: { familyId, email: "protection-end@example.test", displayName: "Test Parent", passwordHash: "synthetic" },
    });
    const consent = (grantedAt: Date, revokedAt: Date | null) => prisma.consentRecord.create({
      data: { childId: d.childId, parentId: parent.id, jurisdiction: "EU", method: "credit_card", grantedAt, revokedAt },
    });
    const read = () => app.inject({
      method: "GET", url: `/v1/devices/${d.id}/commands?ack=1`,
      headers: deviceHeader(app, { deviceId: d.id, childId: d.childId, familyId }),
    });
    const stored = async () => (await prisma.deviceCommand.findFirstOrThrow({ where: { deviceId: d.id, type: "unlock" } })).status;

    await consent(new Date(Date.now() - 3_600_000), new Date());
    await enqueueDeviceCommand(d.id, "unlock");
    const ended = await read();
    expect(ended.statusCode).toBe(428);
    expect(ended.json()).toMatchObject({ protectionEnded: true, endKind: "final" });
    expect(ended.json()).not.toHaveProperty("releaseCommands");
    expect(await stored()).toBe("pending");

    await expireCommandsBeforeNewStart(d.childId);
    await consent(new Date(), null);
    expect(await stored()).toBe("pending");
    const allowed = await read();
    expect(allowed.statusCode).toBe(200);
    expect(types(allowed.json())).toEqual(["unlock"]);
    const second = await read();
    expect(second.statusCode).toBe(200);
    expect(second.json()).toEqual([]);
    await app.close();
  });
});
