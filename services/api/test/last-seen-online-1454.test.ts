import { beforeEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock, buildApp, deviceHeader } from "./helpers.js";

vi.mock("../src/db.js", () => ({ prisma: prismaMock }));
vi.mock("../src/redis.js", async () => {
  const { MockRedis } = await import("./helpers.js");
  const redis = new MockRedis();
  return {
    getRedis: () => redis,
    publishJson: vi.fn(async () => undefined),
    setJson: vi.fn(async () => undefined),
    getJson: vi.fn(async () => null),
    setJsonNx: vi.fn(async () => true),
  };
});

import { deviceRoutes } from "../src/routes/devices.js";
import { locationRoutes } from "../src/routes/location.js";
import { LAST_SEEN_REFRESH_MS, touchLastSeen } from "../src/lib/pollCadence.js";

const STALE_103H = () => new Date(Date.now() - 103 * 60 * 60_000);
const FRESH_30S = () => new Date(Date.now() - 30_000);

describe("#1454 item 1: check-ins, command acks, and activity refresh lastSeen & online status", () => {
  beforeEach(() => resetPrismaMock());

  it("flips an offline device back to online on poll even when rules recently touched lastSeen", async () => {
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    const now = new Date("2026-12-03T02:00:00Z");
    await touchLastSeen(
      {
        id: "dev-1",
        status: "offline",
        lastSeen: new Date(now.getTime() - 30_000), // fresh from GET /v1/rules (markOnline: false)
        protectionRemovedAt: null,
      },
      now,
    );

    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    const arg = prismaMock.device.updateMany.mock.calls[0][0];
    expect(arg.where).toMatchObject({ id: "dev-1", status: "offline", protectionRemovedAt: null });
    expect(arg.data).toEqual({ lastSeen: now, status: "online" });
  });

  it("never flips a PIN-removed-protection device (#1422) back to online on poll", async () => {
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    const now = new Date("2026-12-03T02:00:00Z");
    await touchLastSeen(
      {
        id: "dev-1",
        status: "offline",
        lastSeen: new Date(now.getTime() - LAST_SEEN_REFRESH_MS - 10_000),
        protectionRemovedAt: new Date("2026-12-02T10:00:00Z"),
      },
      now,
    );

    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    const arg = prismaMock.device.updateMany.mock.calls[0][0];
    expect(arg.data).toEqual({ lastSeen: now });
    expect(arg.data.status).toBeUndefined();
  });

  it("command ack (e.g. Locate confirmed) refreshes stale lastSeen and flips offline -> online", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "offline",
      lastSeen: STALE_103H(),
      protectionRemovedAt: null,
      child: { familyId: "fam-1" },
    });
    prismaMock.deviceCommand.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.deviceCommand.findUnique.mockResolvedValue({
      id: "cmd-1",
      deviceId: "dev-1",
      type: "locate_now",
      status: "acked",
      payload: {},
      result: { fix: "fresh" },
    });
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/commands/cmd-1/ack",
      headers: deviceHeader(app),
      payload: { status: "ok", detail: { fix: "fresh" } },
    });
    await app.close();

    expect(res.statusCode).toBe(200);
    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    const arg = prismaMock.device.updateMany.mock.calls[0][0];
    expect(arg.where.id).toBe("dev-1");
    expect(arg.data).toMatchObject({ status: "online" });
    expect(arg.data.lastSeen).toBeInstanceOf(Date);
  });

  it("activity heartbeat refreshes stale lastSeen and flips offline -> online", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "offline",
      lastSeen: STALE_103H(),
      protectionRemovedAt: null,
      child: { familyId: "fam-1" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cons-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: new Date(Date.now() + 86_400_000),
    });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", family: { region: "AE" } });
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/activity",
      headers: deviceHeader(app),
      payload: {
        events: [{ type: "app_usage", payload: { app: "YouTube", minutes: 10, live: true } }],
      },
    });
    await app.close();

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    const arg = prismaMock.device.updateMany.mock.calls[0][0];
    expect(arg.where.id).toBe("dev-1");
    expect(arg.data).toMatchObject({ status: "online" });
    expect(arg.data.lastSeen).toBeInstanceOf(Date);
  });

  it("location ping refreshes lastSeen and keeps PIN-removed-protection device offline (#1422)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", family: { region: "AE" } });
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "offline",
      lastSeen: FRESH_30S(),
      protectionRemovedAt: new Date("2026-12-02T10:00:00Z"),
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cons-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: new Date(Date.now() + 86_400_000),
    });
    prismaMock.geofence.findMany.mockResolvedValue([]);
    prismaMock.locationPing.create.mockResolvedValue({
      id: "ping-1",
      childId: "child-1",
      deviceId: "dev-1",
      lat: 25.2,
      lng: 55.27,
      accuracyM: 12,
      timestamp: new Date(),
    });
    prismaMock.device.update.mockResolvedValue({ id: "dev-1" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app),
      payload: { lat: 25.2, lng: 55.27, accuracyM: 12 },
    });
    await app.close();

    expect(res.statusCode).toBe(201);
    expect(prismaMock.device.update).toHaveBeenCalledTimes(1);
    const arg = prismaMock.device.update.mock.calls[0][0];
    expect(arg.data.lastSeen).toBeInstanceOf(Date);
    expect(arg.data.status).toBeUndefined();
  });
});
