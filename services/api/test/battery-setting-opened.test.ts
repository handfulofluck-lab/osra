import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { hasUninstallPrecursor } from "../src/jobs/deviceSilence.js";
import { adminPauseHourKey, adminPauseKey } from "../src/lib/batterySettingOpened.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { setPushProviders, type PushProvider } from "../src/lib/push/notify.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DEVICE_KEY = "b".repeat(64);
const SERVER_KEY = "a".repeat(32);
const MINUTE = 60_000;

/** ADR-0098: the parent PIN opened OSRA's battery setting on a phone where Android greyed it out. */
describe("battery_setting_opened", () => {
  const created: Array<Record<string, unknown>> = [];
  const store = new Map<string, { value: string; args: unknown[] }>();
  let redis: MockRedis;

  beforeEach(() => {
    resetPrismaMock();
    created.length = 0;
    store.clear();
    process.env.INTERNAL_HMAC_SECRET = SERVER_KEY;
    redis = getRedis() as unknown as MockRedis;
    redis.set.mockImplementation(async (...all: unknown[]) => {
      const [key, value, ...args] = all as [string, string, ...unknown[]];
      if (args.includes("NX") && store.has(key)) return null;
      store.set(key, { value, args });
      return "OK";
    });
    redis.get.mockImplementation(async (key: string) => store.get(key)?.value ?? null);
    redis.publish.mockResolvedValue(1);
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      where.id === "dev-1"
        ? { id: "dev-1", childId: "child-1", platform: "android", pairedAt: new Date(), setupCompletedAt: null, capabilities: null, internalSecret: encryptSecret(DEVICE_KEY) }
        : null,
    );
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Zayd", family: { timezone: "Asia/Dubai" } });
    prismaMock.alert.findFirst.mockImplementation(async ({ where }: { where: { dedupeKey?: string } }) =>
      created.find((row) => where.dedupeKey !== undefined && row.dedupeKey === where.dedupeKey) ?? null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const row = { id: `alert-${created.length + 1}`, createdAt: new Date(), lastActivityAt: new Date(), ...data };
      created.push(row);
      return row;
    });
    prismaMock.parent.findMany.mockResolvedValue([]);
  });

  const post = async (
    ago: number | string | undefined,
    { key = DEVICE_KEY, caller = "device:dev-1", use = "1", change = {}, details = {} }: { key?: string; caller?: string; use?: string; change?: object; details?: object } = {},
  ) => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const payload = JSON.stringify({
      childId: "child-1", deviceId: "dev-1", severity: "info", category: "tamper", title: "from the phone", body: "from the phone",
      dedupeKey: `dev-1|battery_setting_opened|${use}`,
      metadata: { type: "battery_setting_opened", note: "from the phone", ...(ago === undefined ? {} : { openedAgoMs: String(ago) }), ...details },
      ...change,
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload,
      headers: { "content-type": "application/json", ...signV2(key, payload, { caller }) },
    });
    await app.close();
    return res;
  };

  /** Mutant: hold it during setup, or keep the phone's own text. */
  it("tells the parent at once in the server's own words, also while the setup is still open", async () => {
    const before = Date.now();
    const res = await post(30_000);
    expect(res.statusCode, res.body).toBe(201);
    expect(created[0]).toMatchObject({
      severity: "warning",
      title: "OSRA's battery setting was opened",
      body: "The parent PIN was used on your child's device to change OSRA's battery setting. Device admin, which protects OSRA from being removed, is off until the last step is done. If you or another parent didn't do this, check the device.",
      dedupeKey: "dev-1|battery_setting_opened|1",
      metadata: { type: "battery_setting_opened", bodyKey: "alertBodyBatterySettingOpened", bodyParams: {} },
    });
    const openedAt = Date.parse((created[0].metadata as { openedAt: string }).openedAt);
    expect(openedAt).toBeGreaterThanOrEqual(before - 30_000);
    expect(openedAt).toBeLessThanOrEqual(Date.now() - 30_000);
    expect(JSON.stringify(created[0])).not.toContain("from the phone");
  });

  /** Mutant: take the type out of `isCriticalPrefsBypassAlert`. */
  it("reaches a parent who switched pushes off", async () => {
    const sent: string[] = [];
    const fcm: PushProvider = { platform: "android", canWakeDevices: true, send: async (token) => { sent.push(token); return { ok: true }; } };
    setPushProviders([fcm]);
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", pushEnabled: false, dailyEmail: false, weeklyEmail: false, emails: [] });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "owner-1", sessionVersion: 1 }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-1", parentId: "owner-1", token: "tok-owner", platform: "android", sessionVersion: 1 },
    ]);
    expect((await post(0)).statusCode).toBe(201);
    await vi.waitFor(() => expect(sent).toEqual(["tok-owner"]));
    setPushProviders([]);
  });

  /** Mutant: drop a guard -> somebody else could keep "A permission is missing" quiet. */
  it("takes it only from the child's phone and only as a tamper alert", async () => {
    expect((await post(0, { key: SERVER_KEY, caller: "ai-engine" })).json()).toEqual({ error: "battery_setting_opened_device_only" });
    expect((await post(0, { change: { category: "screen_time_exceeded" } })).json()).toEqual({ error: "battery_setting_opened_requires_tamper" });
    expect(created).toHaveLength(0);
    expect([...store.keys()].filter((key) => key.startsWith("admin_pause"))).toEqual([]);
  });

  /** Mutant: count the 10 minutes from the arrival. */
  it("counts the 10 minutes from the event", async () => {
    await post(4 * MINUTE);
    expect(store.get(adminPauseKey("dev-1"))?.args).toEqual(["PX", 6 * MINUTE]);
    expect(store.get(adminPauseHourKey("dev-1"))?.args).toEqual(["EX", 3600, "NX"]);
  });

  /** Mutant: treat an unknown time as "now". */
  it.each([
    ["missing", undefined], ["negative", -1], ["a word", "now"], ["empty", ""], ["not whole", 1.5], ["10 minutes old", 10 * MINUTE], ["a day old", 1440 * MINUTE],
  ])("a time that is %s starts no pause, and the alert is still sent", async (_name, ago) => {
    expect((await post(ago)).statusCode).toBe(201);
    expect(created).toHaveLength(1);
    expect(store.has(adminPauseKey("dev-1"))).toBe(false);
    // It didn't use up the hour either.
    expect(store.has(adminPauseHourKey("dev-1"))).toBe(false);
  });

  /** Mutant: start the pause from the wall clock, or leave the time of the event out. */
  it("after a restart the time is only shown", async () => {
    const before = Date.now();
    await post(undefined, { details: { eventAgoMs: String(5 * MINUTE) } });
    const openedAt = Date.parse((created[0].metadata as { openedAt: string }).openedAt);
    expect(openedAt).toBeGreaterThanOrEqual(before - 5 * MINUTE);
    expect(openedAt).toBeLessThanOrEqual(Date.now() - 5 * MINUTE);
    expect([...store.keys()].filter((key) => key.startsWith("admin_pause"))).toEqual([]);
  });

  /** Mutant: drop the hour, or join the second alert with the first. */
  it("starts one pause per hour, and every opening has its own alert", async () => {
    await post(0);
    store.delete(adminPauseKey("dev-1")); // the first pause is over
    expect((await post(0, { use: "2" })).statusCode).toBe(201);
    expect(created).toHaveLength(2);
    expect(store.has(adminPauseKey("dev-1"))).toBe(false);
  });

  /** Mutant: start the pause for a repeat. After an hour a repeat would open a new one. */
  it("a repeat of the same alert starts nothing", async () => {
    await post(0);
    store.clear();
    expect((await post(0)).statusCode).toBe(200);
    expect(created).toHaveLength(1);
    expect([...store.keys()].filter((key) => key.startsWith("admin_pause"))).toEqual([]);
  });

  it("without Redis the alert is sent and nothing is paused", async () => {
    redis.set.mockRejectedValue(new Error("redis unreachable (test)"));
    expect((await post(0)).statusCode).toBe(201);
    expect(created).toHaveLength(1);
  });

  /** Mutant: take the type out of the list -> five minutes instead of one. */
  it("a phone that goes quiet after it is asked after one minute whether OSRA is still there", async () => {
    const client = { alert: { findMany: vi.fn(async () => [{ deviceId: "dev-1", metadata: { type: "battery_setting_opened" } }]) } } as never;
    expect(await hasUninstallPrecursor("dev-1", new Date(), client)).toBe(true);
  });
});
