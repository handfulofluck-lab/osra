import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { PrismaClient } from "@prisma/client";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

/**
 * #1349: real-Postgres migration regression for `0054_alert_last_activity_at`.
 * Runs in an isolated schema on the loopback, trust-only `osra_test_*` database CI provides
 * (`OSRA_TEST_DATABASE_URL`) so it never collides with other database tests.
 *
 * Mutant: replacing `pg_temp.osra_try_parse_utc_ts` with an unguarded `::timestamptz` cast
 * aborts `prisma migrate deploy` on the impossible-calendar-date fixtures (`2026-13-45` / `2026-02-30`).
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "alert_activity_1349";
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
  throw new Error("The alert migration test requires a dedicated, trust-only osra_test_* database on loopback");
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

async function migrateDeploy(schema?: string) {
  const throughCmd = process.platform === "win32";
  const args = ["exec", "prisma", "migrate", "deploy", ...(schema ? ["--schema", schema] : [])];
  return execFileAsync(
    throughCmd ? (process.env.ComSpec ?? "cmd.exe") : pnpm,
    throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
    { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
  );
}

describeDatabase("0054_alert_last_activity_at migration backfill (#1349)", () => {
  beforeAll(async () => {
    db = new PrismaClient({ datasources: { db: { url: schemaUrl } } });
    await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await db.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    legacyRoot = await mkdtemp(path.join(tmpdir(), "osra-alert-0053-"));
    await cp(path.join(apiRoot, "prisma", "schema.prisma"), path.join(legacyRoot, "schema.prisma"));
    await mkdir(path.join(legacyRoot, "migrations"));
    const migrations = path.join(apiRoot, "prisma", "migrations");
    for (const entry of await readdir(migrations, { withFileTypes: true })) {
      if (entry.isDirectory() && entry.name < "0054") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name), { recursive: true });
      }
    }
    await migrateDeploy(path.join(legacyRoot, "schema.prisma"));
  }, 120_000);

  afterAll(async () => {
    if (db) {
      await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => {});
      await db.$disconnect();
    }
    if (legacyRoot) await rm(legacyRoot, { recursive: true, force: true });
  });

  it("backfills valid timestamps and falls back cleanly on impossible calendar dates without aborting", async () => {
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Family" ("id", "name", "region") VALUES ('fam-1349', 'Migration Test', 'EU')`,
    );
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Child" ("id", "familyId", "displayName", "birthYear") VALUES ('child-1349', 'fam-1349', 'Alex', 2015)`,
    );

    await db.$executeRawUnsafe(`
      INSERT INTO "${SCHEMA}"."Alert" ("id", "childId", "familyId", "severity", "category", "title", "body", "metadata", "createdAt")
      VALUES
        ('a-valid-latest', 'child-1349', 'fam-1349', 'warning', 'social_concern', 'T1', 'B1',
          '{"latestAt":"2026-12-02T12:00:00Z"}'::jsonb, '2026-12-01T08:00:00Z'::timestamp),
        ('a-bad-latest-good-last', 'child-1349', 'fam-1349', 'warning', 'social_concern', 'T2', 'B2',
          '{"latestAt":"2026-13-45T10:00:00Z","lastAt":"2026-12-02T11:30:00Z"}'::jsonb, '2026-12-01T08:00:00Z'::timestamp),
        ('a-both-malformed', 'child-1349', 'fam-1349', 'info', 'app_blocked', 'T3', 'B3',
          '{"latestAt":"2026-02-30T10:00:00Z","lastAt":"2026-01-01T25:99:99Z"}'::jsonb, '2026-12-01T09:15:00Z'::timestamp),
        ('a-bad-tz-offset', 'child-1349', 'fam-1349', 'info', 'tamper', 'T4', 'B4',
          '{"latestAt":"2026-11-20T10:00:00+99:00"}'::jsonb, '2026-12-01T08:30:00Z'::timestamp),
        ('a-bad-tz-name', 'child-1349', 'fam-1349', 'info', 'tamper', 'T5', 'B5',
          '{"latestAt":"2026-11-20T10:00:00 Mars/Phobos"}'::jsonb, '2026-12-01T08:15:00Z'::timestamp),
        ('a-past-bc', 'child-1349', 'fam-1349', 'info', 'tamper', 'T6', 'B6',
          '{"latestAt":"2026-11-20T10:00:00 BC"}'::jsonb, '2026-12-01T07:30:00Z'::timestamp),
        ('a-future-spoofed', 'child-1349', 'fam-1349', 'info', 'tamper', 'T7', 'B7',
          '{"latestAt":"2099-01-01T00:00:00Z"}'::jsonb, '2026-12-01T07:00:00Z'::timestamp),
        ('a-empty-meta', 'child-1349', 'fam-1349', 'info', 'tamper', 'T8', 'B8',
          '{}'::jsonb, '2026-12-01T10:00:00Z'::timestamp)
    `);

    await migrateDeploy();

    const rows = await db.alert.findMany({
      where: { familyId: "fam-1349" },
      orderBy: [{ lastActivityAt: "desc" }, { id: "desc" }],
    });

    expect(rows.map((r) => r.id)).toEqual([
      "a-valid-latest",
      "a-bad-latest-good-last",
      "a-empty-meta",
      "a-both-malformed",
      "a-bad-tz-offset",
      "a-bad-tz-name",
      "a-past-bc",
      "a-future-spoofed",
    ]);
    const byId = new Map(rows.map((r) => [r.id, r.lastActivityAt.toISOString()]));
    expect(byId.get("a-valid-latest")).toBe("2026-12-02T12:00:00.000Z");
    expect(byId.get("a-bad-latest-good-last")).toBe("2026-12-02T11:30:00.000Z");
    expect(byId.get("a-empty-meta")).toBe("2026-12-01T10:00:00.000Z");
    expect(byId.get("a-both-malformed")).toBe("2026-12-01T09:15:00.000Z");
    expect(byId.get("a-bad-tz-offset")).toBe("2026-12-01T08:30:00.000Z");
    expect(byId.get("a-bad-tz-name")).toBe("2026-12-01T08:15:00.000Z");
    expect(byId.get("a-past-bc")).toBe("2026-12-01T07:30:00.000Z");
    expect(byId.get("a-future-spoofed")).toBe("2026-12-01T07:00:00.000Z");
  }, 120_000);
});
