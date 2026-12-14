import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { PrismaClient } from "@prisma/client";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, MockRedis } from "./helpers.js";

const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "social_origin_1899";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The provenance tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => {
  const url = new URL(target.toString());
  url.searchParams.set("schema", SCHEMA);
  return url.toString();
})() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const { prisma } = await import("../src/db.js");
const { getRedis } = await import("../src/redis.js");
const { rulesRoutes } = await import("../src/routes/rules.js");
const { DEFAULT_RULESET } = await import("../src/lib/defaultRules.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
let legacyRoot: string | undefined;

async function migrateDeploy(schemaPath?: string) {
  const args = ["exec", "prisma", "migrate", "deploy", ...(schemaPath ? ["--schema", schemaPath] : [])];
  const throughCmd = process.platform === "win32";
  return execFileAsync(
    throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
    throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
    { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
  );
}

function fullPayload(socialMonitoring: Record<string, boolean>) {
  return {
    screenTime: {
      dailyLimitMinutes: 180,
      weekendLimitMinutes: 300,
      bedtimeStart: "21:00",
      bedtimeEnd: "07:00",
      schoolHours: { start: "08:00", end: "15:00", days: [1, 2, 3, 4, 5] },
    },
    webFilter: {
      blockedCategories: ["pornography"],
      allowedDomains: [],
      blockedDomains: [],
      safeSearchEnforced: true,
    },
    appRules: [],
    routines: [],
    socialMonitoring,
  };
}

async function scenario() {
  const family = await prisma.family.create({ data: { name: "Origin race test", region: "US" } });
  const parentA = await prisma.parent.create({
    data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent A", role: "owner" },
  });
  const parentB = await prisma.parent.create({
    data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Parent B", role: "co-parent", permissions: ["rules"] },
  });
  const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic", birthYear: 2015 } });
  await prisma.consentRecord.create({
    data: { childId: child.id, parentId: parentA.id, method: "sms_plus", jurisdiction: "US" },
  });
  return { family, parentA, parentB, child };
}

async function removeScenario(ids: Awaited<ReturnType<typeof scenario>>) {
  await prisma.child.deleteMany({ where: { id: ids.child.id } });
  await prisma.parent.deleteMany({ where: { familyId: ids.family.id } });
  await prisma.family.deleteMany({ where: { id: ids.family.id } });
}

describeDatabase("social monitoring origin on real PostgreSQL (#1899)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    legacyRoot = await mkdtemp(path.join(tmpdir(), "osra-origin-0069-"));
    await cp(path.join(apiRoot, "prisma", "schema.prisma"), path.join(legacyRoot, "schema.prisma"));
    await mkdir(path.join(legacyRoot, "migrations"));
    const migrations = path.join(apiRoot, "prisma", "migrations");
    for (const entry of await readdir(migrations, { withFileTypes: true })) {
      if (entry.isDirectory() && entry.name < "0070") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name), { recursive: true });
      }
    }
    await migrateDeploy(path.join(legacyRoot, "schema.prisma"));
    await prisma.$executeRawUnsafe('INSERT INTO "Family" ("id", "name", "region") VALUES (\'legacy-origin-family\', \'Legacy\', \'US\')');
    await prisma.$executeRawUnsafe('INSERT INTO "Parent" ("id", "familyId", "email", "passwordHash", "displayName") VALUES (\'legacy-origin-parent\', \'legacy-origin-family\', \'legacy-origin@example.invalid\', \'not-a-login\', \'Legacy Parent\')');
    await prisma.$executeRawUnsafe('INSERT INTO "Child" ("id", "familyId", "displayName", "birthYear") VALUES (\'legacy-origin-child\', \'legacy-origin-family\', \'Legacy Child\', 2014)');
    await prisma.$executeRawUnsafe('INSERT INTO "RuleSet" ("childId", "blockedCategories", "allowedDomains", "blockedDomains", "socialMonitoring", "updatedAt") VALUES (\'legacy-origin-child\', \'{}\', \'{}\', \'{}\', \'{"twitter":true,"sms":false}\', CURRENT_TIMESTAMP)');
    await migrateDeploy();
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
    await (getRedis() as unknown as MockRedis).quit();
    if (legacyRoot) await rm(legacyRoot, { recursive: true, force: true });
  });

  it("adds the nullable column without changing a pre-existing social map", async () => {
    const columns = await prisma.$queryRawUnsafe<Array<{ isNullable: string }>>(
      `SELECT is_nullable AS "isNullable" FROM information_schema.columns WHERE table_schema = $1 AND table_name = 'RuleSet' AND column_name = 'socialMonitoringOrigin'`,
      SCHEMA,
    );
    expect(columns).toEqual([{ isNullable: "YES" }]);
    const rows = await prisma.$queryRawUnsafe<Array<{ origin: string | null; socialMonitoring: Record<string, boolean> }>>(
      `SELECT "socialMonitoringOrigin" AS origin, "socialMonitoring" FROM "RuleSet" WHERE "childId" = 'legacy-origin-child'`,
    );
    expect(rows).toEqual([{ origin: null, socialMonitoring: { twitter: true, sms: false } }]);
  });

  it.each(["PUT", "PATCH"] as const)("two simultaneous first %s writes produce one winner and one 409", async (method) => {
    const ids = await scenario();
    const app = await buildApp(rulesRoutes, "/v1/rules");
    const redis = getRedis() as unknown as MockRedis;
    redis.publish.mockClear();
    try {
      const payload = (twitter: boolean) => ({
        ...(method === "PUT" ? fullPayload({ ...DEFAULT_RULESET.socialMonitoring, twitter }) : {}),
        socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, twitter },
        socialMonitoringSelection: true,
        expectedRulesVersion: 0,
      });
      const [a, b] = await Promise.all([
        app.inject({ method, url: `/v1/rules/${ids.child.id}`, headers: authHeader(app, ids.family.id, ids.parentA.id), payload: payload(true) }),
        app.inject({ method, url: `/v1/rules/${ids.child.id}`, headers: authHeader(app, ids.family.id, ids.parentB.id), payload: payload(false) }),
      ]);
      expect([a.statusCode, b.statusCode].sort()).toEqual([200, 409]);
      const success = a.statusCode === 200 ? a : b;
      const conflict = a.statusCode === 409 ? a : b;
      expect(conflict.json()).toMatchObject({ error: "rules_version_conflict", currentRulesVersion: 1 });
      const winnerTwitter = success.json().socialMonitoring.twitter;
      const stored = await prisma.ruleSet.findUnique({ where: { childId: ids.child.id } });
      expect(stored).toMatchObject({ rulesVersion: 1, socialMonitoringOrigin: "submitted" });
      expect((stored?.socialMonitoring as Record<string, boolean>).twitter).toBe(winnerTwitter);
      const rulePublishes = redis.publish.mock.calls.filter(([channel]) => channel === `child:${ids.child.id}:rules`);
      expect(rulePublishes).toHaveLength(1);
      const published = JSON.parse(rulePublishes[0][1] as string) as Record<string, unknown>;
      expect(published).not.toHaveProperty("socialMonitoringOrigin");
      expect((published.socialMonitoring as Record<string, boolean>).twitter).toBe(winnerTwitter);
    } finally {
      await app.close();
      await removeScenario(ids);
    }
  }, 30_000);
});
