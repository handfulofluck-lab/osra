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
const dbError = (code?: string) => Object.assign(new Error("Invalid `prisma.locationPing.createManyAndReturn()` invocation"), code ? { code } : {});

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

  const PING = { lat: 40.7128, lng: -74.006, accuracyM: 5, timestamp: "2026-12-24T10:00:00Z" };

  async function upload(times = 1, payload: object = PING) {
    // With the production guard: it runs first and sees a paired device, as in the real race.
    const app = await buildApp(locationRoutes, "/v1/location", { sessionGuard: true });
    const answers = [];
    for (let i = 0; i < times; i++) {
      answers.push(await app.inject({ method: "POST", url: "/v1/location/ping", headers: deviceHeader(app), payload }));
    }
    await app.close();
    return answers;
  }

  // Mutant: one fixed answer for every failure.
  // P2010 is no known outage: rethrowing it into the shared handler gives 400, and a 400 makes a phone drop the batch.
  for (const code of [undefined, "P2010", "P1001", "P1017", "P2024", "P2028"]) {
    it(`one failed write (${code ?? "no code"}) is 503, and the same upload is stored on the next try`, async () => {
      prismaMock.locationPing.createManyAndReturn.mockRejectedValueOnce(dbError(code));
      const [failed, retried] = await upload(2);
      expect(failed.statusCode).toBe(503);
      expect(failed.json()).toEqual({ error: "temporarily_unavailable" });
      expect(retried.statusCode).toBe(201);
      expect(store.has(revokedDeviceKey("dev-1"))).toBe(false);
    });
  }

  it("an upload is saved whole or not at all, so the repeat stores exactly its three positions", async () => {
    // Mutant: one write per position (Codex: one of three writes fails, five rows after the retry).
    const rows: unknown[] = [];
    let writes = 0;
    const write = (data: unknown[]) => {
      if (++writes === 1) throw dbError("P2010");
      rows.push(...data);
      return data;
    };
    prismaMock.locationPing.create.mockImplementation(async ({ data }: { data: unknown }) => write([data])[0]);
    prismaMock.locationPing.createManyAndReturn.mockImplementation(async ({ data }: { data: unknown[] }) => write(data));
    const pings = ["10:00", "10:01", "10:02"].map((time) => ({ ...PING, timestamp: `2026-12-24T${time}:00Z` }));
    const [failed, retried] = await upload(2, { pings });
    expect([failed.statusCode, retried.statusCode]).toEqual([503, 201]);
    expect(retried.json().count).toBe(3);
    expect(rows).toHaveLength(3);
  });

  describe("with a place that has a routine", () => {
    beforeEach(() => {
      prismaMock.geofence.findMany.mockResolvedValue([{
        id: "fence-1", childId: "child-1", label: "School", lat: PING.lat, lng: PING.lng, radiusM: 150,
        notifyOnEnter: true, notifyOnExit: true, routineId: "routine-school",
      }]);
      prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.72, lng: -74.006, timestamp: new Date("2026-12-24T09:55:00Z") });
      prismaMock.alert.create.mockResolvedValue({ id: "alert-1" });
      prismaMock.device.findMany.mockResolvedValue([DEVICE]);
      prismaMock.ruleSet.findUnique.mockResolvedValue({
        id: "rs-1",
        childId: "child-1",
        dailyLimitMinutes: 180,
        weekendLimitMinutes: 300,
        bedtimeStart: "21:00",
        bedtimeEnd: "07:00",
        schoolHoursStart: "08:00",
        schoolHoursEnd: "15:00",
        schoolDays: [1, 2, 3, 4, 5],
        blockedCategories: ["pornography"],
        allowedDomains: [],
        blockedDomains: [],
        safeSearchEnforced: true,
        appRules: [],
        routines: [{ id: "routine-school", name: "School" }],
        alwaysAllowedApps: [],
        bonusMinutesToday: 0,
        socialMonitoring: {},
        contactAllowlist: [],
        updatedAt: "2026-09-16T00:00:00.000Z",
      });
    });
    const routinePushes = () => prismaMock.deviceCommand.create.mock.calls
      .filter(([{ data }]: [{ data: { type: string } }]) => data.type === "rules_updated").length;

    it("two failed saves, then a good one: one alert and one routine push", async () => {
      // Mutant: judge before the save (three alerts, three pushes).
      prismaMock.locationPing.createManyAndReturn
        .mockRejectedValueOnce(dbError("P2010")).mockRejectedValueOnce(dbError("P2010"));
      const answers = await upload(3);
      expect(answers.map((res) => res.statusCode)).toEqual([503, 503, 201]);
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
      expect(routinePushes()).toBe(1);
    });

    it("the crossing is judged against the position before the upload", async () => {
      // Mutant: read the previous position after the save. It is then the upload itself and no arrival is seen.
      prismaMock.locationPing.createManyAndReturn.mockImplementation(async ({ data }: { data: Array<{ timestamp: Date }> }) => {
        prismaMock.locationPing.findFirst.mockResolvedValue(data[0]);
        return data;
      });
      await upload();
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    });

    for (const code of ["P1008", "P2034"]) {
      it(`a temporary fault of the alert (${code}) is 503, and the repeat stores the position and one alert`, async () => {
        // Mutants: 201 here; leave P2034 out. The save is undone together with the alert
        // (location-freshness-db.test.ts), so a phone that is told 201 would throw away positions the server does not have.
        prismaMock.alert.create.mockRejectedValueOnce(dbError(code));
        const answers = await upload(2);
        expect(answers.map((res) => res.statusCode)).toEqual([503, 201]);
        expect(prismaMock.alert.create).toHaveBeenCalledTimes(2);
        expect(routinePushes()).toBe(1);
      });
    }

    it("an alert that can never be stored costs neither the position nor the routine", async () => {
      // Mutants: throw every fault (503 for good); skip the routine together with the alert (0 pushes).
      prismaMock.alert.create.mockRejectedValue(dbError("P2004"));
      const [res] = await upload();
      expect(res.statusCode).toBe(201);
      expect(res.json().count).toBe(1);
      expect(routinePushes()).toBe(1);
    });

    it("when the connection is gone after the alert's fault, nothing is confirmed", async () => {
      // Mutant: swallow a failed way back to the savepoint (201 for positions that are not saved).
      prismaMock.alert.create.mockRejectedValue(dbError("P2004"));
      prismaMock.$executeRaw.mockImplementation(async (sql: TemplateStringsArray) => {
        if (sql.join("").startsWith("ROLLBACK TO")) throw dbError("P2010");
        return 0;
      });
      const [res] = await upload();
      expect(res.statusCode).toBe(503);
    });
  });

  it("when the places cannot be read, nothing is saved and the answer is 503", async () => {
    // Mutant: read them outside the try (400 from the shared handler).
    prismaMock.geofence.findMany.mockRejectedValue(dbError("P2010"));
    const [res] = await upload();
    expect(res.statusCode).toBe(503);
    expect(prismaMock.locationPing.createManyAndReturn).not.toHaveBeenCalled();
  });

  it("a device removed in between is 401 device_revoked", async () => {
    // Mutant: 503 for every failure.
    prismaMock.locationPing.createManyAndReturn.mockImplementation(async () => {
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
    prismaMock.locationPing.createManyAndReturn.mockImplementation(async () => {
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
    prismaMock.locationPing.createManyAndReturn.mockRejectedValue(dbError("P2003"));
    const [res] = await upload();
    expect(res.statusCode).toBe(503);
  });

  it("a child removed in between, the device still there, is 404 child_not_found", async () => {
    // Mutant: drop the child question (503 for ever: the phone would send these positions again and again).
    prismaMock.locationPing.createManyAndReturn.mockImplementation(async () => {
      prismaMock.child.findUnique.mockResolvedValue(null);
      throw dbError("P2003");
    });
    const [res] = await upload();
    expect(res.statusCode).toBe(404);
    expect(res.json()).toEqual({ error: "child_not_found" });
  });

  it("when the device question fails too, the answer is 503", async () => {
    // Mutant: read a failed question as "gone", or let it reach the shared handler (400).
    prismaMock.locationPing.createManyAndReturn.mockImplementation(async () => {
      store.delete(liveDeviceKey("dev-1"));
      prismaMock.device.findUnique.mockRejectedValue(dbError("P2010"));
      throw dbError("P2003");
    });
    const [res] = await upload();
    expect(res.statusCode).toBe(503);
    expect(store.has(revokedDeviceKey("dev-1"))).toBe(false);
  });
});
