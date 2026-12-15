import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { PrismaClient } from "@prisma/client";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

/**
 * osra-security#180: fail-first, no-allow-list guard for schema drift between the applied
 * migrations and prisma/schema.prisma.
 *
 * Runs on the loopback, trust-only osra_test_* database CI provides (OSRA_TEST_DATABASE_URL), in
 * its own schema. Applies every applied migration with `prisma migrate deploy` into that isolated
 * schema (equivalent to a fresh shadow database; the 0002 replacement included), then runs
 * `prisma migrate diff --from-url <schema> --to-schema-datamodel prisma/schema.prisma --exit-code`.
 * On main 36663917f the same comparison reports the 19 items of osra-security#180; on the corrected
 * model it must exit 0 with no differences on any table.
 *
 * Mutants: reverting any one of the nine `@default(dbgenerated("gen_random_uuid()"))` lines or any
 * one of the ten `onDelete` actions makes `--exit-code` return 2 and fails this test.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "prisma_drift_180";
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
  throw new Error("The Prisma drift guard requires a dedicated, trust-only osra_test_* database on loopback");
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

function runPnpmPrisma(args: string[], env: NodeJS.ProcessEnv) {
  const throughCmd = process.platform === "win32";
  return execFileAsync(
    throughCmd ? (process.env.ComSpec ?? "cmd.exe") : pnpm,
    throughCmd ? ["/d", "/s", "/c", pnpm, "exec", "prisma", ...args] : ["exec", "prisma", ...args],
    { cwd: apiRoot, env, maxBuffer: 8 * 1024 * 1024 },
  );
}

describeDatabase("Prisma model matches applied migrations (osra-security#180)", () => {
  beforeAll(async () => {
    db = new PrismaClient({ datasources: { db: { url: schemaUrl } } });
    await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await db.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    await runPnpmPrisma(["migrate", "deploy"], { ...process.env, DATABASE_URL: schemaUrl });
  }, 180_000);

  afterAll(async () => {
    if (db) {
      await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => {});
      await db.$disconnect();
    }
  });

  it("migrate diff --from-url ... --to-schema-datamodel reports zero differences on all tables", async () => {
    try {
      const { stdout, stderr } = await runPnpmPrisma(
        [
          "migrate",
          "diff",
          "--from-url",
          schemaUrl,
          "--to-schema-datamodel",
          "prisma/schema.prisma",
          "--exit-code",
        ],
        { ...process.env },
      );
      expect(`${stdout}${stderr}`.trim()).not.toMatch(/(AlterTable|DropForeignKey|AddForeignKey|SetDefault|DropDefault|CREATE|ALTER)/);
    } catch (error) {
      const e = error as { code?: number | string; stdout?: string; stderr?: string; message?: string };
      throw new Error(
        `prisma migrate diff reported drift (exit ${String(e.code)}):\n${e.stdout ?? ""}${e.stderr ?? ""}${e.message ?? ""}`,
      );
    }
  }, 120_000);

  it("database keeps the applied gen_random_uuid() defaults on the nine ID columns", async () => {
    const rows = await db.$queryRawUnsafe<Array<{ table_name: string; column_default: string | null }>>(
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
});
