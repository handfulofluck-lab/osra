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

  it("location ping refreshes lastSeen and keeps PIN-removed-protection device offline even when marker commits concurrently (osra-security#115)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", family: { region: "AE" } });
    // Earlier auth read still saw protectionRemovedAt: null, but PIN removal committed before the write.
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "online",
      lastSeen: FRESH_30S(),
      protectionRemovedAt: null,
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
    prismaMock.device.updateMany
      .mockResolvedValueOnce({ count: 0 }) // conditional online write matched 0 rows (protectionRemovedAt is set in DB)
      .mockResolvedValueOnce({ count: 1 }); // timestamp-only fallback

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app),
      payload: { lat: 25.2, lng: 55.27, accuracyM: 12 },
    });
    await app.close();

    expect(res.statusCode).toBe(201);
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(2);
    expect(prismaMock.device.updateMany.mock.calls[0][0]).toMatchObject({
      where: { id: "dev-1", protectionRemovedAt: null },
      data: { lastSeen: expect.any(Date), status: "online" },
    });
    expect(prismaMock.device.updateMany.mock.calls[1][0]).toEqual({
      where: { id: "dev-1" },
      data: { lastSeen: expect.any(Date) },
    });
  });

  it("location ping never fails open to online when the device DB write throws (osra-security#115)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", family: { region: "AE" } });
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "offline",
      lastSeen: FRESH_30S(),
      protectionRemovedAt: null,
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
    prismaMock.device.updateMany.mockRejectedValueOnce(new Error("db connection lost"));

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app),
      payload: { lat: 25.2, lng: 55.27, accuracyM: 12 },
    });
    await app.close();

    expect(res.statusCode).toBe(201);
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.device.updateMany.mock.calls[0][0].where).toMatchObject({
      id: "dev-1",
      protectionRemovedAt: null,
    });
  });

  it("touchLastSeen stale heartbeat gates online on protectionRemovedAt: null at write time and refreshes timestamp only on concurrent PIN removal (osra-security#115)", async () => {
    prismaMock.device.updateMany
      .mockResolvedValueOnce({ count: 0 }) // concurrent PIN removal set protectionRemovedAt before write
      .mockResolvedValueOnce({ count: 1 }); // timestamp-only fallback
    const now = new Date("2026-12-03T02:00:00Z");
    await touchLastSeen(
      {
        id: "dev-1",
        status: "online",
        lastSeen: new Date(now.getTime() - LAST_SEEN_REFRESH_MS - 10_000),
        protectionRemovedAt: null, // stale request snapshot
      },
      now,
    );

    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(2);
    expect(prismaMock.device.updateMany.mock.calls[0][0]).toMatchObject({
      where: { id: "dev-1", protectionRemovedAt: null },
      data: { lastSeen: now, status: "online" },
    });
    expect(prismaMock.device.updateMany.mock.calls[1][0]).toMatchObject({
      where: { id: "dev-1", protectionRemovedAt: { not: null } },
      data: { lastSeen: now },
    });
    expect(prismaMock.device.updateMany.mock.calls[1][0].data.status).toBeUndefined();
  });

  it("POST /:id/apps gates online on protectionRemovedAt: null inside the transaction rather than trusting the earlier snapshot (osra-security#115)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "online",
      protectionRemovedAt: null, // stale snapshot before concurrent PIN removal
      child: { familyId: "fam-1" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cons-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: new Date(Date.now() + 86_400_000),
    });
    prismaMock.device.update.mockResolvedValue({ id: "dev-1" });
    prismaMock.device.updateMany.mockResolvedValue({ count: 0 });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/apps",
      headers: deviceHeader(app),
      payload: { version: 1, apps: [] },
    });
    await app.close();

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.device.update.mock.calls[0][0].data.status).toBeUndefined();
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: "dev-1", protectionRemovedAt: null },
      data: { status: "online" },
    });
  });

  it("POST /:id/telemetry gates status online on write-time protectionRemovedAt: null when PIN removal commits after the read (osra-security#115)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "online",
      protectionRemovedAt: null, // stale snapshot before concurrent PIN removal
      child: { familyId: "fam-1" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cons-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: new Date(Date.now() + 86_400_000),
    });
    prismaMock.device.update.mockResolvedValue({ id: "dev-1" });
    prismaMock.device.updateMany.mockResolvedValue({ count: 0 }); // concurrent removal set protectionRemovedAt in DB

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 75 },
    });
    await app.close();

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.device.update.mock.calls[0][0].data.status).toBeUndefined();
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: "dev-1", protectionRemovedAt: null },
      data: { status: "online" },
    });
  });

  it("POST /:id/telemetry with Device Admin granted clears an earlier removal only via CAS on priorRemovedAt so a newer removal wins (osra-security#115)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const olderRemoval = new Date("2026-12-02T09:00:00.000Z");
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "offline",
      protectionRemovedAt: olderRemoval,
      child: { familyId: "fam-1" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cons-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: new Date(Date.now() + 86_400_000),
    });
    prismaMock.device.update.mockResolvedValue({ id: "dev-1" });
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: {
        batteryPct: 80,
        capabilities: {
          client: { app: "child-android", version: "0.5.0", build: 50, flavour: "full" },
          grants: {
            accessibility: "granted",
            usage_access: "granted",
            overlay: "granted",
            device_admin: "granted",
            web_filter: "granted",
            location: "granted",
            private_dns: "granted",
            battery: "granted",
            usb_debugging: "granted",
            notification_listener: "granted",
          },
          features: { lock_screen: "ready", location: "ready" },
        },
      },
    });
    await app.close();

    expect(res.statusCode).toBe(202);
    // Unconditional metadata update must NOT clear protectionRemovedAt or set status online.
    expect(prismaMock.device.update.mock.calls[0][0].data.status).toBeUndefined();
    expect(prismaMock.device.update.mock.calls[0][0].data.protectionRemovedAt).toBeUndefined();
    // Conditional CAS write requires protectionRemovedAt === olderRemoval so any newer removal wins.
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: {
        id: "dev-1",
        protectionRemovedAt: olderRemoval,
        OR: [
          { protectionRemovedReason: null },
          { protectionRemovedReason: { not: "unpaired_by_parent_pin" } },
          { protectionRemovedAt: { lte: expect.any(Date) } },
        ],
      },
      data: { status: "online", protectionRemovedAt: null, protectionRemovedReason: null },
    });
  });

  it("POST /:id/telemetry with stale protectionRemovedAt guards status offline on protectionRemovedAt: { not: null } so a newer recovery stays online (osra-security#115)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const staleRemoval = new Date("2026-12-02T09:00:00.000Z");
    // Request read the stale removal marker before a concurrent Device Admin re-grant cleared it.
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-1",
      childId: "child-1",
      status: "offline",
      protectionRemovedAt: staleRemoval,
      child: { familyId: "fam-1" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cons-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: new Date(Date.now() + 86_400_000),
    });
    prismaMock.device.update.mockResolvedValue({ id: "dev-1" });
    // Concurrent recovery already cleared protectionRemovedAt to null in DB -> conditional offline write matches 0 rows.
    prismaMock.device.updateMany.mockResolvedValue({ count: 0 });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 62 },
    });
    await app.close();

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.update).toHaveBeenCalledTimes(1);
    expect(prismaMock.device.update.mock.calls[0][0].data.status).toBeUndefined();
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: "dev-1", protectionRemovedAt: { not: null } },
      data: { status: "offline" },
    });
  });
});
