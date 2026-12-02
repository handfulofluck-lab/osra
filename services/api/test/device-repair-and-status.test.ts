import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { familyRoutes } from "../src/routes/family.js";
import { getRedis } from "../src/redis.js";
import { PAIR_SCRIPTS } from "../src/lib/pairApproval.js";
import { touchLastSeen } from "../src/lib/pollCadence.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * Issue #1409: Re-paired phone shows twice; stale device keeps showing "connected".
 *
 * Mutants each group catches (AGENTS.md §3):
 *  - skip `retireSupersededDevices` inside `markDevicePaired` → same-fingerprint and legacy-PIN-removed
 *    re-pair tests fail (old row remains in DB and is never revoked).
 *  - retire on `/pair/claims/:claimId/poll` before proof → pending-device safety test fails (old row
 *    deleted while new row is still unproved `pairedAt: null`).
 *  - drop `deviceFingerprint` discrimination → two-identical-Flip4s test fails (sibling phone deleted).
 *  - drop `effectiveDeviceStatus` projection in `sanitizeDevice` → stale-online Android/Apple and
 *    `protectionRemovedAt` read tests fail across `/v1/family/me`, `/v1/devices`, `/v1/devices/:id`.
 *  - omit `deviceFingerprint` from `sanitizeDevice` strip list → fingerprint-leak assertion fails.
 *  - overwrite `status: "online"` in `touchLastSeen` / `POST /:id/apps` when `protectionRemovedAt` is
 *    set → writer regression tests fail.
 */

const kv = new Map<string, string>();

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});

vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

function wireRedis(): MockRedis {
  const redis = getRedis() as unknown as MockRedis;
  redis.get.mockImplementation(async (key: string) => kv.get(key) ?? null);
  redis.set.mockImplementation(async (key: string, value: unknown, ...args: (string | number)[]) => {
    const upper = args.map((a) => String(a).toUpperCase());
    if (upper.includes("NX") && kv.has(key)) return null;
    kv.set(key, String(value));
    return "OK";
  });
  redis.del.mockImplementation(async (...keys: string[]) =>
    keys.reduce((n, k) => n + (kv.delete(k) ? 1 : 0), 0),
  );
  redis.eval.mockImplementation(async (script: string, _n: number, ...args: string[]) => {
    if (script === PAIR_SCRIPTS.reserve) {
      const [codeKey, codeClaimKey, claimId] = args;
      const v = kv.get(codeKey);
      if (v === undefined) return [0];
      if (kv.has(codeClaimKey)) return [2];
      kv.set(codeClaimKey, claimId);
      return [1, v, 600_000];
    }
    if (script === PAIR_SCRIPTS.compareAndSet) {
      const [key, expected, next] = args;
      if (kv.get(key) !== expected) return 0;
      kv.set(key, next);
      return 1;
    }
    if (script === PAIR_SCRIPTS.compareAndDelete) {
      const [key, expected] = args;
      if (kv.get(key) !== expected) return 0;
      kv.delete(key);
      return 1;
    }
    return 0;
  });
  return redis;
}

const FP_FLIP_A = "a".repeat(64);
const FP_FLIP_B = "b".repeat(64);

interface StoredDevice {
  id: string;
  childId: string;
  platform: string;
  model: string;
  osVersion: string;
  status: string;
  batteryPct: number;
  lastSeen: Date;
  pairedAt: Date | null;
  protectionRemovedAt: Date | null;
  protectionRemovedReason: string | null;
  deviceFingerprint: string | null;
  pushToken: string | null;
  internalSecret: string | null;
  capabilities: unknown;
  capabilitiesReportedAt: Date | null;
  child: { id: string; familyId: string; displayName: string };
}

function makeDevice(overrides: Partial<StoredDevice> = {}): StoredDevice {
  return {
    id: "dev-1",
    childId: "child-1",
    platform: "android",
    model: "SM-F721B",
    osVersion: "14",
    status: "online",
    batteryPct: 85,
    lastSeen: new Date(),
    pairedAt: new Date(Date.now() - 60 * 60_000),
    protectionRemovedAt: null,
    protectionRemovedReason: null,
    deviceFingerprint: null,
    pushToken: null,
    internalSecret: "enc:secret",
    capabilities: null,
    capabilitiesReportedAt: null,
    child: { id: "child-1", familyId: "fam-1", displayName: "Alex" },
    ...overrides,
  };
}

