import { randomUUID } from "node:crypto";
import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import type { PushProvider } from "../src/lib/push/types.js";

import { buildApp, authHeader, deviceHeader } from "./helpers.js";

/** Synthetic recovery checks. Local PostgreSQL, signed reports, captured push and mail.
 * restart() rebuilds Fastify and its database connection. Only the worker cases exit a real process.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const { SCHEMA } = await vi.hoisted(async () => {
  const { randomUUID } = await import("node:crypto");
  return { SCHEMA: "nightly_recovery_" + randomUUID().replaceAll("-", "") };
});
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["postgresql:", "postgres:"].includes(target.protocol) ||
    !["127.0.0.1", "[::1]"].includes(target.hostname) || target.search || target.hash ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The recovery tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (process.env.OSRA_TEST_DATABASE_URL) {
    const u = new URL(process.env.OSRA_TEST_DATABASE_URL);
    u.searchParams.set("schema", SCHEMA);
    u.searchParams.set("connection_limit", "8");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { signV2 } = await import("../src/lib/internalAuth.js");
const { runDeviceSilenceCheck, runDeviceUninstallProbe } = await import("../src/jobs/deviceSilence.js");
const { runSosReminderSweep } = await import("../src/jobs/sosReminder.js");
const { deviceRoutes } = await import("../src/routes/devices.js");
const { alertsRoutes } = await import("../src/routes/alerts.js");
const KEY = "synthetic-child-test";
const { setPushProviders } = await import("../src/lib/push/notify.js");
const { setEmailSender } = await import("../src/lib/email/index.js");
const { publishFamilyEvent } = await import("../src/realtime/gateway.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

const push = vi.fn(async (_token: string) => ({ ok: true as const, messageId: "m" }));
const provider: PushProvider = { platform: "android", send: push };
const email = vi.fn(async () => ({ ok: true as const, id: "e" }));

async function family() {
  const row = await prisma.family.create({ data: { name: "Recovery Test", region: "EU" } });
  const child = await prisma.child.create({ data: { familyId: row.id, displayName: "Test Child", birthYear: 2015 } });
  const device = await prisma.device.create({
    data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", status: "online", internalSecret: KEY, setupCompletedAt: new Date(), pairedAt: new Date(Date.now() - 3600_000), lastSeen: new Date() },
  });
  const parent = await prisma.parent.create({
    data: { familyId: row.id, email: `${row.id}@example.test`, displayName: "Test Parent", passwordHash: "x" },
  });
  await prisma.parentPushToken.create({ data: { parentId: parent.id, token: `synthetic-${row.id}`, platform: "android" } });
  return { family: row, child, device, parent };
}

describeDatabase("offline recovery on disposable PostgreSQL", () => {
  beforeAll(async () => {
    // Each run migrates its own empty schema and only drops that schema on exit.
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  beforeEach(() => {
    push.mockClear();
    email.mockClear();
    setEmailSender({ name: "capture", send: email });
    vi.mocked(publishFamilyEvent).mockClear();
    setPushProviders([provider]);
  });

  afterAll(async () => {
    setPushProviders(null);
    setEmailSender(null);
    try {
      await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    } finally {
      await prisma.$disconnect();
    }
  });

  let app: Awaited<ReturnType<typeof buildApp>>;
  async function startApp() {
    app = await buildApp(async (router) => {
      await router.register(deviceRoutes, { prefix: "/v1/devices" });
      await router.register(alertsRoutes, { prefix: "/v1/alerts" });
    }, "");
  }
  async function restart() {
    await app.close();
    await prisma.$disconnect();
    await startApp();
  }
  beforeEach(startApp);
  afterEach(async () => { await app.close(); });

  async function seed() {
    const home = await family();
    await prisma.consentRecord.create({ data: {
      childId: home.child.id, parentId: home.parent.id, jurisdiction: "EU", method: "sms_plus",
    } });
    const id = home.device.id;
    const prefix = `/v1/devices/${id}`;
    const asParent = () => authHeader(app, home.family.id, home.parent.id);
    const asPhone = () => deviceHeader(app, { familyId: home.family.id, childId: home.child.id, deviceId: id });
    return {
      id,
      pushCount: () => push.mock.calls.filter(([token]) => token === "synthetic-" + home.family.id).length,
      async send(command: "lock" | "unlock" | "pause" | "resume" | "pause_internet" | "resume_internet") {
        const r = await app.inject({ method: "POST", url: prefix + "/command", payload: { command }, headers: asParent() });
        expect(r.statusCode).toBe(200);
        expect(r.json().status).toBe("pending");
        return r.json().id as string;
      },
      async poll(acks = true) {
        const r = await app.inject({ method: "GET", url: prefix + "/commands" + (acks ? "?ack=1" : ""), headers: asPhone() });
        expect(r.statusCode).toBe(200);
        return r.json() as { id: string; type: string; attempt: number }[];
      },
      async reportOpening(id: string, relocked: boolean) {
        const r = await app.inject({ method: "POST", url: prefix + (relocked ? "/pin-relock" : "/pin-unlock"),
          headers: asPhone(), payload: relocked ? { id, waitedMs: 0, locked: true } : { id, waitedMs: 901_000, openMinutes: 15 } });
        expect(r.statusCode).toBe(204);
      },
      async history() {
        const r = await app.inject({ method: "GET", url: prefix + "/commands/history", headers: asParent() });
        expect(r.statusCode).toBe(200);
        return r.json().items as { id: string; type: string; status: string; attempts: number; ackedAt: string | null }[];
      },
      async receipt(command: string) {
        const r = await app.inject({ method: "GET", url: prefix + "/commands/" + command, headers: asParent() });
        expect(r.statusCode).toBe(200);
        return r.json().command as { id: string; type: string; status: string; ackedAt: string | null };
      },
      async ack(command: string) {
        const r = await app.inject({ method: "POST", url: prefix + "/commands/" + command + "/ack", headers: asPhone(), payload: { status: "ok" } });
        expect(r.statusCode).toBe(200);
      },
      async report(category: "sos" | "tamper", stamp: number, waitedMs?: number | string) {
        const raw = JSON.stringify({
          childId: home.child.id, deviceId: id, severity: "critical", category, title: "Synthetic", body: "Synthetic",
          dedupeKey: id + "|" + category + "|" + stamp,
          metadata: category === "sos" ? { tappedAt: new Date(stamp).toISOString(), waitedMs } : { type: "device_admin_removed" },
        });
        const r = await app.inject({
          method: "POST", url: "/v1/alerts/internal", payload: raw,
          headers: { "content-type": "application/json", "x-device-id": id, ...signV2(KEY, raw) },
        });
        expect([200, 201]).toContain(r.statusCode);
        return r.json().alert.id as string;
      },
      async inbox() {
        const r = await app.inject({ method: "GET", url: "/v1/alerts/", headers: asParent() });
        expect(r.statusCode).toBe(200);
        return r.json().items as { id: string; category: string; metadata: { type?: string } }[];
      },
    };
  }

  async function interrupt(step: "lose-reply" | "exit-at-push", id: string, stamp: number) {
    const redis = process.env.OSRA_TEST_REDIS_URL;
    if (!redis) throw new Error("Disposable local Redis required for the process interruption cases");
    const file = fileURLToPath(new URL("./fixtures/nightly-recovery-worker.ts", import.meta.url));
    const work = execFileAsync(process.execPath, ["--import", "tsx", file, step, id, String(stamp)], {
      cwd: apiRoot, timeout: 12_000, killSignal: "SIGKILL",
      env: { NODE_ENV: "test", DATABASE_URL: schemaUrl, REDIS_URL: redis, TSX_DISABLE_CACHE: "1" },
    });
    await expect(work).rejects.toMatchObject({ code: step === "lose-reply" ? 83 : 84, killed: false });
    await restart();
  }

  // Mutant: a process-local command cache is the only copy of a claimed Unlock.
  it("recovers Unlock when the serving process exits before sending the reply", async () => {
    const phone = await seed();
    const lock = await phone.send("lock");
    expect(await phone.poll()).toMatchObject([{ id: lock }]);
    await phone.ack(lock);
    const id = await phone.send("unlock");
    await interrupt("lose-reply", phone.id, Date.now());
    expect(await phone.receipt(id)).toMatchObject({ status: "delivered", ackedAt: null });
    await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    expect(await phone.poll()).toMatchObject([{ id, type: "unlock", attempt: 2 }]);
    await phone.ack(id);
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: the only SOS reminder state is in the process which tried to send it.
  it("recovers one SOS when the first process exits inside the push provider", async () => {
    const phone = await seed();
    const stamp = Date.now();
    await interrupt("exit-at-push", phone.id, stamp);
    const inbox = await phone.inbox();
    expect(inbox).toMatchObject([{ category: "sos" }]);
    const id = inbox[0].id;
    expect(await phone.report("sos", stamp)).toBe(id);
    expect(await phone.inbox()).toEqual(inbox);
    const row = await prisma.alert.findUniqueOrThrow({ where: { id } });
    const later = new Date(row.createdAt.getTime() + 121_000);
    const retries = await Promise.all([runSosReminderSweep(later), runSosReminderSweep(later)]);
    expect(retries.flatMap(r => r.pushed).filter(a => a.alertId === id)).toHaveLength(1);
    expect(phone.pushCount()).toBe(1);
  });

  // Mutant: an old undelivered Lock reappears after an Unlock or the unlock disappears with a lost HTTP response.
  it("recovers a lost unlock response after reconnect without delivering the superseded lock", async () => {
    const phone = await seed();
    const lock = await phone.send("lock");
    expect((await phone.poll()).map(c => c.id)).toEqual([lock]);
    // Lock applied, confirmation lost. The parent changes course while the simulated child is offline.
    const unlock = await phone.send("unlock");
    await restart();
    expect((await phone.poll()).map(c => c.id)).toEqual([unlock]);
    // Discard the full response before applying it. Advance only the delivery age, never the expiry.
    await prisma.deviceCommand.updateMany({
      where: { deviceId: phone.id, status: "delivered" }, data: { deliveredAt: new Date(Date.now() - 121_000) },
    });
    const concurrent = await Promise.all([phone.poll(), phone.poll()]);
    expect(concurrent.flat()).toMatchObject([{ id: unlock, type: "unlock", attempt: 2 }]);
    await phone.ack(unlock);
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: a legacy phone that asks only after reconnect receives both orders.
  it("sends only the final unlock to a legacy poll after a gap and two locks", async () => {
    const phone = await seed();
    await phone.send("lock");
    await phone.send("lock");
    const id = await phone.send("unlock");
    await restart();
    expect(await phone.poll(false)).toMatchObject([{ id, type: "unlock" }]);
    expect(await phone.poll(false)).toEqual([]);
  });

  // Mutant: the push is repeated on retry, or the first successful response never becomes visible to the parent.
  it.each(["sos", "tamper"] as const)("keeps a single %s after response loss and a router restart", async (category) => {
    const phone = await seed();
    const stamp = Date.now();
    const id = await phone.report(category, stamp);
    await restart();
    expect(await phone.report(category, stamp)).toBe(id);
    expect(await phone.inbox()).toMatchObject([{ id, category }]);
    expect(push).toHaveBeenCalledTimes(1);
    if (category === "sos") expect(email).toHaveBeenCalledTimes(1);
  });

  // Mutant: a delayed press becomes a new SOS on replay or silently loses its late indication.
  it.each([121_000, "121000"])("retains a late SOS and retries a failed push after restart (%s)", async waited => {
    const phone = await seed();
    const stamp = Date.now() - 121_000;
    push.mockRejectedValueOnce(new Error("synthetic offline provider"));
    const id = await phone.report("sos", stamp, waited);
    expect(push).toHaveBeenCalledTimes(1);
    await restart();
    const row = await prisma.alert.findUniqueOrThrow({ where: { id } });
    expect(row.metadata).toMatchObject({ sosArrivedLate: true });
    const later = new Date(row.createdAt.getTime() + 121_000);
    const repeats = await Promise.all([runSosReminderSweep(later), runSosReminderSweep(later)]);
    expect(repeats.flatMap(r => r.pushed).filter(a => a.alertId === id)).toHaveLength(1);
    expect(phone.pushCount()).toBe(2);
    expect(await phone.inbox()).toMatchObject([{ id, category: "sos" }]);
  });

  // Mutant: a late Lock acknowledgment confirms a later Unlock or undoes its confirmed receipt.
  it.each(["before", "after"])("isolates a delayed Lock acknowledgment %s Unlock confirmation", async order => {
    const phone = await seed();
    const lock = await phone.send("lock");
    expect(await phone.poll()).toMatchObject([{ id: lock }]);
    const unlock = await phone.send("unlock");
    expect(await phone.poll()).toMatchObject([{ id: unlock }]);
    await restart();
    if (order === "before") {
      await phone.ack(lock);
      expect(await phone.receipt(unlock)).toMatchObject({ id: unlock, status: "delivered", ackedAt: null });
    }
    await phone.ack(unlock);
    const confirmed = await phone.receipt(unlock);
    expect(confirmed).toMatchObject({ id: unlock, status: "acked", ackedAt: expect.any(String) });
    if (order === "after") await phone.ack(lock);
    expect(await phone.receipt(unlock)).toEqual(confirmed);
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: recovery resurrects an earlier lost Unlock after a newer timed PIN opening ended.
  it.each([1, 3])("keeps the phone relocked after a timed PIN and %i lost replies", async attempts => {
    const phone = await seed();
    const lock = await phone.send("lock");
    expect(await phone.poll()).toMatchObject([{ id: lock }]);
    await phone.ack(lock);
    const unlock = await phone.send("unlock");
    for (let i = 0; i < attempts; i++) {
      expect(await phone.poll()).toMatchObject([{ id: unlock, type: "unlock", attempt: i + 1 }]);
      await prisma.deviceCommand.update({ where: { id: unlock }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    }
    // Reconstruct the offline interval without waiting 15 minutes. Both commands precede
    // the timed opening. The lost Unlock would still be valid at the simulated reconnect.
    const t = Date.now();
    await prisma.deviceCommand.update({ where: { id: lock }, data: {
      createdAt: new Date(t - 1_420_000), deliveredAt: new Date(t - 1_419_000), ackedAt: new Date(t - 1_418_000),
    } });
    await prisma.deviceCommand.update({ where: { id: unlock }, data: {
      createdAt: new Date(t - 1_400_000), deliveredAt: new Date(t - 1_100_000),
    } });
    const opening = randomUUID();
    await phone.reportOpening(opening, false);
    await restart();
    await phone.reportOpening(opening, true);
    await phone.reportOpening(opening, true);
    expect(await phone.receipt(unlock)).toMatchObject({ id: unlock, status: "expired", ackedAt: null });
    expect(await phone.poll()).toEqual([]);
    const fresh = await phone.send("unlock");
    expect(await phone.poll()).toMatchObject([{ id: fresh }]);
  });

  // Mutant: an Unlock-only recovery policy also retries a Lock indefinitely.
  it("stops offering a Lock after three attempts", async () => {
    const phone = await seed();
    const lock = await phone.send("lock");
    for (let attempt = 1; attempt <= 3; attempt++) {
      expect(await phone.poll()).toMatchObject([{ id: lock, type: "lock", attempt }]);
      await prisma.deviceCommand.update({ where: { id: lock }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    }
    await restart();
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: the oldest delivered release remains eligible after a newer parent decision
  // on the same shield. iOS maps legacy Pause/Resume and Lock/Unlock to the same shield.
  it.each([
    ["unlock", "lock"], ["unlock", "unlock"], ["unlock", "pause"], ["resume", "lock"],
    ["lock", "unlock"], ["pause", "resume"], ["resume", "pause"], ["lock", "resume"], ["pause", "unlock"],
  ] as const)("does not repeat %s after newer %s confirmed on iOS", async (old, next) => {
    const phone = await seed();
    await prisma.device.update({ where: { id: phone.id }, data: { platform: "ios", osVersion: "18" } });
    const lost = await phone.send(old);
    expect(await phone.poll()).toMatchObject([{ id: lost, type: old }]);
    const latest = await phone.send(next);
    expect(await phone.poll()).toMatchObject([{ id: latest, type: next }]);
    await phone.ack(latest);
    expect(await phone.receipt(latest)).toMatchObject({ status: "acked" });
    await prisma.deviceCommand.update({ where: { id: lost }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    await restart();
    const retry = await phone.poll();
    expect(retry.map(c => c.type)).toEqual([]);
  });

  // Mutant: only supersede during enqueue. Seed the shape left by an older server,
  // with an acknowledged later action, and exercise each delivery path independently.
  it.each(["retry", "poll", "legacy", "peek", "claim", "release", "release-peek"] as const)(
    "keeps an old screen row out of %s after a later confirmed Pause", async path => {
      const phone = await seed();
      const queue = await import("../src/lib/deviceCommands.js");
      const t = Date.now();
      const lost = await prisma.deviceCommand.create({ data: {
        deviceId: phone.id, type: "unlock", createdAt: new Date(t - 124_000), expiresAt: new Date(t + 60_000),
        ...(path === "retry" ? { status: "delivered", deliveredAt: new Date(t - 123_000), attempts: 1 } : {}),
      } });
      await prisma.deviceCommand.create({ data: {
        deviceId: phone.id, type: "pause", status: "acked", createdAt: new Date(t - 122_000),
        deliveredAt: new Date(t - 121_000), ackedAt: new Date(t - 120_000), expiresAt: new Date(t - 1),
      } });
      if (path === "claim") expect(await queue.claimDeviceCommand(phone.id, lost.id)).toBeNull();
      else if (path === "peek") expect(await queue.peekPendingCommands(phone.id)).toEqual([]);
      else if (path === "release") expect(await queue.claimReleaseCommands(phone.id)).toEqual([]);
      else if (path === "release-peek") expect(await queue.peekReleaseCommands(phone.id)).toEqual([]);
      else expect(await phone.poll(path !== "legacy")).toEqual([]);
      expect(await prisma.deviceCommand.findUniqueOrThrow({ where: { id: lost.id } }))
        .toMatchObject({ attempts: path === "retry" ? 1 : 0, ackedAt: null });
    });

  // Mutant: a frozen clock gives different names on the same screen identical times.
  it("orders all screen names on a single clock even if the clock stalls", async () => {
    const phone = await seed();
    const { enqueueDeviceCommand } = await import("../src/lib/deviceCommands.js");
    const t = Date.now();
    for (const type of ["pause", "unlock", "resume", "lock", "lock"]) {
      await enqueueDeviceCommand(phone.id, type, {}, { now: () => t });
    }
    const rows = await prisma.deviceCommand.findMany({ where: { deviceId: phone.id }, orderBy: { createdAt: "asc" } });
    expect(rows.map(row => row.createdAt.getTime() - t)).toEqual([0, 1, 2, 3, 4]);
    expect(rows.map(row => row.status)).toEqual(["expired", "expired", "expired", "expired", "pending"]);
    expect(await phone.poll()).toMatchObject([{ id: rows[4].id, type: "lock" }]);
  });

  // Mutant: invent an acknowledgment or offer attempt four after all three responses were lost.
  it("reports a lost Unlock unconfirmed at expiry and accepts a fresh parent request", async () => {
    const phone = await seed();
    const id = await phone.send("unlock");
    for (let attempt = 1; attempt <= 3; attempt++) {
      expect(await phone.poll()).toMatchObject([{ id, type: "unlock", attempt }]);
      await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    }
    await restart();
    expect(await phone.poll()).toEqual([]);
    await prisma.deviceCommand.update({ where: { id }, data: { expiresAt: new Date(Date.now() - 1) } });
    expect(await phone.receipt(id)).toMatchObject({ status: "unconfirmed", ackedAt: null });
    const next = await phone.send("unlock");
    expect(next).not.toBe(id);
    expect(await phone.poll()).toMatchObject([{ id: next, type: "unlock", attempt: 1 }]);
    await phone.ack(next);
    expect(await phone.receipt(next)).toMatchObject({ status: "acked" });
  });

  // Mutant: the screen predicate is global, or an unrelated newer request hides the right device's release.
  it("preserves a waiting release on a different device, including direct claim and peek", async () => {
    const a = await seed();
    const b = await seed();
    const queue = await import("../src/lib/deviceCommands.js");
    const release = await a.send("unlock");
    const hold = await b.send("pause");
    expect(await queue.peekReleaseCommands(a.id)).toMatchObject([{ id: release }]);
    expect(await queue.claimDeviceCommand(b.id, release)).toBeNull();
    const claims = await Promise.all([queue.claimDeviceCommand(a.id, release), queue.claimDeviceCommand(a.id, release)]);
    expect(claims.filter(Boolean)).toMatchObject([{ id: release, type: "unlock" }]);
    expect(await b.poll()).toMatchObject([{ id: hold, type: "pause" }]);
  });

  // Mutant: a request refused before delivery competes with the last accepted screen action.
  it.each(["lock", "pause", "unlock", "resume"] as const)(
    "keeps a waiting Unlock after a server refusal of %s", async refused => {
      const phone = await seed();
      const queue = await import("../src/lib/deviceCommands.js");
      const release = await queue.enqueueDeviceCommand(phone.id, "unlock", {}, { now: () => Date.now() - 5000 });
      const denied = await queue.enqueueFailedDeviceCommand(phone.id, refused, "not_available");
      expect(await phone.poll()).toMatchObject([{ id: release.id, type: "unlock" }]);
      expect(await phone.receipt(denied.id)).toMatchObject({ status: "failed" });
    },
  );

  // Mutant: filter in the poll but not in direct claims, safe releases or Parent history.
  it.each(["direct", "peek", "release", "release-peek", "legacy", "retry", "parent"] as const)(
    "does not treat a server refusal as a competing screen action in %s", async path => {
      const phone = await seed();
      const queue = await import("../src/lib/deviceCommands.js");
      const id = await phone.send("unlock");
      if (path === "retry") {
        expect(await phone.poll()).toMatchObject([{ id }]);
        await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
      }
      const denied = await queue.enqueueFailedDeviceCommand(phone.id, "pause", "not_available");
      const { createdAt } = await prisma.deviceCommand.findUniqueOrThrow({ where: { id } });
      await prisma.deviceCommand.update({ where: { id: denied.id }, data: { createdAt } });
      if (path === "parent") expect(await phone.receipt(id)).toMatchObject({ status: "pending" });
      if (path === "direct") expect(await queue.claimDeviceCommand(phone.id, id)).toMatchObject({ id });
      if (path === "peek") expect(await queue.peekPendingCommands(phone.id)).toMatchObject([{ id }]);
      if (path === "release") expect(await queue.claimReleaseCommands(phone.id)).toMatchObject([{ id }]);
      if (path === "release-peek") expect(await queue.peekReleaseCommands(phone.id)).toMatchObject([{ id }]);
      if (path === "legacy") expect(await phone.poll(false)).toMatchObject([{ id }]);
      if (path === "retry") expect(await phone.poll()).toMatchObject([{ id, attempt: 2 }]);
    },
  );

  // Mutant: exclude every failed row, even a real delivery with a negative acknowledgment.
  it("keeps a delivered failure distinct from a server refusal", async () => {
    const phone = await seed();
    const queue = await import("../src/lib/deviceCommands.js");
    const id = await phone.send("unlock");
    const later = await queue.enqueueFailedDeviceCommand(phone.id, "lock", "failure");
    const { createdAt } = await prisma.deviceCommand.findUniqueOrThrow({ where: { id } });
    await prisma.deviceCommand.update({ where: { id: later.id }, data: {
      createdAt: new Date(+createdAt + 1), deliveredAt: new Date(+createdAt + 2), attempts: 1,
    } });
    expect(await queue.peekPendingCommands(phone.id)).toEqual([]);
    expect(await queue.claimDeviceCommand(phone.id, id)).toBeNull();
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: a pre-repair collision is broken by UUID or order returned by PostgreSQL.
  it("does not replay ambiguous old ties, then accepts the next explicit action", async () => {
    const phone = await seed();
    const queue = await import("../src/lib/deviceCommands.js");
    const createdAt = new Date();
    const expiresAt = new Date(createdAt.getTime() + 90_000);
    const batch = await Promise.all(["pause", "unlock"].map(type => prisma.deviceCommand.create({
      data: { deviceId: phone.id, type, createdAt, expiresAt },
    })));
    expect(await queue.peekPendingCommands(phone.id)).toEqual([]);
    expect(await queue.claimDeviceCommand(phone.id, batch[1].id)).toBeNull();
    expect(await queue.claimReleaseCommands(phone.id)).toEqual([]);
    expect(await phone.poll()).toEqual([]);
    const next = await phone.send("resume");
    expect(await phone.poll()).toMatchObject([{ id: next, type: "resume" }]);
  });

  // Mutants: drop one distinct pending action needed by an older client, or
  // replay the first after a confirmed second action when the service restarts.
  it.each([
    ["unlock", "resume"], ["resume", "unlock"], ["lock", "pause"], ["pause", "lock"],
  ] as const)("offers both %s and %s once, then respects the later receipt", async (first, last) => {
    const phone = await seed();
    const a = await phone.send(first);
    const b = await phone.send(last);
    expect(await phone.poll()).toMatchObject([{ id: a, type: first }, { id: b, type: last }]);
    await phone.ack(b);
    await prisma.deviceCommand.update({ where: { id: a }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    await restart();
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: decide eligibility in an earlier read, then issue an unconditional
  // delivery after a newer contrary command has expired the candidate.
  it.each(["direct", "retry", "legacy", "release"] as const)(
    "orders %s claims and contrary enqueue at the command row lock", async path => {
      const queue = await import("../src/lib/deviceCommands.js");
      for (const first of ["claim", "enqueue"]) {
        const phone = await seed();
        const old = await phone.send("unlock");
        const claim = async () => {
          if (path === "direct") {
            const command = await queue.claimDeviceCommand(phone.id, old);
            return command ? [command.id] : [];
          }
          const batch = path === "release" ? await queue.claimReleaseCommands(phone.id)
            : await queue.claimPendingCommands(phone.id, { ackCapable: path === "retry" });
          return batch.map(command => command.id);
        };
        const enqueue = () => queue.enqueueDeviceCommand(phone.id, "lock", {}, {});
        let reading!: ReturnType<typeof claim>;
        let writing!: ReturnType<typeof enqueue>;
        await prisma.$transaction(async tx => {
          await tx.$queryRaw`SELECT id FROM "DeviceCommand" WHERE id = ${old} FOR UPDATE`;
          // Require the PostgreSQL lock chain itself, not the order of JS promise creation.
          const queued = async (count: number) => {
            for (let k = 0; k < 100; k++) {
              await tx.$executeRaw`SELECT pg_stat_clear_snapshot()`;
              const [row] = await tx.$queryRaw<{ n: number }[]>`
                WITH RECURSIVE waits(pid) AS (
                  SELECT pg_backend_pid()
                  UNION
                  SELECT a.pid FROM pg_stat_get_activity(NULL) a JOIN waits w ON w.pid = ANY(pg_blocking_pids(a.pid))
                ) SELECT count(*)::int - 1 AS n FROM waits`;
              if (row.n >= count) return;
              await new Promise(resolve => setTimeout(resolve, 10));
            }
            throw new Error(`missing waiter ${count} in ${first}-first case`);
          };
          if (first === "claim") reading = claim();
          else writing = enqueue();
          await queued(1);
          if (first === "claim") writing = enqueue();
          else reading = claim();
          await queued(2);
        });
        const [got, newest] = await Promise.all([reading, writing]);
        expect(got).toEqual(first === "claim" ? [old] : []);
        expect(await phone.poll()).toMatchObject([{ id: newest.id, type: "lock" }]);
        expect(await phone.poll()).toEqual([]);
      }
    },
  );

  // Mutant: always collapse a concurrent batch into a single name. Older
  // clients still need both distinct pending actions in the same direction.
  it.each([["lock", "pause"], ["unlock", "resume"]] as const)(
    "keeps %s and %s once each across concurrent claims", async (a, b) => {
      const phone = await seed();
      const queue = await import("../src/lib/deviceCommands.js");
      const t = Date.now();
      await Promise.all([a, b, a, b].map(type =>
        queue.enqueueDeviceCommand(phone.id, type, {}, { now: () => t })));
      const rows = await prisma.deviceCommand.findMany({ where: { deviceId: phone.id }, orderBy: { createdAt: "desc" } });
      expect(rows.map(row => row.createdAt.getTime() - t)).toEqual([3, 2, 1, 0]);
      const expected = [a, b].map(name => rows.find(row => row.type === name)!.id).sort();
      const result = await Promise.all([phone.poll(), phone.poll(), phone.poll(false)]);
      expect(result.flat().map(command => command.id).sort()).toEqual(expected);
    },
  );

  // Mutants: use promise order as the serialization order, return a stale
  // same-name action, or lose a distinct action from the last uninterrupted direction.
  it("offers the exact accepted screen actions from a concurrent mixed burst", async () => {
    const phone = await seed();
    const queue = await import("../src/lib/deviceCommands.js");
    const t = Date.now();
    await Promise.all(["lock", "resume", "pause", "unlock", "lock", "resume"].map(type =>
      queue.enqueueDeviceCommand(phone.id, type, {}, { now: () => t })));
    const rows = await prisma.deviceCommand.findMany({ where: { deviceId: phone.id }, orderBy: { createdAt: "desc" } });
    expect(rows.map(row => row.createdAt.getTime() - t)).toEqual([5, 4, 3, 2, 1, 0]);
    const result = await Promise.all([phone.poll(), phone.poll(), phone.poll(false)]);
    // Derive the oracle from the six committed timestamps, independently
    // of status, eligibility, or which poll got to PostgreSQL first.
    const direction = (type: string) => type === "lock" || type === "pause";
    const expected = new Map<string, string>();
    for (const row of rows) {
      if (direction(row.type) !== direction(rows[0].type)) break;
      if (!expected.has(row.type)) expected.set(row.type, row.id);
    }
    const actual = result.flat().map(({ id, type, attempt }) => ({ id, type, attempt }));
    expect(actual.sort((a, b) => a.type.localeCompare(b.type))).toEqual(
      [...expected].map(([type, id]) => ({ type, id, attempt: 1 })).sort((a, b) => a.type.localeCompare(b.type)),
    );
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: after three lost replies a parent still sees "delivered" beyond the retry window.
  it("shows an unconfirmed Unlock in Parent history one retry window after attempt three", async () => {
    const phone = await seed();
    const id = await phone.send("unlock");
    for (let attempt = 1; attempt <= 3; attempt++) {
      expect(await phone.poll()).toMatchObject([{ id, type: "unlock", attempt }]);
      await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    }
    expect(await phone.poll()).toEqual([]);
    const receipt = await phone.receipt(id);
    const [history] = await phone.history();
    const next = await phone.send("unlock");
    expect(await phone.poll()).toMatchObject([{ id: next, type: "unlock", attempt: 1 }]);
    await phone.ack(next);
    expect((await phone.history())[0]).toMatchObject({ id: next, status: "acked" });
    expect(history).toMatchObject({ id, status: "unconfirmed", attempts: 3, ackedAt: null });
    expect(receipt).toMatchObject({ id, status: "unconfirmed", ackedAt: null });
  });

  // Mutant: an old Unlock replayed after Resume still overrides bedtime even though the
  // phone already confirmed the newer, narrower action. A repeat Lock can also reset state.
  it.each([
    ["unlock", "resume"], ["resume", "unlock"], ["lock", "pause"], ["pause", "lock"],
  ] as const)("does not retry %s after a different same-direction %s has been confirmed", async (a, b) => {
    const phone = await seed();
    const first = await phone.send(a);
    expect(await phone.poll()).toMatchObject([{ id: first }]);
    const second = await phone.send(b);
    expect(await phone.poll()).toMatchObject([{ id: second }]);
    await phone.ack(second);
    expect(await phone.receipt(second)).toMatchObject({ status: "acked" });
    await prisma.deviceCommand.update({ where: { id: first }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    await restart();
    expect(await phone.poll()).toEqual([]);
  });

  // Mutant: the retry limit is a write of final failure or applies to unrelated controls.
  it.each(["lock", "unlock", "pause", "resume", "pause_internet", "resume_internet"] as const)(
    "keeps %s pending confirmation for the grace period and admits a late reply", async type => {
      const phone = await seed();
      const id = await phone.send(type);
      const time = Date.now();
      await prisma.deviceCommand.update({ where: { id }, data: {
        createdAt: new Date(time - 370_000), status: "delivered", attempts: 3, deliveredAt: new Date(time - 100_000),
      } });
      expect(await phone.receipt(id)).toMatchObject({ status: "delivered", ackedAt: null });
      await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(time - 121_000) } });
      const receipt = await phone.receipt(id);
      const [history] = await phone.history();
      expect(await phone.poll()).toEqual([]);
      await phone.ack(id);
      expect((await phone.history())[0]).toMatchObject({ id, type, status: "acked", attempts: 3 });
      const status = type.endsWith("_internet") ? "delivered" : "unconfirmed";
      expect(receipt).toMatchObject({ id, status, ackedAt: null });
      expect(history).toMatchObject({ id, status, ackedAt: null });
    });

  // Mutant: the phone declines both ambiguous requests but their parent keeps seeing pending.
  it("explains an unorderable old pair in history and in each receipt before a fresh action", async () => {
    const phone = await seed();
    const createdAt = new Date();
    const expiresAt = new Date(createdAt.getTime() + 90_000);
    const pair = await Promise.all(["pause", "unlock"].map(type => prisma.deviceCommand.create({
      data: { deviceId: phone.id, type, createdAt, expiresAt },
    })));
    const history = await phone.history();
    const receipts = await Promise.all(pair.map(row => phone.receipt(row.id)));
    expect(await phone.poll()).toEqual([]);
    const fresh = await phone.send("unlock");
    expect(await phone.poll()).toMatchObject([{ id: fresh, type: "unlock" }]);
    await phone.ack(fresh);
    expect((await phone.history())[0]).toMatchObject({ id: fresh, status: "acked" });
    expect(history.map(h => h.status)).toEqual(["unconfirmed", "unconfirmed"]);
    expect(receipts.map(r => r.status)).toEqual(["unconfirmed", "unconfirmed"]);
  });

  // Mutant: a later internet action suppresses the release of the unrelated screen shield.
  it("does not confuse an internet pause with a screen Lock", async () => {
    const phone = await seed();
    await prisma.device.update({ where: { id: phone.id }, data: { platform: "ios", osVersion: "18" } });
    const lost = await phone.send("unlock");
    expect(await phone.poll()).toMatchObject([{ id: lost }]);
    const network = await phone.send("pause_internet");
    expect(await phone.poll()).toMatchObject([{ id: network }]);
    await phone.ack(network);
    await prisma.deviceCommand.update({ where: { id: lost }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    await restart();
    expect(await phone.poll()).toMatchObject([{ id: lost, type: "unlock", attempt: 2 }]);
  });

  // Mutant: recovery ignores the existing expiry deadline for an unconfirmed release.
  it("does not repeat an expired Unlock and reports it unconfirmed", async () => {
    const phone = await seed();
    const id = await phone.send("unlock");
    expect(await phone.poll()).toMatchObject([{ id }]);
    const t = Date.now();
    await prisma.deviceCommand.update({ where: { id }, data: {
      createdAt: new Date(t - 130_000), deliveredAt: new Date(t - 121_000), expiresAt: new Date(t - 1_000),
    } });
    await restart();
    expect(await phone.poll()).toEqual([]);
    expect(await phone.receipt(id)).toMatchObject({ id, status: "unconfirmed", ackedAt: null });
  });

  // Mutant: a restart invents an acknowledgment, extends the retry budget,
  // or prevents the parent from sending a new Unlock. Legacy clients cannot ack.
  it.each([1, 3])("preserves the %i-attempt limit on restart and accepts a new Unlock", async attempts => {
    const phone = await seed();
    const capable = attempts === 3;
    const lock = await phone.send("lock");
    expect(await phone.poll(capable)).toMatchObject([{ id: lock }]);
    if (capable) await phone.ack(lock);
    const id = await phone.send("unlock");
    for (let attempt = 1; attempt <= attempts; attempt++) {
      expect(await phone.poll(capable)).toMatchObject([{ id, type: "unlock", attempt }]);
      await prisma.deviceCommand.update({ where: { id }, data: { deliveredAt: new Date(Date.now() - 121_000) } });
    }
    await restart();
    expect(await phone.poll(capable)).toEqual([]);
    expect(await phone.receipt(id)).toMatchObject({ status: capable ? "unconfirmed" : "delivered", ackedAt: null });
    const rescue = await phone.send("unlock");
    expect(rescue).not.toBe(id);
    expect(await phone.poll(capable)).toMatchObject([{ id: rescue, type: "unlock", attempt: 1 }]);
    if (capable) {
      await phone.ack(rescue);
      expect(await phone.receipt(rescue)).toMatchObject({ status: "acked" });
    }
  });

  // Mutant: no report for two minutes is called an uninstall or a confirmed loss.
  it("reports ordinary Android silence only at its configured window after restart", async () => {
    const phone = await seed();
    const start = Date.now();
    await restart();
    await runDeviceSilenceCheck(new Date(start + 121_000), {});
    expect(await phone.inbox()).toEqual([]);
    await runDeviceSilenceCheck(new Date(start + 31 * 60_000), {});
    expect(await phone.inbox()).toMatchObject([{ category: "tamper", metadata: { type: "device_silent" } }]);
  });

  // Mutant: the phone that rotated its push token is silenced by a late reply about its old token.
  // A dropped or stale probe must not look like a confirmed removal. Exercise the real transaction.
  it.each([
    ["android", 5, 10, "UNREGISTERED"],
    ["ios", 60, 90, "HTTP 410 Unregistered"],
  ] as const)("uses only the current %s token for a removal after a restart", async (platform, first, second, reason) => {
    const phone = await seed();
    const old = "test-old-" + phone.id;
    const fresh = "test-new-" + phone.id;
    const lastSeen = new Date();
    const where = { id: phone.id };
    await prisma.device.update({ where, data: { platform, lastSeen, pushToken: old } });
    const tokens: string[] = [];
    const denied: PushProvider["send"] = async (token) => {
      if (token !== old && token !== fresh) return push(token);
      tokens.push(token);
      if (token === old) {
        await prisma.device.update({ where, data: { pushToken: fresh } });
      }
      return { ok: false, invalidToken: true, reason };
    };
    const simulated: PushProvider = { platform, send: denied, canWakeDevices: true };
    setPushProviders(platform === "ios" ? [provider, simulated] : [simulated]);
    const probe = (minute: number) => runDeviceUninstallProbe(new Date(+lastSeen + minute * 60_000), {});
    expect(await probe(first - 1)).not.toContain(phone.id);
    expect(await probe(first + 1)).toContain(phone.id);
    expect(tokens).toEqual([old]);
    expect(await prisma.device.findUniqueOrThrow({ where })).toMatchObject({ pushToken: fresh, status: "online" });
    expect(phone.pushCount()).toBe(0);
    expect(await phone.inbox()).toEqual([]);
    await restart();
    // The mock cache admits both claims. Only the database may win the race here.
    await Promise.all([probe(second + 1), probe(second + 1)]);
    expect(tokens).toContain(fresh);
    expect(await prisma.device.findUniqueOrThrow({ where })).toMatchObject({ pushToken: null, status: "offline" });
    expect(phone.pushCount()).toBe(1);
    expect(await phone.inbox()).toMatchObject([{
      category: "tamper", metadata: { type: "app_uninstalled", signal: "push_unregistered" },
    }]);
    expect(await probe(second + 2)).not.toContain(phone.id);
  });

  // Mutant: a quiet iPhone inherits the Android alarm window, or a second tick duplicates the parent alert.
  it.each([
    ["android", 30, "android", "critical"],
    ["ios", 360, "apple", "warning"],
  ] as const)("distinguishes an unconfirmed %s silence from an explicit loss", async (platform, minutes, window, severity) => {
    const phone = await seed();
    const lastSeen = new Date();
    await prisma.device.update({ where: { id: phone.id }, data: { platform, lastSeen } });
    const check = (after: number) => runDeviceSilenceCheck(new Date(+lastSeen + after * 60_000), {});
    await runDeviceSilenceCheck(new Date(+lastSeen + 121_000), {});
    expect(await phone.inbox()).toEqual([]);
    await check(minutes - 1);
    expect(await phone.inbox()).toEqual([]);
    await restart();
    await Promise.all([check(minutes + 1), check(minutes + 1)]);
    await check(minutes + 5);
    const inbox = await phone.inbox();
    expect(inbox).toMatchObject([{
      category: "tamper", metadata: { type: "device_silent", window, silentMinutes: minutes },
    }]);
    expect(await prisma.alert.findUniqueOrThrow({ where: { id: inbox[0]!.id } })).toMatchObject({ severity });
  });

  // Mutant: a confirmed loss waits for the generic silence job, or an unrelated family gets its push.
  it("tells the right family immediately after a signed loss and probes again within two minutes", async () => {
    const phone = await seed();
    const other = await seed();
    const token = "test-probe-" + phone.id;
    const lastSeen = new Date();
    await prisma.device.update({ where: { id: phone.id }, data: { lastSeen, pushToken: token } });
    const id = await phone.report("tamper", +lastSeen);
    expect(phone.pushCount()).toBe(1);
    expect(await phone.inbox()).toMatchObject([{ id, category: "tamper", metadata: { type: "device_admin_removed" } }]);
    await restart();
    expect(await runDeviceUninstallProbe(new Date(+lastSeen + 90_000), {})).toContain(phone.id);
    expect(push.mock.calls.filter(([t]) => t === token)).toHaveLength(1);
    expect(other.pushCount()).toBe(0);
    expect(await other.inbox()).toEqual([]);
  });
});
