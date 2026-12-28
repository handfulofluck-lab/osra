import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import Fastify, { type FastifyInstance } from "fastify";
import fastifyJwt from "@fastify/jwt";
import { PrismaClient } from "@prisma/client";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

/**
 * ADR-0060 (#1683) against real Postgres: the one-statement build write in `lib/deviceBuildHistory.ts`, driven
 * through the production `onResponse` hook (`middleware/clientHeader.ts`) with the route's own Prisma client.
 * Runs in an isolated schema on the loopback, trust-only `osra_test_*` database CI provides, like the 0064 test.
 *
 * Falsifiable claims (ADR-0060 "Falsifiable claims" 1 and 2) and the mutants that break them:
 *  - a changed build writes one history row and moves the old build into `previous*`
 *    (mutant: drop the `ins` CTE → 0 rows; set previous from the NEW value → fromBuild equals toBuild);
 *  - ten identical requests afterwards write nothing: no new row, and the Device row's `xmin` (its row version,
 *    which every UPDATE changes) is unchanged (mutant: compare with `=` instead of `IS DISTINCT FROM` on a
 *    null column → the first report is skipped; drop the WHERE change guard → xmin moves on every poll);
 *  - a parent-JWT request carrying a child header writes no Device row (mutant: drop the role check);
 *  - history is bounded to HISTORY_KEEP rows per device (mutant: LIMIT HISTORY_KEEP → 51 rows);
 *  - 0067 deploys over a device that already reported a build and gives it exactly one history row.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "device_build_1683";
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
  throw new Error("The device build history test requires a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target
  ? (() => {
      const u = new URL(target.toString());
      u.searchParams.set("schema", SCHEMA);
      return u.toString();
    })()
  : "";

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
let db: PrismaClient;
let legacyRoot: string | undefined;
let app: FastifyInstance | undefined;
let routePrisma: { $disconnect: () => Promise<void> } | undefined;

async function migrateDeploy(schema?: string) {
  const throughCmd = process.platform === "win32";
  const args = ["exec", "prisma", "migrate", "deploy", ...(schema ? ["--schema", schema] : [])];
  return execFileAsync(
    throughCmd ? (process.env.ComSpec ?? "cmd.exe") : pnpm,
    throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
    { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
  );
}

async function historyCount(deviceId: string): Promise<number> {
  return db.deviceClientBuild.count({ where: { deviceId } });
}

async function rowVersion(deviceId: string): Promise<string> {
  const rows = await db.$queryRawUnsafe<Array<{ v: string }>>(
    `SELECT xmin::text AS v FROM "${SCHEMA}"."Device" WHERE "id" = $1`,
    deviceId,
  );
  return rows[0]?.v ?? "missing";
}

function deviceAuth(deviceId: string) {
  const token = app!.jwt.sign({ sub: deviceId, deviceId, childId: "child-1683", familyId: "fam-1683", role: "device" });
  return { authorization: `Bearer ${token}` };
}

// `inject` resolves when the response is sent, which is before `onResponse` hooks finish. A hook registered after
// the production one runs only once that one has resolved, so waiting for it waits for the build write.
let hooksDone: (() => void) | undefined;
async function ping(headers: Record<string, string>) {
  const finished = new Promise<void>((resolve) => {
    hooksDone = resolve;
  });
  const res = await app!.inject({ method: "GET", url: "/ping", headers });
  expect(res.statusCode, res.body).toBe(200);
  await finished;
}

describeDatabase("ADR-0060: device build history on real Postgres", () => {
  beforeAll(async () => {
    db = new PrismaClient({ datasources: { db: { url: schemaUrl } } });
    await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await db.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    // Deploy up to 0066 first, so the backfill in 0067 runs over a device that already reported a build.
    legacyRoot = await mkdtemp(path.join(tmpdir(), "osra-build-0066-"));
    await cp(path.join(apiRoot, "prisma", "schema.prisma"), path.join(legacyRoot, "schema.prisma"));
    await mkdir(path.join(legacyRoot, "migrations"));
    const migrations = path.join(apiRoot, "prisma", "migrations");
    for (const entry of await readdir(migrations, { withFileTypes: true })) {
      if (entry.name === "migration_lock.toml") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name));
      } else if (entry.isDirectory() && entry.name < "0067") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name), { recursive: true });
      }
    }
    await migrateDeploy(path.join(legacyRoot, "schema.prisma"));
    await db.$executeRawUnsafe(`INSERT INTO "${SCHEMA}"."Family" ("id", "name", "region") VALUES ('fam-1683', 'Build Test', 'EU')`);
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Child" ("id", "familyId", "displayName", "birthYear") VALUES ('child-1683', 'fam-1683', 'Alex', 2015)`,
    );
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Device" ("id", "childId", "platform", "model", "osVersion", "clientApp", "clientVersion", "clientBuild", "clientFlavour")
       VALUES ('dev-old', 'child-1683', 'android', 'Test', '14', 'child-android', '0.2.0', 1719, 'full')`,
    );
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Device" ("id", "childId", "platform", "model", "osVersion") VALUES ('dev-new', 'child-1683', 'android', 'Test', '15')`,
    );
    await migrateDeploy();

    process.env.DATABASE_URL = schemaUrl;
    const { registerClientHeader } = await import("../src/middleware/clientHeader.js");
    routePrisma = (await import("../src/db.js")).prisma;
    app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    registerClientHeader(app);
    app.addHook("onResponse", async () => {
      hooksDone?.();
    });
    // The hook reads `req.user`, which the real routes set through `jwtVerify`; this route does only that.
    app.get("/ping", async (req) => {
      await req.jwtVerify();
      return { ok: true };
    });
    await app.ready();
  }, 180_000);

  afterAll(async () => {
    if (app) await app.close();
    if (routePrisma) await routePrisma.$disconnect().catch(() => {});
    if (db) {
      await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => {});
      await db.$disconnect();
    }
    if (legacyRoot) await rm(legacyRoot, { recursive: true, force: true });
  });

  it("0067 backfills one history row for a device that already reported its build, none for one that did not", async () => {
    const rows = await db.deviceClientBuild.findMany({ where: { deviceId: "dev-old" } });
    expect(rows.map((r) => [r.app, r.version, r.build, r.flavour, r.osVersion])).toEqual([["child-android", "0.2.0", 1719, "full", "14"]]);
    expect(await historyCount("dev-new")).toBe(0);
  });

  it("a first report is a change: fields set, one history row, no previous build", async () => {
    await ping({ ...deviceAuth("dev-new"), "x-osra-client": "child-android/0.2.0+1788 (full)" });
    const device = await db.device.findUniqueOrThrow({ where: { id: "dev-new" } });
    expect([device.clientApp, device.clientVersion, device.clientBuild, device.clientFlavour]).toEqual(["child-android", "0.2.0", 1788, "full"]);
    expect(device.previousClientBuild).toBeNull();
    expect(device.clientChangedAt).toBeInstanceOf(Date);
    const rows = await db.deviceClientBuild.findMany({ where: { deviceId: "dev-new" } });
    expect(rows.map((r) => [r.build, r.osVersion])).toEqual([[1788, "15"]]);
  });

  it("a changed build keeps the previous one and adds exactly one row; ten identical requests then write nothing", async () => {
    await ping({ ...deviceAuth("dev-old"), "x-osra-client": "child-android/0.2.1+1788 (full)" });
    const changed = await db.device.findUniqueOrThrow({ where: { id: "dev-old" } });
    expect([changed.clientVersion, changed.clientBuild]).toEqual(["0.2.1", 1788]);
    expect([changed.previousClientVersion, changed.previousClientBuild]).toEqual(["0.2.0", 1719]);
    expect(await historyCount("dev-old")).toBe(2);

    const version = await rowVersion("dev-old");
    for (let i = 0; i < 10; i++) {
      await ping({ ...deviceAuth("dev-old"), "x-osra-client": "child-android/0.2.1+1788 (full)" });
    }
    expect(await historyCount("dev-old")).toBe(2);
    expect(await rowVersion("dev-old")).toBe(version);
    const after = await db.device.findUniqueOrThrow({ where: { id: "dev-old" } });
    expect(after.clientChangedAt?.getTime()).toBe(changed.clientChangedAt?.getTime());
  });

  it("a parent-JWT request carrying a child header writes no Device row and no history", async () => {
    const version = await rowVersion("dev-old");
    const before = await historyCount("dev-old");
    const parentToken = app!.jwt.sign({ sub: "parent-1683", familyId: "fam-1683", role: "parent" });
    await ping({ authorization: `Bearer ${parentToken}`, "x-osra-client": "child-android/9.9.9+9999 (full)" });
    expect(await rowVersion("dev-old")).toBe(version);
    expect(await historyCount("dev-old")).toBe(before);
  });

  it("history is bounded: after 60 changes the device keeps the newest 50 rows", async () => {
    const { HISTORY_KEEP } = await import("../src/lib/deviceBuildHistory.js");
    for (let build = 2000; build < 2060; build++) {
      await ping({ ...deviceAuth("dev-new"), "x-osra-client": `child-android/0.3.0+${build} (full)` });
    }
    const rows = await db.deviceClientBuild.findMany({ where: { deviceId: "dev-new" }, orderBy: { build: "asc" } });
    expect(rows).toHaveLength(HISTORY_KEEP);
    expect(rows[0]?.build).toBe(2060 - HISTORY_KEEP);
    expect(rows.at(-1)?.build).toBe(2059);
    const device = await db.device.findUniqueOrThrow({ where: { id: "dev-new" } });
    expect([device.previousClientBuild, device.clientBuild]).toEqual([2058, 2059]);
  }, 60_000);

  // Codex 7648590920: equal timestamps must not lose insertion order. Every older row here shares one
  // `firstSeenAt`, so only an insertion-order key can tell them apart. Mutant: prune (or read) by
  // `firstSeenAt DESC, id DESC` and the random ids decide which tied rows survive, so the kept set and the
  // read order stop being the newest ones.
  it("ties on firstSeenAt keep insertion order in the prune and in the ops read", async () => {
    const { HISTORY_KEEP } = await import("../src/lib/deviceBuildHistory.js");
    const { lookupDevices } = await import("../src/ops/clientVersions.js");
    await db.deviceClientBuild.deleteMany({ where: { deviceId: "dev-new" } });
    const tied = new Date("2026-12-12T08:00:00.000Z");
    for (let build = 3000; build < 3060; build++) {
      await db.deviceClientBuild.create({
        data: { deviceId: "dev-new", app: "child-android", version: "0.4.0", build, flavour: "full", firstSeenAt: tied },
      });
    }
    await ping({ ...deviceAuth("dev-new"), "x-osra-client": "child-android/0.4.0+3060 (full)" });
    const kept = (await db.deviceClientBuild.findMany({ where: { deviceId: "dev-new" }, select: { build: true } }))
      .map((r) => r.build).sort((a, b) => a - b);
    const expected = Array.from({ length: HISTORY_KEEP }, (_, i) => 3061 - HISTORY_KEEP + i);
    expect(kept).toEqual(expected);
    const [view] = await lookupDevices(db, { deviceId: "dev-new" });
    const shown = view!.history.map((h) => h.build);
    expect(shown).toEqual(expected.slice().reverse().slice(0, shown.length));
    expect(shown.length).toBeGreaterThan(2);
  }, 60_000);

  // Codex 7648689894: two overlapping build reports for one device. Writer A changes the build inside an open
  // transaction (holding the Device row lock); writer B starts while A is open, waits on that lock, and finishes
  // after A commits. Mutant: prune inside the change statement (B's history snapshot predates A's commit) and
  // 51 rows remain.
  it("two overlapping reports still leave exactly the newest 50 rows", async () => {
    const { HISTORY_KEEP, recordDeviceBuild } = await import("../src/lib/deviceBuildHistory.js");
    await db.deviceClientBuild.deleteMany({ where: { deviceId: "dev-new" } });
    for (let build = 101; build < 101 + HISTORY_KEEP; build++) {
      await db.deviceClientBuild.create({
        data: { deviceId: "dev-new", app: "child-android", version: "0.5.0", build, flavour: "full" },
      });
    }
    const id = (build: number) => ({ app: "child-android", version: "0.5.0", build, flavour: "full" }) as const;
    const writerB = new PrismaClient({ datasources: { db: { url: schemaUrl } } });
    try {
      let bDone: Promise<unknown> | undefined;
      await db.$transaction(async (tx) => {
        expect(await recordDeviceBuild(tx, "dev-new", id(151))).not.toBeNull();
        bDone = recordDeviceBuild(writerB, "dev-new", id(152));
        // B is now blocked on A's row lock; wait until Postgres shows it waiting, then let A commit.
        for (let i = 0; i < 50; i++) {
          const waiting = await db.$queryRaw<Array<{ n: number }>>`
            SELECT count(*)::int AS n FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND datname = current_database()`;
          if ((waiting[0]?.n ?? 0) > 0) break;
          await new Promise((r) => setTimeout(r, 50));
        }
      }, { timeout: 15_000 });
      expect(await bDone).not.toBeNull();
      const kept = (await db.deviceClientBuild.findMany({ where: { deviceId: "dev-new" }, select: { build: true } }))
        .map((r) => r.build).sort((a, b) => a - b);
      expect(kept).toEqual(Array.from({ length: HISTORY_KEEP }, (_, i) => 153 - HISTORY_KEEP + i));
      // An unchanged report after all that still writes nothing.
      const before = await db.deviceClientBuild.count({ where: { deviceId: "dev-new" } });
      expect(await recordDeviceBuild(db, "dev-new", id(152))).toBeNull();
      expect(await db.deviceClientBuild.count({ where: { deviceId: "dev-new" } })).toBe(before);
    } finally {
      await writerB.$disconnect();
    }
  }, 60_000);

  // Codex 7648802634: the bound must never be left broken. The change and the prune are one transaction, so a
  // prune that fails takes the change back with it and the next report redoes it. A trigger makes the prune fail
  // on a real database. Mutant: run the two statements outside a transaction and the failed report leaves the
  // Device changed and 51 rows, which the unchanged retry never repairs.
  it("a failed prune rolls the change back; the next report makes it again and the bound holds", async () => {
    const { HISTORY_KEEP, recordDeviceBuild } = await import("../src/lib/deviceBuildHistory.js");
    await db.deviceClientBuild.deleteMany({ where: { deviceId: "dev-new" } });
    for (let build = 201; build < 201 + HISTORY_KEEP; build++) {
      await db.deviceClientBuild.create({
        data: { deviceId: "dev-new", app: "child-android", version: "0.6.0", build, flavour: "full" },
      });
    }
    await db.device.update({ where: { id: "dev-new" }, data: { clientBuild: 250, clientVersion: "0.6.0" } });
    const id = { app: "child-android", version: "0.6.0", build: 251, flavour: "full" } as const;
    await db.$executeRawUnsafe(`CREATE OR REPLACE FUNCTION "${SCHEMA}".fail_prune_1683() RETURNS trigger AS $$
      BEGIN RAISE EXCEPTION 'prune refused (test)'; END; $$ LANGUAGE plpgsql`);
    await db.$executeRawUnsafe(`CREATE TRIGGER fail_prune_1683 BEFORE DELETE ON "${SCHEMA}"."DeviceClientBuild"
      FOR EACH ROW EXECUTE FUNCTION "${SCHEMA}".fail_prune_1683()`);
    try {
      await expect(recordDeviceBuild(db, "dev-new", id)).rejects.toThrow();
      expect((await db.device.findUniqueOrThrow({ where: { id: "dev-new" } })).clientBuild).toBe(250);
      expect(await db.deviceClientBuild.count({ where: { deviceId: "dev-new" } })).toBe(HISTORY_KEEP);
    } finally {
      await db.$executeRawUnsafe(`DROP TRIGGER IF EXISTS fail_prune_1683 ON "${SCHEMA}"."DeviceClientBuild"`);
    }
    expect(await recordDeviceBuild(db, "dev-new", id)).toEqual({ fromBuild: 250, toBuild: 251 });
    const kept = (await db.deviceClientBuild.findMany({ where: { deviceId: "dev-new" }, select: { build: true } }))
      .map((r) => r.build).sort((a, b) => a - b);
    expect(kept).toEqual(Array.from({ length: HISTORY_KEEP }, (_, i) => 202 + i));
    expect(await recordDeviceBuild(db, "dev-new", id)).toBeNull();
    expect(await db.deviceClientBuild.count({ where: { deviceId: "dev-new" } })).toBe(HISTORY_KEEP);
  }, 60_000);

  // ADR-0060 claims 4 and 5 for the ops tool. Mutants: select `model`/`displayName` in DEVICE_FIELDS, or join the
  // child's name → the "no names" row fails; drop pending rows from the census → the total row fails; remove
  // `SET TRANSACTION READ ONLY` → the read-only row fails.
  it("ops lookup and census: ids and counts only, total equals count(Device), and the reads cannot write", async () => {
    const { census, lookupDevices, readOnly } = await import("../src/ops/clientVersions.js");
    await db.parent.create({
      data: { id: "parent-1683", familyId: "fam-1683", email: "sarah.private@example.test", passwordHash: "x", displayName: "Sarah Private", role: "owner" },
    });
    await db.device.update({ where: { id: "dev-old" }, data: { model: "Alex's phone", displayName: "Alex Tablet", pairedAt: new Date() } });
    await db.device.create({ data: { id: "dev-pending", childId: "child-1683", platform: "android", model: "Pending", osVersion: "15" } });
    await db.parentPushToken.create({
      data: { parentId: "parent-1683", token: "tok-1683", platform: "android", clientApp: "parent-app", clientVersion: "0.9.0", clientBuild: 9, clientFlavour: "android" },
    });

    const byDevice = await lookupDevices(db, { deviceId: "dev-old" });
    expect(byDevice).toHaveLength(1);
    expect(byDevice[0]).toMatchObject({ deviceId: "dev-old", build: 1788, previousBuild: 1719, version: "0.2.1", previousVersion: "0.2.0", pending: false });
    expect(byDevice[0]?.history.map((h) => h.build)).toEqual([1788, 1719]);
    const byFamily = await lookupDevices(db, { familyId: "fam-1683" });
    expect(byFamily.map((d) => d.deviceId)).toEqual(["dev-new", "dev-old", "dev-pending"]);
    expect((await lookupDevices(db, { childId: "child-1683" })).length).toBe(3);

    const result = await census(db);
    expect(result.devices.total).toBe(await db.device.count());
    expect(result.devices.pending).toBe(await db.device.count({ where: { pairedAt: null } }));
    expect(result.devices.neverReported).toBe(1);
    expect(result.devices.byBuild.find((r) => r.build === 1788)).toMatchObject({ app: "child-android", version: "0.2.1", total: 1, active24h: 1 });
    expect(result.parentInstalls).toMatchObject({ total: 1, neverReported: 0 });
    expect(result.parentInstalls.byBuild[0]).toMatchObject({ app: "parent-app", version: "0.9.0", build: 9 });

    const printed = JSON.stringify({ byDevice, byFamily, result });
    for (const secret of ["Sarah", "Private", "sarah.private@example.test", "Alex", "Tablet", "Build Test", "tok-1683"]) {
      expect(printed).not.toContain(secret);
    }

    await expect(readOnly(db, (tx) => tx.$executeRawUnsafe(`UPDATE "Device" SET "batteryPct" = 1 WHERE "id" = 'dev-old'`))).rejects.toThrow(
      /read-only transaction/,
    );
  });
});
