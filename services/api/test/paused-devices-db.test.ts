import { execFile } from "node:child_process";
import { randomUUID } from "node:crypto";
import { readdirSync, readFileSync } from "node:fs";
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
    return next(params);
  });
  return { prisma };
});
const fault = vi.hoisted(() => ({ on: false, asked: 0 }));
const pushed = vi.hoisted(() => vi.fn(async () => ({ recipients: 1, delivered: 1, pruned: 0, skipped: null })));
const redis = vi.hoisted(() => ({ kept: [] as unknown[] }));
vi.mock("../src/lib/push/notify.js", async (original) => ({ ...(await original<object>()), notifyParentsOfAlert: pushed, wakeDeviceDetached: () => {} }));
vi.mock("../src/lib/sosDelivery.js", async (original) => ({ ...(await original<object>()), dispatchSosOutOfBandChannels: async () => {} }));
vi.mock("../src/realtime/gateway.js", async (original) => ({ ...(await original<object>()), publishFamilyEvent: async () => {} }));
vi.mock("../src/redis.js", () => ({
  getRedis: () => ({ set: async () => "OK", get: async () => null, del: async () => 1, incrby: async () => 1, expire: async () => 1, publish: async () => 1 }),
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
const { raiseAlertOnce, TAMPER_WHILE_PAUSED } = await import("../src/lib/alerts.js");
const { raiseAppUninstalledAlert } = await import("../src/lib/uninstallAlert.js");
const { runDeviceSilenceCheck } = await import("../src/jobs/deviceSilence.js");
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
const call = async (method: "GET" | "POST" | "PUT", url: string, payload?: object, who: "device" | "parent" = "device") => {
  const claims = who === "device"
    ? { sub: device, deviceId: device, childId: child, familyId: family, role: "device" }
    : { sub: parent, familyId: family, role: "parent" };
  const res = await app.inject({ method, url, payload, headers: { authorization: `Bearer ${app.jwt.sign(claims)}`, "x-test-device": device } });
  return { status: res.statusCode, body: res.body ? res.json() : null };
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
    process.env.ACTIVITY_V2_ENABLED = "1";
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
    await app.register((await import("../src/routes/activityV2.js")).activityV2Routes, { prefix: "/v2/devices" });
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
    redis.kept = [];
    Object.assign(fault, { on: false, asked: 0 });
  });

  afterAll(async () => {
    delete process.env.PLAN_PAUSE_ENABLED;
    delete process.env.ACTIVITY_V2_ENABLED;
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
      await pause();
      const told = await rules();
      expect(told).toMatchObject({ service: "paused", serviceVersion: 5, rulesVersion: 7, alwaysAllowedApps: ["phone"] });
      expect(told.screenTime).toMatchObject({ dailyLimitMinutes: 1440, weekendLimitMinutes: 1440, bedtimeStart: "", bedtimeEnd: "", bedtimeEnabled: false, schoolHoursEnabled: false, schoolHours: { days: [] } });
      expect(told.webFilter).toEqual({ blockedCategories: [], allowedDomains: [], blockedDomains: [], safeSearchEnforced: false, youtubeRestrictedMode: "off" });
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

    // #2484: a family that once had a device can connect another after its trial. Mutant: ask when the device was paired.
    it("and one connected only during the pause, is paused like the others", async () => {
      await pause({ since: ago(3 * DAY) });
      device = (await prisma.device.create({
        data: { childId: child, platform: "android", model: "New phone", osVersion: "15", status: "online", pairedAt: ago(MIN), setupCompletedAt: ago(MIN), lastSeen: ago(MIN) },
      })).id;
      expect(await rules()).toMatchObject({ service: "paused", serviceVersion: 5, screenTime: { dailyLimitMinutes: 1440 }, webFilter: { blockedDomains: [] } });
      await enqueueDeviceCommand(device, "lock");
      const told = await poll();
      expect(told).toContain("unlock");
      expect(told).not.toContain("lock");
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

    describe("whose older commands went wrong", () => {
      const had = (type: string, status: string, age: number, extra: object = {}) => prisma.deviceCommand.create({
        data: { deviceId: device, type, status, createdAt: ago(age), expiresAt: ago(age - DAY), attempts: ["pending", "expired"].includes(status) ? 0 : 1, ackedAt: ["acked", "failed"].includes(status) ? ago(age) : null, ...extra },
      });
      const H = 60 * MIN;
      const release = ["resume_internet", "rules_updated", "unlock"];

      // Codex (osra-security#260, 8242205143). Mutants: count from the service pause; count a "resume" that ran out as done;
      // look at the newest of both types only.
      it.each([
        ["ran out unfetched, still marked pending", [["resume_internet", "pending", 4 * DAY]], release],
        ["ran out unfetched, marked expired", [["resume_internet", "expired", 4 * DAY]], release],
        ["was fetched and never confirmed", [["resume_internet", "delivered", 4 * DAY]], release],
        ["failed long ago", [["resume_internet", "failed", 4 * DAY]], release],
        ["was never sent", [], release],
        ["was confirmed", [["resume_internet", "acked", 4 * DAY]], ["rules_updated", "unlock"]],
        ["was confirmed, and a later one failed", [["resume_internet", "acked", 4 * DAY], ["resume_internet", "failed", 3 * DAY]], ["rules_updated", "unlock"]],
        ["was confirmed before the internet was paused again", [["resume_internet", "acked", 4 * DAY], ["pause_internet", "acked", 3 * DAY]], release],
        // Rather one release too many: the phone may have applied such a pause and only its answer got lost.
        ["was confirmed before a new pause that failed", [["resume_internet", "acked", 4 * DAY], ["pause_internet", "failed", 3 * DAY]], release],
        ["was confirmed before a new pause that ran out", [["resume_internet", "acked", 4 * DAY], ["pause_internet", "expired", 3 * DAY]], release],
        ["was confirmed before a new pause that still waited", [["resume_internet", "acked", 4 * DAY], ["pause_internet", "pending", 60 * MIN]], release],
      ] as [string, [string, string, number][], string[]][])("gets its internet back when the parent's resume %s", async (_name, later, expected) => {
        await had("pause_internet", "acked", 5 * DAY);
        for (const [type, status, age] of later) await had(type, status, age);
        await pause({ since: ago(2 * DAY) });
        expect((await poll()).sort()).toEqual(expected);
        await ackAll();
        expect(await poll()).toEqual([]);
      });

      it.each(["failed", "expired", "pending"])("hears nothing about the internet when that was never paused, though an old resume %s", async (status) => {
        await had("resume_internet", status, 4 * DAY);
        await pause({ since: ago(2 * DAY) });
        expect((await poll()).sort()).toEqual(["rules_updated", "unlock"]);
      });

      it("gets the parent's own resume when that still waits, not a second one", async () => {
        await had("pause_internet", "acked", 5 * DAY);
        await had("resume_internet", "pending", H);
        await pause({ since: ago(MIN) });
        expect((await poll()).filter((type) => type === "resume_internet")).toHaveLength(1);
        expect(await poll()).toEqual([]);
        expect(await prisma.deviceCommand.count({ where: { deviceId: device, type: "resume_internet" } })).toBe(1);
      });

      // Mutants: count a failed one as done for its day; ask again at once; never wait longer; forget the longest wait.
      it.each([
        ["one failed a moment ago", 1, 1, false], ["one failed three minutes ago", 1, 3, true],
        ["three failed, the last seven minutes ago", 3, 7, false], ["three failed, the last nine minutes ago", 3, 9, true],
        ["twelve failed, the last 23 hours ago", 12, 23 * 60, false], ["twelve failed, the last a day ago", 12, 24 * 60 + 1, true],
      ])("is tried again, with a longer wait each time: %s", async (_name, failures, minutes, again) => {
        await had("lock", "acked", 40 * DAY);
        await had("pause_internet", "acked", 40 * DAY);
        await pause({ since: ago(30 * DAY) });
        for (const type of release) for (let i = failures - 1; i >= 0; i--) await had(type, "failed", minutes * MIN + i * DAY, { expiresAt: new Date(Date.now() + DAY) });
        expect((await poll()).sort()).toEqual(again ? release : []);
      });

      it("is not left waiting longer because of older ones that only ran out", async () => {
        await pause({ since: ago(9 * DAY) });
        await had("rules_updated", "acked", 8 * DAY);
        for (const [status, age] of [["failed", 8 * DAY], ["expired", 6 * DAY], ["expired", 4 * DAY], ["failed", 3 * MIN]] as const) await had("unlock", status, age);
        expect(await poll()).toEqual(["unlock"]);
      });

      it("waits its two minutes too when the one that failed was a day old", async () => {
        await pause({ since: ago(9 * DAY) });
        await had("rules_updated", "acked", 8 * DAY);
        await had("unlock", "failed", DAY + MIN, { ackedAt: ago(MIN) });
        expect(await poll()).toEqual([]);
      });

      it.each([["it may still be offered again", 2, false], ["it was offered as often as it may be", 3, true]])("that took a release and never answered gets a new one only once %s", async (_name, attempts, again) => {
        await pause({ since: ago(H) });
        await had("rules_updated", "acked", 30 * MIN);
        const { id } = await had("unlock", "delivered", 30 * MIN, { attempts, deliveredAt: ago(10 * MIN) });
        expect(await poll()).toEqual(["unlock"]);
        expect((await prisma.deviceCommand.findUniqueOrThrow({ where: { id } })).attempts).toBe(3);
        expect(await prisma.deviceCommand.count({ where: { deviceId: device, type: "unlock" } })).toBe(again ? 2 : 1);
      });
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

    describe("its place", () => {
      const sos = () => alert("sos", { metadata: { lat: 25.2, lng: 55.3, accuracyM: 900, takenAt: ago(120 * MIN).toISOString() } });
      const send = (pings: object[], body: object = {}) => call("POST", "/v1/location/ping", { childId: child, deviceId: device, pings, ...body });
      const ping = (lat: number, age: number, extra: object = {}) => ({ childId: child, deviceId: device, lat, lng: 55.4, accuracyM: 8, timestamp: ago(age).toISOString(), ...extra });
      const place = async () => (await prisma.alert.findFirstOrThrow({ where: { familyId: family, category: "sos" } })).metadata;

      it.each([["during a pause", true], ["without one", false]])("becomes the newest one the phone sends afterwards, %s", async (_name, paused) => {
        if (paused) await pause();
        await sos();
        expect((await send([ping(25.7, 20_000), ping(25.9, 1000), ping(25.8, 10_000)])).status).toBe(201);
        expect(await place()).toMatchObject({ lat: 25.9, lng: 55.4, accuracyM: 8 });
        // Only the alert has it: a paused family's places are not kept.
        expect(await prisma.locationPing.count({ where: { childId: child } })).toBe(paused ? 0 : 3);
      });

      it.each([[true, "first"], [true, "last"], [false, "first"], [false, "last"]])("is the good one when a fix from a wrong clock is in the upload (paused %s, the wrong one %s)", async (paused, where) => {
        if (paused) await pause();
        await sos();
        const pings = [ping(25.9, 1000), ping(1, -120_000)];
        expect((await send(where === "first" ? pings.reverse() : pings)).status).toBe(201);
        expect(await place()).toMatchObject({ lat: 25.9, lng: 55.4 });
        expect(await prisma.locationPing.count({ where: { childId: child } })).toBe(paused ? 0 : 2);
      });

      it.each([true, false])("stays when every fix is ahead of the clock (paused %s)", async (paused) => {
        if (paused) await pause();
        await sos();
        expect((await send([ping(1, -120_000), ping(2, -600_000)])).status).toBe(201);
        expect(await place()).toMatchObject({ lat: 25.2, lng: 55.3 });
        expect(await prisma.locationPing.count({ where: { childId: child } })).toBe(paused ? 0 : 2);
      });

      it("isn't taken from before the parents' newest consent", async () => {
        await pause();
        await sos();
        await send([ping(25.9, 1000, { consentPeriod: "an-ended-period" })]);
        expect(await place()).toMatchObject({ lat: 25.2, lng: 55.3 });
      });

      it("isn't moved once a parent has answered the SOS", async () => {
        await pause();
        await sos();
        await prisma.alert.updateMany({ where: { familyId: family }, data: { acknowledged: true } });
        await send([ping(25.9, 1000)]);
        expect(await place()).toMatchObject({ lat: 25.2, lng: 55.3 });
      });

      it("isn't kept anywhere when the paused phone has no open SOS", async () => {
        await pause();
        expect((await send([ping(25.9, 1000)])).body).toEqual({ ping: null, pings: [], count: 0 });
        expect([await prisma.locationPing.count({ where: { childId: child } }), await prisma.alert.count({ where: { familyId: family } })]).toEqual([0, 0]);
        expect(JSON.stringify([await prisma.device.findUnique({ where: { id: device } }), redis.kept])).not.toContain("25.9");
      });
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

  describe("what an app without the pause still sends", () => {
    const at = () => new Date().toISOString();
    const uploads = (): [string, string, object, number][] => [
      ["a message", "/v1/social/scan", { childId: child, deviceId: device, app: "whatsapp", contact: "x", text: "I will kill myself" }, 200],
      ["a search", "/v1/content/search-event", { childId: child, deviceId: device, engine: "google", query: "how to kill myself" }, 200],
      ["a video", "/v1/content/youtube-watch", { childId: child, deviceId: device, videoId: "v", title: "how to kill myself" }, 200],
      ["a place", "/v1/location/ping", { childId: child, deviceId: device, lat: 25.2, lng: 55.3, accuracyM: 5 }, 201],
      ["activity", `/v1/devices/${device}/activity`, { events: [{ ts: at(), type: "call", payload: { number: "1" } }] }, 202],
      ["activity (v2)", `/v2/devices/${device}/activity`, { events: [{ eventId: randomUUID(), ts: at(), type: "lock_period", payload: { startedAt: at(), endedAt: null, attempts: 0, mode: "locked" } }] }, 200],
      ["its apps", `/v1/devices/${device}/apps`, { version: 1, apps: [{ packageId: "a.b", label: "A", isSystem: false }] }, 202],
      ["a blocked site", "/v1/alerts/internal", { childId: child, deviceId: device, severity: "warning", category: "web_threat", title: "T", body: "B" }, 200],
      ["a missing permission", "/v1/alerts/internal", { childId: child, deviceId: device, severity: "critical", category: "tamper", title: "T", body: "B" }, 200],
    ];
    const stored = async () => ({
      messages: await prisma.socialEvent.count({ where: { childId: child } }), places: await prisma.locationPing.count({ where: { childId: child } }),
      activity: await prisma.activityEvent.count({ where: { childId: child } }), apps: await prisma.deviceApp.count({ where: { deviceId: device } }),
      alerts: await prisma.alert.count({ where: { familyId: family } }), scans: await prisma.aiScanUsage.count({ where: { familyId: family } }),
    });

    it("is answered with success and not kept", async () => {
      await pause();
      for (const [name, url, payload, status] of uploads()) {
        expect([name, (await call("POST", url, payload)).status]).toEqual([name, status]);
      }
      expect(await stored()).toEqual({ messages: 0, places: 0, activity: 0, apps: 0, alerts: 0, scans: 0 });
      expect(pushed).not.toHaveBeenCalled();
    });

    it("is kept as always for a family that is not paused", async () => {
      for (const [name, url, payload] of uploads()) expect([name, (await call("POST", url, payload)).status < 300]).toEqual([name, true]);
      const kept = await stored();
      expect(Object.entries(kept).filter(([, count]) => count === 0)).toEqual([]);
    });

    // Mutant: forget the reason, so that a repeat after the pause is stored after all.
    it("is refused for good on the v2 route, also when it is sent again after the pause", async () => {
      const at = new Date().toISOString();
      const eventId = randomUUID();
      const send = () => call("POST", `/v2/devices/${device}/activity`, { events: [{ eventId, ts: at, type: "lock_period", payload: { startedAt: at, endedAt: null, attempts: 0, mode: "locked" } }] });
      const refused = { accepted: 0, results: [{ eventId, outcome: "discarded", reason: "service_paused" }] };
      await pause();
      expect((await send()).body).toEqual(refused);
      await pause({ state: "running", version: 6 });
      expect((await send()).body).toEqual(refused);
      expect(await prisma.activityEvent.count({ where: { childId: child } })).toBe(0);
    });

    // Mutant: give the phone its permission to read previews during a pause.
    it("gets no permission to read message previews", async () => {
      const ask = async () => (await call("POST", "/v1/social/preview-permission", { deviceId: device })).body;
      await prisma.device.update({ where: { id: device }, data: { clientFlavour: "play" } });
      await prisma.family.update({ where: { id: family }, data: { timezone: "Europe/Berlin", timezoneSource: "device" } });
      vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "true");
      expect(await ask()).toMatchObject({ disclosureId: expect.any(String) });
      await pause();
      expect(await ask()).toEqual({ tokens: {}, disclosureId: null });
      vi.unstubAllEnvs();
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

  describe("alerts about the protection itself", () => {
    const agreedLongAgo = () => prisma.consentRecord.updateMany({ where: { childId: child }, data: { grantedAt: ago(30 * DAY) } });
    const silent = () => raiseAlertOnce({ childId: child, familyId: family, deviceId: device, severity: "critical", category: "tamper", title: "Device stopped reporting", body: "B", dedupeKey: "k", metadata: { type: "device_silent" } });
    const shown = () => prisma.alert.count({ where: { familyId: family, heldDuringSetup: false } });

    it("are held during a pause, and the same one is raised after it", async () => {
      await pause();
      await silent();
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

    // During a pause the parents read that SOS still works on this phone. Mutants: hold it; hold it under a key of its own.
    it("tell the parents that OSRA was uninstalled, once, and not again after the pause", async () => {
      const uninstalled = () => raiseAppUninstalledAlert({ deviceId: device, childId: child, familyId: family, childName: "C", model: "Tab A9", signal: "admin_removed_then_silent", discriminator: "d" });
      await pause();
      await uninstalled();
      expect([await shown(), pushed.mock.calls.length]).toEqual([1, 1]);
      await uninstalled();
      await pause({ state: "running", version: 6 });
      await uninstalled();
      expect([await shown(), pushed.mock.calls.length]).toEqual([1, 1]);
    });

    it.each(["device_replaced", "agent_data_cleared"])("tell the parents what happened to a phone although the plan is paused: %s", async (type) => {
      await pause();
      await raiseAlertOnce({ childId: child, familyId: family, deviceId: device, severity: "warning", category: "tamper", title: "T", body: "B", metadata: { type }, dedupeKey: type });
      expect([await shown(), pushed.mock.calls.length]).toEqual([1, 1]);
    });

    it.each(["protection_removed_for_uninstall", "battery_setting_opened", "parent_pin_locked", "battery_exemption_lost", "precise_location_off", "protection_stopped_repeatedly", "tray_pipe_create_failed"])(
      "take from the device what it says only once: %s", async (type) => {
        await pause();
        expect((await alert("tamper", { metadata: { type } })).status).toBe(201);
        expect([await shown(), pushed.mock.calls.length]).toEqual([1, 1]);
      });

    // Mutants: drop the phone's word that Device admin is off; show it; mark a silent phone offline during the pause.
    it("find an uninstall during a pause by the phone's last word, which is not shown itself", async () => {
      await pause();
      expect((await alert("tamper", { metadata: { type: "device_admin_removed" }, dedupeKey: "a" })).status).toBe(201);
      expect(await shown()).toBe(0);
      await agreedLongAgo();
      await prisma.device.update({ where: { id: device }, data: { lastSeen: ago(90 * MIN) } });
      await runDeviceSilenceCheck();
      const rows = await prisma.alert.findMany({ where: { familyId: family, heldDuringSetup: false } });
      expect(rows.map((row) => (row.metadata as { type: string }).type)).toEqual(["app_uninstalled"]);
    });

    it("say after the pause that a phone went silent in it, counted from the new start", async () => {
      await agreedLongAgo();
      await prisma.device.update({ where: { id: device }, data: { lastSeen: ago(DAY) } });
      await pause();
      await runDeviceSilenceCheck();
      expect(await prisma.alert.count({ where: { familyId: family } })).toBe(0);
      await pause({ state: "running", version: 6, since: ago(5 * MIN) });
      await runDeviceSilenceCheck();
      expect(await shown()).toBe(0);
      await pause({ state: "running", version: 6, since: ago(90 * MIN) });
      await runDeviceSilenceCheck();
      const [row] = await prisma.alert.findMany({ where: { familyId: family } });
      expect([(row!.metadata as { type: string }).type, row!.heldDuringSetup]).toEqual(["device_silent", false]);
    });

    it("have a rule for a pause for every type that the phone, the computer and the parents' app know", () => {
      // Whole paths: scripts/check-ci-paths.mjs reads them, so that this test runs when one of these files changes.
      const read = (path: string) => readFileSync(new URL(path, import.meta.url), "utf8");
      const services = "../../../apps/agent-desktop/Services";
      const computer = readdirSync(new URL(services, import.meta.url), { recursive: true, encoding: "utf8" })
        .filter((name) => name.endsWith(".cs")).map((name) => read(`${services}/${name.replaceAll("\\", "/")}`)).join("\n");
      const all = (text: string, pattern: RegExp) => [...text.matchAll(pattern)].map((found) => found[1]!);
      const app = /'tamper' => switch \(tamperType\) \{([\s\S]*?)\n\s+_ =>/.exec(read("../../../apps/parent-app/lib/l10n/l10n.dart"))![1]!;
      const found = {
        parentApp: all(app, /'([a-z_]+)'/g),
        android: [
          ...all(read("../../../apps/child-android/app/src/main/java/com/familyshield/agent/security/TamperAlertWorker.kt"), /const val TYPE_[A-Z_]+ = "([a-z_]+)"/g),
          ...all(read("../../../apps/child-android/app/src/main/java/com/familyshield/agent/security/UninstallAlertNotifier.kt"), /const val TYPE_[A-Z_]+ = "([a-z_]+)"/g),
        ],
        windows: [
          ...all(computer, /PostTamperAlert\("([a-z_]+)"/g),
          ...all(read("../../../apps/agent-desktop/Services/WebFilter/WebFilterService.cs"), /PostTamper\([\s\S]*?, "([a-z_]+)"\)/g),
        ],
      };
      for (const [where, least] of [["parentApp", 30], ["android", 15], ["windows", 5]] as const) expect(found[where].length, where).toBeGreaterThanOrEqual(least);
      expect([...new Set(Object.values(found).flat())].filter((type) => !Object.hasOwn(TAMPER_WHILE_PAUSED, type))).toEqual([]);
    });

    // Mutant: hold every alert of this category, or drop the phone's own report of a new PIN.
    it("still tell the parents that a parent PIN was set, or used, and that OSRA ended for a child", async () => {
      await pause();
      expect((await alert("tamper", { metadata: { type: "parent_pin_set" } })).status).toBe(201);
      for (const type of ["unlocked_by_parent_pin", "consent_withdrawn", "protection_ended", "protection_on_again", "time_zone_check"]) {
        await raiseAlertOnce({ childId: child, familyId: family, deviceId: device, severity: "critical", category: "tamper", title: "T", body: "B", metadata: { type } });
      }
      expect(await shown()).toBe(6);
    });
  });
});
