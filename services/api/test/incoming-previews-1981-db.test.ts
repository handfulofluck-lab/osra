import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp } from "./helpers.js";

/**
 * ADR-0076 (#1981) on real PostgreSQL: migration 0071's defaults, and one winner when two owner sessions change the
 * family switch from the same version. Mocks cannot show either. Runs in its own schema of the loopback, trust-only
 * `osra_test_*` database CI provides.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "incoming_previews_1981";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The preview switch tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (target) target.searchParams.set("schema", SCHEMA);
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const { prisma } = await import("../src/db.js");
const { familyRoutes } = await import("../src/routes/family.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

describeDatabase("incoming preview switches on real PostgreSQL (#1981)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      shell: process.platform === "win32",
      maxBuffer: 4 * 1024 * 1024,
    });
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  it("starts off, and lets exactly one of two changes from the same version win", async () => {
    // Mutant: a read followed by an unconditional update lets both sessions win and skips a version.
    const family = await prisma.family.create({ data: { name: "Preview race test", region: "US" } });
    const owner = await prisma.parent.create({
      data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic", birthYear: 2015 } });
    // Raw, so the database's own default for the new column is what is read back, not Prisma's.
    await prisma.$executeRaw`
      INSERT INTO "RuleSet" ("childId", "blockedCategories", "allowedDomains", "blockedDomains", "updatedAt")
      VALUES (${child.id}, '{}', '{}', '{}', CURRENT_TIMESTAMP)`;
    expect(family).toMatchObject({ incomingPreviewsEnabled: false, incomingPreviewsVersion: 0, incomingPreviewsChangedAt: null });
    expect((await prisma.ruleSet.findUniqueOrThrow({ where: { childId: child.id } })).incomingPreviews).toEqual({});

    const app = await buildApp(familyRoutes, "/v1/family");
    try {
      const change = () => app.inject({
        method: "PATCH", url: "/v1/family/incoming-previews", headers: authHeader(app, family.id, owner.id),
        payload: { incomingPreviewsEnabled: true, incomingPreviewsVersion: 0 },
      });
      const statuses = (await Promise.all([change(), change()])).map((r) => r.statusCode).sort();
      expect(statuses).toEqual([200, 409]);
      const stored = await prisma.family.findUniqueOrThrow({ where: { id: family.id } });
      expect(stored).toMatchObject({ incomingPreviewsEnabled: true, incomingPreviewsVersion: 1, incomingPreviewsChangedBy: owner.id });
      expect((await prisma.ruleSet.findUniqueOrThrow({ where: { childId: child.id } })).rulesVersion).toBe(1);
    } finally {
      await app.close();
    }
  });
});
