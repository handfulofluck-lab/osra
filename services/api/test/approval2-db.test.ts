import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { buildApp } from "./helpers.js";

/**
 * The AI model learning choice (#1373, migration 0091) through the real routes on a real Postgres: what is asked, what
 * is stored, and what is current. Same database rules as protection-end-db.test.ts. Synthetic rows only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "approval2_ledger";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The consent tests require a dedicated, trust-only osra_test_* database on loopback");
}
const schemaUrl = target ? (() => { const u = new URL(target.toString()); u.searchParams.set("schema", SCHEMA); return u.toString(); })() : "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const raw = process.env.OSRA_TEST_DATABASE_URL;
  let url = "postgresql://postgres@127.0.0.1:5432/osra_test_unused";
  if (raw) {
    const u = new URL(raw);
    u.searchParams.set("schema", "approval2_ledger");
    url = u.toString();
  }
  return { prisma: new PrismaClient({ datasources: { db: { url } } }) };
});
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const { prisma } = await import("../src/db.js");
const { approval2Routes } = await import("../src/routes/approval2.js");
const { meRoutes } = await import("../src/routes/me.js");
const { APPROVAL2_NOTICE_VERSION } = await import("../src/lib/approval2Copy.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const apiRoot = fileURLToPath(new URL("..", import.meta.url));
const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
const URL_NEW = "/v1/me/consents/approval2";

let parents = 0;
async function signedIn(region = "AE") {
  const family = await prisma.family.create({ data: { name: "Consent Test", region } });
  const parent = await prisma.parent.create({
    data: { familyId: family.id, email: `approval2-${++parents}@example.test`, passwordHash: "x", displayName: "Test Parent" },
  });
  const accept = (purpose: string, action = "granted") => prisma.parentConsentEvent.create({
    data: { parentId: parent.id, purpose, action, textVersion: "signup-v1", locale: "en", textHash: "0".repeat(64), surface: "test" },
  });
  const app = await buildApp(async (instance) => {
    await instance.register(meRoutes);
    await instance.register(approval2Routes);
  }, "/v1/me");
  const headers = { authorization: `Bearer ${app.jwt.sign({ sub: parent.id, familyId: family.id, role: "parent" })}` };
  const get = async () => (await app.inject({ method: "GET", url: URL_NEW, headers })).json();
  const post = (action: string, checkboxChecked = action === "consent") =>
    app.inject({ method: "POST", url: URL_NEW, headers, payload: { action, checkboxChecked, noticeVersion: APPROVAL2_NOTICE_VERSION } });
  const turnOffOld = (textVersion: string) =>
    app.inject({ method: "PUT", url: "/v1/me/consents/ai_improvement", headers, payload: { granted: false, textVersion, locale: "en" } });
  const rows = () => prisma.approval2ConsentEvent.findMany({ where: { parentId: parent.id }, orderBy: { createdAt: "asc" } });
  return { parent, accept, get, post, turnOffOld, rows };
}

describeDatabase("the AI model learning choice, on real Postgres", () => {
  beforeAll(async () => {
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true");
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const throughCmd = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      throughCmd ? process.env.ComSpec ?? "cmd.exe" : pnpm,
      throughCmd ? ["/d", "/s", "/c", pnpm, ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: schemaUrl }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  afterEach(() => vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true"));

  afterAll(async () => {
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  // Mutants: update the row instead of adding one; read the oldest row as the current one.
  it("yes, then off: two rows under one consent id, and the newest is current", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    expect((await p.get()).current).toBeNull();
    expect((await p.post("consent")).statusCode).toBe(201);
    expect((await p.get()).current.effectiveState).toBe("consented");
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false"); // the offer has ended; the way out has not
    expect((await p.post("withdraw")).statusCode).toBe(201);
    expect((await p.get()).current.effectiveState).toBe("withdrawn");
    const rows = await p.rows();
    expect(rows.map((r) => [r.state, r.buttonWording])).toEqual([
      ["consented", "I consent to optional AI model learning"],
      ["withdrawn", "Turn off AI model learning"],
    ]);
    expect(new Set(rows.map((r) => r.consentId)).size).toBe(1);
    expect(rows.map((r) => r.intakeStoppedAt !== null)).toEqual([false, true]);
  });

  // Mutants: skip the tick, the first consent, or the US rule.
  it("stores no yes without the tick, before the first consent, or for a US family", async () => {
    const p = await signedIn();
    expect((await p.post("consent")).json().error).toBe("approval1_required");
    await p.accept("terms_privacy");
    expect((await p.post("consent", false)).json().error).toBe("approval2_checkbox_required");
    const us = await signedIn("US");
    await us.accept("terms_privacy");
    expect((await us.post("consent")).json().error).toBe("approval2_not_offered");
    expect([await p.rows(), await us.rows()]).toEqual([[], []]);
  });

  // Mutants: copy the old yes into the new ledger; keep naming it after it was turned off.
  it("an old yes stays in its own table and can be turned off once", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    await p.accept("ai_improvement");
    const before = await p.get();
    expect(before.current).toBeNull();
    expect((await p.turnOffOld(before.earlierYes.textVersion)).statusCode).toBe(201);
    expect((await p.get()).earlierYes).toBeNull();
    expect((await p.turnOffOld(before.earlierYes.textVersion)).statusCode).toBe(200);
    expect(await p.rows()).toEqual([]);
    expect(await prisma.parentConsentEvent.count({ where: { parentId: p.parent.id, purpose: "ai_improvement" } })).toBe(2);
  });

  // The app sends two requests when both are on. Mutant: store a second withdrawal for the old choice.
  it("both on, and the connection drops between the two: a retry finishes it with one withdrawal each", async () => {
    const p = await signedIn();
    await p.accept("terms_privacy");
    expect((await p.post("consent")).statusCode).toBe(201);
    await p.accept("ai_improvement");
    const version = (await p.get()).earlierYes.textVersion;
    expect((await p.turnOffOld(version)).statusCode).toBe(201);
    const half = await p.get();
    expect([half.earlierYes, half.current.effectiveState]).toEqual([null, "consented"]);
    expect((await p.turnOffOld(version)).statusCode).toBe(200); // a phone that never got the first answer
    expect((await p.post("withdraw")).statusCode).toBe(201);
    const after = await p.get();
    expect([after.earlierYes, after.current.effectiveState]).toEqual([null, "withdrawn"]);
    expect(await prisma.parentConsentEvent.count({
      where: { parentId: p.parent.id, purpose: "ai_improvement", action: "withdrawn" },
    })).toBe(1);
    expect((await p.rows()).map((r) => r.state)).toEqual(["consented", "withdrawn"]);
  });

  // Mutant: drop the check in migration 0091.
  it("the database itself refuses an unknown state", async () => {
    const p = await signedIn();
    await p.post("decline");
    await expect(prisma.approval2ConsentEvent.updateMany({ where: { parentId: p.parent.id }, data: { state: "yes" } })).rejects.toThrow();
    expect((await p.rows()).map((r) => r.state)).toEqual(["declined"]);
  });
});
