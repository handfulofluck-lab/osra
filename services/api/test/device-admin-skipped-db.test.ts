import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * A phone on which Android would not turn device admin on finishes its setup without it, and the parent is told once.
 * On a real Postgres: the loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in its own
 * schema. Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "device_admin_skipped";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The device admin tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "device_admin_skipped");
  return { prisma: new PrismaClient({ datasources: { db: { url: u.toString() } } }) };
});
vi.mock("../src/redis.js", () => ({ getRedis: () => ({ get: async () => null, set: async () => "OK", del: async () => 0 }) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => undefined) }));

const { prisma } = await import("../src/db.js");
const { alertMissingPermissionsFromReport, completeDeviceSetupIfReady, endAdminSkip, evaluateDeviceSetupIncomplete } =
  await import("../src/lib/deviceSetupTransitions.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
const MINUTE = 60_000;

/** Only the Full build has a notification listener, and only newer builds report `notifications`. */
const caps = (missing: string[], skipped: boolean) => ({
  client: { app: "child-android", version: "0.2.0", build: 42, flavour: missing.includes("notification_listener") ? "full" : "play" },
  grants: Object.fromEntries(
    ["accessibility", "usage_access", "overlay", "device_admin", "web_filter", "location", "private_dns", "battery",
      ...missing.filter((grant) => grant === "notification_listener" || grant === "notifications")]
      .map((grant) => [grant, missing.includes(grant) ? "missing" : "granted"]),
  ),
  features: {},
  ...(skipped ? { deviceAdminSkipped: true } : {}),
});

describeDatabase("a setup that ends without device admin", () => {
  let start: Date;
  let deviceId: string;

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
    start = new Date();
    const family = await prisma.family.create({ data: { name: "Admin Skip Test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    deviceId = (await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", pairedAt: new Date(start.getTime() - 10 * MINUTE) },
    })).id;
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  const read = () => prisma.device.findUniqueOrThrow({
    where: { id: deviceId },
    include: { child: { select: { familyId: true, displayName: true } } },
  });

  /** One report of the phone, in the order of the telemetry route. */
  const report = async (missing: string[], skipped = false, minutes = 0) => {
    const now = new Date(start.getTime() + minutes * MINUTE);
    const before = await read();
    const capabilities = caps(missing, skipped);
    await prisma.device.update({ where: { id: deviceId }, data: { capabilities, capabilitiesReportedAt: now } });
    await completeDeviceSetupIfReady(before as never, capabilities, now);
    await alertMissingPermissionsFromReport(before as never, capabilities, now);
    await endAdminSkip(before as never, capabilities, now);
  };

  const told = async () => (await prisma.alert.findMany({ where: { deviceId }, orderBy: { createdAt: "asc" } }))
    .map(({ metadata }) => metadata as { type: string; missing?: string[] })
    .map(({ type, missing }) => (missing ? `${type}: ${missing.join(", ")}` : type));

  // Mutant: leave the skip out of `completeDeviceSetupIfReady` -> the setup never ends and nobody is told.
  it("ends the setup and tells the parent once, with the child's name", async () => {
    await report(["device_admin"], true);
    await report(["device_admin"], true, 20);
    await report(["device_admin"], true, 40);
    expect((await read()).setupCompletedAt).toEqual(start);
    expect(await told()).toEqual(["device_admin_skipped"]);
    const notice = await prisma.alert.findFirstOrThrow({ where: { deviceId } });
    expect(notice).toMatchObject({
      severity: "warning",
      title: "OSRA Kids isn't protected from removal",
      metadata: { bodyKey: "alertBodyDeviceAdminSkipped", bodyParams: { childName: "Test Child" } },
    });
    expect(await evaluateDeviceSetupIncomplete(await read() as never, new Date(start.getTime() + 60 * MINUTE))).toMatchObject({ due: false });
  });

  // Mutant: ask only for the flag in `onlySkippedAdminMissing` -> one of these ends the setup.
  it.each([
    ["accessibility"], ["usage_access"], ["overlay"], ["web_filter"], ["location"], ["private_dns"], ["battery"],
    ["notification_listener"], ["notifications"],
  ])("stays open while %s is missing too", async (grant) => {
    await report(["device_admin", grant], true);
    expect((await read()).setupCompletedAt).toBeNull();
    expect(await told()).toEqual([]);
  });

  // Mutant: drop the flag from the condition -> any phone without device admin counts as set up.
  it("stays open without the phone's word", async () => {
    await report(["device_admin"]);
    expect((await read()).setupCompletedAt).toBeNull();
    expect(await told()).toEqual([]);
  });

  // Mutant: drop the check of `adminOnAt` -> the last report is silent.
  it("names device admin again once it was on and went off, whatever the phone still says", async () => {
    await report(["device_admin"], true);
    // Another permission is missing, so "Phone is protected" is not said yet.
    await report(["location"], false, 20);
    await report(["device_admin"], true, 40);
    expect(await told()).toEqual(["device_admin_skipped", "permission_missing: device_admin"]);
  });

  // Mutant: note it only when the report before still carried the skip -> the last report is silent.
  it("notes that device admin was on with the next report when the first write failed", async () => {
    await report(["device_admin"], true);
    const write = vi.spyOn(prisma, "$executeRaw").mockRejectedValueOnce(new Error("no connection"));
    await expect(report([], false, 10)).rejects.toThrow("no connection");
    write.mockRestore();
    await report([], false, 20);
    await report(["device_admin"], true, 30);
    expect(await told()).toEqual(["device_admin_skipped", "setup_complete", "permission_missing: device_admin"]);
  });

  // Mutant: drop the check for the notice -> the flag alone keeps this one quiet.
  it("takes no skip from a phone that finished its setup with device admin", async () => {
    await report([]);
    await report(["device_admin"], true, 20);
    expect(await told()).toEqual(["setup_complete", "permission_missing: device_admin"]);
  });

  it("still names another permission that goes off, and says it when the phone is protected", async () => {
    await report(["device_admin"], true);
    await report(["device_admin", "accessibility"], true, 20);
    expect(await told()).toEqual(["device_admin_skipped", "permission_missing: accessibility"]);
    await report([], false, 40);
    expect(await told()).toContain("setup_complete");
  });
});
