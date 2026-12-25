import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * Site names leave alerts after 90 days, on a real Postgres: a blocked site's alert stays without the name, a
 * visited site's rows go. The alerts are written by the real writers, so a new place for a name fails here.
 * Runs on the loopback, trust-only osra_test_* database CI provides, in its own schema. Synthetic data only.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "alert_site_names";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The alert site name tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "alert_site_names");
  return { prisma: new PrismaClient({ datasources: { db: { url: url.toString() } } }) };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/push/notify.js", async (original) => ({
  ...(await original<typeof import("../src/lib/push/notify.js")>()), notifyParentsOfAlert: vi.fn(async () => undefined),
}));

const { prisma } = await import("../src/db.js");
const { recordBlockedAttempt } = await import("../src/lib/blockedAttemptWindow.js");
const { notifyParentsOfAlert } = await import("../src/lib/push/notify.js");
const { applyRetention } = await import("../src/lib/usageModel.js");

const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const HOST = "canary-site.example";
const APP = "com.canary.game";
const NOW = new Date("2026-12-24T02:00:00Z");
const daysAgo = (days: number) => new Date(NOW.getTime() - days * 86_400_000);
// A raised RETENTION_DAYS must not extend the 90 days.
const ENV = { RETENTION_DAYS: "365", ROLLUP_RETENTION_DAYS: "365" } as NodeJS.ProcessEnv;
let ids: { family: string; child: string; device: string };

/** One blocked attempt through the real writer, `days` old. */
async function blocked(
  days: number,
  metadata: Record<string, unknown>,
  category: "web_threat" | "app_blocked" = "web_threat",
  siteNames = true,
  copy: { title: string; body: string } = {
    title: "Blocked site",
    body: "This device tried to connect to a blocked site, and OSRA stopped it. This can happen in the background, even if nobody opened the page.",
  },
) {
  const { alert } = await recordBlockedAttempt({
    childId: ids.child, familyId: ids.family, deviceId: ids.device, timeZone: "UTC", category, severity: "info",
    title: copy.title, body: copy.body,
    metadata, siteNames, now: daysAgo(days),
  });
  await prisma.alert.update({ where: { id: alert.id }, data: { createdAt: daysAgo(days), lastActivityAt: daysAgo(days) } });
  return alert.id;
}
const row = (id: string) => prisma.alert.findUnique({ where: { id } });
const text = async (id: string) => JSON.stringify(await row(id));

