import { readdirSync, readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/** #2484: with `PAIRING_NEEDS_PLAN=true` a new device is connected only for a family with a plan, a trial or a grant,
 * or with a device it already has. The parent's Allow asks again: `pairing.test.ts`. */
const DAY = 86_400_000;
const purchase = (over: Record<string, unknown> = {}) => ({
  familyId: "fam-1", source: "google_play", productId: "family.monthly", storeRefHash: "a".repeat(64), status: "active",
  expiresAt: new Date(Date.now() + DAY), endedAt: null, autoRenews: true, lastVerifiedAt: new Date(Date.now() - DAY), cause: "verify", ...over,
});
const ended = purchase({ status: "expired", expiresAt: new Date(Date.now() - 3 * DAY), endedAt: new Date(Date.now() - 3 * DAY) });
const WAYS = [
  { url: "/v1/devices/pair", payload: { childId: "child-1" } },
  { url: "/v1/devices/register", payload: { childId: "child-1", platform: "android", model: "test", osVersion: "15" } },
];

async function connect(way: (typeof WAYS)[number]) {
  const app = await buildApp(deviceRoutes, "/v1/devices");
  const res = await app.inject({ method: "POST", url: way.url, headers: authHeader(app), payload: way.payload });
  await app.close();
  return res;
}

beforeEach(() => {
  resetPrismaMock();
  vi.stubEnv("PAIRING_NEEDS_PLAN", "true");
  (getRedis() as unknown as MockRedis).set.mockReset().mockResolvedValue("OK");
  prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
  prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", timezone: "UTC" });
  prismaMock.familyPurchase.findMany.mockResolvedValue([]);
  prismaMock.familyPurchase.count.mockResolvedValue(0);
  prismaMock.device.count.mockResolvedValue(0);
  prismaMock.device.create.mockResolvedValue({ id: "dev-1", childId: "child-1" });
});
afterEach(() => vi.unstubAllEnvs());

describe.each(WAYS)("connecting a device through $url", (way) => {
  it("P1 is refused without a plan and after one has ended, and nothing is created", async () => {
    // Mutant: drop the check from this route.
    for (const rows of [[], [ended]]) {
      prismaMock.familyPurchase.findMany.mockResolvedValue(rows);
      const res = await connect(way);
      expect(res.statusCode).toBe(402);
      expect(res.json()).toEqual({ error: "plan_required" });
    }
    expect((getRedis() as unknown as MockRedis).set).not.toHaveBeenCalled();
    expect(prismaMock.device.create).not.toHaveBeenCalled();
  });

  it("P2 works with a store plan, a grant and a running trial", async () => {
    // Mutant: refuse whenever the switch is on, or accept store purchases only.
    for (const row of [purchase(), purchase({ source: "grant", autoRenews: false }), purchase({ source: "trial", autoRenews: false })]) {
      prismaMock.familyPurchase.findMany.mockResolvedValue([row]);
      expect((await connect(way)).statusCode).toBe(201);
    }
  });

  it("P3 works without a plan while the switch is not exactly true", async () => {
    // Mutant: any value turns it on, or it is on by default.
    for (const value of ["", "false", "1"]) {
      vi.stubEnv("PAIRING_NEEDS_PLAN", value);
      expect((await connect(way)).statusCode, value).toBe(201);
    }
    expect(prismaMock.familyPurchase.findMany).not.toHaveBeenCalled();
  });

  it("P4 works after the plan has ended for a family with a connected device, so a phone that was reset comes back", async () => {
    // Mutants: drop the device count; count a device that never answered.
    prismaMock.familyPurchase.findMany.mockResolvedValue([ended]);
    prismaMock.device.count.mockResolvedValue(1);
    expect((await connect(way)).statusCode).toBe(201);
    expect(prismaMock.device.count).toHaveBeenCalledWith({ where: { child: { familyId: "fam-1" }, pairedAt: { not: null } } });
  });

  it("P5 works past the paid end while the store has not said that the plan is over", async () => {
    // Mutant: trust our own date. The renewal notice may be lost (#815).
    prismaMock.familyPurchase.findMany.mockResolvedValue([purchase({ expiresAt: ended.expiresAt })]);
    prismaMock.familyPurchase.count.mockImplementation(async ({ where }: any) =>
      where.familyId === "fam-1" && where.source?.notIn.includes("trial") && where.source.notIn.includes("grant") && where.status.in?.includes("active") ? 1 : 0);
    expect((await connect(way)).statusCode).toBe(201);
  });

  it("P6 starts the free days for an account from before the trial", async () => {
    // Mutant: refuse a family that never had a trial while the trial is on.
    vi.stubEnv("FREE_TRIAL", "own");
    prismaMock.familyPurchase.createMany.mockImplementation(async ({ data }: any) => {
      prismaMock.familyPurchase.findMany.mockResolvedValue(data);
      return { count: 1 };
    });
    expect((await connect(way)).statusCode).toBe(201);
    expect(prismaMock.familyPurchase.createMany).toHaveBeenCalledTimes(1);
  });
});

it("P7 only the three steps of connecting a device ask for a plan", () => {
  // Mutant: ask it anywhere else. Removing a device, alerts, SOS, export and deletion must work without one (#2484).
  const root = new URL("../src/", import.meta.url);
  const asking = readdirSync(root, { recursive: true, encoding: "utf8" })
    .filter((file) => file.endsWith(".ts"))
    .flatMap((file) => {
      const calls = readFileSync(new URL(file.replaceAll("\\", "/"), root), "utf8").match(/mayConnectDevice\(/g) ?? [];
      return calls.length ? [[file.replaceAll("\\", "/"), calls.length]] : [];
    });
  expect(asking.sort()).toEqual([["lib/planGate.ts", 1], ["routes/devices.ts", 3]]);
});
