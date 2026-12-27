import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * ADR-0098: while a parent changes OSRA's battery setting with the PIN, only Device admin is left out of
 * "A permission is missing", on a real Postgres. Runs on the loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in
 * its own schema so it never touches the tables other database tests rebuild. Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "battery_setting_0098";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The battery setting tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

const sent = vi.hoisted(() => ({ events: [] as string[] }));
vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "battery_setting_0098");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
const redisStub = vi.hoisted(() => ({ store: new Map<string, { value: string; until: number }>(), down: false, now: 0 }));
vi.mock("../src/redis.js", () => {
  const guard = () => { if (redisStub.down) throw new Error("redis unreachable (test)"); };
  const read = (key: string) => {
    const entry = redisStub.store.get(key);
    return entry && entry.until > redisStub.now ? entry.value : null;
  };
  return {
    getRedis: () => ({
      async set(key: string, value: string, unit: string, time: number, ...rest: unknown[]) {
        guard();
        if (rest.includes("NX") && read(key) !== null) return null;
        redisStub.store.set(key, { value, until: redisStub.now + (unit === "EX" ? time * 1000 : time) });
        return "OK";
      },
      async get(key: string) { guard(); return read(key); },
      async del(...keys: string[]) { guard(); return keys.reduce((n, k) => n + (redisStub.store.delete(k) ? 1 : 0), 0); },
    }),
  };
});
vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: vi.fn(async () => { sent.events.push("publish"); }),
}));
vi.mock("../src/lib/push/notify.js", () => ({
  notifyParentsOfAlert: vi.fn(async () => { sent.events.push("push"); }),
}));

