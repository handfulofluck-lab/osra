import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import {
  deviceDisplayName,
  MAX_DEVICE_DISPLAY_NAME_LENGTH,
  validateDeviceDisplayName,
} from "../src/lib/deviceDisplayName.js";
import { authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const PAIRED_DEVICE = {
  id: "dev-1",
  childId: "child-1",
  platform: "android",
  model: "Pixel 7a",
  displayName: null as string | null,
  osVersion: "14",
  status: "online",
  batteryPct: 82,
  lastSeen: new Date("2026-12-07T09:00:00.000Z"),
  pairedAt: new Date("2026-12-01T09:00:00.000Z"),
  internalSecret: "secret-should-be-stripped",
  pushToken: "tok-should-be-stripped",
  deviceFingerprint: "fp-should-be-stripped",
  updateChannel: null,
  child: { id: "child-1", familyId: "fam-1", displayName: "Alex" },
};

describe("deviceDisplayName helper (#1574)", () => {
  it("resolves custom displayName when set and falls back to model otherwise", () => {
    expect(deviceDisplayName({ displayName: "Kids tablet", model: "Pixel 7a" })).toBe("Kids tablet");
    expect(deviceDisplayName({ displayName: "  هاتف المدرسة  ", model: "Redmi 23124RN87G" })).toBe("هاتف المدرسة");
    expect(deviceDisplayName({ displayName: null, model: "Pixel 7a" })).toBe("Pixel 7a");
    expect(deviceDisplayName({ displayName: "   ", model: "Pixel 7a" })).toBe("Pixel 7a");
    expect(deviceDisplayName({ displayName: null, model: "" }, "device")).toBe("device");
  });

  it("validates trimming, 1..30 grapheme limit, emoji/Arabic, control chars, and model normalization", () => {
    expect(validateDeviceDisplayName("  Kids tablet  ", "Pixel 7a")).toEqual({ ok: true, value: "Kids tablet" });
    expect(validateDeviceDisplayName("هاتف المدرسة 📱", "Pixel 7a")).toEqual({ ok: true, value: "هاتف المدرسة 📱" });
    expect(validateDeviceDisplayName(null, "Pixel 7a")).toEqual({ ok: true, value: null });
    expect(validateDeviceDisplayName("Pixel 7a", "Pixel 7a")).toEqual({ ok: true, value: null });
    expect(validateDeviceDisplayName("   ", "Pixel 7a")).toEqual({ ok: false, code: "empty" });
    expect(validateDeviceDisplayName("a".repeat(MAX_DEVICE_DISPLAY_NAME_LENGTH), "Pixel 7a")).toEqual({
      ok: true,
      value: "a".repeat(MAX_DEVICE_DISPLAY_NAME_LENGTH),
    });
    expect(validateDeviceDisplayName("a".repeat(MAX_DEVICE_DISPLAY_NAME_LENGTH + 1), "Pixel 7a")).toEqual({
      ok: false,
      code: "too_long",
    });
    expect(validateDeviceDisplayName("Line1\nLine2", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Spoof\u202Ename", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Mark\u200Ename", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Mark\u200Fname", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Mark\u061Cname", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Zero\u200Bwidth", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Bom\uFEFFname", "Pixel 7a")).toEqual({ ok: false, code: "invalid_chars" });
    expect(validateDeviceDisplayName("Family 👨‍👩‍👧", "Pixel 7a")).toEqual({ ok: true, value: "Family 👨‍👩‍👧" });
  });
});

describe("PATCH /v1/devices/:id — Rename device (#1574)", () => {
  let app: Awaited<ReturnType<typeof buildApp>>;

  beforeEach(async () => {
    resetPrismaMock();
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      familyId: "fam-1",
      role: "owner",
      permissions: ["rules", "alerts", "location", "social", "devices"],
    });
    app = await buildApp(deviceRoutes, "/v1/devices");
  });

  afterEach(async () => {
    if (app) await app.close();
  });

  it("lets family owner rename an enrolled device, trims spaces, and strips secrets", async () => {
    prismaMock.device.findUnique.mockResolvedValueOnce(PAIRED_DEVICE);
    prismaMock.device.update.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: "Kids tablet" });

    const res = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", "parent-1"),
      payload: { displayName: "  Kids tablet  " },
    });

    expect(res.statusCode).toBe(200);
    expect(prismaMock.device.update).toHaveBeenCalledWith({
      where: { id: "dev-1" },
      data: { displayName: "Kids tablet" },
    });
    const body = res.json();
    expect(body.displayName).toBe("Kids tablet");
    expect(body.model).toBe("Pixel 7a");
    expect(body.internalSecret).toBeUndefined();
    expect(body.pushToken).toBeUndefined();
    expect(body.deviceFingerprint).toBeUndefined();
  });

  it("allows co-parent with devices permission and supports Arabic + emoji", async () => {
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "parent-2",
      familyId: "fam-1",
      role: "co_parent",
      permissions: ["devices", "alerts"],
    });
    prismaMock.device.findUnique.mockResolvedValueOnce(PAIRED_DEVICE);
    prismaMock.device.update.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: "هاتف المدرسة 📱" });

    const res = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", "parent-2"),
      payload: { displayName: "هاتف المدرسة 📱" },
    });

    expect(res.statusCode).toBe(200);
    expect(res.json().displayName).toBe("هاتف المدرسة 📱");
  });

  it("resets custom displayName to null when displayName is null or equals hardware model", async () => {
    prismaMock.device.findUnique.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: "Kids tablet" });
    prismaMock.device.update.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: null });

    const resNull = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", "parent-1"),
      payload: { displayName: null },
    });
    expect(resNull.statusCode).toBe(200);
    expect(prismaMock.device.update).toHaveBeenCalledWith({ where: { id: "dev-1" }, data: { displayName: null } });

    prismaMock.device.findUnique.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: "Kids tablet" });
    prismaMock.device.update.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: null });

    const resSameModel = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", "parent-1"),
      payload: { displayName: "Pixel 7a" },
    });
    expect(resSameModel.statusCode).toBe(200);
    expect(prismaMock.device.update).toHaveBeenLastCalledWith({ where: { id: "dev-1" }, data: { displayName: null } });
  });

  it("rejects cross-family parent with 403/404 and never mutates the device", async () => {
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "parent-other",
      familyId: "fam-other",
      role: "owner",
      permissions: ["devices"],
    });
    prismaMock.device.findUnique.mockResolvedValueOnce(PAIRED_DEVICE);

    const res = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-other", "parent-other"),
      payload: { displayName: "Hijacked" },
    });

    expect([403, 404]).toContain(res.statusCode);
    expect(prismaMock.device.update).not.toHaveBeenCalled();
  });

  it("rejects guardian lacking devices permission with 403", async () => {
    prismaMock.parent.findUnique.mockResolvedValueOnce({
      id: "guardian-1",
      familyId: "fam-1",
      role: "guardian",
      permissions: ["alerts"],
    });

    const res = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", "guardian-1"),
      payload: { displayName: "No perms" },
    });

    expect(res.statusCode).toBe(403);
    expect(prismaMock.device.update).not.toHaveBeenCalled();
  });

  it("rejects device JWT tokens with 403 and hides displayName from child GET /v1/devices/:id", async () => {
    const patchRes = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: deviceHeader(app, { deviceId: "dev-1", childId: "child-1", familyId: "fam-1" }),
      payload: { displayName: "Child spoof" },
    });
    expect(patchRes.statusCode).toBe(403);
    expect(prismaMock.device.update).not.toHaveBeenCalled();

    prismaMock.device.findUnique.mockResolvedValueOnce({ ...PAIRED_DEVICE, displayName: "Secret parent name" });
    prismaMock.device.findUnique.mockResolvedValueOnce({ capabilities: null, capabilitiesReportedAt: null });

    const getRes = await app.inject({
      method: "GET",
      url: "/v1/devices/dev-1",
      headers: deviceHeader(app, { deviceId: "dev-1", childId: "child-1", familyId: "fam-1" }),
    });
    expect(getRes.statusCode).toBe(200);
    expect(getRes.json().device.displayName).toBeUndefined();
  });

  it("returns 404 for pending (unpaired) devices", async () => {
    prismaMock.device.findUnique.mockResolvedValueOnce({ ...PAIRED_DEVICE, pairedAt: null });

    const res = await app.inject({
      method: "PATCH",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", "parent-1"),
      payload: { displayName: "Pending phone" },
    });

    expect(res.statusCode).toBe(404);
    expect(prismaMock.device.update).not.toHaveBeenCalled();
  });

  it("rejects empty, over-30-char, control/bidi-override chars, and extra body fields with 400", async () => {
    for (const payload of [
      { displayName: "   " },
      { displayName: "x".repeat(31) },
      { displayName: "Bad\nName" },
      { displayName: "Bidi\u202ESpoof" },
      { displayName: "Valid", model: "Spoofed" },
    ]) {
      prismaMock.device.findUnique.mockResolvedValueOnce(PAIRED_DEVICE);
      const res = await app.inject({
        method: "PATCH",
        url: "/v1/devices/dev-1",
        headers: authHeader(app, "fam-1", "parent-1"),
        payload,
      });
      expect(res.statusCode).toBe(400);
      expect(prismaMock.device.update).not.toHaveBeenCalled();
    }
  });
});
