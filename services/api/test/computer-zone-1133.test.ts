import { beforeEach, describe, expect, it, vi } from "vitest";
import { askedZone, computerZoneQuestion, knownZone, zoneToFollow, type ComputerZoneState } from "../src/lib/computerZone.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/** #1133: the question about a computer's time zone, without a database. The rows with one are in `-db.test.ts`. */
const NOW = new Date("2026-12-26T08:00:00.000Z");
const state = (over: Partial<ComputerZoneState> = {}): ComputerZoneState => ({
  currentZone: "Asia/Tokyo", followedZone: "Asia/Dubai", chosenZone: null, previousZone: null, keptAgainst: [], ...over,
});
const FAMILY = { timezone: "Asia/Dubai", timezoneSource: "parent" };

describe("the question about a computer's time zone (#1133)", () => {
  it("takes only zones of its own list, under one name each", () => {
    expect(knownZone("Asia/Dubai")).toBe("Asia/Dubai");
    expect(knownZone("Asia/Calcutta")).toBe("Asia/Kolkata");
    expect(knownZone("Asia/Kolkata")).toBe("Asia/Kolkata");
    expect(knownZone("America/Argentina/Buenos_Aires")).toBe("America/Argentina/Buenos_Aires");
    expect(knownZone("Etc/UTC")).toBe("UTC");
    expect(knownZone("Etc/GMT+11")).toBe("Etc/GMT+11");
    for (const bad of ["+04:00", "Mars/Base", "Arabian Standard Time", "", "x".repeat(65), 4, null, { zone: "Asia/Dubai" }]) {
      expect(knownZone(bad)).toBeNull();
    }
  });

  it("asks only about another clock that no parent has said keep to", () => {
    expect(askedZone(state(), NOW)).toBe("Asia/Tokyo");
    expect(askedZone(state({ currentZone: "Asia/Dubai" }), NOW)).toBeNull();
    // The same clock all year: no bedtime moves.
    expect(askedZone(state({ currentZone: "Asia/Muscat" }), NOW)).toBeNull();
    // The same clock in winter only.
    expect(askedZone(state({ followedZone: "Africa/Cairo", currentZone: "Africa/Johannesburg" }), NOW)).toBe("Africa/Johannesburg");
    expect(askedZone(state({ keptAgainst: ["Asia/Tokyo"] }), NOW)).toBeNull();
    expect(askedZone(state({ keptAgainst: ["Asia/Tokyo"], currentZone: "Europe/London" }), NOW)).toBe("Europe/London");
  });

  it("goes by a parent's answer before what the computer says it follows", () => {
    expect(zoneToFollow(state({ chosenZone: "Asia/Tokyo" }))).toBe("Asia/Tokyo");
    expect(askedZone(state({ chosenZone: "Asia/Tokyo" }), NOW)).toBeNull();
  });

  it("shows the family's own city where Windows has one zone for several countries, and answers about the reported one", () => {
    const kuwait = { timezone: "Asia/Kuwait", timezoneSource: "parent" };
    expect(computerZoneQuestion(state({ followedZone: "Asia/Riyadh" }), kuwait, NOW))
      .toEqual({ asked: "Asia/Tokyo", now: "Asia/Tokyo", follows: "Asia/Kuwait", nowOffset: 540, followsOffset: 180 });
    expect(computerZoneQuestion(state({ followedZone: "Asia/Tokyo", currentZone: "Asia/Riyadh" }), kuwait, NOW))
      .toEqual({ asked: "Asia/Riyadh", now: "Asia/Kuwait", follows: "Asia/Tokyo", nowOffset: 180, followsOffset: 540 });
    expect(computerZoneQuestion(state({ followedZone: "Asia/Riyadh" }), { timezone: "Asia/Kuwait", timezoneSource: "default" }, NOW)?.follows)
      .toBe("Asia/Riyadh");
    expect(computerZoneQuestion(state({ currentZone: "Asia/Dubai" }), FAMILY, NOW)).toBeNull();
    expect(computerZoneQuestion(null, FAMILY, NOW)).toBeNull();
  });

  // Mutants: send whole hours; the offset of winter all year; the two the wrong way round.
  it("sends today's offset of both zones, also with a quarter of an hour and in summer time", () => {
    expect(computerZoneQuestion(state({ currentZone: "Asia/Kathmandu", followedZone: "Asia/Ho_Chi_Minh" }), FAMILY, NOW))
      .toMatchObject({ nowOffset: 345, followsOffset: 420 });
    const london = state({ currentZone: "Europe/London" });
    expect(computerZoneQuestion(london, FAMILY, NOW)).toMatchObject({ nowOffset: 0, followsOffset: 240 });
    expect(computerZoneQuestion(london, FAMILY, new Date("2026-07-01T08:00:00.000Z"))).toMatchObject({ nowOffset: 60, followsOffset: 240 });
  });

  // Mutants: no way back after "keep"; the line stays when the clocks agree again.
  it("after keep it only says that the clocks differ, and nothing once they agree", () => {
    const kept = { keptAgainst: ["Asia/Tokyo"] };
    expect(computerZoneQuestion(state(kept), FAMILY, NOW)).toEqual({ asked: "Asia/Tokyo", now: "Asia/Tokyo", follows: "Asia/Dubai", nowOffset: 540, followsOffset: 240, kept: true });
    expect(computerZoneQuestion(state({ ...kept, currentZone: "Europe/London" }), FAMILY, NOW)).not.toHaveProperty("kept");
    expect(computerZoneQuestion(state({ ...kept, currentZone: "Asia/Dubai" }), FAMILY, NOW)).toBeNull();
    expect(computerZoneQuestion(state({ currentZone: "Asia/Muscat", keptAgainst: ["Asia/Muscat"] }), FAMILY, NOW)).toBeNull();
  });
});

describe("POST /v1/devices/:id/time-zone-answer (#1133)", () => {
  const url = "/v1/devices/dev-1/time-zone-answer";
  const payload = { answer: "use", zone: "Asia/Tokyo" };
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", platform: "windows", pairedAt: NOW, child: { familyId: "fam-1" } });
  });

  // Mutant: take the permission from the route.
  it("refuses a parent who may not change the rules, and the computer itself", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "guardian", permissions: ["alerts"] });
    expect((await app.inject({ method: "POST", url, headers: authHeader(app), payload })).statusCode).toBe(403);
    expect((await app.inject({ method: "POST", url, headers: deviceHeader(app), payload })).statusCode).toBeGreaterThanOrEqual(401);
    expect(prismaMock.computerZone.update).not.toHaveBeenCalled();
    expect(prismaMock.computerZone.upsert).not.toHaveBeenCalled();
  });

  // Mutant: drop `model: "device"` from the family check.
  it("refuses a computer of another family", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-9", platform: "windows", pairedAt: NOW, child: { familyId: "fam-9" } });
    expect((await app.inject({ method: "POST", url, headers: authHeader(app), payload })).statusCode).toBeGreaterThanOrEqual(403);
    expect(prismaMock.computerZone.update).not.toHaveBeenCalled();
  });

  it("refuses anything but the two answers", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    for (const bad of [{}, { answer: "later", zone: "Asia/Tokyo" }, { answer: "use" }, { ...payload, follows: "Asia/Tokyo" }]) {
      expect((await app.inject({ method: "POST", url, headers: authHeader(app), payload: bad })).statusCode).toBe(400);
    }
  });
});
