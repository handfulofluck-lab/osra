import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { SETUP_WINDOW_MS, protectionOffAt, setupIncompleteDue } from "../src/lib/deviceSetup.js";
import { runDeviceSetupCheck } from "../src/lib/deviceSetupTransitions.js";
import type { Capabilities } from "../src/lib/capabilities.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const DEVICE = { id: "dev-1", childId: "child-1", child: { familyId: "fam-1", displayName: "Alex" } };

const START = new Date("2026-11-26T01:00:00.000Z");
const AFTER_WINDOW = new Date(START.getTime() + SETUP_WINDOW_MS + 1);

const ALL_REQUIRED = {
  accessibility: "granted",
  usage_access: "granted",
  overlay: "granted",
  device_admin: "granted",
  web_filter: "granted",
  location: "granted",
  private_dns: "granted", battery: "granted",
} as const;

function android(grants: Capabilities["grants"]): Capabilities {
  return {
    client: { app: "child-android", version: "0.2.0", build: 42, flavour: "full" },
    grants,
    features: {},
  };
}

describe("#1419 protection removed with the parent PIN — route", () => {
  beforeEach(() => {
    resetPrismaMock();
  });

  it("records a parent_pin removal against the device and takes it off the online list (204)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    const at = "2026-12-02T09:15:00.000Z";

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: deviceHeader(app),
      payload: { reason: "parent_pin", at },
    });

    expect(res.statusCode).toBe(204);
    expect(prismaMock.device.update).toHaveBeenCalledWith({
      where: { id: "dev-1" },
      data: {
        protectionRemovedAt: new Date(at),
        protectionRemovedReason: "parent_pin",
        status: "offline",
      },
    });
    await app.close();
  });

  it("refuses any reason other than parent_pin, and writes nothing (400)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);

    // An unauthorised removal must not be able to wear the authorised label: `tamper` and
    // `data_cleared` stay what they are — an alert, not a suppression.
    for (const reason of ["tamper", "data_cleared", "device_admin", ""]) {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/protection-removed",
        headers: deviceHeader(app),
        payload: { reason, at: "2026-12-02T09:15:00.000Z" },
      });
      expect(res.statusCode).toBe(400);
    }
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses a malformed instant, and writes nothing (400)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);

    for (const at of ["yesterday", "2026-12-02", 42]) {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/protection-removed",
        headers: deviceHeader(app),
        payload: { reason: "parent_pin", at },
      });
      expect(res.statusCode).toBe(400);
    }
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses a report from before this row's pairing (osra-security#112)", async () => {
    // A re-pair is a new Device row; a queued event from the old enrollment arrives under the new
    // credentials with an instant before `pairedAt`. It must not silence the new enrollment's notice.
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, pairedAt: new Date("2026-12-02T09:00:00.000Z") });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: deviceHeader(app),
      payload: { reason: "parent_pin", at: "2026-12-02T08:59:59.000Z" },
    });

    expect(res.statusCode).toBe(400);
    expect(res.json()).toEqual({ error: "protection_removal_before_pairing" });
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("accepts a report at or after this row's pairing, and on a pending row with no anchor", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, pairedAt: new Date("2026-12-02T09:00:00.000Z") });

    const atPair = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: deviceHeader(app),
      payload: { reason: "parent_pin", at: "2026-12-02T09:00:00.000Z" },
    });
    expect(atPair.statusCode).toBe(204);

    // A pending row (no accepted request yet, `pairedAt` null) has no anchor to bind against.
    prismaMock.device.update.mockClear();
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, pairedAt: null });
    const pending = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: deviceHeader(app),
      payload: { reason: "parent_pin", at: "2026-12-02T08:00:00.000Z" },
    });
    expect(pending.statusCode).toBe(204);
    expect(prismaMock.device.update).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("refuses a device token for another device, and a parent token (403)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);
    const payload = { reason: "parent_pin", at: "2026-12-02T09:15:00.000Z" };

    const sibling = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: deviceHeader(app, { deviceId: "dev-9", childId: "child-1", familyId: "fam-1" }),
      payload,
    });
    expect(sibling.statusCode).toBe(403);

    const parent = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: authHeader(app),
      payload,
    });
    expect(parent.statusCode).toBe(403);

    expect(prismaMock.device.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("refuses a device token whose family does not own the device (403)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, child: { familyId: "fam-2" } });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/protection-removed",
      headers: deviceHeader(app),
      payload: { reason: "parent_pin", at: "2026-12-02T09:15:00.000Z" },
    });
    expect(res.statusCode).toBe(403);
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("#1419 protection removed — telemetry keeps it off the online list", () => {
  beforeEach(() => {
    resetPrismaMock();
  });

  it("stores status offline while the record stands and Device Admin is still missing", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const removedAt = new Date("2026-12-02T09:15:00.000Z");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, protectionRemovedAt: removedAt });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 66, capabilities: android({ ...ALL_REQUIRED, device_admin: "missing" }) },
    });

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: "dev-1", protectionRemovedAt: { not: null } },
      data: { status: "offline" },
    });
    // The record is not cleared while the admin stays gone, and metadata update never writes status.
    const updateData = prismaMock.device.update.mock.calls.at(-1)?.[0]?.data as Record<string, unknown>;
    expect(updateData).not.toHaveProperty("status");
    expect(updateData).not.toHaveProperty("protectionRemovedAt", null);
    expect(updateData.status).toBeUndefined();
    await app.close();
  });

  it("Device Admin granted again ends the suppression: status online and the record is cleared via CAS", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const removedAt = new Date("2026-12-02T09:15:00.000Z");
    prismaMock.device.findUnique.mockResolvedValue({ ...DEVICE, protectionRemovedAt: removedAt });

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 66, capabilities: android(ALL_REQUIRED) },
    });

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: {
          id: "dev-1",
          protectionRemovedAt: removedAt,
          OR: [
            { protectionRemovedReason: null },
            { protectionRemovedReason: { not: "unpaired_by_parent_pin" } },
            { protectionRemovedAt: { lte: expect.any(Date) } },
          ],
        },
        data: expect.objectContaining({ status: "online", protectionRemovedAt: null, protectionRemovedReason: null }),
      }),
    );
    await app.close();
  });

  it("a phone with no removal record is still online via conditional write-time guard", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue(DEVICE);

    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-1/telemetry",
      headers: deviceHeader(app),
      payload: { batteryPct: 40, capabilities: android({ ...ALL_REQUIRED, device_admin: "missing" }) },
    });

    expect(res.statusCode).toBe(202);
    expect(prismaMock.device.update).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { id: "dev-1" },
        data: expect.not.objectContaining({ status: "online" }),
      }),
    );
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({
      where: { id: "dev-1", protectionRemovedAt: null },
      data: { status: "online" },
    });
    await app.close();
  });
});

