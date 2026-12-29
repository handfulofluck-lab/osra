import Fastify from "fastify";
import fastifyJwt from "@fastify/jwt";
import argon2 from "argon2";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { AUTH_RATE_LIMIT } from "../src/lib/rateLimits.js";
import { verifyTotpFresh } from "../src/lib/mfaVerify.js";
import { setRevokedDeviceWakeSender, type RevokedDeviceWakeTarget } from "../src/lib/push/notify.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("argon2", () => ({
  default: { verify: vi.fn(async () => true), hash: vi.fn(async () => "argon2$stub") },
}));
vi.mock("../src/lib/mfaVerify.js", () => ({ verifyTotpFresh: vi.fn(async () => false) }));

/**
 * #742: Server-enforced re-authentication before Remove device (`DELETE /v1/devices/:id`).
 * Mirrors `#1385` (`DELETE /v1/family/children/:id`) using `ReauthSchema`, `checkReauth`,
 * and `AUTH_RATE_LIMIT`, while preserving the `#1353` permission model (`requirePermission("devices")`).
 */

const OWNER = {
  id: "parent-1",
  familyId: "fam-1",
  email: "owner@example.com",
  displayName: "Nadia",
  role: "owner",
  permissions: [] as string[],
  passwordHash: "hash",
  mfaEnabled: false,
  mfaSecret: null as string | null,
  sessionVersion: 1,
};

const CO_PARENT_DEVICES = {
  id: "parent-co",
  familyId: "fam-1",
  email: "coparent@example.com",
  displayName: "Tariq",
  role: "co-parent",
  permissions: ["devices"],
  passwordHash: "hash",
  mfaEnabled: false,
  mfaSecret: null as string | null,
  sessionVersion: 1,
};

const GUARDIAN_NO_DEVICES = {
  id: "parent-guard",
  familyId: "fam-1",
  email: "guardian@example.com",
  displayName: "Rami",
  role: "guardian",
  permissions: ["alerts"],
  passwordHash: "hash",
  mfaEnabled: false,
  mfaSecret: null as string | null,
  sessionVersion: 1,
};

const DEVICE_1 = {
  id: "dev-1",
  pairedAt: new Date("2026-12-01T00:00:00Z"),
  childId: "child-1",
  platform: "android",
  pushToken: "fcm-token-1",
  child: { familyId: "fam-1" },
};

function seedMocks(caller: typeof OWNER = OWNER) {
  prismaMock.parent.findUnique.mockResolvedValue(caller);
  prismaMock.device.findUnique.mockResolvedValue(DEVICE_1);
  prismaMock.device.delete.mockResolvedValue(DEVICE_1);
}

beforeEach(() => {
  resetPrismaMock();
  vi.mocked(argon2.verify).mockClear().mockResolvedValue(true);
  vi.mocked(verifyTotpFresh).mockClear().mockResolvedValue(false);
  setRevokedDeviceWakeSender(null);
});

afterEach(() => {
  setRevokedDeviceWakeSender(null);
});

