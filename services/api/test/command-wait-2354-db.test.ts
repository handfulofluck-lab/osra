import { execFile, spawn } from "node:child_process";
import { once } from "node:events";
import { setTimeout as sleep } from "node:timers/promises";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import fastifyJwt from "@fastify/jwt";
import argon2 from "argon2";
import Fastify, { type FastifyInstance } from "fastify";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { authHeader, deviceHeader } from "./helpers.js";

/**
 * #2354: a computer's question that waits for a command, over real connections, PostgreSQL 16 and Redis. The database
 * client has ONE connection, so a wait that kept it would stop every other request here. All data is made up.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const redisUrl = process.env.OSRA_TEST_REDIS_URL;
const SCHEMA = "command_wait";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !(databaseUrl && redisUrl)) {
  throw new Error("OSRA_TEST_DATABASE_URL and OSRA_TEST_REDIS_URL are required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const LOOPBACK = ["127.0.0.1", "localhost", "::1"];
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!LOOPBACK.includes(target.hostname) || !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The command wait tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (redisUrl && !LOOPBACK.includes(new URL(redisUrl).hostname)) throw new Error("The command wait tests require Redis on loopback");
target?.searchParams.set("schema", SCHEMA);
target?.searchParams.set("connection_limit", "1");
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<object>()), wakeDeviceDetached: vi.fn(), wakeRevokedDeviceDetached: vi.fn(),
}));
vi.mock("../src/lib/deviceCommands.js", async (original) => ({ ...(await original<object>()) })); // so that a test can step in
const MAX_OPEN = 4;
vi.stubEnv("COMMAND_WAIT_MAX_OPEN", String(MAX_OPEN));
if (redisUrl) vi.stubEnv("REDIS_URL", redisUrl);

const { prisma } = await import("../src/db.js");
const { getRedis } = await import("../src/redis.js");
const { CommandWaits, WAIT_OFF_KEY, WAIT_SWITCH_CHANNEL, commandWaits, maxOpenFromEnv } = await import("../src/lib/commandWait.js");
const commands = await import("../src/lib/deviceCommands.js");
const { enqueueDeviceCommand, expireEndedCommands } = commands;
const { grantEntitlement } = await import("../src/lib/entitlement.js");
const { runServicePause } = await import("../src/jobs/servicePause.js");
const { registerLoadShedding } = await import("../src/middleware/loadShedding.js");
const { registerRequestLog } = await import("../src/lib/requestLog.js");
const { sessionGuardHook } = await import("../src/middleware/sessionGuard.js");
const { deviceRoutes } = await import("../src/routes/devices.js");
const { familyRoutes } = await import("../src/routes/family.js");

afterAll(() => { if (redisUrl) getRedis().disconnect(); });

const describeDatabase = databaseUrl && redisUrl ? describe.sequential : describe.skip;
const JWT_SECRET = "made-up-secret-for-the-command-wait-tests-only";
const PASSWORD = "made-up-Password-1";
const MAX_IN_FLIGHT = 2;

describeDatabase("a computer's question waits for a command", () => {
  let app: FastifyInstance;
  let shed: { inFlight: () => number };
  let base = "";
  let passwordHash = "";
  const logged: Array<Record<string, unknown>> = [];
  const other = new CommandWaits(MAX_OPEN); // the second API task

  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl }, shell: process.platform === "win32", maxBuffer: 4 * 1024 * 1024,
    });
    passwordHash = await argon2.hash(PASSWORD);
    await getRedis().del(WAIT_OFF_KEY);
    const stream = { write: (line: string) => { logged.push(JSON.parse(line) as Record<string, unknown>); } };
    app = Fastify({ logger: { level: "info", stream }, disableRequestLogging: true });
    registerRequestLog(app, 1);
    shed = registerLoadShedding(app, MAX_IN_FLIGHT);
    await app.register(fastifyJwt, { secret: JWT_SECRET });
    app.addHook("preHandler", sessionGuardHook);
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    await app.register(familyRoutes, { prefix: "/v1/family" });
    base = await app.listen({ port: 0, host: "127.0.0.1" });
    commandWaits.start();
    other.start();
    await vi.waitFor(async () => {
      for (const waits of [commandWaits, other]) {
        const wait = await waits.open("nobody");
        expect(wait).not.toBeNull();
        wait!.close();
      }
    }, 5_000);
  }, 120_000);

  afterEach(async () => {
    await getRedis().del(WAIT_OFF_KEY);
    await vi.waitFor(() => expect(commandWaits.openCount()).toBe(0));
    expect(shed.inFlight()).toBe(0);
  });

  afterAll(async () => {
    await commandWaits.stop();
    await other.stop();
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  async function computer(data: { platform?: string; pairedAt?: Date | null } = {}) {
    const family = await prisma.family.create({ data: { name: "Wait test", region: "EU" } });
    const parent = await prisma.parent.create({ data: { familyId: family.id, email: `${family.id}@example.test`, passwordHash, displayName: "Owner", role: "owner" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    await prisma.consentRecord.create({ data: { childId: child.id, parentId: parent.id, jurisdiction: "EU", method: "checkbox_attestation" } });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "windows", model: "Test PC", osVersion: "11", pairedAt: new Date(), lastSeen: new Date(), ...data },
    });
    const key = deviceHeader(app, { deviceId: device.id, childId: child.id, familyId: family.id });
    return { id: device.id, childId: child.id, key, parent: authHeader(app, family.id, parent.id) };
  }
  type Computer = Awaited<ReturnType<typeof computer>>;

  async function ask(c: Computer, word = "&wait=1", signal?: AbortSignal) {
    const since = performance.now();
    const res = await fetch(`${base}/v1/devices/${c.id}/commands?ack=bonus_time&release=1${word}`, { headers: c.key, signal });
    const body = await res.json() as Array<{ type: string }>;
    return { status: res.status, answer: res.headers.get("x-command-wait"), after: res.headers.get("x-poll-after"), body, ms: performance.now() - since };
  }
  const open = (n: number) => vi.waitFor(() => { expect(commandWaits.openCount()).toBe(n); expect(shed.inFlight()).toBe(0); }, 3_000);
  /** Starts to wait and says when it does. */
  async function waiting(c: Computer, n = 1) {
    const answer = ask(c);
    await open(n);
    return { answer };
  }

  it("a Lock ends the wait at once; the next question fetches it, once", async () => {
    const c = await computer();
    const { answer } = await waiting(c);
    await enqueueDeviceCommand(c.id, "lock");
    expect(await answer).toMatchObject({ status: 200, answer: "again", body: [] });
    // Nothing was handed out into a connection that may be dead by now.
    expect(await prisma.deviceCommand.findFirst({ where: { deviceId: c.id } })).toMatchObject({ status: "pending", attempts: 0 });
    const next = await ask(c);
    expect(next).toMatchObject({ answer: "again" });
    expect(next.body.map((x) => x.type)).toEqual(["lock"]);
  });

  it("a Lock sent after the queue was read and before the wait began is not missed", async () => {
    const c = await computer();
    const { claimPendingCommands } = commands;
    vi.spyOn(commands, "claimPendingCommands").mockImplementationOnce(async (...args) => {
      const nothing = await claimPendingCommands(...args);
      await enqueueDeviceCommand(c.id, "lock");
      return nothing;
    });
    const answer = await ask(c);
    expect(answer).toMatchObject({ answer: "again", body: [] });
    expect(answer.ms).toBeLessThan(5_000);
    expect((await ask(c)).body.map((x) => x.type)).toEqual(["lock"]);
  });

  // Mutants: pause the family without telling its devices; ask for the commands before the pause is settled.
  it("a pause of the family ends the wait, and the next question settles it before a Lock is handed out (#2024)", async () => {
    vi.stubEnv("PLAN_PAUSE_ENABLED", "true");
    const c = await computer();
    const { familyId } = await prisma.child.findUniqueOrThrow({ where: { id: c.childId } });
    const now = Date.now();
    const HOUR = 3_600_000;
    await grantEntitlement({
      familyId, source: "google_play", productId: "family.monthly", expiresAt: new Date(now - 90 * HOUR).toISOString(), autoRenews: true,
      storeRef: `held-${c.id}`, effectiveAt: new Date(now - 80 * HOUR).toISOString(), cause: "test", state: "on_hold",
    });
    let clock = new Date(now);
    const job = () => runServicePause({
      enabled: true, clock: () => clock, log: () => {}, sender: { name: "test", send: async () => ({ ok: true }) },
      stores: { google_play: {
        verifySubscription: async (token) => ({
          familyIdFromObfuscatedAccountId: null, state: "on_hold", storeRef: token, expiryTime: new Date(now - 90 * HOUR).toISOString(),
          productId: "family.monthly", linkedStoreRef: null, autoRenews: true, acknowledgementState: "acknowledged",
        }),
        acknowledgeSubscription: async () => {},
      } },
    });
    await job();
    clock = (await prisma.servicePause.findUniqueOrThrow({ where: { familyId } })).pausesAt!;
    const { answer } = await waiting(c);
    await job();
    expect(await prisma.servicePause.findUnique({ where: { familyId } })).toMatchObject({ state: "paused" });
    const over = await answer;
    expect(over).toMatchObject({ status: 200, answer: "again", body: [] });
    expect(over.ms).toBeLessThan(10_000);
    await enqueueDeviceCommand(c.id, "lock");
    expect((await ask(c)).body.map((x) => x.type).sort()).toEqual(["rules_updated", "unlock"]);
    vi.stubEnv("PLAN_PAUSE_ENABLED", "");
  });

  it("waiting questions take no place in the load limit and no database connection", async () => {
    const computers = await Promise.all(Array.from({ length: MAX_OPEN }, () => computer()));
    const answers: Array<ReturnType<typeof ask>> = [];
    for (const [i, c] of computers.entries()) answers.push((await waiting(c, i + 1)).answer);
    // One more: the places are full, so it hears "off" at once, never a 503.
    const late = await computer();
    expect(await ask(late)).toMatchObject({ status: 200, answer: "off", after: "60", body: [] });
    await enqueueDeviceCommand(late.id, "unlock");
    expect((await ask(late)).body.map((x) => x.type)).toEqual(["unlock"]);
    for (const c of computers) await enqueueDeviceCommand(c.id, "lock");
    for (const a of answers) expect(await a).toMatchObject({ status: 200, answer: "again" });
  });

  it("one question per computer: the second ends the first, on this task and on another", async () => {
    const c = await computer();
    const first = (await waiting(c)).answer;
    const second = ask(c);
    expect(await first).toMatchObject({ status: 200, answer: "off", body: [] });
    await open(1);
    await sleep(5);
    const elsewhere = await other.open(c.id);
    expect(await second).toMatchObject({ answer: "off" });
    // The word of an older question that comes late doesn't end the newer one.
    await getRedis().publish(`device:${c.id}:waits`, JSON.stringify({ id: "zzz", since: Date.now() - 60_000 }));
    await sleep(100);
    expect(other.openCount()).toBe(1);
    elsewhere!.close();
  });

  it("of many questions in the same millisecond the last one stays", async () => {
    const clock = vi.spyOn(Date, "now").mockReturnValue(Date.now());
    try {
      for (let round = 0; round < 10; round++) {
        await commandWaits.open("hasty");
        const last = await commandWaits.open("hasty");
        await getRedis().publish("device:other:commands", "{}"); // Redis has told everything before this
        await sleep(20);
        expect(commandWaits.openCount()).toBe(1);
        last!.close();
      }
    } finally {
      clock.mockRestore();
    }
  });

  it("a removed computer hears it at once, and its key opens nothing any more", async () => {
    const c = await computer();
    const { answer } = await waiting(c);
    const res = await fetch(`${base}/v1/devices/${c.id}`, {
      method: "DELETE", headers: { ...c.parent, "content-type": "application/json" }, body: JSON.stringify({ password: PASSWORD }),
    });
    expect(res.status).toBe(200);
    expect(await answer).toMatchObject({ answer: "again", body: [] });
    expect(await ask(c)).toMatchObject({ status: 401, answer: null });
    expect(commandWaits.openCount()).toBe(0);
  });

  it("consent withdrawn: the wait ends at once, the next question is a 428 with the waiting Unlock", async () => {
    const c = await computer();
    const { answer } = await waiting(c);
    const res = await fetch(`${base}/v1/family/children/${c.childId}/consent/revoke`, { method: "POST", headers: c.parent });
    expect(res.status).toBe(200);
    expect(await answer).toMatchObject({ answer: "again", body: [] });
    await enqueueDeviceCommand(c.id, "unlock");
    const next = await ask(c);
    expect(next).toMatchObject({ status: 428, answer: null });
    expect(next.body).toMatchObject({ releaseCommands: [{ type: "unlock" }] });
  });

  it("protection that ends without a command to the computer ends the wait too", async () => {
    const c = await computer();
    const { answer } = await waiting(c);
    await expireEndedCommands(c.childId);
    expect(await answer).toMatchObject({ answer: "again", body: [] });
  });

  it("the switch ends every wait and allows no new one until it is taken back", async () => {
    const run = (word: string) => promisify(execFile)(process.execPath, ["--import", "tsx", "src/scripts/command-wait-switch.ts", word], {
      cwd: fileURLToPath(new URL("..", import.meta.url)), env: process.env,
    });
    const c = await computer();
    const { answer } = await waiting(c);
    expect((await run("off")).stdout).toContain("switched off since");
    expect(await answer).toMatchObject({ status: 200, answer: "off", after: "60" });
    expect(await ask(c)).toMatchObject({ status: 200, answer: "off" });
    // A Lock still comes, and with it the word that nobody waits now (Codex's review of #2384).
    await enqueueDeviceCommand(c.id, "lock");
    const withLock = await ask(c);
    expect(withLock).toMatchObject({ status: 200, answer: "off" });
    expect(withLock.body.map((x) => x.type)).toEqual(["lock"]);
    expect((await run("on")).stdout).toContain("allowed");
    const again = (await waiting(c)).answer;
    await enqueueDeviceCommand(c.id, "ring");
    expect(await again).toMatchObject({ answer: "again" });
  });

  it("a task that stops with waits open answers them first, then stops", async () => {
    // Below 32768: from there on Linux hands the ports to outgoing connections, and the task could not listen.
    const port = 20_000 + Math.floor(Math.random() * 12_000);
    const task = spawn(process.execPath, ["--import", "tsx", "src/server.ts"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)), stdio: "ignore",
      env: { ...process.env, NODE_ENV: "test", DATABASE_URL: schemaUrl, PORT: String(port), JWT_SECRET, JOBS_ENABLED: "0", SKIP_PRISMA_SYNC_CHECK: "1" },
    });
    const stopped = once(task, "exit");
    try {
      const c = await computer();
      const url = `http://127.0.0.1:${port}/v1/devices/${c.id}/commands?ack=bonus_time&release=1`;
      await vi.waitFor(async () => expect((await fetch(url, { headers: c.key })).status).toBe(200), { timeout: 30_000, interval: 200 });
      const answer = fetch(`${url}&wait=1`, { headers: c.key });
      expect(await Promise.race([answer, sleep(1_500)])).toBeUndefined(); // it waits
      task.kill("SIGTERM");
      const res = await answer;
      expect([res.status, res.headers.get("x-command-wait"), await res.json()]).toEqual([200, "off", []]);
      expect(await stopped).toEqual([null, "SIGTERM"]);
    } finally {
      task.kill("SIGKILL");
    }
  }, 60_000);

  it("a computer that hangs up gives its place back", async () => {
    const c = await computer();
    const hangUp = new AbortController();
    const gone = ask(c, "&wait=1", hangUp.signal).catch(() => "gone");
    await open(1);
    hangUp.abort();
    expect(await gone).toBe("gone");
    await open(0);
  });

  it("a computer that hangs up while its place is taken gives it back too", async () => {
    const c = await computer();
    const hangUp = new AbortController();
    const open = commandWaits.open.bind(commandWaits);
    let taken = 0;
    vi.spyOn(commandWaits, "open").mockImplementationOnce(async (id) => {
      const wait = await open(id);
      taken = commandWaits.openCount();
      hangUp.abort();
      await sleep(200);
      return wait;
    });
    expect(await ask(c, "&wait=1", hangUp.signal).catch(() => "gone")).toBe("gone");
    await vi.waitFor(() => { expect(taken).toBe(1); expect(commandWaits.openCount()).toBe(0); }, 3_000);
  });

  it("nobody but the computer itself waits or ends its wait", async () => {
    const c = await computer();
    const { answer } = await waiting(c);
    const sibling = await prisma.device.create({
      data: { childId: c.childId, platform: "windows", model: "Second PC", osVersion: "11", pairedAt: new Date(), lastSeen: new Date() },
    });
    const { familyId } = await prisma.child.findUniqueOrThrow({ where: { id: c.childId } });
    const key = deviceHeader(app, { deviceId: sibling.id, childId: c.childId, familyId });
    expect((await ask({ ...c, key })).answer).toBeNull();
    expect((await ask({ ...c, key: c.parent as Computer["key"] })).answer).toBeNull();
    expect(commandWaits.openCount()).toBe(1);
    await enqueueDeviceCommand(c.id, "lock");
    expect(await answer).toMatchObject({ answer: "again" });
  });

  it("nobody else waits: a phone, a new computer, a peek, a question without the word", async () => {
    const quick = async (c: Computer, word?: string) => {
      const a = await ask(c, word);
      expect(a).toMatchObject({ status: 200, answer: null, body: [] });
      expect(a.ms).toBeLessThan(2_000);
    };
    await quick(await computer({ platform: "android" }));
    await quick(await computer({ pairedAt: null }));
    const c = await computer();
    await quick(c, "&wait=1&peek=1");
    await quick(c, "&wait=50");
    await quick(c, "");
  });

  it("the log keeps the waiting apart from the answer time", async () => {
    const c = await computer();
    const { answer } = await waiting(c);
    await sleep(1_100);
    await enqueueDeviceCommand(c.id, "lock");
    await answer;
    const line = await vi.waitFor(() => {
      const found = logged.find((l) => l.waitedMs !== undefined && String(l.url).includes(c.id));
      expect(found).toBeDefined();
      return found!;
    });
    expect(line.waitedMs).toBeGreaterThan(1_000);
    expect(line.durationMs).toBeLessThan(1_000);
  });

  it("a wait ends by itself, and without Redis nobody waits", async () => {
    const short = new CommandWaits(2, 200);
    expect(await short.open("computer")).toBeNull(); // it doesn't listen yet
    short.start();
    const wait = await vi.waitFor(async () => {
      const w = await short.open("computer");
      expect(w).not.toBeNull();
      return w!;
    }, 5_000);
    expect(await wait.over).toBe("again");
    const cut = await short.open("computer");
    (short as unknown as { subscriber: { disconnect(reconnect: boolean): void } }).subscriber.disconnect(true);
    expect(await cut!.over).toBe("off");
    // It listens again by itself.
    await vi.waitFor(async () => {
      const w = await short.open("computer");
      expect(w).not.toBeNull();
      await getRedis().publish("device:computer:commands", "{}");
      expect(await w!.over).toBe("again");
    }, 5_000);
    await short.stop();
  });
});

describeDatabase("many waits", () => {
  it("the switch ends all of them, in groups, and none that began later", async () => {
    const many = new CommandWaits(100);
    many.start();
    await vi.waitFor(async () => expect(await many.open("c0")).not.toBeNull(), 5_000);
    const waits = await Promise.all(Array.from({ length: 70 }, (_, i) => many.open(`c${i}`)));
    await getRedis().publish(WAIT_SWITCH_CHANNEL, "off");
    await waits[0]!.over;
    expect(many.openCount()).toBeGreaterThan(0); // others get their turn in between
    const later = await many.open("later");
    expect(new Set(await Promise.all(waits.map((w) => w!.over)))).toEqual(new Set(["off"]));
    expect(many.openCount()).toBe(1);
    later!.close();
    await many.stop();
  });
});

it("the number of places is a whole number above 0, or there is no waiting", async () => {
  expect(["", "0", "-5", "2.5", "many", undefined].map(maxOpenFromEnv)).toEqual([0, 0, 0, 0, 0, 0]);
  expect(maxOpenFromEnv("500")).toBe(500);
  const off = new CommandWaits(0);
  off.start();
  expect(await off.open("computer")).toBeNull();
});
