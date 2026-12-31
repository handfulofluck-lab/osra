import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * #2027: a repeat is written only if the SOS still holds exactly what was just read. That comparison is done by
 * Postgres, so a mock cannot show that it matches (no repeat would ever go out) or that two servers send one.
 * Runs on the loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "sos_repeat_2027";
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
  throw new Error("The SOS repeat test requires a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = (() => {
  const u = new URL(databaseUrl ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", SCHEMA);
  return u.toString();
})();

/** Runs once, between the read and the write of the next alert update. */
const beforeWrite = vi.hoisted(() => ({ run: null as null | (() => Promise<unknown>) }));
vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const u = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  u.searchParams.set("schema", "sos_repeat_2027");
  const prisma = new PrismaClient({ datasources: { db: { url: u.toString() } } }).$extends({
    query: {
      alert: {
        async updateMany({ args, query }) {
          const run = beforeWrite.run;
          beforeWrite.run = null;
          await run?.();
          return query(args);
        },
      },
    },
  });
  return { prisma };
});
const store = vi.hoisted(() => new Map<string, string>());
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({
    get: async (key: string) => store.get(key) ?? null,
    set: async (key: string, value: string, ...args: unknown[]) => {
      if (args.includes("NX") && store.has(key)) return null;
      store.set(key, value);
      return "OK";
    },
    del: async (key: string) => (store.delete(key) ? 1 : 0),
  }),
}));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));
const notify = vi.hoisted(() => vi.fn(async () => undefined));
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: notify }));

const { prisma } = await import("../src/db.js");
const { initialSosMetadata, readSosDeliveryMetadata } = await import("../src/lib/sosDelivery.js");
const { runSosReminderSweep } = await import("../src/jobs/sosReminder.js");
const { refreshOpenSosLocation } = await import("../src/lib/sosLocation.js");

const START = Date.parse("2026-12-23T10:00:00.000Z");
const at = (minute: number) => new Date(START + minute * 60_000);

(databaseUrl ? describe.sequential : describe.skip)("SOS repeats on real Postgres (#2027)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const win = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(win ? (process.env.ComSpec ?? "cmd.exe") : "pnpm", win ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args, {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      maxBuffer: 4 * 1024 * 1024,
    });
  }, 120_000);
  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  // Mutant: compare the metadata as text, or leave out the claim.
  it("sends each repeat once from two servers, keeps the place, and stops when it is dismissed", async () => {
    const family = await prisma.family.create({ data: { name: "Repeat Test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    const place = { lat: 25.276987, lng: 55.296249, accuracyM: 12.5, takenAt: at(0).toISOString(), note: "ملاحظة" };
    const { id } = await prisma.alert.create({
      data: {
        childId: child.id,
        familyId: family.id,
        severity: "critical",
        category: "sos",
        title: "SOS",
        body: "SOS pressed",
        createdAt: at(0),
        metadata: initialSosMetadata(place, at(0).toISOString()) as object,
      },
    });

    for (const minute of [2, 4]) {
      const runs = await Promise.all([runSosReminderSweep(at(minute)), runSosReminderSweep(at(minute))]);
      expect(runs.flatMap((run) => run.pushed)).toHaveLength(1);
    }
    expect(notify).toHaveBeenCalledTimes(2);
    const row = await prisma.alert.findUniqueOrThrow({ where: { id } });
    expect(row.metadata).toMatchObject(place);
    expect(readSosDeliveryMetadata(row.metadata)?.seq).toBe(3);

    await prisma.alert.update({ where: { id }, data: { acknowledged: true } });
    expect((await runSosReminderSweep(at(6))).pushed).toHaveLength(0);
    expect(notify).toHaveBeenCalledTimes(2);
  });

  // Mutant: write either one without comparing. The place or the repeat's number would be lost.
  it.each(["the place lands first", "the repeat lands first"])(
    "a fresh place and a repeat at the same moment both stay: %s",
    async (order) => {
      const family = await prisma.family.create({ data: { name: "Repeat Test", region: "EU" } });
      const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
      const device = await prisma.device.create({ data: { childId: child.id, platform: "android", model: "Test", osVersion: "16" } });
      const old = { lat: 25.1, lng: 55.1, accuracyM: 900, takenAt: at(-60).toISOString(), ageSeconds: 3600 };
      const { id } = await prisma.alert.create({
        data: {
          childId: child.id,
          familyId: family.id,
          deviceId: device.id,
          severity: "critical",
          category: "sos",
          title: "SOS",
          body: "SOS pressed",
          createdAt: at(0),
          metadata: initialSosMetadata(old, at(0).toISOString()) as object,
        },
      });
      const ping = { lat: 25.276987, lng: 55.296249, accuracyM: 12.5, timestamp: at(1) };
      const place = () => refreshOpenSosLocation({ familyId: family.id, childId: child.id, deviceId: device.id }, [ping], at(2));
      const repeat = () => runSosReminderSweep(at(2));
      const [first, second] = order === "the place lands first" ? [place, repeat] : [repeat, place];
      beforeWrite.run = first;
      await second();

      const row = await prisma.alert.findUniqueOrThrow({ where: { id } });
      expect(row.metadata).toMatchObject({ lat: 25.276987, lng: 55.296249, takenAt: at(1).toISOString(), ageSeconds: 0 });
      expect(readSosDeliveryMetadata(row.metadata)?.seq).toBe(2);
    },
  );
});