describe("DELETE /v1/devices/:id re-authentication (#742)", () => {
  it("carries AUTH_RATE_LIMIT (mutant: drop config.rateLimit on DELETE /:id)", async () => {
    const seen = new Map<string, unknown>();
    const app = Fastify({ logger: false });
    await app.register(fastifyJwt, { secret: "test-secret" });
    app.addHook("onRoute", (route) => {
      if (route.method === "DELETE") {
        seen.set(route.url, (route.config as { rateLimit?: unknown } | undefined)?.rateLimit);
      }
    });
    await app.register(deviceRoutes, { prefix: "/v1/devices" });
    await app.ready();
    expect(seen.get("/v1/devices/:id")).toBe(AUTH_RATE_LIMIT);
    await app.close();
  });

  it("refuses missing or empty password with 400 and does not delete, revoke, or wake (mutant: skip ReauthSchema)", async () => {
    seedMocks();
    const woken: RevokedDeviceWakeTarget[] = [];
    setRevokedDeviceWakeSender(async (t) => {
      woken.push(t);
      return { delivered: 1, clearedToken: false, skipped: null };
    });
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockClear();

    for (const payload of [undefined, {}, { password: "" }]) {
      const res = await app.inject({
        method: "DELETE",
        url: "/v1/devices/dev-1",
        headers: authHeader(app),
        ...(payload !== undefined ? { payload } : {}),
      });
      expect(res.statusCode).toBe(400);
    }

    expect(prismaMock.device.delete).not.toHaveBeenCalled();
    expect(redis.set).not.toHaveBeenCalledWith("revoked:device:dev-1", expect.anything(), expect.anything(), expect.anything());
    expect(woken).toEqual([]);
    await app.close();
  });

  it("refuses wrong password with 401 reauth_failed and does not delete, revoke, or wake (mutant: skip checkReauth)", async () => {
    seedMocks();
    vi.mocked(argon2.verify).mockResolvedValue(false);
    const woken: RevokedDeviceWakeTarget[] = [];
    setRevokedDeviceWakeSender(async (t) => {
      woken.push(t);
      return { delivered: 1, clearedToken: false, skipped: null };
    });
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockClear();

    const res = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app),
      payload: { password: "WrongPassword!" },
    });

    expect(res.statusCode).toBe(401);
    expect(res.json()).toEqual({ error: "reauth_failed" });
    expect(prismaMock.device.delete).not.toHaveBeenCalled();
    expect(redis.set).not.toHaveBeenCalledWith("revoked:device:dev-1", expect.anything(), expect.anything(), expect.anything());
    expect(woken).toEqual([]);
    await app.close();
  });

  it("enforces fresh TOTP when MFA is enabled (missing/wrong -> 401, no secret -> 401 mfa_reenroll_required, fresh Arabic digits -> 200)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");

    // 1) MFA enabled, missing mfaCode -> 401 reauth_failed
    seedMocks({ ...OWNER, mfaEnabled: true, mfaSecret: "enc-secret" });
    const missingCode = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app),
      payload: { password: "CorrectPassword!" },
    });
    expect(missingCode.statusCode).toBe(401);
    expect(missingCode.json()).toEqual({ error: "reauth_failed" });
    expect(prismaMock.device.delete).not.toHaveBeenCalled();

    // 2) MFA enabled, wrong/replayed mfaCode -> 401 reauth_failed
    vi.mocked(verifyTotpFresh).mockResolvedValueOnce(false);
    const wrongCode = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app),
      payload: { password: "CorrectPassword!", mfaCode: "123456" },
    });
    expect(wrongCode.statusCode).toBe(401);
    expect(wrongCode.json()).toEqual({ error: "reauth_failed" });
    expect(prismaMock.device.delete).not.toHaveBeenCalled();

    // 3) MFA policy enabled but no secret bound -> 401 mfa_reenroll_required
    seedMocks({ ...OWNER, mfaEnabled: true, mfaSecret: null });
    const reenroll = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app),
      payload: { password: "CorrectPassword!", mfaCode: "123456" },
    });
    expect(reenroll.statusCode).toBe(401);
    expect(reenroll.json()).toEqual({ error: "mfa_reenroll_required" });
    expect(prismaMock.device.delete).not.toHaveBeenCalled();

    // 4) MFA enabled + valid password + fresh TOTP (Arabic-Indic digits normalized by digitsSchema) -> 200
    seedMocks({ ...OWNER, mfaEnabled: true, mfaSecret: "enc-secret" });
    vi.mocked(verifyTotpFresh).mockResolvedValueOnce(true);
    const ok = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app),
      payload: { password: "CorrectPassword!", mfaCode: "١٢٣٤٥٦" },
    });
    expect(ok.statusCode).toBe(200);
    expect(ok.json()).toEqual({ deleted: true, id: "dev-1" });
    expect(verifyTotpFresh).toHaveBeenCalledWith("parent-1", "enc-secret", "123456");
    expect(prismaMock.device.delete).toHaveBeenCalledWith({ where: { id: "dev-1" } });
    // #2400: the family remembers when a paired device left it.
    expect(prismaMock.family.updateMany).toHaveBeenCalledWith({ where: { id: expect.any(String) }, data: { membersChangedAt: expect.any(Date) } });

    await app.close();
  });

  it("allows co-parent with devices permission + valid proof (200), and blocks guardian without permission, cross-family, or device token before argon2 (403)", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");

    // Guardian without devices permission -> 403 permission_required before checkReauth
    seedMocks(GUARDIAN_NO_DEVICES);
    const noPerm = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", GUARDIAN_NO_DEVICES.id),
      payload: { password: "CorrectPassword!" },
    });
    expect(noPerm.statusCode).toBe(403);
    expect(noPerm.json()).toEqual({ error: "permission_required", permission: "devices" });
    expect(argon2.verify).not.toHaveBeenCalled();

    // Cross-family parent -> 403 before checkReauth
    seedMocks({ ...OWNER, id: "parent-other", familyId: "fam-2" });
    const crossFam = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-2", "parent-other"),
      payload: { password: "CorrectPassword!" },
    });
    expect(crossFam.statusCode).toBe(403);
    expect(argon2.verify).not.toHaveBeenCalled();

    // Device token -> 403 before checkReauth
    const devTok = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: deviceHeader(app),
      payload: { password: "CorrectPassword!" },
    });
    expect(devTok.statusCode).toBe(403);
    expect(argon2.verify).not.toHaveBeenCalled();

    // Co-parent WITH devices permission + valid proof -> 200
    seedMocks(CO_PARENT_DEVICES);
    const ok = await app.inject({
      method: "DELETE",
      url: "/v1/devices/dev-1",
      headers: authHeader(app, "fam-1", CO_PARENT_DEVICES.id),
      payload: { password: "CorrectPassword!" },
    });
    expect(ok.statusCode).toBe(200);
    expect(ok.json()).toEqual({ deleted: true, id: "dev-1" });
    expect(argon2.verify).toHaveBeenCalledTimes(1);

    await app.close();
  });
});
