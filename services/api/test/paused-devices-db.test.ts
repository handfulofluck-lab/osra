import { execFile } from "node:child_process";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";
import fastifyJwt from "@fastify/jwt";
import Fastify, { type FastifyInstance } from "fastify";
import { afterAll, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * #2024: what a paused family's devices are told, what still gets through and what is dropped. The real routes on a real
 * Postgres: the loopback, trust-only osra_test_* database CI provides, in its own schema. Everything is synthetic.
 * The signature check and the consent record are stood in for; they have their own tests.
 */
const execFileAsync = promisify(execFile);
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "paused_devices_2024";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The pause tests require a dedicated, trust-only osra_test_* database on loopback");
}
target?.searchParams.set("schema", SCHEMA);

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  const url = new URL(process.env.OSRA_TEST_DATABASE_URL ?? "postgresql://postgres@127.0.0.1:5432/osra_test_unused");
  url.searchParams.set("schema", "paused_devices_2024");
  const prisma = new PrismaClient({ datasources: { db: { url: url.toString() } } });
  prisma.$use(async (params, next) => {
    if (params.model === "ServicePause" && fault.on) {
      fault.asked++;
      throw new Error("down");
    }
    const answer = await next(params);
    // From the second question on, the pause is as old as `fault.since` says.
    return params.model === "ServicePause" && answer && fault.since && fault.asked++ > 0 ? { ...answer, since: fault.since } : answer;
  });
  return { prisma };
});
const fault = vi.hoisted(() => ({ on: false, asked: 0, since: null as Date | null }));
const pushed = vi.hoisted(() => vi.fn(async () => ({ recipients: 1, delivered: 1, pruned: 0, skipped: null })));
const visited = vi.hoisted(() => vi.fn(async () => "accepted"));
const redis = vi.hoisted(() => ({ kept: [] as unknown[] }));
vi.mock("../src/lib/push/notify.js", async (original) => ({ ...(await original<object>()), notifyParentsOfAlert: pushed, wakeDeviceDetached: () => {} }));
vi.mock("../src/lib/suggestiveSite.js", async (original) => ({ ...(await original<object>()), recordSuggestiveSiteVisit: visited }));
vi.mock("../src/lib/sosDelivery.js", async (original) => ({ ...(await original<object>()), dispatchSosOutOfBandChannels: async () => {} }));
vi.mock("../src/realtime/gateway.js", async (original) => ({ ...(await original<object>()), publishFamilyEvent: async () => {} }));
vi.mock("../src/redis.js", async () => ({
  getRedis: ((store) => () => store)(new (await import("./helpers.js")).MockRedis()),
  publishJson: async () => {}, getJson: async () => null, setJsonNx: async () => true,
  setJson: async (_key: string, value: unknown) => { redis.kept.push(value); },
}));
vi.mock("../src/lib/internalAuth.js", async (original) => ({
  ...(await original<object>()),
  authenticateInternalRequest: async (_body: unknown, _signature: unknown, headers: Record<string, string>) => {
    const { prisma } = await import("../src/db.js");
    return { valid: true, version: 2, device: await prisma.device.findUnique({ where: { id: headers["x-test-device"] } }) };
  },
}));

const { prisma } = await import("../src/db.js");
const { grantEntitlement } = await import("../src/lib/entitlement.js");
const { enqueueDeviceCommand } = await import("../src/lib/deviceCommands.js");
const { announceService } = await import("../src/lib/pausedDevices.js");
const { raiseAlertOnce } = await import("../src/lib/alerts.js");
const { raiseAppUninstalledAlert } = await import("../src/lib/uninstallAlert.js");
const { alertMissingPermissionsFromReport } = await import("../src/lib/deviceSetupTransitions.js");


const describeDatabase = databaseUrl ? describe.sequential : describe.skip;
const MIN = 60_000;
const DAY = 24 * 60 * MIN;
const ago = (ms: number) => new Date(Date.now() - ms);

