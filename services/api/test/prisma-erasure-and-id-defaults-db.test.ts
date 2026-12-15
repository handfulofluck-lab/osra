import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

/**
 * osra-security#180: opt-in synthetic DB tests for the corrected model and applied migrations.
 * Runs only with a loopback, trust-only osra_test_* database (OSRA_TEST_DATABASE_URL), in its own
 * schema; no shared database, no real data.
 *
 * Covers: eraseChildData leaves zero rows for the child and an unrelated family untouched;
 * a family with a live child is refused under NO ACTION; the inline-consent transaction reuses the
 * DB-generated child id; omitted-ID createMany writes get DB-generated canonical UUIDv4 ids.
 *
 * Mutants: reverting ConsentRecord.childId/Device.childId/Geofence.childId/LocationPing.childId/
 * LocationPing.deviceId/RuleSet.childId/Alert.childId from Cascade to the Prisma defaults breaks
 * the zero-row erasure assertions; reverting Child.familyId to Cascade lets the family delete
 * succeed instead of throwing P2003; reverting the nine defaults leaves omitted-ID writes without
 * a canonical UUID.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "prisma_erasure_180";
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
  throw new Error("The erasure DB tests require a dedicated, trust-only osra_test_* database on loopback");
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
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "prisma_erasure_180");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({
    del: vi.fn(async () => 1),
    set: vi.fn(async () => "OK"),
  }),
  publishJson: vi.fn(async () => undefined),
}));
vi.mock("../src/lib/deviceRevocation.js", () => ({
  markDeviceRevoked: vi.fn(async () => undefined),
}));
vi.mock("../src/lib/push/notify.js", () => ({
  wakeRevokedDeviceDetached: vi.fn(),
}));

const { prisma } = await import("../src/db.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");

function runMigrateDeploy() {
  const throughCmd = process.platform === "win32";
  return execFileAsync(
    throughCmd ? (process.env.ComSpec ?? "cmd.exe") : pnpm,
    throughCmd
      ? ["/d", "/s", "/c", pnpm, "exec", "prisma", "migrate", "deploy"]
      : ["exec", "prisma", "migrate", "deploy"],
    { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 8 * 1024 * 1024 },
  );
}

async function seedFamily(label: string) {
  const [family] = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
    `INSERT INTO "Family" ("name","region") VALUES ($1,'EU') RETURNING "id"`,
    `Family ${label}`,
  );
  const [parent] = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
    `INSERT INTO "Parent" ("familyId","email","passwordHash","displayName") VALUES ($1,$2,'h','Parent') RETURNING "id"`,
    family.id,
    `parent-${label}-${family.id}@example.com`,
  );
  const [child] = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
    `INSERT INTO "Child" ("familyId","displayName","birthYear") VALUES ($1,$2,2015) RETURNING "id"`,
    family.id,
    `Child ${label}`,
  );
  const [device] = await prisma.$queryRawUnsafe<Array<{ id: string }>>(
    `INSERT INTO "Device" ("childId","platform","model","osVersion") VALUES ($1,'android','Test','14') RETURNING "id"`,
    child.id,
  );
  return { familyId: family.id, parentId: parent.id, childId: child.id, deviceId: device.id };
}

describeDatabase("Prisma applied migrations: erasure, FKs and DB-generated IDs (osra-security#180)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    await runMigrateDeploy();
  }, 180_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => {});
    await prisma.$disconnect();
  });

  it("eraseChildData leaves zero rows for a linked child and an unrelated family untouched", async () => {
    const a = await seedFamily("ErasureA");
    const b = await seedFamily("ErasureB");

    for (const [seed, tag] of [[a, "A"], [b, "B"]] as const) {
      await prisma.$executeRawUnsafe(
        `INSERT INTO "LocationPing" ("childId","deviceId","lat","lng","accuracyM") VALUES ($1,$2,1,1,5)`,
        seed.childId,
        seed.deviceId,
      );
      await prisma.$executeRawUnsafe(
        `INSERT INTO "Geofence" ("childId","label","lat","lng","radiusM") VALUES ($1,$2,1,1,100)`,
        seed.childId,
        `Geo ${tag}`,
      );
      await prisma.$executeRawUnsafe(
        `INSERT INTO "Alert" ("childId","familyId","severity","category","title","body") VALUES ($1,$2,'warning','app_blocked',$3,'body')`,
        seed.childId,
        seed.familyId,
        `Alert ${tag}`,
      );
      await prisma.$executeRawUnsafe(
        `INSERT INTO "ConsentRecord" ("childId","parentId","method","jurisdiction") VALUES ($1,$2,'parent_consent','EU')`,
        seed.childId,
        seed.parentId,
      );
    }

    await eraseChildData(a.childId, 60);

    const countFor = async (table: string, column: string, id: string) => {
      const rows = await prisma.$queryRawUnsafe<Array<{ n: bigint }>>(
        `SELECT COUNT(*)::bigint AS n FROM "${table}" WHERE "${column}" = $1`,
        id,
      );
      return Number(rows[0].n);
    };
    for (const table of ["Device", "LocationPing", "Geofence", "Alert", "ConsentRecord"]) {
      expect(await countFor(table, "childId", a.childId), `${table} child A`).toBe(0);
    }
    expect(await countFor("Child", "id", a.childId)).toBe(0);

    expect(await countFor("Child", "id", b.childId)).toBe(1);
    expect(await countFor("Device", "childId", b.childId)).toBe(1);
    expect(await countFor("LocationPing", "childId", b.childId)).toBe(1);
    expect(await countFor("Geofence", "childId", b.childId)).toBe(1);
    expect(await countFor("Alert", "childId", b.childId)).toBe(1);
    expect(await countFor("ConsentRecord", "childId", b.childId)).toBe(1);
  });

  it("deleting a family that still has a child is refused under NO ACTION", async () => {
    const c = await seedFamily("NoActionC");
    await expect(prisma.family.delete({ where: { id: c.familyId } })).rejects.toMatchObject({
      code: "P2003",
    });
    const rows = await prisma.$queryRawUnsafe<Array<{ n: bigint }>>(
      `SELECT COUNT(*)::bigint AS n FROM "Child" WHERE "id" = $1`,
      c.childId,
    );
    expect(Number(rows[0].n)).toBe(1);
  });

  it("inline-consent transaction returns a DB-generated child id and reuses it for consent and rules", async () => {
    const created = await prisma.$transaction(async (tx) => {
      const family = await tx.family.create({ data: { name: "Inline Consent", region: "EU" } });
      const parent = await tx.parent.create({
        data: {
          familyId: family.id,
          email: `inline-${family.id}@example.com`,
          passwordHash: "h",
          displayName: "Parent",
        },
      });
      const child = await tx.child.create({
        data: { familyId: family.id, displayName: "Child", birthYear: 2015 },
      });
      const consent = await tx.consentRecord.create({
        data: { childId: child.id, parentId: parent.id, method: "parent_consent", jurisdiction: "EU" },
      });
      const ruleSet = await tx.ruleSet.create({
        data: {
          childId: child.id,
          blockedCategories: [],
          allowedDomains: [],
          blockedDomains: [],
        },
      });
      return { family, parent, child, consent, ruleSet };
    });

    expect(created.child.id).toMatch(UUID_V4);
    expect(created.family.id).toMatch(UUID_V4);
    expect(created.parent.id).toMatch(UUID_V4);
    expect(created.consent.id).toMatch(UUID_V4);
    expect(created.ruleSet.id).toMatch(UUID_V4);

    const consent = await prisma.consentRecord.findUnique({ where: { id: created.consent.id } });
    const ruleSet = await prisma.ruleSet.findUnique({ where: { id: created.ruleSet.id } });
    expect(consent).toMatchObject({ childId: created.child.id, parentId: created.parent.id });
    expect(ruleSet).toMatchObject({ childId: created.child.id });
  });

  it("createMany without IDs inserts one row per key with DB-generated canonical UUIDv4 ids", async () => {
    const seed = await seedFamily("BulkIds");

    const consentResult = await prisma.consentRecord.createMany({
      data: [{ childId: seed.childId, parentId: seed.parentId, method: "parent_consent", jurisdiction: "EU" }],
    });
    const ruleSetResult = await prisma.ruleSet.createMany({
      data: [{ childId: seed.childId, blockedCategories: [], allowedDomains: [], blockedDomains: [] }],
    });
    const geofenceResult = await prisma.geofence.createMany({
      data: [{ childId: seed.childId, label: "BulkGeo", lat: 1, lng: 1, radiusM: 50 }],
    });
    const pingResult = await prisma.locationPing.createMany({
      data: [{ childId: seed.childId, deviceId: seed.deviceId, lat: 1, lng: 1, accuracyM: 5 }],
    });
    expect(consentResult.count).toBe(1);
    expect(ruleSetResult.count).toBe(1);
    expect(geofenceResult.count).toBe(1);
    expect(pingResult.count).toBe(1);

    const consents = await prisma.consentRecord.findMany({
      where: { childId: seed.childId, parentId: seed.parentId, method: "parent_consent", jurisdiction: "EU" },
    });
    const ruleSets = await prisma.ruleSet.findMany({ where: { childId: seed.childId } });
    const geofences = await prisma.geofence.findMany({ where: { childId: seed.childId, label: "BulkGeo" } });
    const pings = await prisma.locationPing.findMany({
      where: { childId: seed.childId, deviceId: seed.deviceId },
    });
    for (const rows of [consents, ruleSets, geofences, pings]) {
      expect(rows).toHaveLength(1);
      expect(rows[0].id).toMatch(UUID_V4);
    }
  });

  it("explicit-ID control: a supplied id is stored unchanged", async () => {
    const seed = await seedFamily("ExplicitId");
    const explicit = "11111111-2222-4333-8444-555555555555";
    const created = await prisma.geofence.create({
      data: { id: explicit, childId: seed.childId, label: "ExplicitGeo", lat: 1, lng: 1, radiusM: 50 },
    });
    expect(created.id).toBe(explicit);
    const readBack = await prisma.geofence.findUnique({ where: { id: explicit } });
    expect(readBack?.id).toBe(explicit);
  });
});