function wireDeviceStore(devices: StoredDevice[]) {
  prismaMock.device.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const created = makeDevice({
      id: `dev-new-${devices.length + 1}`,
      childId: String(data.childId),
      platform: String(data.platform ?? "android"),
      model: String(data.model ?? "SM-F721B"),
      osVersion: String(data.osVersion ?? "14"),
      status: String(data.status ?? "offline"),
      lastSeen: (data.lastSeen as Date) ?? new Date(),
      pairedAt: (data.pairedAt as Date | null | undefined) ?? null,
      deviceFingerprint: (data.deviceFingerprint as string | null | undefined) ?? null,
      pushToken: (data.pushToken as string | null | undefined) ?? null,
      internalSecret: (data.internalSecret as string | null | undefined) ?? "enc:new",
      child: { id: String(data.childId), familyId: "fam-1", displayName: "Alex" },
    });
    devices.push(created);
    return created;
  });

  prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
    return devices.find((d) => d.id === where.id) ?? null;
  });

  prismaMock.device.findMany.mockImplementation(async ({ where }: { where?: Record<string, unknown> } = {}) => {
    return devices.filter((d) => {
      if (!where) return true;
      if (typeof where.childId === "string" && d.childId !== where.childId) return false;
      if (where.child && typeof where.child === "object" && "familyId" in where.child) {
        if (d.child.familyId !== (where.child as { familyId: string }).familyId) return false;
      }
      if (where.id && typeof where.id === "object" && "not" in where.id) {
        if (d.id === (where.id as { not: string }).not) return false;
      }
      if (where.pairedAt && typeof where.pairedAt === "object" && "not" in where.pairedAt) {
        if (d.pairedAt === null) return false;
      }
      return true;
    });
  });

  prismaMock.device.updateMany.mockImplementation(
    async ({ where, data }: { where: { id?: string; pairedAt?: null }; data: Partial<StoredDevice> }) => {
      let count = 0;
      for (const d of devices) {
        if (where.id && d.id !== where.id) continue;
        if (where.pairedAt === null && d.pairedAt !== null) continue;
        Object.assign(d, data);
        count++;
      }
      return { count };
    },
  );

  prismaMock.device.delete.mockImplementation(async ({ where }: { where: { id: string } }) => {
    const idx = devices.findIndex((d) => d.id === where.id);
    if (idx < 0) throw new Error(`device not found: ${where.id}`);
    const [removed] = devices.splice(idx, 1);
    return removed;
  });
}

async function runPairFlow(
  app: Awaited<ReturnType<typeof buildApp>>,
  code: string,
  payload: Record<string, unknown>,
) {
  kv.set(`pair:${code}`, JSON.stringify({ childId: "child-1", familyId: "fam-1" }));
  const claim = await app.inject({
    method: "POST",
    url: "/v1/devices/pair/claim",
    payload: { code, platform: "android", model: "SM-F721B", osVersion: "14", ...payload },
  });
  expect(claim.statusCode).toBe(202);
  const { claimId, pollSecret } = claim.json() as { claimId: string; pollSecret: string };
  const approve = await app.inject({
    method: "POST",
    url: `/v1/devices/pair/claims/${claimId}/approve`,
    headers: authHeader(app),
  });
  expect(approve.statusCode).toBe(200);
  const poll = await app.inject({
    method: "POST",
    url: `/v1/devices/pair/claims/${claimId}/poll`,
    payload: { pollSecret },
  });
  expect(poll.statusCode).toBe(201);
  return poll.json() as { device: Record<string, unknown>; token: string };
}

