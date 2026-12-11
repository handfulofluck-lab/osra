import { execFile } from "node:child_process";
import { randomBytes } from "node:crypto";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import * as argon2 from "argon2";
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
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const { prisma } = await import("../src/db.js");
const { defaultRuleSetRow } = await import("../src/lib/defaultRules.js");
const { buildChildInsights } = await import("../src/lib/insightsV2.js");
const { claimPendingCommands, ackDeviceCommand } = await import("../src/lib/deviceCommands.js");
const { readFamilyUsageCalendar, recordUsageTelemetry, screenTimeTodayFromDb, usageSeries } = await import("../src/lib/usageModel.js");
const { authRoutes } = await import("../src/routes/auth.js");
const { familyRoutes } = await import("../src/routes/family.js");
const { buildApp } = await import("./helpers.js");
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

  it.each([
    ["Asia/Qatar", "2026-12-11T20:58:00Z", "2026-12-11T21:02:00Z"],
    ["Asia/Dubai", "2026-12-11T19:58:00Z", "2026-12-11T20:02:00Z"],
    ["Asia/Kuala_Lumpur", "2026-12-11T15:58:00Z", "2026-12-11T16:02:00Z"],
  ])("uses the same durable day for Home, Screen time and Insights in %s", async (timezone, beforeIso, afterIso) => {
    const before = new Date(beforeIso);
    const after = new Date(afterIso);
    const family = await prisma.family.create({
      data: { name: "Test family calendar", region: "EU", timezone, timezoneSource: "device" },
    });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test child", birthYear: 2014 } });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test phone", osVersion: "15", pairedAt: before, lastSeen: after },
    });
    const sendMinutes = async (at: Date, minutes: number) => {
      const calendar = await readFamilyUsageCalendar(child.id);
      await recordUsageTelemetry(child.id, device.id, minutes, [{ packageId: "example.test", minutes }], at, calendar);
    };
    const usage = async (at: Date) => {
      const calendar = await readFamilyUsageCalendar(child.id);
      return screenTimeTodayFromDb(child.id, at, calendar);
    };
    await prisma.ruleSet.create({
      data: { ...defaultRuleSetRow(child.id), dailyLimitMinutes: 60, weekendLimitMinutes: 90 },
    });
    const legacyDay = new Date("2026-12-10T00:00:00Z");
    await prisma.appUsageDaily.create({
      data: { childId: child.id, deviceId: device.id, day: legacyDay, app: "*", minutes: 23 },
    });
    await sendMinutes(before, 40);
    expect(await usage(before)).toBe(40);
    // Mutants: use UTC or fall back to the last telemetry delta on an empty local day.
    expect(await usage(after)).toBe(0);
    // Two accepted telemetry deltas may reach the same row concurrently.
    await Promise.all([sendMinutes(after, 2), sendMinutes(after, 3)]);
    expect(await usage(after)).toBe(5);
    const calendar = await readFamilyUsageCalendar(child.id);
    const report = await usageSeries(child.id, 3, after, calendar);
    expect(report.map(({ day, minutes }) => [day, minutes])).toEqual([
      ["2026-12-10", 23], ["2026-12-11", 40], ["2026-12-12", 5],
    ]);
    expect(report[2].apps).toEqual([{ app: "example.test", minutes: 5 }]);
    const insights = await buildChildInsights(child.id, 3, { now: after });
    expect(insights.trend.map(({ day, minutes }) => [day, minutes])).toEqual(report.map(({ day, minutes }) => [day, minutes]));
    expect(insights.limitRings.daily).toMatchObject({ usedMinutes: 5, limitMinutes: 90, bonusMinutes: 0 });
    await prisma.ruleSet.update({ where: { childId: child.id }, data: { schoolDays: [1, 2, 3, 4, 6] } });
    const customSchoolWeek = await buildChildInsights(child.id, 1, { now: after });
    expect(customSchoolWeek.limitRings.daily).toMatchObject({ usedMinutes: 5, limitMinutes: 60, bonusMinutes: 0 });
    expect(await prisma.appUsageDaily.count({ where: { childId: child.id } })).toBe(1);
    expect(await prisma.appUsageLocalDaily.count({ where: { childId: child.id } })).toBe(4);
  });

  it("a default family stays on UTC until a parent signs in with a device timezone", async () => {
    const family = await prisma.family.create({ data: { name: "Default timezone fixture", region: "EU" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Test child", birthYear: 2014 } });
    const device = await prisma.device.create({
      data: { childId: child.id, platform: "android", model: "Test phone", osVersion: "15" },
    });
    const evening = new Date("2026-12-11T19:55:00Z");
    const afterDubaiMidnight = new Date("2026-12-11T20:02:00Z");
    expect(family).toMatchObject({ timezone: "UTC", timezoneSource: "default" });
    expect(await readFamilyUsageCalendar(child.id)).toBeNull();
    await recordUsageTelemetry(child.id, device.id, 40, [], evening, null);
    expect(await screenTimeTodayFromDb(child.id, afterDubaiMidnight)).toBe(40);
    expect(await prisma.appUsageLocalDaily.count({ where: { childId: child.id } })).toBe(0);

    const email = "family-zone-fixture@example.test";
    const password = randomBytes(16).toString("hex");
    await prisma.parent.create({
      data: { familyId: family.id, email, displayName: "Test parent", passwordHash: await argon2.hash(password) },
    });
    const app = await buildApp(authRoutes, "/v1/auth");
    try {
      const signIn = (timezone: string) => app.inject({
        method: "POST", url: "/v1/auth/login", payload: { email, password, timezone },
      });
      // Mutants: discard the device hint, overwrite the first assignment, or fall back to the UTC rollup after fill.
      expect((await signIn("Asia/Dubai")).statusCode).toBe(200);
      expect(await prisma.family.findUnique({ where: { id: family.id } }))
        .toMatchObject({ timezone: "Asia/Dubai", timezoneSource: "device" });
      expect((await signIn("Asia/Qatar")).statusCode).toBe(200);
      const calendar = await readFamilyUsageCalendar(child.id);
      expect(calendar).toEqual({ timeZone: "Asia/Dubai", startDay: null });
      expect(await screenTimeTodayFromDb(child.id, afterDubaiMidnight, calendar)).toBe(0);
      expect((await usageSeries(child.id, 2, afterDubaiMidnight, calendar)).map(({ minutes }) => minutes)).toEqual([40, 0]);
    } finally {
      await app.close();
    }
  });

  it("fills the default zone once through an authenticated owner's app-start hint", async () => {
    const family = await prisma.family.create({ data: { name: "Owner startup fixture", region: "EU" } });
    const other = await prisma.family.create({ data: { name: "Other fixture", region: "EU" } });
    const email = "owner-zone-fixture@example.test";
    const password = randomBytes(16).toString("hex");
    await prisma.parent.create({
      data: { familyId: family.id, email, displayName: "Test owner", passwordHash: await argon2.hash(password) },
    });
    const app = await buildApp(async (instance) => {
      await instance.register(authRoutes, { prefix: "/auth" });
      await instance.register(familyRoutes, { prefix: "/family" });
    }, "/v1");
    try {
      const login = await app.inject({ method: "POST", url: "/v1/auth/login", payload: { email, password } });
      expect(login.statusCode).toBe(200);
      const authorization = `Bearer ${login.json().token}`;
      const hint = (familyId: string, timezone: string) => app.inject({
        method: "PATCH", url: "/v1/family/me/device-timezone", headers: { authorization }, payload: { familyId, timezone },
      });
      // Mutants: use the requested family in the update, omit the default-only guard, or change the source to 'parent'.
      expect((await hint(other.id, "Asia/Dubai")).statusCode).toBe(409);
      expect((await hint(family.id, "Mars/Olympus_Mons")).statusCode).toBe(400);
      expect((await hint(family.id, "Asia/Dubai")).json()).toEqual({
        family: { id: family.id, timezone: "Asia/Dubai", timezoneSource: "device", utcOffsetMinutes: 240 },
      });
      expect((await hint(family.id, "Asia/Qatar")).json().family.timezone).toBe("Asia/Dubai");
      expect(await prisma.family.findUnique({ where: { id: other.id } })).toMatchObject({ timezoneSource: "default" });
    } finally {
      await app.close();
    }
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
