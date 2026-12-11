import { execFile } from "node:child_process";
import { cp, mkdir, mkdtemp, readdir, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { PrismaClient } from "@prisma/client";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp } from "./helpers.js";

// The route's Redis publish and device wake are not what this test is about; the database is real.
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #1577 follow-up (Karim's live test, 11 Dec): real-Postgres regression for
 * `0064_time_request_resolution_60`. Runs in an isolated schema on the loopback, trust-only `osra_test_*`
 * database CI provides (`OSRA_TEST_DATABASE_URL`), like the #1349 migration test.
 *
 * It first deploys the migrations up to 0063 and shows the bug as the database saw it (a 60-minute grant
 * is refused by the CHECK), then deploys 0064 over rows that already exist and shows the fix. The last
 * row drives the real route (`POST /v1/alerts/:id/time-decision`) with the real Prisma client against
 * that database, so the grant goes through the same transaction and the same constraint as in staging.
 *
 * Mutants: remove 0064, or leave its list at (15, 30) → the 60-minute insert after the migration fails;
 * drop the CHECK without re-adding it → the 45-minute and the decline-with-minutes inserts succeed.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "time_request_60";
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
  throw new Error("The time-request migration test requires a dedicated, trust-only osra_test_* database on loopback");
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

/** Inserts one resolution row; resolves to "ok" or to the name of the constraint that refused it. */
async function insertResolution(alertId: string, action: string, minutes: number | null): Promise<string> {
  try {
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."TimeRequestResolution" ("alertId", "action", "minutes", "actorName") VALUES ($1, $2, $3, 'Parent')`,
      alertId,
      action,
      minutes,
    );
    return "ok";
  } catch (error) {
    const text = String((error as { message?: unknown }).message ?? error);
    return text.includes("TimeRequestResolution_decision") ? "TimeRequestResolution_decision" : `other: ${text}`;
  }
}

describeDatabase("0064_time_request_resolution_60: a 1-hour grant can be stored", () => {
  beforeAll(async () => {
    db = new PrismaClient({ datasources: { db: { url: schemaUrl } } });
    await db.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await db.$executeRawUnsafe(`CREATE SCHEMA "${SCHEMA}"`);
    legacyRoot = await mkdtemp(path.join(tmpdir(), "osra-time-0063-"));
    await cp(path.join(apiRoot, "prisma", "schema.prisma"), path.join(legacyRoot, "schema.prisma"));
    await mkdir(path.join(legacyRoot, "migrations"));
    const migrations = path.join(apiRoot, "prisma", "migrations");
    for (const entry of await readdir(migrations, { withFileTypes: true })) {
      if (entry.name === "migration_lock.toml") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name));
      } else if (entry.isDirectory() && entry.name < "0064") {
        await cp(path.join(migrations, entry.name), path.join(legacyRoot, "migrations", entry.name), { recursive: true });
      }
    }
    await migrateDeploy(path.join(legacyRoot, "schema.prisma"));
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Family" ("id", "name", "region") VALUES ('fam-t60', 'Migration Test', 'EU')`,
    );
    await db.$executeRawUnsafe(
      `INSERT INTO "${SCHEMA}"."Child" ("id", "familyId", "displayName", "birthYear") VALUES ('child-t60', 'fam-t60', 'Alex', 2015)`,
    );
    for (const id of ["a-15", "a-30", "a-60-before", "a-60", "a-45", "a-decline", "a-decline-minutes", "a-grant-null"]) {
      await db.$executeRawUnsafe(
        `INSERT INTO "${SCHEMA}"."Alert" ("id", "childId", "familyId", "severity", "category", "title", "body") VALUES ($1, 'child-t60', 'fam-t60', 'info', 'app_blocked', 'T', 'B')`,
        id,
      );
    }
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

  it("before 0064 the database refuses a 60-minute grant (the bug) and accepts 15 and 30", async () => {
    expect(await insertResolution("a-15", "grant", 15)).toBe("ok");
    expect(await insertResolution("a-30", "grant", 30)).toBe("ok");
    expect(await insertResolution("a-60-before", "grant", 60)).toBe("TimeRequestResolution_decision");
  });

  it("0064 deploys over existing rows; then 60 is stored, and 45, a grant with no minutes and a decline with minutes are still refused", async () => {
    await migrateDeploy();

    expect(await insertResolution("a-60", "grant", 60)).toBe("ok");
    expect(await insertResolution("a-45", "grant", 45)).toBe("TimeRequestResolution_decision");
    expect(await insertResolution("a-grant-null", "grant", null)).toBe("TimeRequestResolution_decision");
    expect(await insertResolution("a-decline-minutes", "decline", 60)).toBe("TimeRequestResolution_decision");
    expect(await insertResolution("a-decline", "decline", null)).toBe("ok");

    const rows = await db.timeRequestResolution.findMany({ orderBy: { alertId: "asc" } });
    expect(rows.map((r) => [r.alertId, r.action, r.minutes])).toEqual([
      ["a-15", "grant", 15],
      ["a-30", "grant", 30],
      ["a-60", "grant", 60],
      ["a-decline", "decline", null],
    ]);
  }, 120_000);

  it("the route approves a 1-hour request: 200, the resolution, the bonus and the bonus_time command are stored", async () => {
    await db.parent.create({
      data: { id: "parent-t60", familyId: "fam-t60", email: "parent-t60@example.test", passwordHash: "x", displayName: "Sarah", role: "owner" },
    });
    await db.consentRecord.create({
      data: { childId: "child-t60", parentId: "parent-t60", method: "checkbox_attestation", jurisdiction: "EU" },
    });
    await db.device.create({
      data: { id: "dev-t60", childId: "child-t60", platform: "android", model: "Test", osVersion: "14", pairedAt: new Date() },
    });
    for (const [id, minutes] of [["req-60", "60"], ["req-45", "60"]] as const) {
      await db.alert.create({
        data: {
          id,
          childId: "child-t60",
          familyId: "fam-t60",
          severity: "info",
          category: "app_blocked",
          title: "T",
          body: "B",
          metadata: { requestType: "time", reason: "daily_limit", minutes },
        },
      });
    }

    // The route's own Prisma client, pointed at this schema: nothing between the route and Postgres is mocked.
    process.env.DATABASE_URL = schemaUrl;
    const { alertsRoutes } = await import("../src/routes/alerts.js");
    routePrisma = (await import("../src/db.js")).prisma;
    app = await buildApp(alertsRoutes, "/v1/alerts");
    const headers = authHeader(app, "fam-t60", "parent-t60");

    const refused = await app.inject({
      method: "POST",
      url: "/v1/alerts/req-45/time-decision",
      headers,
      payload: { action: "grant", minutes: 45 },
    });
    expect(refused.statusCode).toBe(400);
    expect(await db.timeRequestResolution.findUnique({ where: { alertId: "req-45" } })).toBeNull();

    const granted = await app.inject({
      method: "POST",
      url: "/v1/alerts/req-60/time-decision",
      headers,
      payload: { action: "grant", minutes: 60 },
    });
    expect(granted.statusCode, granted.body).toBe(200);
    expect(granted.json().resolution).toMatchObject({ alertId: "req-60", action: "grant", minutes: 60, actorName: "Sarah" });

    const stored = await db.timeRequestResolution.findUnique({ where: { alertId: "req-60" } });
    expect(stored).toMatchObject({ action: "grant", minutes: 60, actorName: "Sarah" });
    expect((await db.alert.findUnique({ where: { id: "req-60" } }))?.acknowledged).toBe(true);
    expect((await db.ruleSet.findUnique({ where: { childId: "child-t60" } }))?.bonusMinutesToday).toBe(60);
    const commands = await db.deviceCommand.findMany({ where: { deviceId: "dev-t60" } });
    expect(commands.map((c) => [c.type, c.payload])).toEqual([["bonus_time", { minutes: 60 }]]);

    // A second tap does not grant twice.
    const again = await app.inject({
      method: "POST",
      url: "/v1/alerts/req-60/time-decision",
      headers,
      payload: { action: "grant", minutes: 60 },
    });
    expect(again.statusCode).toBe(409);
    expect((await db.ruleSet.findUnique({ where: { childId: "child-t60" } }))?.bonusMinutesToday).toBe(60);
  }, 120_000);
});
