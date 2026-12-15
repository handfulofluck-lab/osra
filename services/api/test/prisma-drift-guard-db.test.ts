import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { describe, expect, it } from "vitest";

/**
 * osra-security#180: opt-in, no-allow-list guard for schema drift between the applied migrations
 * and prisma/schema.prisma.
 *
 * Runs only when a dedicated, disposable shadow database URL is supplied in
 * OSRA_SHADOW_DATABASE_URL (PostgreSQL, loopback, trust-only, no connection options, dedicated
 * osra_shadow_* database). It is never pointed at the shared test-data database: any alias of
 * OSRA_TEST_DATABASE_URL — including localhost vs 127.0.0.1 and an implicit vs explicit 5432 port —
 * is rejected before Prisma is invoked. The shadow URL is passed only as --shadow-database-url.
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

const LOOPBACK_NAMES = new Set(["localhost", "127.0.0.1", "::1", "[::1]"]);

function parseTrustUrl(raw: string | undefined, label: string) {
  if (!raw) return undefined;
  const url = new URL(raw);
  if (url.protocol !== "postgres:" && url.protocol !== "postgresql:") {
    throw new Error(`${label} must use the postgres:// or postgresql:// scheme`);
  }
  if (!LOOPBACK_NAMES.has(url.hostname.toLowerCase())) {
    throw new Error(`${label} must point at loopback`);
  }
  if (url.password) throw new Error(`${label} must be trust-only without a password`);
  if (url.search || raw.includes("?")) {
    throw new Error(`${label} must not carry connection options`);
  }
  return url;
}

function dbKey(url: URL): string {
  const host = LOOPBACK_NAMES.has(url.hostname.toLowerCase()) ? "loopback" : url.hostname.toLowerCase();
  const port = url.port || "5432";
  return `${host}:${port}/${url.pathname.replace(/^\//, "").toLowerCase()}`;
}

function redactUrls(text: string): string {
  return text.replace(/postgres(?:ql)?:\/\/[^\s"'`]+/gi, "[redacted-url]");
}

const shadowTarget = parseTrustUrl(process.env.OSRA_SHADOW_DATABASE_URL, "OSRA_SHADOW_DATABASE_URL");
const testTarget = parseTrustUrl(process.env.OSRA_TEST_DATABASE_URL, "OSRA_TEST_DATABASE_URL");
if (shadowTarget && !/^\/osra_shadow_[a-z0-9_]+$/.test(shadowTarget.pathname)) {
  throw new Error("OSRA_SHADOW_DATABASE_URL must name a dedicated disposable osra_shadow_* database");
}
if (shadowTarget && testTarget && dbKey(shadowTarget) === dbKey(testTarget)) {
  throw new Error("OSRA_SHADOW_DATABASE_URL must not alias the shared test-data database (OSRA_TEST_DATABASE_URL)");
}

const shadowUrl = shadowTarget ? process.env.OSRA_SHADOW_DATABASE_URL : undefined;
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
      expect(`${stdout}${stderr}`.trim()).not.toMatch(
        /(AlterTable|DropForeignKey|AddForeignKey|SetDefault|DropDefault|CREATE|ALTER)/,
      );
    } catch (error) {
      const e = error as { code?: number | string; stdout?: string; stderr?: string; message?: string };
      throw new Error(
        `prisma migrate diff reported drift (exit ${String(e.code)}):\n${redactUrls(
          `${e.stdout ?? ""}${e.stderr ?? ""}${e.message ?? ""}`,
        )}`,
      );
    }
  }, 180_000);
});
