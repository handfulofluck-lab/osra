import { beforeEach, describe, expect, it, vi } from "vitest";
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

/** #624: who may register and confirm an update. What happens then is in `computer-update-624-db.test.ts`. */
const updateId = "3f0a4c2e-7b1d-4c55-9a86-0d1c2b3a4f5e";
const CALLS = [
  { url: "/v1/devices/dev-1/update-start", payload: { updateId, build: 7 } },
  { url: "/v1/devices/dev-1/update-confirmed", payload: { updateId } },
];
const NOW = new Date("2026-12-29T08:00:00.000Z");
const device = (over: Record<string, unknown> = {}) =>
  ({ id: "dev-1", childId: "child-1", platform: "windows", pairedAt: NOW, child: { familyId: "fam-1" }, ...over });
const wrote = () => prismaMock.computerUpdate.upsert.mock.calls.length + prismaMock.computerUpdate.updateMany.mock.calls.length;

describe("POST /v1/devices/:id/update-start and /update-confirmed (#624)", () => {
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.$transaction.mockImplementation(async (run: (tx: typeof prismaMock) => unknown) => run(prismaMock));
    prismaMock.device.findUnique.mockResolvedValue(device());
    prismaMock.computerUpdate.findUnique.mockResolvedValue(null);
    prismaMock.computerUpdate.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
  });

  it("takes both from the computer itself", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    for (const call of CALLS) expect((await app.inject({ method: "POST", headers: deviceHeader(app), ...call })).statusCode).toBe(204);
    expect(prismaMock.computerUpdate.upsert).toHaveBeenCalledTimes(1);
    expect(prismaMock.computerUpdate.updateMany).toHaveBeenCalledTimes(1);
  });

  // Mutants: take `requireDeviceRole` or `requireOwnDevice` from a route.
  it("refuses a parent and another computer of the family", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => device({ id: where.id }));
    for (const { url, payload } of CALLS) {
      expect((await app.inject({ method: "POST", url, headers: authHeader(app), payload })).statusCode).toBe(403);
      expect((await app.inject({ method: "POST", url: url.replace("dev-1", "dev-2"), headers: deviceHeader(app), payload })).statusCode).toBe(403);
    }
    expect(wrote()).toBe(0);
  });

  it("refuses a body that isn't exactly the agreed one", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const [start, confirm] = CALLS;
    for (const payload of [{}, { updateId }, { updateId: "7", build: 7 }, { updateId, build: 0 }, { ...start.payload, startedAt: NOW.toISOString() }]) {
      expect((await app.inject({ method: "POST", url: start.url, headers: deviceHeader(app), payload })).statusCode).toBe(400);
    }
    for (const payload of [{}, { updateId: "7" }, { updateId, build: 7 }]) {
      expect((await app.inject({ method: "POST", url: confirm.url, headers: deviceHeader(app), payload })).statusCode).toBe(400);
    }
    expect(wrote()).toBe(0);
  });

  it("refuses a phone, and an id that was confirmed already", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.computerUpdate.findUnique.mockResolvedValue({ deviceId: "dev-1", updateId, build: 7, startedAt: NOW, confirmedAt: NOW, alertedAt: null });
    const ended = await app.inject({ method: "POST", headers: deviceHeader(app), ...CALLS[0] });
    expect([ended.statusCode, ended.json().error]).toEqual([409, "update_already_confirmed"]);
    prismaMock.device.findUnique.mockResolvedValue(device({ platform: "android" }));
    const phone = await app.inject({ method: "POST", headers: deviceHeader(app), ...CALLS[0] });
    expect([phone.statusCode, phone.json().error]).toEqual([409, "not_a_windows_computer"]);
    expect(wrote()).toBe(0);
  });

  // Mutants: refuse the update while protection is off; store it all the same.
  it("with protection off the computer may update, and nothing is stored", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.consentRecord.findFirst.mockResolvedValue(null);
    expect((await app.inject({ method: "POST", headers: deviceHeader(app), ...CALLS[0] })).statusCode).toBe(204);
    expect(wrote()).toBe(0);
  });
});
