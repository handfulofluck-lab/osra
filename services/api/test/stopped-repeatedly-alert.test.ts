import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { signV2 } from "../src/lib/internalAuth.js";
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

/** OSRA was stopped again and again, and protection was away for minutes in total. */
describe("protection_stopped_repeatedly", () => {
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
        ? { id: "dev-1", childId: "child-1", platform: "android", pairedAt: new Date(), setupCompletedAt: new Date(), capabilities: null, internalSecret: encryptSecret(DEVICE_KEY) }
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

  const post = async (change: object = {}) => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const payload = JSON.stringify({
      childId: "child-1", deviceId: "dev-1", severity: "critical", category: "tamper", title: "from the phone", body: "from the phone",
      dedupeKey: "dev-1|protection_stopped_repeatedly|7", metadata: { type: "protection_stopped_repeatedly", note: "from the phone" }, ...change,
    });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload,
      headers: { "content-type": "application/json", ...signV2(DEVICE_KEY, payload, { caller: "device:dev-1" }) },
    });
    await app.close();
    return res;
  };

  /** Mutants: keep the phone's own metadata or text, or drop the body key -> the first test fails. */
  it("names the child in the server's own words", async () => {
    const res = await post();
    expect(res.statusCode, res.body).toBe(201);
    expect(created).toHaveLength(1);
    expect(created[0]).toMatchObject({
      severity: "critical",
      category: "tamper",
      title: "OSRA Kids was closed again and again",
      body: "OSRA Kids was closed several times on Zayd's phone, and protection was off for a few minutes. OSRA Kids starts again by itself.",
      dedupeKey: "dev-1|protection_stopped_repeatedly|7",
      metadata: { type: "protection_stopped_repeatedly", bodyKey: "alertBodyStoppedRepeatedly", bodyParams: { childName: "Zayd" } },
    });
    expect(JSON.stringify(created[0])).not.toContain("from the phone");
  });

  /** Mutant: drop the category from the condition -> an alert of another kind gets these words. */
  it("leaves an alert of another kind alone", async () => {
    const res = await post({ category: "screen_time_exceeded" });
    expect(res.statusCode, res.body).toBe(201);
    expect(created).toHaveLength(1);
    expect(created[0]).toMatchObject({ category: "screen_time_exceeded", title: "from the phone", body: "from the phone" });
    expect(JSON.stringify(created)).not.toContain("alertBodyStoppedRepeatedly");
  });

  it("is one alert when the phone sends it again", async () => {
    prismaMock.alert.findFirst.mockResolvedValue({ id: "alert-1", attemptCount: 1 });
    expect((await post()).statusCode).toBe(200);
    expect(created).toHaveLength(0);
    expect(prismaMock.alert.findFirst).toHaveBeenCalledWith(expect.objectContaining({
      where: expect.objectContaining({ deviceId: "dev-1", category: "tamper", dedupeKey: "dev-1|protection_stopped_repeatedly|7" }),
    }));
  });
});