describe("#1419 protection removed — setup-incomplete suppression", () => {
  function device(overrides: Record<string, unknown> = {}) {
    return {
      id: "dev-1",
      pairedAt: START,
      setupCompletedAt: null,
      capabilities: android({ ...ALL_REQUIRED, device_admin: "missing" }),
      ...overrides,
    };
  }

  it("suppresses the setup-incomplete reminder while a removal record stands", () => {
    expect(setupIncompleteDue(device({ protectionRemovedAt: START }), AFTER_WINDOW)).toBe(false);
    expect(setupIncompleteDue(device({ protectionRemovedAt: new Date(START.getTime() + 60_000) }), AFTER_WINDOW)).toBe(false);
  });

  it("does not depend on the phone's clock: a record before pairedAt still suppresses (Ahmed finding 3)", () => {
    // A phone whose clock was behind when it paired would fail a `record >= pairedAt` comparison even
    // though the removal happened after the pairing. The record's existence is the rule; re-pairing
    // deletes the row (unpair is a delete), so a new phone cannot inherit it.
    expect(setupIncompleteDue(device({ protectionRemovedAt: new Date(START.getTime() - 3_600_000) }), AFTER_WINDOW)).toBe(false);
  });

  it("a phone with no record keeps the reminder", () => {
    expect(setupIncompleteDue(device(), AFTER_WINDOW)).toBe(true);
  });

  it("the 30-minute sweep reads the record and stays quiet for it (Ahmed finding 2)", async () => {
    prismaMock.device.findMany.mockResolvedValue([
      {
        id: "dev-1",
        childId: "child-1",
        platform: "android",
        model: "Pixel 7a",
        pairedAt: START,
        setupCompletedAt: null,
        capabilities: android({ ...ALL_REQUIRED, device_admin: "missing" }),
        protectionRemovedAt: new Date(START.getTime() + 1_000),
        child: { familyId: "fam-1", displayName: "Alex" },
      },
    ]);
    expect(await runDeviceSetupCheck(AFTER_WINDOW)).toEqual({ checked: 1, alerted: [] });
    // The select must actually carry the field, or the sweep reads undefined and alerts again.
    expect(prismaMock.device.findMany).toHaveBeenCalledWith(
      expect.objectContaining({ select: expect.objectContaining({ protectionRemovedAt: true }) }),
    );
  });

  it("protectionOffAt is the one rule the telemetry writer uses", () => {
    const record = new Date("2026-12-02T09:15:00.000Z");
    expect(protectionOffAt(record, false)).toBe(true);
    expect(protectionOffAt(record, true)).toBe(false);
    expect(protectionOffAt(null, false)).toBe(false);
    expect(protectionOffAt(undefined, true)).toBe(false);
  });
});