describe("#1409: re-paired physical phone retires its old record on first accepted proof", () => {
  beforeEach(() => {
    resetPrismaMock();
    kv.clear();
    wireRedis();
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      familyId: "fam-1",
      role: "owner",
      permissions: ["devices"],
      emailVerifiedAt: new Date(),
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1",
      childId: "child-1",
      jurisdiction: "US",
      revokedAt: null,
      expiresAt: null,
    });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", displayName: "Alex" });
    prismaMock.pairingDecision.create.mockResolvedValue({ id: "pd-1" });
  });

  it("retires the prior same-fingerprint row only after the new pairing makes an accepted request, and revokes its JWT", async () => {
    const oldFlip = makeDevice({ id: "dev-old", deviceFingerprint: FP_FLIP_A, status: "online" });
    const otherChildSameFp = makeDevice({
      id: "dev-other-child",
      childId: "child-2",
      deviceFingerprint: FP_FLIP_A,
      child: { id: "child-2", familyId: "fam-1", displayName: "Sam" },
    });
    const devices = [oldFlip, otherChildSameFp];
    wireDeviceStore(devices);

    const app = await buildApp(deviceRoutes, "/v1/devices", { sessionGuard: true, pairedAtHook: true });

    const { device: pendingDevice, token: newToken } = await runPairFlow(app, "123456", {
      deviceFingerprint: FP_FLIP_A,
    });
    const newId = String(pendingDevice.id);
    // Fingerprint must never be echoed back in responses.
    expect(pendingDevice).not.toHaveProperty("deviceFingerprint");

    // Still pending (#790): old row MUST NOT be retired yet before the new install proves itself.
    expect(devices.some((d) => d.id === "dev-old")).toBe(true);
    expect(kv.has("revoked:device:dev-old")).toBe(false);

    // Refused request (400) from the new device does NOT retire the old row either.
    const refused = await app.inject({
      method: "POST",
      url: `/v1/devices/${newId}/telemetry`,
      headers: { authorization: `Bearer ${newToken}` },
      payload: { batteryPct: "bad" },
    });
    expect(refused.statusCode).toBe(400);
    expect(devices.some((d) => d.id === "dev-old")).toBe(true);

    // First ACCEPTED request proves the new enrollment → retires `dev-old`, keeps `dev-other-child`.
    const accepted = await app.inject({
      method: "GET",
      url: `/v1/devices/${newId}`,
      headers: { authorization: `Bearer ${newToken}` },
    });
    expect(accepted.statusCode).toBe(200);
    expect(devices.some((d) => d.id === "dev-old")).toBe(false);
    expect(devices.some((d) => d.id === newId)).toBe(true);
    expect(devices.some((d) => d.id === "dev-other-child")).toBe(true);
    // Old device JWT is immediately revoked in Redis.
    expect(kv.has("revoked:device:dev-old")).toBe(true);

    // Parent device list shows only the new row for child-1 (no duplicate Flip4).
    const list = await app.inject({ method: "GET", url: "/v1/devices", headers: authHeader(app) });
    expect(list.statusCode).toBe(200);
    const child1Rows = (list.json().devices as Array<{ id: string; childId: string }>).filter((d) => d.childId === "child-1");
    expect(child1Rows.map((d) => d.id)).toEqual([newId]);
    expect(child1Rows[0]).not.toHaveProperty("deviceFingerprint");

    await app.close();
  });

  it("keeps two distinct physical phones of the same model when their fingerprints differ", async () => {
    const flip1 = makeDevice({ id: "dev-flip-1", deviceFingerprint: FP_FLIP_A, model: "SM-F721B" });
    const devices = [flip1];
    wireDeviceStore(devices);

    const app = await buildApp(deviceRoutes, "/v1/devices", { sessionGuard: true, pairedAtHook: true });
    const { device: pendingDevice, token: newToken } = await runPairFlow(app, "234567", {
      model: "SM-F721B",
      deviceFingerprint: FP_FLIP_B,
    });
    const newId = String(pendingDevice.id);

    const accepted = await app.inject({
      method: "GET",
      url: `/v1/devices/${newId}`,
      headers: { authorization: `Bearer ${newToken}` },
    });
    expect(accepted.statusCode).toBe(200);
    expect(devices.map((d) => d.id).sort()).toEqual(["dev-flip-1", newId].sort());
    await app.close();
  });

  it("retires legacy pre-fingerprint same-model rows that had protection removed with PIN or went offline/silent, while keeping a live legacy sibling", async () => {
    const legacyPinRemoved = makeDevice({
      id: "dev-legacy-pin",
      deviceFingerprint: null,
      protectionRemovedAt: new Date(Date.now() - 5 * 60_000),
      status: "offline",
      lastSeen: new Date(Date.now() - 5 * 60_000),
    });
    const legacySilent = makeDevice({
      id: "dev-legacy-silent",
      deviceFingerprint: null,
      protectionRemovedAt: null,
      status: "online",
      lastSeen: new Date(Date.now() - 45 * 60_000),
    });
    const legacyLiveSibling = makeDevice({
      id: "dev-legacy-live",
      deviceFingerprint: null,
      protectionRemovedAt: null,
      status: "online",
      lastSeen: new Date(Date.now() - 2 * 60_000),
    });
    const devices = [legacyPinRemoved, legacySilent, legacyLiveSibling];
    wireDeviceStore(devices);

    const app = await buildApp(deviceRoutes, "/v1/devices", { sessionGuard: true, pairedAtHook: true });
    const { device: pendingDevice, token: newToken } = await runPairFlow(app, "345678", {
      model: "SM-F721B",
      deviceFingerprint: FP_FLIP_A,
    });
    const newId = String(pendingDevice.id);

    const accepted = await app.inject({
      method: "GET",
      url: `/v1/devices/${newId}`,
      headers: { authorization: `Bearer ${newToken}` },
    });
    expect(accepted.statusCode).toBe(200);
    expect(devices.some((d) => d.id === "dev-legacy-pin")).toBe(false);
    expect(devices.some((d) => d.id === "dev-legacy-silent")).toBe(false);
    expect(devices.some((d) => d.id === "dev-legacy-live")).toBe(true);
    expect(kv.has("revoked:device:dev-legacy-pin")).toBe(true);
    expect(kv.has("revoked:device:dev-legacy-silent")).toBe(true);
    await app.close();
  });

  it("rejects malformed deviceFingerprint on POST /v1/devices/pair/claim with 400", async () => {
    kv.set("pair:456789", JSON.stringify({ childId: "child-1", familyId: "fam-1" }));
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const bad = await app.inject({
      method: "POST",
      url: "/v1/devices/pair/claim",
      payload: {
        code: "456789",
        platform: "android",
        model: "SM-F721B",
        osVersion: "14",
        deviceFingerprint: "not-a-sha256",
      },
    });
    expect(bad.statusCode).toBe(400);
    expect(kv.has("pair:456789:claim")).toBe(false);
    await app.close();
  });
});

