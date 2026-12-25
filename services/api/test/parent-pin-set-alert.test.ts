import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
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

/** The phone reports that its first parent PIN was set although it was connected before. */
describe("parent_pin_set", () => {
  const created: Array<Record<string, unknown>> = [];

  beforeEach(() => {
    resetPrismaMock();
    created.length = 0;
    process.env.INTERNAL_HMAC_SECRET = SERVER_KEY;
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");
    redis.get.mockResolvedValue(null);
    redis.publish.mockResolvedValue(1);
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      where.id === "dev-1"
        ? { id: "dev-1", childId: "child-1", platform: "android", pairedAt: new Date(), setupCompletedAt: null, capabilities: null, internalSecret: encryptSecret(DEVICE_KEY) }
        : null,
    );
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Zayd", family: { timezone: "Asia/Dubai" } });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const row = { id: "alert-1", createdAt: new Date(), lastActivityAt: new Date(), ...data };
      created.push(row);
      return row;
    });
    prismaMock.parent.findMany.mockResolvedValue([]);
  });

  const post = async (key: string, caller: string, change: object = {}) => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const payload = JSON.stringify({
      childId: "child-1", deviceId: "dev-1", severity: "info", category: "tamper", title: "from the phone", body: "from the phone",
      dedupeKey: "dev-1|parent_pin_set|1", metadata: { type: "parent_pin_set", pin: "from the phone" }, ...change,
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload,
      headers: { "content-type": "application/json", ...signV2(key, payload, { caller }) },
    });
    await app.close();
    return res;
  };

  /** Mutant: keep the phone's own metadata or text -> "from the phone" is stored. */
  it("tells the parent in the server's own words, also while the setup is still open", async () => {
    const res = await post(DEVICE_KEY, "device:dev-1");
    expect(res.statusCode, res.body).toBe(201);
    expect(created).toHaveLength(1);
    expect(created[0]).toMatchObject({
      deviceId: "dev-1",
      severity: "warning",
      category: "tamper",
      title: "A parent PIN was set",
      body: "A parent PIN was set in OSRA Kids on Zayd's phone. If no parent did this, change the PIN.",
      dedupeKey: "dev-1|parent_pin_set|1",
      metadata: { type: "parent_pin_set", bodyKey: "alertBodyParentPinSet", bodyParams: { childName: "Zayd" } },
    });
    expect(JSON.stringify(created[0])).not.toContain("from the phone");
  });

  /** Mutant: take the type out of `isCriticalPrefsBypassAlert` -> nobody is told. */
  it("reaches a parent who switched pushes off", async () => {
    const sent: string[] = [];
    const fcm: PushProvider = { platform: "android", canWakeDevices: true, send: async (token) => { sent.push(token); return { ok: true }; } };
    setPushProviders([fcm]);
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", pushEnabled: false, dailyEmail: false, weeklyEmail: false, emails: [] });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "owner-1", sessionVersion: 1 }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-1", parentId: "owner-1", token: "tok-owner", platform: "android", sessionVersion: 1 },
    ]);
    expect((await post(DEVICE_KEY, "device:dev-1")).statusCode).toBe(201);
    await vi.waitFor(() => expect(sent).toEqual(["tok-owner"]));
    setPushProviders([]);
  });

  /** Mutant: drop a guard -> another service, or an alert of another kind, could use a push that is never muted. */
  it("takes it only from the child's phone and only as a tamper alert", async () => {
    expect((await post(SERVER_KEY, "ai-engine")).statusCode).toBe(403);
    const other = await post(DEVICE_KEY, "device:dev-1", { category: "screen_time_exceeded" });
    expect(other.json()).toEqual({ error: "parent_pin_set_requires_tamper" });
    expect(created).toHaveLength(0);
  });
});
