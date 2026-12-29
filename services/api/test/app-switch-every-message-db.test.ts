import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { fileURLToPath } from "node:url";
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "./helpers.js";

/**
 * The parent's switch for an app decides for every message a phone uploads, however the phone read it: before the
 * check of the message and again before the alert. Through the real route, on real PostgreSQL. Made-up words only.
 */
const databaseUrl = process.env.OSRA_TEST_DATABASE_URL;
const SCHEMA = "app_switch_scan";
if (process.env.OSRA_REQUIRE_DATABASE_TESTS === "1" && !databaseUrl) {
  throw new Error("OSRA_TEST_DATABASE_URL is required when OSRA_REQUIRE_DATABASE_TESTS=1");
}
const target = databaseUrl ? new URL(databaseUrl) : undefined;
if (target && (!["127.0.0.1", "localhost", "::1"].includes(target.hostname) ||
    !/^\/osra_test_[a-z0-9_]+$/.test(target.pathname) || target.password)) {
  throw new Error("The app switch tests require a dedicated, trust-only osra_test_* database on loopback");
}
if (target) target.searchParams.set("schema", SCHEMA);
const schemaUrl = target?.toString() ?? "";

vi.mock("../src/db.js", async () => {
  const { PrismaClient } = await import("@prisma/client");
  return { prisma: new PrismaClient({ datasources: { db: { url: schemaUrl || "postgresql://postgres@127.0.0.1:5432/osra_test_unused" } } }) };
});
const store = vi.hoisted(() => new Map<string, { value: string; until: number }>());
vi.mock("../src/redis.js", () => {
  const read = (key: string) => {
    const entry = store.get(key);
    return entry && entry.until > Date.now() ? entry.value : null;
  };
  const write = (key: string, value: string, seconds: number) => {
    store.set(key, { value, until: Date.now() + seconds * 1000 });
  };
  return {
    getRedis: () => ({
      get: async (key: string) => read(key),
      set: async (key: string, value: string, _ex: string, seconds: number, mode?: string) => {
        if ((mode === "NX" && read(key) !== null) || (mode === "XX" && read(key) === null)) return null;
        write(key, value, seconds);
        return "OK";
      },
      del: async (key: string) => (store.delete(key) ? 1 : 0),
      eval: async (script: string, _keys: number, key: string, ...args: string[]) => {
        if (script.includes("LRANGE")) { write(key, args[1]!, Number(args[2])); return []; }
        if (script.includes("'DEL'")) return read(key) === args[0] && store.delete(key) ? 1 : 0;
        return 1;
      },
      lrange: async () => [],
      publish: async () => 1,
    }),
    publishJson: vi.fn(async () => undefined), getJson: vi.fn(async () => null),
    setJson: vi.fn(async () => undefined), setJsonNx: vi.fn(async () => undefined),
  };
});

const { prisma } = await import("../src/db.js");
const { signV2 } = await import("../src/lib/internalAuth.js");
const { socialRoutes } = await import("../src/routes/social.js");
const { setPushProviders } = await import("../src/lib/push/notify.js");
const describeDatabase = databaseUrl ? describe.sequential : describe.skip;

const INSULT = "you are a loser";
const OFF = { ok: false, reason: "social_monitoring_disabled" };