let app: FastifyInstance;
let family: string;
let parent: string;
let child: string;
let device: string;
let n = 0;

const pause = (extra: object = {}) => prisma.servicePause.upsert({
  where: { familyId: family },
  create: { familyId: family, state: "paused", version: 5, since: ago(MIN), lastPausedAt: ago(MIN), ...extra },
  update: { state: "paused", version: 5, since: ago(MIN), lastPausedAt: ago(MIN), ...extra },
});
const call = async (method: "GET" | "POST" | "PUT", url: string, payload?: object, who: "device" | "parent" = "device", heard?: string) => {
  const claims = who === "device"
    ? { sub: device, deviceId: device, childId: child, familyId: family, role: "device" }
    : { sub: parent, familyId: family, role: "parent" };
  const res = await app.inject({ method, url, payload, headers: { authorization: `Bearer ${app.jwt.sign(claims)}`, "x-test-device": device, ...(heard === undefined ? {} : { "x-osra-service-version": heard }) } });
  return { status: res.statusCode, body: res.body ? res.json() : null, told: [res.headers["x-osra-service"], res.headers["x-osra-service-version"]] };
};
const agree = (childId: string, parentId: string) => prisma.consentRecord.create({ data: { childId, parentId, method: "sms_plus", jurisdiction: "EU" } });
const rules = async () => (await call("GET", `/v1/rules/${child}`)).body;
const poll = async () => (await call("GET", `/v1/devices/${device}/commands?ack=1`)).body.map((c: { type: string }) => c.type) as string[];
const ackAll = () => prisma.deviceCommand.updateMany({ where: { deviceId: device, status: "delivered" }, data: { status: "acked", ackedAt: new Date() } });
const alert = (category: string, extra: object = {}) =>
  call("POST", "/v1/alerts/internal", { childId: child, deviceId: device, severity: "critical", category, title: "T", body: "B", ...extra });