describeDatabase("site names after 90 days (real Postgres)", () => {
  beforeAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
  }, 120_000);

  beforeEach(async () => {
    await prisma.alert.deleteMany();
    const family = await prisma.family.create({ data: { name: "Site Name Test", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test Child", birthYear: 2015 } });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test Phone", osVersion: "14", pairedAt: new Date() },
    });
    ids = { family: family.id, child: child.id, device: device.id };
  });

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  it.each([
    ["a plain attempt", {}],
    ["a child's request to open it", { requestType: "access" }],
    ["a request for more time", { requestType: "time" }],
  ])("a blocked site: %s keeps the alert and loses the name after 90 days", async (_name, extra) => {
    // Each request to open a site has its own id; the other two kinds send none.
    const metadata = (n: number) => ({
      domain: HOST, reason: `blocked_domain:${HOST}`, ...extra,
      ...("requestType" in extra && extra.requestType === "access" ? { requestId: `00000000-0000-4000-8000-00000000000${n}` } : {}),
    });
    const old = await blocked(91, metadata(1));
    // Answered, so the younger request opens its own row.
    await prisma.alert.update({ where: { id: old }, data: { acknowledged: true } });
    const young = await blocked(89, metadata(2));
    expect(young).not.toBe(old);
    // The writer really stored the name in all three places this test is about.
    const before = (await row(old))!;
    expect(before.dedupeKey).toContain(HOST);
    expect(JSON.stringify((before.metadata as { blockGroup: unknown }).blockGroup)).toContain(HOST);
    expect((before.metadata as { domain: string }).domain).toBe(HOST);
    const youngBefore = await text(young);

    const result = await applyRetention(NOW, ENV);
    expect(result.alertSiteNames).toBe(1);
    const after = (await row(old))!;
    expect(JSON.stringify(after)).not.toContain(HOST);
    expect(after).toMatchObject({
      category: "web_threat", title: "Blocked site", attemptCount: before.attemptCount, acknowledged: true,
      createdAt: before.createdAt, lastActivityAt: before.lastActivityAt,
      metadata: {
        reason: "blocked_domain",
        siteNameDeleted: true,
        blockGroup: { kind: "web", attempts: [{ at: daysAgo(91).toISOString() }] },
      },
    });
    expect(await text(young)).toBe(youngBefore);
    // The next night finds nothing left to do.
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(0);
  });

  it.each(["access", "time"])("an open request (%s) closes after 90 days without an answer and without a push; a younger one stays open", async (requestType) => {
    const request = (n: number) => ({
      domain: HOST, requestType, ...(requestType === "access" ? { requestId: `00000000-0000-4000-8000-00000000000${n}` } : {}),
    });
    const old = await blocked(91, request(1));
    const young = await blocked(89, request(2));
    expect(young).not.toBe(old);
    expect((await row(old))!.acknowledged).toBe(false);
    vi.mocked(notifyParentsOfAlert).mockClear();

    await applyRetention(NOW, ENV);
    const closed = (await row(old))!;
    expect(closed.acknowledged).toBe(true);
    expect(closed.metadata).toMatchObject({ requestType, requestExpiredAt: NOW.toISOString(), siteNameDeleted: true });
    expect(JSON.stringify(closed)).not.toContain(HOST);
    // Nobody answered, so nothing may say that a parent did.
    expect(await prisma.accessRequestResolution.count({ where: { alertId: { in: [old, young] } } })).toBe(0);
    expect(notifyParentsOfAlert).not.toHaveBeenCalled();
    const open = (await row(young))!;
    expect(open.acknowledged).toBe(false);
    expect(open.metadata).not.toHaveProperty("requestExpiredAt");
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(0);
  });

  it("free text and a full address from an older computer app go too, and two such rows on one device don't collide", async () => {
    const make = (key: string) => prisma.alert.create({
      data: {
        childId: ids.child, familyId: ids.family, deviceId: ids.device, severity: "warning", category: "web_threat",
        title: `Blocked website: ${HOST}`, body: `https://${HOST}/private/page?q=1 (category: custom)`,
        metadata: { host: HOST, url: `https://${HOST}/private/page?q=1`, category: "custom" },
        dedupeKey: key, createdAt: daysAgo(91),
      },
    });
    const rows = [await make(`web:${HOST}:2026-09-24`), await make(`held|web:${HOST}:2026-09-24`)];
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(2);
    for (const { id } of rows) {
      const after = await text(id);
      expect(after).not.toContain(HOST);
      expect(after).not.toContain("private");
    }
  });

  it("a nameless blocked-site alert older than 90 days (both old and new wording) is left untouched and gets no siteNameDeleted mark", async () => {
    const calmId = await blocked(91, { reason: "blocked_domain" }, "web_threat", false);
    const legacyId = await blocked(
      91,
      { reason: "blocked_domain" },
      "web_threat",
      false,
      { title: "Blocked site opened", body: "Your child tried to open a blocked site." },
    );
    const calmBefore = await text(calmId);
    const legacyBefore = await text(legacyId);
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(0);
    for (const [id, before] of [[calmId, calmBefore], [legacyId, legacyBefore]] as const) {
      const after = (await row(id))!;
      expect(after.metadata).not.toHaveProperty("siteNameDeleted");
      expect(JSON.stringify(after)).toBe(before);
    }
  });

  it("an older 91-day blocked-site alert using pre-#2164 wording still loses its name and marks siteNameDeleted", async () => {
    const id = await blocked(
      91,
      { domain: HOST, reason: `blocked_domain:${HOST}` },
      "web_threat",
      true,
      { title: "Blocked site opened", body: "Your child tried to open a blocked site." },
    );
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(1);
    const after = (await row(id))!;
    expect(JSON.stringify(after)).not.toContain(HOST);
    expect(after.metadata).toMatchObject({ reason: "blocked_domain", siteNameDeleted: true });
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(0);
  });

  it("a blocked app's alert of the same age is left as it is", async () => {
    const id = await blocked(91, { packageId: APP, appName: "Canary Game" }, "app_blocked");
    const before = await text(id);
    expect((await applyRetention(NOW, ENV)).alertSiteNames).toBe(0);
    expect(await text(id)).toBe(before);
  });

  it("a visited site: the alert, the visit and the raw event go after 90 days, the younger ones stay", async () => {
    for (const days of [89, 91]) {
      const at = daysAgo(days);
      await prisma.alert.create({
        data: {
          childId: ids.child, familyId: ids.family, severity: "warning", category: "suggestive_site", title: "Visited", body: "Visited",
          metadata: { domain: HOST, bodyParams: { site: HOST } }, dedupeKey: `suggestive-site:${days}`, createdAt: at,
        },
      });
      await prisma.webVisit.create({ data: { childId: ids.child, deviceId: ids.device, ts: at, domain: HOST, blocked: false } });
      await prisma.activityEvent.create({ data: { childId: ids.child, deviceId: ids.device, type: "url", ts: at, payload: { url: HOST, domain: HOST, blocked: false } } });
    }
    await applyRetention(NOW, ENV);
    expect((await prisma.alert.findMany({ where: { childId: ids.child } })).map((a) => a.createdAt)).toEqual([daysAgo(89)]);
    expect((await prisma.webVisit.findMany({ where: { childId: ids.child } })).map((v) => v.ts)).toEqual([daysAgo(89)]);
    expect((await prisma.activityEvent.findMany({ where: { childId: ids.child } })).map((e) => e.ts)).toEqual([daysAgo(89)]);
  });
});