const { prisma } = await import("../src/db.js");
const { alertMissingPermissionsFromReport, raisePermissionAct } = await import("../src/lib/deviceSetupTransitions.js");
const { precursorDeviceIds, runDeviceSilenceCheck } = await import("../src/jobs/deviceSilence.js");
const { BATTERY_SETTING_OPENED, noteAdminAfterBatterySetting, startAdminPause } = await import("../src/lib/batterySettingOpened.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
const MINUTE = 60_000;

const caps = (missing: string[] = []) => ({
  client: { app: "child-android", version: "0.2.0", build: 42, flavour: "full" },
  grants: Object.fromEntries(
    ["accessibility", "usage_access", "overlay", "device_admin", "web_filter", "location", "private_dns", "battery", "notification_listener"]
      .map((grant) => [grant, missing.includes(grant) ? "missing" : "granted"]),
  ),
  features: {},
});

describeDatabase("the battery setting opened with the parent PIN (ADR-0098)", () => {
  let start: Date;
  let phone: { id: string; childId: string; child: { familyId: string; displayName: string } } & Record<string, unknown>;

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

  beforeEach(async () => {
    sent.events.length = 0;
    redisStub.store.clear();
    redisStub.down = false;
    start = new Date();
    redisStub.now = start.getTime();
    const family = await prisma.family.create({ data: { name: "Battery Setting Test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    const device = await prisma.device.create({
      data: {
        childId: child.id, platform: "android", model: "Test Phone", osVersion: "14",
        pairedAt: new Date(start.getTime() - 120 * MINUTE), setupCompletedAt: new Date(start.getTime() - 60 * MINUTE), capabilities: caps(),
      },
    });
    phone = { ...device, child: { familyId: family.id, displayName: child.displayName } };
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  /** The parent types the PIN: the alert is stored and the pause starts. */
  const openWithPin = async () => {
    await prisma.alert.create({
      data: { childId: phone.childId, deviceId: phone.id, severity: "warning", category: "tamper", title: "t", body: "b", createdAt: start, metadata: { type: BATTERY_SETTING_OPENED } },
    });
    return startAdminPause(phone.id, 0);
  };

  /** One report of the phone, `ms` after the PIN, in the order of the telemetry route. */
  const report = async (ms: number, missing: string[] = []) => {
    const now = new Date(start.getTime() + ms);
    redisStub.now = now.getTime();
    const capabilities = caps(missing);
    await prisma.device.update({ where: { id: phone.id }, data: { capabilities, capabilitiesReportedAt: now } });
    await alertMissingPermissionsFromReport(phone as never, capabilities, now);
    await noteAdminAfterBatterySetting({
      deviceId: phone.id, familyId: phone.child.familyId, admin: missing.includes("device_admin") ? "missing" : "granted", now,
    });
  };

  const told = async () => {
    const rows = await prisma.alert.findMany({ where: { deviceId: phone.id, metadata: { path: ["type"], equals: "permission_missing" } } });
    return rows.flatMap((row) => (row.metadata as { missing: string[] }).missing);
  };
  const opened = async () => (await prisma.alert.findFirstOrThrow({
    where: { deviceId: phone.id, metadata: { path: ["type"], equals: BATTERY_SETTING_OPENED } },
  })).metadata as Record<string, unknown>;

  /** Mutant: don't look at the pause under the lock, or before it. */
  it("Device admin off is not told while the pause runs, and is told right after it", async () => {
    expect(await openWithPin()).toBe(true);
    await report(1 * MINUTE, ["device_admin"]);
    await report(10 * MINUTE - 1, ["device_admin"]);
    expect(await told()).toEqual([]);
    await report(10 * MINUTE, ["device_admin"]);
    expect(await told()).toEqual(["device_admin"]);
  });

  /** Mutant: keep everything quiet during the pause. */
  it("every other missing permission is told at once, without Device admin", async () => {
    await openWithPin();
    await report(1 * MINUTE, ["device_admin", "accessibility"]);
    expect(await told()).toEqual(["accessibility"]);
  });

  it("without a pause, Device admin off is told at once", async () => {
    await report(1 * MINUTE, ["device_admin"]);
    expect(await told()).toEqual(["device_admin"]);
  });

  /** With #2299's rule. Mutants: that rule doesn't know the pause; the pause hides an alert about the act itself. */
  it("after the PIN the parent has only the battery alert, and without the PIN Device admin off rings once", async () => {
    const alerts = async () => (await prisma.alert.findMany({ where: { deviceId: phone.id }, orderBy: { createdAt: "asc" } }))
      .map((row) => (row.metadata as { type: string }).type);
    const pushes = () => sent.events.filter((event) => event === "push").length;
    await openWithPin();
    await report(1 * MINUTE, ["device_admin"]);
    await report(9 * MINUTE, ["device_admin"]);
    expect(await alerts()).toEqual([BATTERY_SETTING_OPENED]);
    expect(pushes()).toBe(0);

    // The phone sends this one only when Device admin went off outside the steps, so the pause never holds it back.
    await raisePermissionAct({ id: phone.id, pairedAt: phone.pairedAt as Date }, "device_admin", {
      childId: phone.childId, familyId: phone.child.familyId, deviceId: phone.id, severity: "critical", category: "tamper",
      title: "Device admin off", body: "b", metadata: { type: "device_admin_removed" }, dedupeKey: `${phone.id}|admin`, childName: "Test Child",
    });
    expect(await alerts()).toEqual([BATTERY_SETTING_OPENED, "device_admin_removed"]);
    expect(pushes()).toBe(1);

    await prisma.alert.deleteMany({ where: { deviceId: phone.id } });
    redisStub.store.clear();
    sent.events.length = 0;
    await report(9 * MINUTE + 1, ["device_admin"]);
    await report(9 * MINUTE + 2, ["device_admin"]);
    expect(await alerts()).toEqual(["permission_missing"]);
    expect(pushes()).toBe(1);
  });

  /** Mutant: let a Redis error count as a pause. */
  it("without Redis, Device admin off is told at once", async () => {
    await openWithPin();
    redisStub.down = true;
    await report(1 * MINUTE, ["device_admin"]);
    expect(await told()).toEqual(["device_admin"]);
  });

  /** Mutant: keep the pause to its end. Whoever switches Device admin off after the steps is told at once. */
  it("Device admin on again ends the pause, and the alert says so", async () => {
    await openWithPin();
    await report(30_000, ["device_admin"]);
    await report(60_000);
    expect((await opened()).adminOnAgainAt).toBe(new Date(start.getTime() + 60_000).toISOString());
    expect(sent.events).toEqual(["publish"]);
    await report(90_000, ["device_admin"]);
    expect(await told()).toEqual(["device_admin"]);
  });

  /** Mutant: write back all the details that were read before. */
  it("keeps a detail that somebody else adds at the same moment", async () => {
    await openWithPin();
    const real = prisma.alert.findMany.bind(prisma.alert);
    const between = vi.spyOn(prisma.alert, "findMany").mockImplementationOnce((async (args: never) => {
      const rows = await real(args);
      await prisma.$executeRaw`UPDATE "Alert" SET "metadata" = "metadata" || '{"seen":"yes"}'::jsonb WHERE "deviceId" = ${phone.id}`;
      return rows;
    }) as never);
    await noteAdminAfterBatterySetting({
      deviceId: phone.id, familyId: phone.child.familyId, admin: "granted", now: new Date(start.getTime() + 3 * MINUTE),
    });
    expect(between).toHaveBeenCalledTimes(1);
    // Not mockRestore(): the client's models are proxies and would be left without the function.
    (prisma.alert as { findMany: unknown }).findMany = real;
    expect(await opened()).toMatchObject({ type: BATTERY_SETTING_OPENED, seen: "yes", adminOnAgainAt: expect.any(String) });
  });

  /** Mutant: take the first "on" for the end. It comes before step 1. */
  it("a report from before step 1 ends nothing", async () => {
    await openWithPin();
    await report(20_000);
    expect(await opened()).not.toHaveProperty("adminOnAgainAt");
    await report(60_000, ["device_admin"]);
    expect(await told()).toEqual([]);
  });

  it("when no report came in between, Device admin on counts once step 1 can't be opened any more", async () => {
    await openWithPin();
    await report(2 * MINUTE + 1);
    expect(await opened()).toHaveProperty("adminOnAgainAt");
  });

  /** The phone goes quiet at `lastSeen` and the silence check runs 40 minutes later. Returns the type of its alert. */
  const goesSilent = async (lastSeen: Date) => {
    const parent = await prisma.parent.create({
      data: { familyId: phone.child.familyId, email: `${phone.id}@example.test`, displayName: "Test Parent", passwordHash: "x" },
    });
    await prisma.consentRecord.create({
      data: { childId: phone.childId, parentId: parent.id, method: "account_owner_attestation", jurisdiction: "EU", grantedAt: phone.pairedAt as Date },
    });
    await prisma.device.update({ where: { id: phone.id }, data: { status: "online", lastSeen } });
    const before = new Set((await prisma.alert.findMany({ where: { deviceId: phone.id } })).map((row) => row.id));
    const now = new Date(lastSeen.getTime() + 40 * MINUTE);
    redisStub.now = now.getTime();
    await runDeviceSilenceCheck(now);
    const rows = await prisma.alert.findMany({ where: { deviceId: phone.id } });
    return rows.filter((row) => !before.has(row.id)).map((row) => (row.metadata as { type: string }).type);
  };

  /** Mutants: count this alert as a sign of a removal also when Device admin is on again; the same in the quick probe. */
  it("all steps done, then the phone is switched off: the ordinary alert, not a removal", async () => {
    await openWithPin();
    await report(30_000, ["device_admin"]);
    expect(await precursorDeviceIds([phone.id], new Date(start.getTime() + 40_000))).toEqual(new Set([phone.id]));
    await report(60_000);
    expect(await precursorDeviceIds([phone.id], new Date(start.getTime() + 70_000))).toEqual(new Set());
    expect(await goesSilent(new Date(start.getTime() + 5 * MINUTE))).toEqual(["device_silent"]);
  });

  it("stopped after step 1, then silent: the alert about a removal", async () => {
    await openWithPin();
    await report(30_000, ["device_admin"]);
    expect(await goesSilent(new Date(start.getTime() + 5 * MINUTE))).toEqual(["app_uninstalled"]);
  });

  /** Mutant: look only at the newest alert. After ten minutes that one is "A permission is missing". */
  it("stopped after step 1 and told about it after ten minutes, then silent: still the alert about a removal", async () => {
    await openWithPin();
    await report(30_000, ["device_admin"]);
    await report(11 * MINUTE, ["device_admin"]);
    expect(await told()).toEqual(["device_admin"]);
    expect(await goesSilent(new Date(start.getTime() + 12 * MINUTE))).toEqual(["app_uninstalled"]);
  });

  it("starts a second pause only after an hour", async () => {
    expect(await startAdminPause(phone.id, 0)).toBe(true);
    redisStub.now += 60 * MINUTE - 1;
    expect(await startAdminPause(phone.id, 0)).toBe(false);
    redisStub.now += 1;
    expect(await startAdminPause(phone.id, 0)).toBe(true);
  });
});
