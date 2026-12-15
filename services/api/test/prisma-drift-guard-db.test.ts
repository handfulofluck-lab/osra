import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { describe, expect, it } from "vitest";
import {
  assertDistinctDatabases,
  assertShadowRequirement,
  formatPrismaFailure,
  requireDataUrl,
  requireShadowUrl,
  resolvePrismaCli,
} from "./prisma-test-urls.js";

/**
 * osra-security#180: opt-in, no-allow-list guard for schema drift between the applied migrations
 * and prisma/schema.prisma.
 *
 * Runs only when a dedicated, disposable shadow database URL is supplied in
 * OSRA_SHADOW_DATABASE_URL (PostgreSQL, loopback, trust-only, no connection options, dedicated
 * osra_shadow_* database). It is never pointed at the shared test-data database: any alias of
 * OSRA_TEST_DATABASE_URL — including localhost vs 127.0.0.1 and an implicit vs explicit 5432 port —
 * is rejected before Prisma is invoked. The shadow URL is passed only as --shadow-database-url, to
 * the resolved Prisma CLI launched with process.execPath and an argument array (no shell).
 *
 * Command (Prisma 5.22):
 *   prisma migrate diff --from-migrations prisma/migrations \
 *     --to-schema-datamodel prisma/schema.prisma \
 *     --shadow-database-url <OSRA_SHADOW_DATABASE_URL> --exit-code
 * On main 36663917f the same comparison reports the 19 items of osra-security#180; on the corrected
 * model it must exit 0 with no differences on any table.
 *
 * Mutants: reverting any one of the nine `@default(dbgenerated("gen_random_uuid()"))` lines or any
 * one of the ten `onDelete` actions makes `--exit-code` return 2 and fails this test.
 */
const execFileAsync = promisify(execFile);

const shadowTarget = requireShadowUrl(process.env.OSRA_SHADOW_DATABASE_URL);
assertShadowRequirement(shadowTarget, process.env.OSRA_REQUIRE_DATABASE_TESTS === "1");
const testTarget = shadowTarget ? requireDataUrl(process.env.OSRA_TEST_DATABASE_URL) : undefined;
assertDistinctDatabases(
  shadowTarget,
  testTarget,
  "OSRA_SHADOW_DATABASE_URL must not alias the shared test-data database (OSRA_TEST_DATABASE_URL)",
);

const shadowUrl = process.env.OSRA_SHADOW_DATABASE_URL;
const describeShadow = shadowTarget ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));

function runPrisma(args: string[]) {
  const { DATABASE_URL: _drop, ...childEnv } = process.env;
  return execFileAsync(process.execPath, [resolvePrismaCli(), ...args], {
    cwd: apiRoot,
    env: childEnv,
    maxBuffer: 8 * 1024 * 1024,
  });
}

describeShadow("Prisma model matches applied migrations via shadow diff (osra-security#180)", () => {
  it("migrate diff --from-migrations --to-schema-datamodel reports zero differences on all tables", async () => {
    let output: string;
    try {
      const { stdout, stderr } = await runPrisma([
        "migrate",
        "diff",
        "--from-migrations",
        "prisma/migrations",
        "--to-schema-datamodel",
        "prisma/schema.prisma",
        "--shadow-database-url",
        shadowUrl!,
        "--exit-code",
      ]);
      output = `${stdout}${stderr}`.trim();
    } catch (error) {
      const code = Number((error as { code?: number | string }).code);
      throw formatPrismaFailure(code === 2 ? "diff-drift" : "diff-failed", error);
    }
    expect(output).not.toMatch(/(AlterTable|DropForeignKey|AddForeignKey|SetDefault|DropDefault|CREATE|ALTER)/);
  }, 180_000);
});
