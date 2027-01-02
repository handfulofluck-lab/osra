import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp } from "./helpers.js";

/**
 * ADR-0090 (#1981) on real PostgreSQL: migration 0100's defaults, reports that arrive at once, and the app revision
 * through real saves. Mocks cannot show any of them. Runs in its own schema of the loopback, trust-only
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
const { rulesRoutes } = await import("../src/routes/rules.js");
const { loadPreviewPermission, previewDisclosureId, previewToken, recordPreviewReport } = await import("../src/lib/incomingPreviews.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

describeDatabase("incoming previews on real PostgreSQL (#1981)", () => {
  beforeAll(async () => {
    vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "true");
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
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  const pair = (childId: string) => prisma.device.create({
    data: { childId, platform: "android", model: "Synthetic", osVersion: "15", clientFlavour: "play", pairedAt: new Date() },
  });
  const makeChild = async () => {
    const family = await prisma.family.create({ data: { name: "Preview test", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" } });
    const owner = await prisma.parent.create({
      data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic", birthYear: 2015 } });
    await prisma.consentRecord.create({ data: { childId: child.id, parentId: owner.id, method: "sms_plus", jurisdiction: "OTHER" } });
    return { family, owner, child };
  };
  const notice = async (childId: string, deviceId: string) => previewDisclosureId(await loadPreviewPermission(childId), deviceId);

  it("starts with nothing said, and a new pairing starts again", async () => {
    const { child } = await makeChild();
    const first = await pair(child.id);
    // Raw, so the database's own defaults are what is read back, not Prisma's.
    const [row] = await prisma.$queryRaw<Array<Record<string, unknown>>>`
      SELECT "previewDisclosureId", "previewAccess", "previewRevision", "previewReportedAt" FROM "Device" WHERE "id" = ${first.id}`;
    expect(row).toEqual({ previewDisclosureId: null, previewAccess: null, previewRevision: 0, previewReportedAt: null });
    const agreed = await recordPreviewReport(child.id, first.id, { passedDisclosureId: await notice(child.id, first.id), notificationAccess: true });
    expect(previewToken(agreed, first.id, "whatsapp")).toEqual(expect.any(String));
    // Mutant: keeping the tap on the child instead of the phone starts a new pairing without its own tap.
    const second = await pair(child.id);
    const again = await recordPreviewReport(child.id, second.id, { passedDisclosureId: await notice(child.id, first.id), notificationAccess: true });
    expect(previewToken(again, second.id, "whatsapp")).toBeNull();
    expect(previewToken(again, first.id, "whatsapp")).toEqual(expect.any(String));
  });

  it("gives every change its own number when several reports arrive at once", async () => {
    // Mutant: an update without the revision it read lets two changes share a number, so an old permission can come back.
    const { child } = await makeChild();
    const phone = await pair(child.id);
    const id = await notice(child.id, phone.id);
    const results = await Promise.allSettled([true, false, true].map((notificationAccess) =>
      recordPreviewReport(child.id, phone.id, { passedDisclosureId: id, notificationAccess })));
    expect(results.some((r) => r.status === "fulfilled")).toBe(true);
    const stored = await prisma.device.findUniqueOrThrow({ where: { id: phone.id } });
    expect(stored.previewRevision).toBeGreaterThan(0);
    const before = stored.previewRevision;
    await recordPreviewReport(child.id, phone.id, { passedDisclosureId: id, notificationAccess: !stored.previewAccess });
    expect((await prisma.device.findUniqueOrThrow({ where: { id: phone.id } })).previewRevision).toBe(before + 1);
  });

  it("gives a new permission when protection starts again, and keeps it in a family where it never stopped", async () => {
    // Mutant: a token without the settings period. The stored start and the consent's own time come from real rows.
    const { child } = await makeChild();
    const phone = await pair(child.id);
    const id = await notice(child.id, phone.id);
    await recordPreviewReport(child.id, phone.id, { passedDisclosureId: id, notificationAccess: true });
    const token = async () => previewToken(await loadPreviewPermission(child.id), phone.id, "whatsapp");
    const first = await token();
    expect(first).toEqual(expect.any(String));
    expect(await token()).toBe(first);
    await prisma.child.update({ where: { id: child.id }, data: { protectionRestartedAt: new Date(Date.now() + 1_000) } });
    const second = await token();
    expect(second).toEqual(expect.any(String));
    expect(second).not.toBe(first);
    expect(await token()).toBe(second);
    expect(await notice(child.id, phone.id)).toBe(id);
  });

  it("gives a new permission after an off and on through real saves", async () => {
    // Mutant: reading the revision without selecting it always reads zero, which a mock cannot show.
    const { family, owner, child } = await makeChild();
    const phone = await pair(child.id);
    await recordPreviewReport(child.id, phone.id, { passedDisclosureId: await notice(child.id, phone.id), notificationAccess: true });
    const app = await buildApp(rulesRoutes, "/v1/rules");
    try {
      const save = async (on: boolean) => {
        const res = await app.inject({
          method: "PATCH", url: `/v1/rules/${child.id}`, headers: authHeader(app, family.id, owner.id),
          payload: { socialMonitoring: { whatsapp: on } },
        });
        expect(res.statusCode).toBe(200);
        expect(res.body).not.toContain("incomingPreviewRevisions");
        return previewToken(await loadPreviewPermission(child.id), phone.id, "whatsapp");
      };
      const first = await save(true);
      expect(first).toEqual(expect.any(String));
      expect(await save(false)).toBeNull();
      const again = await save(true);
      expect(again).toEqual(expect.any(String));
      expect(again).not.toBe(first);
      expect((await prisma.ruleSet.findUniqueOrThrow({ where: { childId: child.id } })).incomingPreviewRevisions).toEqual({ whatsapp: 2 });
      const [event] = await prisma.$queryRaw<Array<{ origin: string | null }>>`
        INSERT INTO "SocialEvent" ("id", "childId", "app") VALUES (${crypto.randomUUID()}, ${child.id}, 'whatsapp') RETURNING "origin"`;
      expect(event?.origin).toBeNull();
    } finally {
      await app.close();
    }
  });
});