describeDatabase("the parent's switch for an app is asked for every message", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;
  let childId: string;
  let device: { id: string; secret: string };
  let pushes = 0;
  /** What the AI engine is asked, and what happens while it thinks. */
  let asked = 0;
  let meanwhile: () => Promise<unknown> = async () => undefined;

  const post = (payload: unknown, edition: string) => {
    const raw = JSON.stringify(payload);
    return app.inject({
      method: "POST", url: "/v1/social/scan", payload: raw,
      headers: {
        "content-type": "application/json", "x-device-id": device.id,
        "x-osra-client": `child-android/1.2.0+2510 (${edition})`, ...signV2(device.secret, raw),
      },
    });
  };
  const item = (over: Record<string, unknown> = {}) => ({
    childId, deviceId: device.id, app: "telegram", contact: "Lina", text: INSULT, source: "screen", ...over,
  });
  const send = async (over: Record<string, unknown> = {}, edition = "full") => {
    const res = await post({ items: [item(over)] }, edition);
    expect(res.statusCode, res.body).toBe(200);
    return res.json().results[0];
  };
  const setMap = (socialMonitoring: unknown) =>
    prisma.ruleSet.update({ where: { childId }, data: { socialMonitoring: socialMonitoring as object } });
  const stored = async () => ({
    lines: await prisma.socialEvent.count({ where: { childId } }),
    alerts: await prisma.alert.count({ where: { childId } }),
    pushes,
  });
  const NOTHING = { lines: 0, alerts: 0, pushes: 0 };
  const ONE = { lines: 1, alerts: 1, pushes: 1 };

  beforeAll(async () => {
    vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
    vi.stubEnv("INTERNAL_HMAC_SECRET", "app-switch-test");
    vi.stubEnv("AI_ENGINE_URL", "http://ai.invalid");
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`);
    const pnpm = process.platform === "win32" ? "pnpm.cmd" : "pnpm";
    await promisify(execFile)(pnpm, ["exec", "prisma", "migrate", "deploy"], {
      cwd: fileURLToPath(new URL("..", import.meta.url)),
      env: { ...process.env, DATABASE_URL: schemaUrl },
      shell: process.platform === "win32",
      maxBuffer: 4 * 1024 * 1024,
    });
    app = await buildApp(socialRoutes, "/v1/social");
  }, 120_000);

  afterAll(async () => {
    setPushProviders(null);
    await app?.close();
    vi.unstubAllEnvs();
    await prisma.$executeRawUnsafe(`DROP SCHEMA IF EXISTS "${SCHEMA}" CASCADE`).catch(() => undefined);
    await prisma.$disconnect();
  });

  beforeEach(async () => {
    store.clear();
    asked = 0;
    await prisma.aiScanUsage.deleteMany();
    meanwhile = async () => undefined;
    // The engine is away, so the local word list decides. That is enough to reach the alert.
    vi.stubGlobal("fetch", vi.fn(async () => {
      asked += 1;
      await meanwhile();
      throw new Error("engine away");
    }));
    const family = await prisma.family.create({ data: { name: "App switch test", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" } });
    const owner = await prisma.parent.create({
      data: { familyId: family.id, email: `${crypto.randomUUID()}@example.invalid`, passwordHash: "not-a-login", displayName: "Owner", role: "owner" },
    });
    await prisma.parentPushToken.create({ data: { parentId: owner.id, token: crypto.randomUUID(), platform: "android" } });
    const child = await prisma.child.create({ data: { familyId: family.id, displayName: "Synthetic", birthYear: 2015 } });
    childId = child.id;
    await prisma.consentRecord.create({ data: { childId, parentId: owner.id, method: "sms_plus", jurisdiction: "OTHER" } });
    await prisma.ruleSet.create({ data: { childId, blockedCategories: [], allowedDomains: [], blockedDomains: [], socialMonitoring: { telegram: true } } });
    const secret = `device-key-${crypto.randomUUID()}`;
    const row = await prisma.device.create({ data: { childId, platform: "android", model: "Synthetic", osVersion: "13", internalSecret: secret, clientFlavour: "full" } });
    device = { id: row.id, secret };
    pushes = 0;
    setPushProviders([{ platform: "android", send: async () => { pushes += 1; return { ok: true }; } }]);
  });
  afterEach(() => vi.unstubAllGlobals());

  it("checks and reports a message while the app is on", async () => {
    expect(await send()).toMatchObject({ ok: true, flagged: true });
    expect({ ...(await stored()), asked }).toEqual({ ...ONE, asked: 1 });
  });

  it.each([
    ["Full, read from the screen", "full", { source: "screen" }],
    ["Full, read from a notification", "full", { source: "notification" }],
    ["Full, without a source", "full", { source: undefined }],
    ["Play, read from the screen", "play", { source: "screen" }],
  ])("refuses it for good when the app is off: %s", async (_name, edition, over) => {
    await prisma.device.update({ where: { id: device.id }, data: { clientFlavour: edition } });
    await setMap({ telegram: false });
    expect(await send(over, edition)).toEqual(OFF);
    const single = await post(item(over), edition);
    expect([single.statusCode, single.json()]).toEqual([403, { error: "social_monitoring_disabled" }]);
    expect({ ...(await stored()), asked }).toEqual({ ...NOTHING, asked: 0 });
    expect(await prisma.aiScanUsage.count()).toBe(0);
  });

  it("stores and reports nothing when the app goes off while the message is being checked", async () => {
    meanwhile = () => setMap({ telegram: false });
    expect(await send({ eventId: crypto.randomUUID() })).toEqual(OFF);
    expect({ ...(await stored()), asked }).toEqual({ ...NOTHING, asked: 1 });
    // The upload is given back, so nothing keeps the phone's ID.
    expect(await prisma.uploadReceipt.count({ where: { deviceId: device.id } })).toBe(0);
  });

  it("holds an SMS to its switch in the same moment", async () => {
    await setMap({ sms: true });
    meanwhile = () => setMap({ sms: false });
    expect(await send({ app: "sms", source: "sms" })).toEqual(OFF);
    expect(await stored()).toEqual(NOTHING);
  });

  it("checks messages again after the app went off and on", async () => {
    await setMap({ telegram: false });
    expect(await send()).toEqual(OFF);
    await setMap({ telegram: true });
    expect(await send({ text: `${INSULT} again` })).toMatchObject({ ok: true, flagged: true });
    expect(await stored()).toEqual(ONE);
  });

  it.each([
    ["no stored choice for this app", { whatsapp: false }],
    ["an empty map", {}],
    ["an app name nobody knows", { telegram: false }, "newchat"],
  ])("counts as on: %s", async (_name, map, name = "telegram") => {
    await setMap(map);
    expect(await send({ app: name })).toMatchObject({ ok: true, flagged: true });
    expect(await stored()).toEqual(ONE);
  });

  it("counts as on for a child without rules", async () => {
    await prisma.ruleSet.delete({ where: { childId } });
    expect(await send()).toMatchObject({ ok: true, flagged: true });
    expect(await stored()).toEqual(ONE);
  });

  it.each([
    ["a list instead of a map", ["telegram"]],
    ["a word instead of on or off", { telegram: "yes" }],
  ])("counts as off: %s", async (_name, map) => {
    await setMap(map);
    expect(await send()).toEqual(OFF);
    expect(await stored()).toEqual(NOTHING);
  });

  it.each([
    [{ x: false }, "twitter"], [{ twitter: false }, "x"], [{ twitter: false, x: true }, "twitter"], [{ telegram: false }, " Telegram "],
  ])("knows an app by all its names: %j, %s", async (map, name) => {
    await setMap(map);
    expect(await send({ app: name })).toEqual(OFF);
    expect(await stored()).toEqual(NOTHING);
  });

  describe.each(["twitter", "x"])("a damaged choice under the old name of X, asked as %s", (name) => {
    it.each([["no"], ["true"], [1], [null], [{}]])("counts as off: %j", async (value) => {
      await setMap({ x: value });
      expect(await send({ app: name })).toEqual(OFF);
      expect({ ...(await stored()), asked }).toEqual({ ...NOTHING, asked: 0 });
      expect(await prisma.aiScanUsage.count()).toBe(0);
    });

    it("stores and reports nothing when it is damaged while the message is being checked", async () => {
      await setMap({ x: true });
      meanwhile = () => setMap({ x: "no" });
      expect(await send({ app: name })).toEqual(OFF);
      expect({ ...(await stored()), asked }).toEqual({ ...NOTHING, asked: 1 });
    });

    it("the new name decides when both are stored", async () => {
      await setMap({ twitter: true, x: "no" });
      expect(await send({ app: name })).toMatchObject({ ok: true, flagged: true });
    });
  });

  it("decides each message of a batch by its own app", async () => {
    await setMap({ telegram: false, whatsapp: true });
    const res = await post({ items: [item(), item({ app: "whatsapp" })] }, "full");
    expect(res.json().results).toEqual([OFF, expect.objectContaining({ ok: true, flagged: true })]);
    expect({ ...(await stored()), asked }).toEqual({ ...ONE, asked: 1 });
    expect(await prisma.socialEvent.findFirst({ where: { childId } })).toMatchObject({ app: "whatsapp" });
  });
});
