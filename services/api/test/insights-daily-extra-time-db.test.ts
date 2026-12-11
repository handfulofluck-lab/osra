import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import { afterAll, beforeAll, describe, expect, it, vi } from "vitest";

const schema = "insights_daily_extra_time_1700";
const url = process.env.OSRA_TEST_DATABASE_URL ? new URL(process.env.OSRA_TEST_DATABASE_URL) : undefined;
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !url) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
if (url && (!["127.0.0.1", "localhost", "::1"].includes(url.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(url.pathname) || url.password)) {
  throw new Error("Daily extra-time tests require a dedicated, trust-only osra_test_* database on loopback");
}
url?.searchParams.set("schema", schema);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: url?.toString() ?? "postgres://localhost/osra_test_unused" } } }) };
});

const { prisma } = await import("../src/db.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { buildChildInsights } = await import("../src/lib/insightsV2.js");
const { claimPendingCommands, ackDeviceCommand } = await import("../src/lib/deviceCommands.js");
const describeDatabase = url ? describe : describe.skip;

describeDatabase("Insights daily extra time on Postgres (#1700)", () => {
  beforeAll(async () => {
    const apiRoot = fileURLToPath(new URL("..", import.meta.url));
    const args = ["exec", "prisma", "migrate", "deploy"];
    const windows = process.platform === "win32";
    await promisify(execFile)(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: apiRoot, env: { ...process.env, DATABASE_URL: url!.toString() } },
    );
  }, 120_000);

  afterAll(async () => {
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${schema}" CASCADE`);
    await prisma.$disconnect();
  });

  it("drops yesterday's grant at family midnight and counts only today's acknowledged primary-device grants", async () => {
    const now = new Date("2026-12-12T20:05:00Z");
    const midnight = new Date("2026-12-12T20:00:00Z");
    const yesterday = new Date(midnight.getTime() - 60_000);
    const today = new Date(midnight.getTime() + 60_000);
    const family = await prisma.family.create({
      data: { name: "Extra time test", region: "EU", timezone: "Asia/Dubai" },
    });
    const child = await prisma.child.create({
      data: { familyId: family.id, displayName: "Test child", birthYear: 2014 },
    });
    const primary = await prisma.device.create({
      data: { childId: child.id, platform: "windows", model: "Test PC", osVersion: "11", pairedAt: yesterday, status: "online", lastSeen: now },
    });
    const secondary = await prisma.device.create({
      data: { childId: child.id, platform: "ios", model: "Test phone", osVersion: "18", pairedAt: yesterday, status: "online", lastSeen: now },
    });
    await prisma.ruleSet.create({
      data: { ...defaultRuleSetRow(child.id), dailyLimitMinutes: 60, weekendLimitMinutes: 90, bonusMinutesToday: 1600 },
    });
    const command = {
      deviceId: primary.id,
      type: "bonus_time",
      status: "acked",
      createdAt: today,
      ackedAt: today,
      expiresAt: new Date(now.getTime() + 60_000),
      payload: { minutes: 15 },
    };
    await prisma.deviceCommand.createMany({
      data: [
        { ...command, createdAt: yesterday, ackedAt: yesterday, payload: { minutes: 1440 } },
        { ...command, createdAt: yesterday, payload: { minutes: 60 } },
        { ...command, status: "pending", ackedAt: null, payload: { minutes: 30 } },
        command,
        { ...command, deviceId: secondary.id },
      ],
    });

    // Mutants: use the lifetime total, group by UTC day, use acknowledgment time
    // to move an old grant into a new day, or count every delivery of a child-wide grant.
    const insights = await buildChildInsights(child.id, 1, { now });
    expect(insights.limitRings.daily).toMatchObject({
      limitMinutes: 90,
      bonusMinutes: 15,
      effectiveLimitMinutes: 105,
    });

    await prisma.deviceCommand.create({ data: { ...command, payload: { minutes: 1440 } } });
    const restOfToday = await buildChildInsights(child.id, 1, { now });
    expect(restOfToday.limitRings.daily.effectiveLimitMinutes).toBe(1440);
    const nextDay = await buildChildInsights(child.id, 1, { now: new Date("2026-12-13T20:00:00Z") });
    expect(nextDay.limitRings.daily.bonusMinutes).toBe(0);
  });

  it("redelivers only bonus commands to the Windows receipt client and accepts a repeated receipt", async () => {
    const family = await prisma.family.create({ data: { name: "Command receipts test", region: "EU" } });
    const child = await prisma.child.create({
      data: { familyId: family.id, displayName: "Test child", birthYear: 2014 },
    });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "windows", model: "Test PC", osVersion: "11", pairedAt: new Date() },
    });
    const delivered = {
      deviceId: device.id,
      status: "delivered",
      deliveredAt: new Date(Date.now() - 600_000),
      expiresAt: new Date(Date.now() + 600_000),
      attempts: 1,
    };
    const grant = await prisma.deviceCommand.create({
      data: { ...delivered, type: "bonus_time", payload: { minutes: 15 } },
    });
    const lock = await prisma.deviceCommand.create({ data: { ...delivered, type: "lock" } });

    // Mutants: replay every command in the bonus-only drain, or reject duplicate bonus acknowledgments.
    expect(await claimPendingCommands(device.id)).toEqual([]);
    const retry = await claimPendingCommands(device.id, { bonusAckCapable: true });
    expect(retry.map((command) => command.id)).toEqual([grant.id]);
    const originalAck = await ackDeviceCommand(device.id, grant.id, "ok");
    expect(originalAck?.status).toBe("acked");
    expect(await ackDeviceCommand(device.id, grant.id, "ok")).toEqual(originalAck);
    expect(await ackDeviceCommand(device.id, grant.id, "failed")).toBeNull();
    expect(await claimPendingCommands(device.id, { bonusAckCapable: true })).toEqual([]);
    const fullRetry = await claimPendingCommands(device.id, { ackCapable: true });
    expect(fullRetry.map((command) => command.id)).toEqual([lock.id]);
  });
});