describeDatabase("a paused family's devices (real Postgres)", () => {
  beforeAll(async () => {
    process.env.PLAN_PAUSE_ENABLED = "true";
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const windows = process.platform === "win32";
    const args = ["exec", "prisma", "migrate", "deploy"];
    await execFileAsync(
      windows ? process.env.ComSpec ?? "cmd.exe" : "pnpm",
      windows ? ["/d", "/s", "/c", "pnpm.cmd", ...args] : args,
      { cwd: fileURLToPath(new URL("..", import.meta.url)), env: { ...process.env, DATABASE_URL: target!.toString() }, maxBuffer: 4 * 1024 * 1024 },
    );
    app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    const routes = {
      rules: (await import("../src/routes/rules.js")).rulesRoutes, devices: (await import("../src/routes/devices.js")).deviceRoutes,
      alerts: (await import("../src/routes/alerts.js")).alertsRoutes, location: (await import("../src/routes/location.js")).locationRoutes,
      content: (await import("../src/routes/content.js")).contentRoutes, social: (await import("../src/routes/social.js")).socialRoutes,
      controls: (await import("../src/routes/controls.js")).controlsRoutes, family: (await import("../src/routes/family.js")).familyRoutes,
    };
    for (const [name, plugin] of Object.entries(routes)) await app.register(plugin, { prefix: `/v1/${name}` });
    await app.ready();
  }, 180_000);

  beforeEach(async () => {
    process.env.PLAN_PAUSE_ENABLED = "true";
    n++;
    family = (await prisma.family.create({ data: { name: "Paused Test", region: "EU", timezone: "Asia/Dubai" } })).id;
    parent = (await prisma.parent.create({ data: { familyId: family, email: `paused-${n}@example.invalid`, passwordHash: "x", displayName: "P", role: "owner" } })).id;
    child = (await prisma.child.create({ data: { familyId: family, displayName: "C", birthYear: 2016 } })).id;
    await agree(child, parent);
    device = (await prisma.device.create({
      data: { childId: child, platform: "android", model: "Tab A9", osVersion: "15", status: "online", pairedAt: ago(30 * DAY), setupCompletedAt: ago(29 * DAY), lastSeen: ago(20 * MIN) },
    })).id;
    await prisma.ruleSet.create({
      data: {
        childId: child, dailyLimitMinutes: 60, weekendLimitMinutes: 90, bedtimeEnabled: true, schoolHoursEnabled: true, blockedCategories: ["adult"], blockedDomains: ["blocked.example"],
        allowedDomains: ["fine.example"], safeSearchEnforced: true, youtubeRestrictedMode: "strict", appRules: [{ packageId: "a.b", action: "block" }], routines: [{ id: "r" }],
        appGroupRules: [{ groupId: "g", action: "block" }], alwaysAllowedApps: ["phone"], socialMonitoring: { whatsapp: true, sms: true }, contactAllowlist: [], rulesVersion: 7,
      },
    });
    pushed.mockClear();
    visited.mockClear();
    redis.kept = [];
    Object.assign(fault, { on: false, asked: 0, since: null });
  });

  afterAll(async () => {
    delete process.env.PLAN_PAUSE_ENABLED;
    await app?.close();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    await prisma.$disconnect();
  });

  // Mutants: read "paused" from the plan's status; give a date nobody was warned of; give it during the pause; say
  // "resumed" to a family that was never paused; ignore the switch.
  it("the parents' app learns what protects the children now, not only what the plan's status is", async () => {
    const told = async () => {
      const { service, pauses_at, resumed_at } = (await call("GET", "/v1/family/entitlement", undefined, "parent")).body;
      return [service, pauses_at, resumed_at];
    };
    const [at, since] = [new Date(Date.now() + 2 * DAY), ago(MIN)];
    await prisma.familyPurchase.create({
      data: { familyId: family, source: "google_play", productId: "family.monthly", storeRefHash: `${n}`.padStart(64, "0"), status: "on_hold", expiresAt: ago(DAY), lastVerifiedAt: ago(MIN), autoRenews: true, cause: "verify" },
    });
    expect(await told()).toEqual(["running", null, null]);
    await pause({ state: "running", lastPausedAt: null, pausesAt: at, warnedAt: null });
    expect(await told()).toEqual(["running", null, null]);
    await pause({ state: "running", lastPausedAt: null, pausesAt: at, warnedAt: ago(MIN) });
    expect(await told()).toEqual(["running", at.toISOString(), null]);
    await pause({ pausesAt: at, warnedAt: ago(MIN) });
    expect(await told()).toEqual(["paused", null, null]);
    delete process.env.PLAN_PAUSE_ENABLED;
    expect(await told()).toEqual(["running", null, null]);
    process.env.PLAN_PAUSE_ENABLED = "true";
    await pause({ state: "running", since, pausesAt: null, warnedAt: null });
    expect(await told()).toEqual(["running", null, since.toISOString()]);
  });

  describe("the rules answer", () => {
    it("switches nothing on during a pause, says so with its version, and keeps the parents' own rules", async () => {
      await prisma.family.update({ where: { id: family }, data: { incomingPreviewsEnabled: true } });
      expect(await rules()).toMatchObject({ incomingPreviewsEnabled: true });
      await pause();
      const told = await rules();
      expect(told).toMatchObject({ service: "paused", serviceVersion: 5, rulesVersion: 7, alwaysAllowedApps: ["phone"] });
      expect(told.screenTime).toMatchObject({ dailyLimitMinutes: 1440, weekendLimitMinutes: 1440, bedtimeStart: "", bedtimeEnd: "", bedtimeEnabled: false, schoolHoursEnabled: false, schoolHours: { days: [] } });
      expect(told.webFilter).toEqual({ blockedCategories: [], allowedDomains: [], blockedDomains: [], safeSearchEnforced: false, youtubeRestrictedMode: "off" });
      expect(told).toMatchObject({ incomingPreviewsEnabled: false });
      expect([told.appRules, told.routines, told.appGroupRules]).toEqual([[], [], []]);
      // An app without a value reads as "on" on the phone, so every one is said.
      expect(Object.keys(told.socialMonitoring).length).toBeGreaterThan(10);
      expect(Object.values(told.socialMonitoring).some(Boolean)).toBe(false);
      const parents = (await call("GET", `/v1/rules/${child}`, undefined, "parent")).body;
      expect(parents).toMatchObject({ screenTime: { dailyLimitMinutes: 60 }, webFilter: { blockedDomains: ["blocked.example"] } });
    });

    it.each([
      ["no pause was ever needed", async () => {}, 0],
      ["the pause has ended", () => pause({ state: "running", version: 6 }), 6],
      ["the switch is off, whatever the row says", async () => { await pause(); delete process.env.PLAN_PAUSE_ENABLED; }, 0],
    ])("is the family's own when %s", async (_name, given, version) => {
      await given();
      expect(await rules()).toMatchObject({ service: "running", serviceVersion: version, screenTime: { dailyLimitMinutes: 60, bedtimeEnabled: true }, webFilter: { blockedDomains: ["blocked.example"] } });
    });

    // Mutant: answer with the pause before asking whether OSRA has ended for this child.
    it("is the end of OSRA, not the pause, once the owner has withdrawn consent", async () => {
      await pause();
      await prisma.consentRecord.updateMany({ where: { childId: child }, data: { revokedAt: new Date() } });
      for (const url of [`/v1/rules/${child}`, `/v1/devices/${device}/commands?ack=1`]) {
        const { status, body } = await call("GET", url);
        expect(status).toBe(428);
        expect(body).toMatchObject({ protectionEnded: true, endKind: "final" });
        expect(body).not.toHaveProperty("service");
      }
    });

    it("does not reach another family", async () => {
      await pause();
      const other = (await prisma.family.create({ data: { name: "Other", region: "EU" } })).id;
      [family, child] = [other, (await prisma.child.create({ data: { familyId: other, displayName: "D", birthYear: 2016 } })).id];
      await agree(child, parent);
      expect((await rules()).service).toBe("running");
    });
  });

  describe("a device that is locked", () => {
    it("is released at its next check-in, once, and an old lock never arrives", async () => {
      await enqueueDeviceCommand(device, "lock");
      await enqueueDeviceCommand(device, "pause_internet");
      await pause({ since: new Date() });
      expect((await poll()).sort()).toEqual(["resume_internet", "rules_updated", "unlock"]);
      await ackAll();
      expect(await poll()).toEqual([]);
    });

    it("is released again when it was offline for days and the first release expired", async () => {
      await pause({ since: ago(3 * DAY) });
      await prisma.deviceCommand.create({ data: { deviceId: device, type: "unlock", status: "pending", createdAt: ago(3 * DAY - MIN), expiresAt: ago(2 * DAY) } });
      expect(await poll()).toContain("unlock");
    });

    // Mutant: count an expired "rules changed" as told.
    it.each([
      ["start", () => pause({ since: ago(3 * DAY) }), "paused"],
      ["end", () => pause({ state: "running", version: 6, since: ago(3 * DAY), lastPausedAt: ago(9 * DAY) }), "running"],
    ])("is told again, once, when it was away for three days across the %s of a pause", async (_name, given, service) => {
      await given();
      await announceService(family);
      const sent = { deviceId: device, type: "rules_updated" };
      // The announcement of that moment, which nobody fetched.
      expect((await prisma.deviceCommand.updateMany({ where: sent, data: { createdAt: ago(3 * DAY - MIN), expiresAt: ago(2 * DAY - MIN) } })).count).toBe(1);
      expect((await poll()).filter((type) => type === "rules_updated")).toHaveLength(1);
      expect(await rules()).toMatchObject({ service });
      await poll();
      await ackAll();
      expect(await poll()).toEqual([]);
      expect(await prisma.deviceCommand.count({ where: sent })).toBe(2);
    });

    it("is released again when a lock slipped in after the release", async () => {
      await pause();
      await poll();
      await ackAll();
      await new Promise((resolve) => setTimeout(resolve, 5));
      await enqueueDeviceCommand(device, "lock");
      expect(await poll()).toEqual(["unlock"]);
    });

    it("hears nothing about the internet when that was not paused", async () => {
      await pause();
      expect((await poll()).sort()).toEqual(["rules_updated", "unlock"]);
    });

    it("fetches the family's rules after a payment, and stays unlocked", async () => {
      await prisma.familyPurchase.create({ data: { familyId: family, source: "google_play", productId: "family.monthly", storeRefHash: String(n).padStart(64, "0"), status: "on_hold", autoRenews: true, lastVerifiedAt: ago(DAY), cause: "test" } });
      await pause();
      await poll();
      await ackAll();
      await grantEntitlement({
        familyId: family, source: "app_store", productId: "family.monthly", expiresAt: new Date(Date.now() + 30 * DAY).toISOString(), autoRenews: true,
        storeRef: `paid-${n}`, effectiveAt: new Date().toISOString(), cause: "test", state: "active",
      });
      // Queued by the payment itself, not first by the check-in.
      expect(await prisma.deviceCommand.count({ where: { deviceId: device, type: "rules_updated", status: "pending" } })).toBe(1);
      expect(await poll()).toEqual(["rules_updated"]);
      expect(await rules()).toMatchObject({ service: "running", serviceVersion: 6, screenTime: { dailyLimitMinutes: 60 } });
    });
  });

  it("refuses what would hold the child back or look for them, and allows the rest", async () => {
    await pause();
    for (const command of ["lock", "pause_internet", "locate_now"]) {
      const { status, body } = await call("POST", `/v1/devices/${device}/command`, { command }, "parent");
      expect([command, status, body.error]).toEqual([command, 409, "service_paused"]);
    }
    for (const [path, payload] of [["pause-internet", {}], ["pause", {}], ["bonus", { minutes: 15 }], ["wind-down", { minutes: 5 }]] as const) {
      const { status, body } = await call("POST", `/v1/controls/children/${child}/${path}`, payload, "parent");
      expect([path, status, body.error]).toEqual([path, 409, "service_paused"]);
    }
    for (const command of ["unlock", "ring", "stop_ring"]) {
      expect((await call("POST", `/v1/devices/${device}/command`, { command }, "parent")).body.published).toBe(true);
    }
    expect((await call("POST", `/v1/controls/children/${child}/resume-internet`, {}, "parent")).status).toBe(200);
  });

  describe("SOS", () => {
    it("reaches the parents from a paused device, with its place", async () => {
      await pause();
      const { status } = await alert("sos", { metadata: { lat: 25.2, lng: 55.3, accuracyM: 10 } });
      expect(status).toBe(201);
      const [row] = await prisma.alert.findMany({ where: { familyId: family } });
      expect(row).toMatchObject({ category: "sos", heldDuringSetup: false });
      expect(row.metadata).toMatchObject({ lat: 25.2, lng: 55.3 });
      expect(pushed).toHaveBeenCalledOnce();
    });

    it("never asks about the plan, so a fault there cannot stop it", async () => {
      fault.on = true;
      expect([(await alert("sos")).status, fault.asked]).toEqual([201, 0]);
      expect([(await alert("app_blocked")).status, fault.asked]).toEqual([500, 1]);
    });
  });

  it("keeps the device's commands coming when the pause cannot be read", async () => {
    await enqueueDeviceCommand(device, "sos_clear");
    fault.on = true;
    expect(await poll()).toEqual(["sos_clear"]);
  });

  const at = () => new Date().toISOString();
  const uploads = (): [string, string, object, number][] => [
    ["a message", "/v1/social/scan", { childId: child, deviceId: device, app: "whatsapp", contact: "x", text: "I want to die" }, 200],
    ["a search", "/v1/content/search-event", { childId: child, deviceId: device, engine: "google", query: "I want to die" }, 200],
    ["a video", "/v1/content/youtube-watch", { childId: child, deviceId: device, videoId: "v", title: "how to kill myself" }, 200],
    ["a place", "/v1/location/ping", { childId: child, deviceId: device, lat: 25.2, lng: 55.3, accuracyM: 5 }, 201],
    ["activity", `/v1/devices/${device}/activity`, { events: [{ ts: at(), type: "call", payload: { number: "1" } }] }, 202],
    ["its apps", `/v1/devices/${device}/apps`, { version: 1, apps: [{ packageId: "a.b", label: "A", isSystem: false }] }, 202],
    ["a blocked site", "/v1/alerts/internal", { childId: child, deviceId: device, severity: "warning", category: "web_threat", title: "T", body: "B" }, 200],
    ["a missing permission", "/v1/alerts/internal", { childId: child, deviceId: device, severity: "critical", category: "tamper", title: "T", body: "B" }, 200],
  ];
  const stored = async () => ({
    messages: await prisma.socialEvent.count({ where: { childId: child, app: "whatsapp" } }),
    searches: await prisma.socialEvent.count({ where: { childId: child, contact: "google" } }),
    videos: await prisma.socialEvent.count({ where: { childId: child, app: "youtube" } }),
    places: await prisma.locationPing.count({ where: { childId: child } }),
    activity: await prisma.activityEvent.count({ where: { childId: child } }), apps: await prisma.deviceApp.count({ where: { deviceId: device } }),
    alerts: await prisma.alert.count({ where: { familyId: family } }), scans: await prisma.aiScanUsage.count({ where: { familyId: family } }),
  });

  const nothing = { messages: 0, searches: 0, videos: 0, places: 0, activity: 0, apps: 0, alerts: 0, scans: 0 };

  describe("what an app without the pause still sends", () => {
    it("is answered with success and not kept", async () => {
      await pause();
      for (const [name, url, payload, status] of uploads()) {
        expect([name, (await call("POST", url, payload)).status]).toEqual([name, status]);
      }
      expect(await stored()).toEqual(nothing);
      expect(pushed).not.toHaveBeenCalled();
    });

    it("is kept as always for a family that is not paused", async () => {
      for (const [name, url, payload] of uploads()) expect([name, (await call("POST", url, payload)).status < 300]).toEqual([name, true]);
      const kept = await stored();
      expect(Object.entries(kept).filter(([, count]) => count === 0)).toEqual([]);
    });

    it("counts as a check-in, with the battery and without the usage", async () => {
      await pause();
      const { status } = await call("POST", `/v1/devices/${device}/telemetry`, { batteryPct: 42, totalMinutes: 30, perAppMinutes: { "a.b": 30 }, urls: ["https://secret.example"] });
      expect(status).toBe(202);
      const row = await prisma.device.findUniqueOrThrow({ where: { id: device } });
      expect([row.batteryPct, row.lastSeen > ago(MIN)]).toEqual([42, true]);
      expect(await prisma.appUsageDaily.count({ where: { childId: child } })).toBe(0);
      expect(JSON.stringify(redis.kept)).toContain("42");
      expect(JSON.stringify(redis.kept)).not.toMatch(/a\.b|secret|totalMinutes/);
    });
  });

  // ADR-0099: Karim's rule of 26 December. A phone that was offline has not heard of the pause, so what it collected counts.
  describe("what a phone collected before it heard of the pause", () => {
    const send = async (heard?: string) => {
      const answers = [];
      for (const [name, url, payload] of uploads()) answers.push({ name, ...(await call("POST", url, payload, "device", heard)) });
      return answers;
    };
    const missing = async () => Object.entries(await stored()).filter(([, count]) => count === 0);

    it("is taken like on any other day, and every answer tells the phone about the pause", async () => {
      await pause();
      for (const { name, status, told } of await send("4")) expect([name, status < 300, told]).toEqual([name, true, ["paused", "5"]]);
      expect(await missing()).toEqual([]);
      expect(pushed).toHaveBeenCalled();
      // The alert about a missing permission too: a pause holds only what is found out during it.
      expect(await prisma.alert.count({ where: { familyId: family, heldDuringSetup: true } })).toBe(0);
      expect(await prisma.alert.count({ where: { familyId: family, category: "tamper" } })).toBe(1);
    });

    it("is taken after the phone has heard, because each request says what counted when it was collected", async () => {
      await pause();
      expect(await rules()).toMatchObject({ service: "paused", serviceVersion: 5 });
      await send("4");
      expect(await missing()).toEqual([]);
    });

    it("includes its usage", async () => {
      await pause();
      await call("POST", `/v1/devices/${device}/telemetry`, { batteryPct: 42, totalMinutes: 30, perAppMinutes: { "a.b": 30 } }, "device", "4");
      expect(JSON.stringify(redis.kept)).toMatch(/a\.b/);
    });

    // A number the server never gave, or none, says nothing. An app without the header stays as it was.
    it.each([["the pause itself", "5"], ["higher", "6"], ["no number", "running"], ["negative", "-1"], ["a fraction", "4.5"], ["empty", ""], ["a list", "4, 4"], ["far too long", "0".repeat(400)], ["missing", undefined]])(
      "is not believed when the number is %s", async (_name, heard) => {
        await pause();
        for (const { name, status, told } of await send(heard)) expect([name, status < 300, told]).toEqual([name, true, ["paused", "5"]]);
        expect(await stored()).toEqual(nothing);
      });

    it("counts seven days from the start of the pause that runs now", async () => {
      await pause({ version: 7, since: ago(7 * DAY - MIN), lastPausedAt: ago(7 * DAY - MIN) });
      await send("4");
      expect(await missing()).toEqual([]);
    });

    it("ends when the pause is seven days old", async () => {
      await pause({ since: ago(7 * DAY) });
      await send("4");
      expect(await stored()).toEqual(nothing);
    });

    it("is taken or dropped as one part when the seven days end in the middle of it", async () => {
      const items = Array.from({ length: 6 }, (_, i) => ({ childId: child, deviceId: device, app: "whatsapp", contact: `c${i}`, text: "I want to die" }));
      await pause();
      fault.since = ago(7 * DAY);
      expect((await call("POST", "/v1/social/scan", { items }, "device", "4")).status).toBe(200);
      expect((await stored()).messages).toBe(items.length);
    });

    it("needs no number once protection runs again", async () => {
      await pause({ state: "running", version: 6 });
      for (const { name, told } of await send()) expect([name, told]).toEqual([name, [undefined, undefined]]);
      expect(await missing()).toEqual([]);
    });

    // Mutant: ask about the pause before asking whether protection has ended.
    it.each([["with", "4"], ["without", undefined]])("is refused once the permission has ended, %s the number", async (_name, heard) => {
      await pause();
      await prisma.consentRecord.updateMany({ where: { childId: child }, data: { revokedAt: new Date() } });
      for (const { name, status, told } of await send(heard)) expect([name, status, told]).toEqual([name, 428, [undefined, undefined]]);
      expect(await stored()).toEqual(nothing);
    });

    // Two uploads that only some servers and phones use. Their pairing and permission are checked before the pause too.
    it("covers a visited site and the lines around a message", async () => {
      const before = { ...process.env };
      Object.assign(process.env, { SITE_NAMES_ENABLED: "true", SUGGESTIVE_SITE_ALERTS_ENABLED: "true", OSRA_DEPLOYMENT_SCOPE: "staging", SOCIAL_MESSAGE_CONTEXT_ENABLED: "true" });
      try {
        const scan = await call("POST", "/v1/social/scan", uploads()[0]![2]);
        expect(scan.body.contextReceipt).toEqual(expect.any(String));
        const visit = (heard?: string) => call("POST", `/v1/devices/${device}/suggestive-site-visit`, { domain: "site.example.org" }, "device", heard);
        const lines = (heard?: string) =>
          call("POST", "/v1/social/context", { deviceId: device, receipt: scan.body.contextReceipt, before: [{ direction: "inbound", text: "hello" }] }, "device", heard);
        const kept = async () => [
          visited.mock.calls.length,
          await prisma.socialEvent.count({ where: { childId: child, contextCipher: { not: null } } }),
        ];
        await pause();
        for (const answer of [await visit(), await lines()]) expect([answer.status < 300, answer.told]).toEqual([true, ["paused", "5"]]);
        expect(await kept()).toEqual([0, 0]);
        for (const answer of [await visit("4"), await lines("4")]) expect([answer.status < 300, answer.told]).toEqual([true, ["paused", "5"]]);
        expect(await kept()).toEqual([1, 1]);
        await prisma.consentRecord.updateMany({ where: { childId: child }, data: { revokedAt: new Date() } });
        for (const answer of [await visit(), await lines(), await visit("4"), await lines("4")]) expect([answer.status, answer.told]).toEqual([428, [undefined, undefined]]);
      } finally {
        process.env = before;
      }
    });

    it("never touches SOS and removal with the parent PIN", async () => {
      await pause({ since: ago(30 * DAY) });
      fault.on = true;
      for (const extra of [{ category: "sos" }, { category: "tamper", metadata: { type: "unpaired_by_parent_pin" } }]) {
        for (const heard of [undefined, "4", "99", "x"]) {
          const { status, told } = await call("POST", "/v1/alerts/internal", { childId: child, deviceId: device, severity: "critical", title: "T", body: "B", ...extra }, "device", heard);
          expect([extra.category, status, told]).toEqual([extra.category, 201, [undefined, undefined]]);
        }
      }
      expect(fault.asked).toBe(0);
    });
  });

  describe("alerts about the protection itself", () => {
    const silent = () => raiseAlertOnce({ childId: child, familyId: family, deviceId: device, severity: "critical", category: "tamper", title: "Device stopped reporting", body: "B", dedupeKey: "k", metadata: { type: "device_silent" } });
    const shown = () => prisma.alert.count({ where: { familyId: family, heldDuringSetup: false } });

    it("are held during a pause, and the same one is raised after it", async () => {
      await pause();
      await silent();
      await raiseAppUninstalledAlert({ deviceId: device, childId: child, familyId: family, childName: "C", model: "Tab A9", signal: "admin_removed_then_silent", discriminator: "d" });
      expect([await shown(), pushed.mock.calls.length]).toEqual([0, 0]);
      await pause({ state: "running", version: 6 });
      await silent();
      expect([await shown(), pushed.mock.calls.length]).toEqual([1, 1]);
    });

    it("say what is missing after the pause, not during it", async () => {
      const row = await prisma.device.findUniqueOrThrow({ where: { id: device } });
      const report = { client: { app: "child-android", version: "0.2.0", build: 42, flavour: "full" }, grants: { accessibility: "missing" }, features: {} };
      await prisma.device.update({ where: { id: device }, data: { capabilities: report, capabilitiesReportedAt: new Date() } });
      const say = () => alertMissingPermissionsFromReport({ ...row, child: { familyId: family, displayName: "C" } } as never, report, new Date());
      await pause();
      await say();
      expect(await prisma.alert.count({ where: { familyId: family } })).toBe(0);
      await pause({ state: "running", version: 6 });
      await say();
      expect(await shown()).toBe(1);
    });

    it("still tell the parents when a device was disconnected with the parent PIN", async () => {
      await pause();
      expect((await alert("tamper", { metadata: { type: "unpaired_by_parent_pin" } })).status).toBe(201);
      expect(await shown()).toBe(1);
    });
  });
});
