import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import {
  assertDistinctDatabases,
  assertShadowRequirement,
  createOwnedSchema,
  formatPrismaFailure,
  requireDataUrl,
  requireShadowUrl,
  resolvePrismaCli,
} from "./prisma-test-urls.js";

/**
 * osra-security#180: opt-in synthetic DB tests for the corrected model and applied migrations.
 * Runs only with a loopback, trust-only PostgreSQL URL in OSRA_TEST_DATABASE_URL naming a dedicated
 * osra_test_* database (no connection options), in a unique schema created and owned by this run;
 * it never pre-drops a schema and only drops one it created successfully.
 *
 * Covers: eraseChildData leaves zero rows for the child and an unrelated family untouched; each
 * NO ACTION edge is refused in isolation (Parent.familyId, Child.familyId);
 * direct child and device deletes measure the actual cascades; the inline-consent transaction
 * reuses the DB-generated child id; omitted-ID createMany writes get DB-generated ids; an
 * explicit-ID control keeps its supplied id; the nine ID column defaults are confirmed from
 * information_schema (independent of UUID format, which a client generator could also satisfy).
 *
 * Mutants: reverting any of Alert.childId, ConsentRecord.childId, Device.childId,
 * Geofence.childId, LocationPing.childId, LocationPing.deviceId or RuleSet.childId from Cascade
 * breaks the direct child/device cascade assertions; reverting Child.familyId or Parent.familyId
 * from NO ACTION lets the isolated delete succeed instead of throwing P2003; reverting a model default fails prisma-drift-guard.test.ts, and any database default
 * change fails the information_schema check.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}

const target = requireDataUrl(databaseUrl);
const shadowTarget = target ? requireShadowUrl(process.env.OSRA_SHADOW_DATABASE_URL) : undefined;
assertDistinctDatabases(
  target,
  shadowTarget,
  "OSRA_TEST_DATABASE_URL must not alias the shadow database (OSRA_SHADOW_DATABASE_URL)",
);

const SCHEMA = `prisma_erasure_180_${process.pid.toString(36)}_${Date.now().toString(36)}_${Math.floor(
  Math.random() * 0xffffff,
)
  .toString(36)
  .padStart(4, "0")}`;
if (!/^[a-z0-9_]+$/.test(SCHEMA) || SCHEMA.length > 63) throw new Error("invalid test schema name");
const schemaUrl = target
  ? (() => {
      const u = new URL(target.toString());
      u.searchParams.set("schema", SCHEMA);
      return u.toString();
    })()
  : "";

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const UUID_V4 = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;

process.env.OSRA_TEST_SCHEMA_180 = SCHEMA;
vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", process.env.OSRA_TEST_SCHEMA_180 ?? "prisma_erasure_180_missing");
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
// The sessions live in Redis; account-deletion.test.ts has the rows for them.
vi.mock("../src/lib/sessions.js", async (original) => ({
  ...(await original<typeof import("../src/lib/sessions.js")>()),
  invalidateSessionsBefore: vi.fn(async () => null),
  tombstoneParentSessions: vi.fn(async () => undefined),
}));
vi.mock("../src/lib/deviceRevocation.js", () => ({
  markDeviceRevoked: vi.fn(async () => undefined),
}));
vi.mock("../src/lib/push/notify.js", () => ({
  wakeRevokedDeviceDetached: vi.fn(),
}));

const { prisma } = await import("../src/db.js");
const { eraseChildData } = await import("../src/lib/usageModel.js");
const { eraseFamilyData, eraseParentAccount } = await import("../src/lib/accountDeletion.js");
const { checkConsentRecord } = await import("../src/lib/consent.js");

async function runMigrateDeploy() {
  try {
    await execFileAsync(process.execPath, [resolvePrismaCli(), "migrate", "deploy"], {
      cwd: apiRoot,
      env: { ...process.env, DATABASE_URL: schemaUrl },
      maxBuffer: 8 * 1024 * 1024,
    });
  } catch (error) {
    throw formatPrismaFailure("deploy", error);
  }
}

async function rawOne<T>(sql: string, ...params: unknown[]): Promise<T> {
  const rows = await prisma.$queryRawUnsafe<T[]>(sql, ...params);
  return rows[0];
}

async function seedFamily(label: string) {
  const family = await rawOne<{ id: string }>(
    `INSERT INTO "Family" ("name","region") VALUES ($1,'EU') RETURNING "id"`,
    `Family ${label}`,
  );
  const parent = await rawOne<{ id: string }>(
    `INSERT INTO "Parent" ("familyId","email","passwordHash","displayName") VALUES ($1,$2,'h','Parent') RETURNING "id"`,
    family.id,
    `parent-${label}-${family.id}@example.com`,
  );
  const child = await rawOne<{ id: string }>(
    `INSERT INTO "Child" ("familyId","displayName","birthYear") VALUES ($1,$2,2015) RETURNING "id"`,
    family.id,
    `Child ${label}`,
  );
  const device = await rawOne<{ id: string }>(
    `INSERT INTO "Device" ("childId","platform","model","osVersion") VALUES ($1,'android','Test','14') RETURNING "id"`,
    child.id,
  );
  return { familyId: family.id, parentId: parent.id, childId: child.id, deviceId: device.id };
}

async function seedLinkedChild(
  seed: { familyId: string; parentId: string; childId: string; deviceId: string },
  tag: string,
): Promise<{ alertId: string }> {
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
  const alert = await rawOne<{ id: string }>(
    `INSERT INTO "Alert" ("childId","familyId","severity","category","title","body") VALUES ($1,$2,'warning','app_blocked',$3,'body') RETURNING "id"`,
    seed.childId,
    seed.familyId,
    `Alert ${tag}`,
  );
  await prisma.$executeRawUnsafe(
    `INSERT INTO "ConsentRecord" ("childId","parentId","method","jurisdiction") VALUES ($1,$2,'parent_consent','EU')`,
    seed.childId,
    seed.parentId,
  );
  await prisma.$executeRawUnsafe(
    `INSERT INTO "RuleSet" ("childId","blockedCategories","allowedDomains","blockedDomains","updatedAt") VALUES ($1,'{}','{}','{}',CURRENT_TIMESTAMP)`,
    seed.childId,
  );
  return { alertId: alert.id };
}

async function countFor(table: string, column: string, id: string): Promise<number> {
  const row = await rawOne<{ n: bigint }>(`SELECT COUNT(*)::bigint AS n FROM "${table}" WHERE "${column}" = $1`, id);
  return Number(row.n);
}

describe("opt-in test URL validation and schema ownership (no connection)", () => {
  it("accepts anchored osra_test_* data and osra_shadow_* shadow URLs on loopback", () => {
    expect(requireDataUrl("postgres://postgres@127.0.0.1:5432/osra_test_unit")?.pathname).toBe("/osra_test_unit");
    expect(requireShadowUrl("postgresql://postgres@localhost/osra_shadow_unit")?.pathname).toBe("/osra_shadow_unit");
    expect(requireDataUrl(undefined)).toBeUndefined();
    expect(requireShadowUrl(undefined)).toBeUndefined();
  });

  it("rejects missing or unrelated database names, non-Postgres schemes, remote hosts, passwords and options", () => {
    expect(() => requireDataUrl("postgres://postgres@127.0.0.1:5432/")).toThrow(/osra_test_/);
    expect(() => requireDataUrl("postgres://postgres@127.0.0.1:5432/other_db")).toThrow(/osra_test_/);
    expect(() => requireDataUrl("postgres://postgres@127.0.0.1:5432/osra_feedback_1065")).toThrow(/osra_test_/);
    expect(() => requireShadowUrl("postgres://postgres@127.0.0.1:5432/osra_test_unit")).toThrow(/osra_shadow_/);
    expect(() => requireDataUrl("mysql://postgres@127.0.0.1/osra_test_unit")).toThrow(/postgres/);
    expect(() => requireDataUrl("postgres://postgres@db.example.com/osra_test_unit")).toThrow(/loopback/);
    expect(() => requireDataUrl("postgres://postgres:secret@127.0.0.1/osra_test_unit")).toThrow(/trust-only/);
    expect(() => requireDataUrl("postgres://postgres@127.0.0.1/osra_test_unit?sslmode=disable")).toThrow(/options/);
  });

  it("treats localhost/127.0.0.1 and implicit/explicit 5432 as the same database", () => {
    const a = requireDataUrl("postgres://postgres@localhost/osra_test_alias");
    const b = requireDataUrl("postgres://postgres@127.0.0.1:5432/osra_test_alias");
    expect(a && b).toBeTruthy();
    expect(() => assertDistinctDatabases(a, b, "alias")).toThrow(/alias/);
    const different = requireDataUrl("postgres://postgres@localhost:5432/osra_test_other");
    expect(() => assertDistinctDatabases(a, different, "alias")).not.toThrow();
  });

  it("failed CREATE owns nothing and issues zero drops", async () => {
    const calls: string[] = [];
    const stub = {
      $executeRawUnsafe: async (sql: string) => {
        calls.push(sql);
        throw new Error("create refused");
      },
    };
    await expect(createOwnedSchema(stub, "owned_schema")).rejects.toThrow("create refused");
    expect(calls.some((sql) => sql.startsWith("DROP"))).toBe(false);
    expect(calls).toHaveLength(1);
  });

  it("successful CREATE returns one drop handle and drops only once", async () => {
    const calls: string[] = [];
    const stub = {
      $executeRawUnsafe: async (sql: string) => {
        calls.push(sql);
      },
    };
    const owned = await createOwnedSchema(stub, "owned_schema");
    await owned.drop();
    await owned.drop();
    expect(calls.filter((sql) => sql.startsWith("DROP"))).toHaveLength(1);
  });

  it("failed DROP is not marked done; a later drop retries and succeeds", async () => {
    const calls: string[] = [];
    let dropAttempts = 0;
    const stub = {
      $executeRawUnsafe: async (sql: string) => {
        calls.push(sql);
        if (sql.startsWith("DROP")) {
          dropAttempts += 1;
          if (dropAttempts === 1) throw new Error("transient drop failure");
        }
      },
    };
    const owned = await createOwnedSchema(stub, "owned_schema");
    await expect(owned.drop()).rejects.toThrow("transient drop failure");
    await owned.drop();
    await owned.drop();
    expect(calls.filter((sql) => sql.startsWith("DROP"))).toHaveLength(2);
  });

  it("requires a shadow URL under OSRA_REQUIRE_DATABASE_TESTS=1, and accepts it when present", () => {
    expect(() => assertShadowRequirement(undefined, true)).toThrow(/OSRA_SHADOW_DATABASE_URL is required/);
    expect(() => assertShadowRequirement(undefined, false)).not.toThrow();
    const shadow = requireShadowUrl("postgres://postgres@127.0.0.1:5432/osra_shadow_unit");
    expect(() => assertShadowRequirement(shadow, true)).not.toThrow();
  });

  it("Prisma failure formatting keeps credentials and URLs out of the error text", () => {
    const rawError = {
      code: 1,
      stdout: "connect postgres://postgres:supersecret@127.0.0.1:5432/osra_test_unit?schema=abc\n",
      stderr: "auth failed for postgresql://user:anothersecret@localhost/osra_shadow_unit\n",
    };
    for (const kind of ["deploy", "diff-failed", "diff-drift"] as const) {
      const formatted = formatPrismaFailure(kind, rawError).message;
      expect(formatted).not.toMatch(/postgres(?:ql)?:\/\//);
      expect(formatted).not.toContain("supersecret");
      expect(formatted).not.toContain("anothersecret");
      expect(formatted).toContain("[redacted-url]");
    }
  });
});

describeDatabase("Prisma applied migrations: erasure, FKs and DB-generated IDs (osra-security#180)", () => {
  let owned: { drop(): Promise<unknown> } | undefined;

  beforeAll(async () => {
    owned = await createOwnedSchema(prisma, SCHEMA);
    await runMigrateDeploy();
  }, 180_000);

  afterAll(async () => {
    try {
      if (owned) await owned.drop();
    } finally {
      await prisma.$disconnect();
    }
  }, 60_000);

  it("eraseChildData leaves zero rows for a linked child and an unrelated family untouched", async () => {
    const a = await seedFamily("ErasureA");
    const b = await seedFamily("ErasureB");
    const linkedA = await seedLinkedChild(a, "A");
    await seedLinkedChild(b, "B");

    await eraseChildData(a.childId, 60);

    for (const table of ["Device", "LocationPing", "Geofence", "Alert", "ConsentRecord", "RuleSet"]) {
      expect(await countFor(table, "childId", a.childId), `${table} child A`).toBe(0);
    }
    expect(await countFor("Alert", "id", linkedA.alertId), "Alert A by id").toBe(0);
    expect(await countFor("Child", "id", a.childId)).toBe(0);

    expect(await countFor("Child", "id", b.childId)).toBe(1);
    expect(await countFor("Device", "childId", b.childId)).toBe(1);
    expect(await countFor("LocationPing", "childId", b.childId)).toBe(1);
    expect(await countFor("Geofence", "childId", b.childId)).toBe(1);
    expect(await countFor("Alert", "childId", b.childId)).toBe(1);
    expect(await countFor("ConsentRecord", "childId", b.childId)).toBe(1);
    expect(await countFor("RuleSet", "childId", b.childId)).toBe(1);
  });

  // Mutant: erase by family instead of by child.
  it("eraseChildData leaves a brother or sister in the same family complete", async () => {
    const a = await seedFamily("Siblings");
    await seedLinkedChild(a, "A");
    const child = await rawOne<{ id: string }>(
      `INSERT INTO "Child" ("familyId","displayName","birthYear") VALUES ($1,'Sibling',2012) RETURNING "id"`,
      a.familyId,
    );
    const device = await rawOne<{ id: string }>(
      `INSERT INTO "Device" ("childId","platform","model","osVersion") VALUES ($1,'android','Test','14') RETURNING "id"`,
      child.id,
    );
    await seedLinkedChild({ ...a, childId: child.id, deviceId: device.id }, "B");

    await eraseChildData(a.childId, 60);

    expect(await countFor("Child", "id", a.childId)).toBe(0);
    expect(await countFor("Child", "id", child.id)).toBe(1);
    for (const table of ["Device", "LocationPing", "Geofence", "Alert", "ConsentRecord", "RuleSet"]) {
      expect(await countFor(table, "childId", a.childId), `${table} removed child`).toBe(0);
      expect(await countFor(table, "childId", child.id), `${table} sibling`).toBe(1);
    }
    expect(await countFor("LocationPing", "deviceId", device.id), "the sibling's own device").toBe(1);
    expect(await countFor("Family", "id", a.familyId)).toBe(1);
    expect(await countFor("Parent", "id", a.parentId)).toBe(1);
  });

  it("direct child delete cascades to the child's linked rows (FK actions measured without eraseChildData)", async () => {
    const seed = await seedFamily("ChildCascade");
    const linked = await seedLinkedChild(seed, "Cascade");
    await prisma.child.delete({ where: { id: seed.childId } });
    for (const table of ["Device", "LocationPing", "Geofence", "Alert", "ConsentRecord", "RuleSet"]) {
      expect(await countFor(table, "childId", seed.childId), `${table} cascade`).toBe(0);
    }
    expect(await countFor("Alert", "id", linked.alertId), "Alert by id must be deleted, not SET NULL").toBe(0);
    expect(await countFor("Family", "id", seed.familyId)).toBe(1);
    expect(await countFor("Parent", "id", seed.parentId)).toBe(1);
  });

  it("direct device delete cascades to its location pings", async () => {
    const seed = await seedFamily("DeviceCascade");
    await prisma.$executeRawUnsafe(
      `INSERT INTO "LocationPing" ("childId","deviceId","lat","lng","accuracyM") VALUES ($1,$2,1,1,5)`,
      seed.childId,
      seed.deviceId,
    );
    const ping = await rawOne<{ id: string }>(
      `SELECT "id" FROM "LocationPing" WHERE "deviceId" = $1 LIMIT 1`,
      seed.deviceId,
    );
    await prisma.device.delete({ where: { id: seed.deviceId } });
    expect(await countFor("LocationPing", "deviceId", seed.deviceId)).toBe(0);
    expect(await countFor("LocationPing", "id", ping.id)).toBe(0);
    expect(await countFor("Child", "id", seed.childId)).toBe(1);
  });

  it("NO ACTION: Parent.familyId refuses deleting a family with only a parent", async () => {
    const family = await rawOne<{ id: string }>(
      `INSERT INTO "Family" ("name","region") VALUES ('ParentOnly','EU') RETURNING "id"`,
    );
    const parent = await rawOne<{ id: string }>(
      `INSERT INTO "Parent" ("familyId","email","passwordHash","displayName") VALUES ($1,$2,'h','Parent') RETURNING "id"`,
      family.id,
      `parent-only-${family.id}@example.com`,
    );
    await expect(prisma.family.delete({ where: { id: family.id } })).rejects.toMatchObject({ code: "P2003" });
    expect(await countFor("Parent", "id", parent.id)).toBe(1);
    expect(await countFor("Family", "id", family.id)).toBe(1);
  });

  it("NO ACTION: Child.familyId refuses deleting a family with only a child", async () => {
    const family = await rawOne<{ id: string }>(
      `INSERT INTO "Family" ("name","region") VALUES ('ChildOnly','EU') RETURNING "id"`,
    );
    const child = await rawOne<{ id: string }>(
      `INSERT INTO "Child" ("familyId","displayName","birthYear") VALUES ($1,'ChildOnly',2015) RETURNING "id"`,
      family.id,
    );
    await expect(prisma.family.delete({ where: { id: family.id } })).rejects.toMatchObject({ code: "P2003" });
    expect(await countFor("Child", "id", child.id)).toBe(1);
    expect(await countFor("Family", "id", family.id)).toBe(1);
  });

  it("#442: a family is deleted although one of its parents gave consent in an earlier family, whose record stays", async () => {
    const earlier = await seedFamily("ConsentEarlier");
    const now = await seedFamily("ConsentNow");
    await seedLinkedChild(earlier, "Earlier");
    await seedLinkedChild(now, "Now");
    await prisma.parent.update({ where: { id: earlier.parentId }, data: { familyId: now.familyId, role: "co-parent" } });

    await eraseFamilyData(now.familyId);

    expect(await countFor("Family", "id", now.familyId)).toBe(0);
    expect(await countFor("Parent", "familyId", now.familyId)).toBe(0);
    expect(await countFor("ConsentRecord", "childId", now.childId)).toBe(0);
    expect(await prisma.consentRecord.findMany({ where: { childId: earlier.childId }, select: { parentId: true, revokedAt: true } }))
      .toEqual([{ parentId: earlier.parentId, revokedAt: null }]);
    await eraseChildData(earlier.childId, 60);
    expect(await countFor("ConsentRecord", "childId", earlier.childId)).toBe(0);
  });

  it("#442: a co-parent deletes their own account; the consent they gave in an earlier family stays, and stays valid", async () => {
    const earlier = await seedFamily("OwnEarlier");
    const now = await seedFamily("OwnNow");
    await seedLinkedChild(earlier, "OwnEarlier");
    const parent = await prisma.parent.update({ where: { id: earlier.parentId }, data: { familyId: now.familyId, role: "co-parent" } });

    await eraseParentAccount(parent);

    expect(await countFor("Parent", "id", parent.id)).toBe(0);
    expect(await countFor("Parent", "familyId", now.familyId)).toBe(1);
    expect(await countFor("Child", "id", earlier.childId)).toBe(1);
    expect(await prisma.consentRecord.findMany({ where: { childId: earlier.childId }, select: { parentId: true, revokedAt: true } }))
      .toEqual([{ parentId: parent.id, revokedAt: null }]);
    expect((await checkConsentRecord(earlier.childId, "EU")).active).toBe(true);
  });

  it("the consent record of a deleted parent stays with the child", async () => {
    const seed = await seedFamily("ConsentParent");
    await prisma.$executeRawUnsafe(
      `INSERT INTO "ConsentRecord" ("childId","parentId","method","jurisdiction") VALUES ($1,$2,'parent_consent','EU')`,
      seed.childId,
      seed.parentId,
    );
    await prisma.parent.delete({ where: { id: seed.parentId } });
    expect(await countFor("ConsentRecord", "childId", seed.childId)).toBe(1);
  });

  it("nine ID columns are backed by the database gen_random_uuid() default", async () => {
    const rows = await prisma.$queryRawUnsafe<Array<{ table_name: string; column_default: string | null }>>(
      `SELECT table_name, column_default FROM information_schema.columns
       WHERE table_schema = $1 AND column_name = 'id'
         AND table_name IN ('Alert','Child','ConsentRecord','Device','Family','Geofence','LocationPing','Parent','RuleSet')`,
      SCHEMA,
    );
    expect(rows).toHaveLength(9);
    for (const row of rows) {
      expect(row.column_default, row.table_name).toMatch(/gen_random_uuid\(\)/);
    }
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
