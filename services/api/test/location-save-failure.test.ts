import { beforeEach, describe, expect, it, vi } from "vitest";
import { MockRedis, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";
import { liveDeviceKey, revokedDeviceKey } from "../src/lib/deviceRevocation.js";
import { getRedis } from "../src/redis.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const { locationRoutes } = await import("../src/routes/location.js");

const DEVICE = { id: "dev-1", childId: "child-1" };
const CHILD = { id: "child-1", familyId: "fam-1" };
const dbError = (code?: string) => Object.assign(new Error("Invalid `prisma.locationPing.create()` invocation"), code ? { code } : {});

/** A failed save of a position is a temporary fault, unless the device row is really gone. */
describe("POST /v1/location/ping when the position cannot be saved", () => {
  let store: Map<string, string>;

  beforeEach(() => {
    resetPrismaMock();
    store = wireRedisStore();
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.geofence.findMany.mockResolvedValue([]);
  });

  function wireRedisStore(): Map<string, string> {
    const values = new Map<string, string>();
    const redis = getRedis() as unknown as MockRedis;
    redis.publish.mockResolvedValue(1);
    redis.get.mockImplementation(async (key: string) => values.get(key) ?? null);
    redis.set.mockImplementation(async (key: string, value: string) => { values.set(key, value); return "OK"; });
    return values;
  }

  async function upload(times = 1) {
    // With the production guard: it runs first and sees a paired device, as in the real race.
    const app = await buildApp(locationRoutes, "/v1/location", { sessionGuard: true });
    const answers = [];
    for (let i = 0; i < times; i++) {
      answers.push(await app.inject({
        method: "POST",
        url: "/v1/location/ping",
        headers: deviceHeader(app),
        payload: { lat: 40.7128, lng: -74.006, accuracyM: 5, timestamp: "2026-12-24T10:00:00Z" },
      }));
    }
    await app.close();
    return answers;
  }

  // Mutant: one fixed answer for every failure.
  // P2010 is no known outage: rethrowing it into the shared handler gives 400, and a 400 makes a phone drop the batch.
  for (const code of [undefined, "P2010", "P1001", "P1017", "P2024", "P2028"]) {
    it(`one failed write (${code ?? "no code"}) is 503, and the same upload is stored on the next try`, async () => {
      prismaMock.locationPing.create.mockRejectedValueOnce(dbError(code)).mockResolvedValue({ id: "ping-1", timestamp: new Date() });
      const [failed, retried] = await upload(2);
      expect(failed.statusCode).toBe(503);
      expect(failed.json()).toEqual({ error: "temporarily_unavailable" });
      expect(retried.statusCode).toBe(201);
      expect(store.has(revokedDeviceKey("dev-1"))).toBe(false);
    });
  }

  it("a failure while judging the geofences is the same temporary fault", async () => {
    // Mutant: leave the geofence step outside the try (400 from the shared handler).
    prismaMock.geofence.findMany.mockRejectedValue(dbError("P2010"));
    const [res] = await upload();
    expect(res.statusCode).toBe(503);
    expect(prismaMock.locationPing.create).not.toHaveBeenCalled();
  });

  it("a device removed in between is 401 device_revoked", async () => {
    // Mutant: 503 for every failure.
    prismaMock.locationPing.create.mockImplementation(async () => {
      store.delete(liveDeviceKey("dev-1"));
      prismaMock.device.findUnique.mockResolvedValue(null);
      throw dbError("P2003");
    });
    const [res] = await upload();
    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "device_revoked" });
  });

  it("any other fault is 503 even when the device is gone too; the guard answers the next request", async () => {
    // Mutant: ask about the device on every code.
    prismaMock.locationPing.create.mockImplementation(async () => {
      store.delete(liveDeviceKey("dev-1"));
      prismaMock.device.findUnique.mockResolvedValue(null);
      throw dbError("P2010");
    });
    const [failed, next] = await upload(2);
    expect(failed.statusCode).toBe(503);
    expect(next.statusCode).toBe(401);
  });

  it("a refused foreign key alone is not enough: the device is still there, so 503", async () => {
    // Mutant: 401 on P2003 without asking deviceVerdict.
    prismaMock.locationPing.create.mockRejectedValue(dbError("P2003"));
    const [res] = await upload();
    expect(res.statusCode).toBe(503);
  });

  it("a child removed in between, the device still there, is 404 child_not_found", async () => {
    // Mutant: drop the child question (503 for ever: the phone would send these positions again and again).
    prismaMock.locationPing.create.mockImplementation(async () => {
      prismaMock.child.findUnique.mockResolvedValue(null);
      throw dbError("P2003");
    });
    const [res] = await upload();
    expect(res.statusCode).toBe(404);
    expect(res.json()).toEqual({ error: "child_not_found" });
  });

  it("when the device question fails too, the answer is 503", async () => {
    // Mutant: read a failed question as "gone", or let it reach the shared handler (400).
    prismaMock.locationPing.create.mockImplementation(async () => {
      store.delete(liveDeviceKey("dev-1"));
      prismaMock.device.findUnique.mockRejectedValue(dbError("P2010"));
      throw dbError("P2003");
    });
    const [res] = await upload();
    expect(res.statusCode).toBe(503);
    expect(store.has(revokedDeviceKey("dev-1"))).toBe(false);
  });
});