describe("#1409: stale or PIN-removed device never keeps showing 'online' on parent reads", () => {
  beforeEach(() => {
    resetPrismaMock();
    kv.clear();
    wireRedis();
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      familyId: "fam-1",
      role: "owner",
      permissions: ["devices"],
    });
  });

  it("projects stale Android (>30m), stale iOS (>6h), and protectionRemovedAt devices as 'offline' on /v1/family/me, /v1/devices, and /v1/devices/:id", async () => {
    const freshAndroid = makeDevice({
      id: "dev-fresh-android",
      platform: "android",
      status: "online",
      lastSeen: new Date(Date.now() - 5 * 60_000),
      deviceFingerprint: FP_FLIP_A,
    });
    const staleAndroid = makeDevice({
      id: "dev-stale-android",
      platform: "android",
      status: "online",
      lastSeen: new Date(Date.now() - 45 * 60_000),
    });
    const freshIos = makeDevice({
      id: "dev-fresh-ios",
      platform: "ios",
      model: "iPhone 15",
      status: "online",
      lastSeen: new Date(Date.now() - 2 * 60 * 60_000),
    });
    const staleIos = makeDevice({
      id: "dev-stale-ios",
      platform: "ios",
      model: "iPhone 14",
      status: "online",
      lastSeen: new Date(Date.now() - 7 * 60 * 60_000),
    });
    const pinRemoved = makeDevice({
      id: "dev-pin-removed",
      platform: "android",
      status: "online",
      lastSeen: new Date(Date.now() - 1 * 60_000),
      protectionRemovedAt: new Date(Date.now() - 2 * 60_000),
    });
    const devices = [freshAndroid, staleAndroid, freshIos, staleIos, pinRemoved];
    wireDeviceStore(devices);
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1",
      name: "Test",
      region: "US",
      timezone: "UTC",
      timezoneSource: "default",
      parents: [{ id: "parent-1", email: "p@example.com", role: "owner", permissions: [] }],
      children: [
        {
          id: "child-1",
          familyId: "fam-1",
          displayName: "Alex",
          birthYear: 2015,
          devices,
          ruleSet: { rulesVersion: 1 },
          consents: [],
          geofences: [],
        },
      ],
    });
    prismaMock.appUsageDaily.aggregate.mockResolvedValue({ _sum: { minutes: 0 } });

    const famApp = await buildApp(familyRoutes, "/v1/family");
    const meRes = await famApp.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(famApp) });
    expect(meRes.statusCode).toBe(200);
    const meStatuses = Object.fromEntries(
      (meRes.json().devices as Array<{ id: string; status: string }>).map((d) => [d.id, d.status]),
    );
    expect(meStatuses).toEqual({
      "dev-fresh-android": "online",
      "dev-stale-android": "offline",
      "dev-fresh-ios": "online",
      "dev-stale-ios": "offline",
      "dev-pin-removed": "offline",
    });
    expect(meRes.json().devices[0]).not.toHaveProperty("deviceFingerprint");
    await famApp.close();

    const devApp = await buildApp(deviceRoutes, "/v1/devices");
    const listRes = await devApp.inject({ method: "GET", url: "/v1/devices", headers: authHeader(devApp) });
    expect(listRes.statusCode).toBe(200);
    const listStatuses = Object.fromEntries(
      (listRes.json().devices as Array<{ id: string; status: string }>).map((d) => [d.id, d.status]),
    );
    expect(listStatuses).toEqual(meStatuses);

    const detailRes = await devApp.inject({
      method: "GET",
      url: "/v1/devices/dev-stale-android",
      headers: authHeader(devApp),
    });
    expect(detailRes.statusCode).toBe(200);
    expect(detailRes.json().device.status).toBe("offline");
    await devApp.close();
  });

  it("touchLastSeen and POST /:id/apps do not flip a PIN-removed device back to 'online'", async () => {
    const removed = makeDevice({
      id: "dev-removed",
      status: "offline",
      lastSeen: new Date(Date.now() - 10 * 60_000),
      protectionRemovedAt: new Date(Date.now() - 5 * 60_000),
    });
    const devices = [removed];
    wireDeviceStore(devices);

    await touchLastSeen(removed, new Date());
    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    const writtenData = prismaMock.device.updateMany.mock.calls[0]?.[0]?.data as Record<string, unknown>;
    expect(writtenData.status).not.toBe("online");

    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "c1",
      childId: "child-1",
      jurisdiction: "US",
      revokedAt: null,
      expiresAt: null,
    });
    prismaMock.device.update.mockImplementation(async ({ data }: { data: Partial<StoredDevice> }) => {
      Object.assign(removed, data);
      return removed;
    });
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-removed/apps",
      headers: deviceHeader(app, { deviceId: "dev-removed", childId: "child-1", familyId: "fam-1" }),
      payload: { version: 1, apps: [] },
    });
    expect(res.statusCode).toBe(202);
    expect(removed.status).toBe("offline");
    await app.close();
  });
});

describe("#1409: additive migration 0058_device_fingerprint", () => {
  it("adds nullable deviceFingerprint column and (childId, deviceFingerprint) index with no destructive DDL", () => {
    const sql = readFileSync(
      new URL("../prisma/migrations/0058_device_fingerprint/migration.sql", import.meta.url),
      "utf8",
    );
    expect(sql).toMatch(/ALTER TABLE "Device"\s+ADD COLUMN "deviceFingerprint" TEXT;/);
    expect(sql).toMatch(/CREATE INDEX "Device_childId_deviceFingerprint_idx"\s+ON "Device"\("childId",\s*"deviceFingerprint"\);/);
    expect(sql).not.toMatch(/\b(DROP|DELETE|TRUNCATE)\b/i);
  });
});
