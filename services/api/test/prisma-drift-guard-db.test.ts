import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { describe, expect, it } from "vitest";

/**
 * osra-security#180: opt-in, no-allow-list guard for schema drift between the applied migrations
 * and prisma/schema.prisma.
 *
 * Runs only when a dedicated, disposable shadow database URL is supplied in
 * OSRA_SHADOW_DATABASE_URL (loopback, trust-only, dedicated osra_shadow_* database). It is never
 * pointed at the shared test-data database: an alias with OSRA_TEST_DATABASE_URL is rejected before
 * Prisma is invoked. The shadow URL is passed only as --shadow-database-url, never as the data URL.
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
const shadowUrl = process.env.OSRA_SHADOW_DATABASE_URL;
const testDatabaseUrl = process.env.OSRA_TEST_DATABASE_URL;

function parseLoopbackTrustUrl(raw: string | undefined, label: string) {
  if (!raw) return undefined;
  const url = new URL(raw);
  if (
    !["127.0.0.1", "localhost", "::1"].includes(url.hostname) ||
    url.password
  ) {
    throw new Error(`${label} must be a loopback, trust-only URL without a password`);
  }
  return url;
}

const shadowTarget = parseLoopbackTrustUrl(shadowUrl, "OSRA_SHADOW_DATABASE_URL");
const testTarget = parseLoopbackTrustUrl(testDatabaseUrl, "OSRA_TEST_DATABASE_URL");
if (shadowTarget && !/^\/osra_shadow_[a-z0-9_]+$/.test(shadowTarget.pathname)) {
  throw new Error("OSRA_SHADOW_DATABASE_URL must name a dedicated disposable osra_shadow_* database");
}
if (shadowTarget && testTarget) {
  const sameHostPort = shadowTarget.hostname === testTarget.hostname && shadowTarget.port === testTarget.port;
  const sameDatabase = shadowTarget.pathname === testTarget.pathname;
  if (sameHostPort && sameDatabase) {
    throw new Error("OSRA_SHADOW_DATABASE_URL must not alias the shared test-data database (OSRA_TEST_DATABASE_URL)");
  }
}

const describeShadow = shadowUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";

function runPnpmPrisma(args: string[]) {
  const throughCmd = process.platform === "win32";
  return execFileAsync(
    throughCmd ? (process.env.ComSpec ?? "cmd.exe") : pnpm,
    throughCmd ? ["/d", "/s", "/c", pnpm, "exec", "prisma", ...args] : ["exec", "prisma", ...args],
    { cwd: apiRoot, env: { ...process.env }, maxBuffer: 8 * 1024 * 1024 },
  );
}

describeShadow("Prisma model matches applied migrations via shadow diff (osra-security#180)", () => {
  it("migrate diff --from-migrations --to-schema-datamodel reports zero differences on all tables", async () => {
    try {
      const { stdout, stderr } = await runPnpmPrisma([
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
      expect(`${stdout}${stderr}`.trim()).not.toMatch(/(AlterTable|DropForeignKey|AddForeignKey|SetDefault|DropDefault|CREATE|ALTER)/);
    } catch (error) {
      const e = error as { code?: number | string; stdout?: string; stderr?: string; message?: string };
      throw new Error(
        `prisma migrate diff reported drift (exit ${String(e.code)}):\n${e.stdout ?? ""}${e.stderr ?? ""}${e.message ?? ""}`,
      );
    }
  }, 180_000);
});
