import { readFileSync } from "node:fs";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { deviceRoutes } from "../src/routes/devices.js";
import { familyRoutes } from "../src/routes/family.js";
import { getRedis } from "../src/redis.js";
import { PAIR_SCRIPTS } from "../src/lib/pairApproval.js";
import { touchLastSeen } from "../src/lib/pollCadence.js";
import { retireSupersededDevices } from "../src/lib/deviceRetirement.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

/**
 * Issue #1409 + osra-security#114: Re-paired phone retires prior matching enrollment safely;
 * stale/PIN-removed devices stop showing "online".
 *
 * Mutants each group catches (AGENTS.md §3):
 *  - skip `retireSupersededDevices` inside `markDevicePaired` → exact-match retirement test fails.
 *  - retire on `/pair/claims/:claimId/poll` before proof → pending-device safety test fails.
 *  - skip `locationPing.updateMany` before deleting the superseded device → location-history preservation fails.
 *  - omit `raiseAlertOnce` (`device_replaced`) on retirement → parent-visible replacement notice test fails.
 *  - re-introduce model/platform/offline/PIN-removed heuristic retirement → distinct offline / legacy sibling test fails.
 *  - remove `(pairedAt, id)` order guard → concurrent & reverse-order proof reconciliation test fails.
 *  - drop `effectiveDeviceStatus` projection in `sanitizeDevice` → stale Android/iOS & PIN-removed read tests fail.
 *  - omit `deviceFingerprint` from `sanitizeDevice` strip list or log it → leak assertions fail.
 *  - overwrite `status: "online"` in `touchLastSeen` / `POST /:id/apps` when `protectionRemovedAt` is set → writer test fails.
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

interface StoredPing {
  id: string;
  childId: string;
  deviceId: string;
  lat: number;
  lng: number;
}

interface StoredCommand {
  id: string;
  deviceId: string;
  type: string;
  status: string;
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

function matchesDeviceWhere(d: StoredDevice, where?: Record<string, unknown>): boolean {
  if (!where) return true;
  if (typeof where.id === "string" && d.id !== where.id) return false;
  if (where.id && typeof where.id === "object") {
    const idCond = where.id as { not?: string; lt?: string };
    if (idCond.not !== undefined && d.id === idCond.not) return false;
    if (idCond.lt !== undefined && !(d.id < idCond.lt)) return false;
  }
  if (typeof where.childId === "string" && d.childId !== where.childId) return false;
  if (where.deviceFingerprint !== undefined && d.deviceFingerprint !== where.deviceFingerprint) return false;
  if (where.protectionRemovedAt === null) {
    if (d.protectionRemovedAt !== null) return false;
  } else if (where.protectionRemovedAt instanceof Date) {
    if (!d.protectionRemovedAt || d.protectionRemovedAt.getTime() !== where.protectionRemovedAt.getTime()) return false;
  } else if (where.protectionRemovedAt && typeof where.protectionRemovedAt === "object" && "not" in where.protectionRemovedAt) {
    if (d.protectionRemovedAt === null) return false;
  }
  if (where.child && typeof where.child === "object" && "familyId" in where.child) {
    if (d.child.familyId !== (where.child as { familyId: string }).familyId) return false;
  }
  if (where.pairedAt === null) {
    if (d.pairedAt !== null) return false;
  } else if (where.pairedAt instanceof Date) {
    if (!d.pairedAt || d.pairedAt.getTime() !== where.pairedAt.getTime()) return false;
  } else if (where.pairedAt && typeof where.pairedAt === "object") {
    const cond = where.pairedAt as { not?: null; lt?: Date };
    if (cond.not === null && d.pairedAt === null) return false;
    if (cond.lt instanceof Date && (!d.pairedAt || !(d.pairedAt.getTime() < cond.lt.getTime()))) return false;
  }
  if (Array.isArray(where.OR)) {
    const anyMatch = (where.OR as Record<string, unknown>[]).some((clause) => matchesDeviceWhere(d, clause));
    if (!anyMatch) return false;
  }
  return true;
}

function wireDeviceStore(
  devices: StoredDevice[],
  pings: StoredPing[] = [],
  alerts: Array<Record<string, unknown>> = [],
  commands: StoredCommand[] = [],
) {
  // Simulate atomic Postgres transactions: snapshot all mutable tables and roll back on throw.
  prismaMock.$transaction.mockImplementation(async (arg: unknown) => {
    if (typeof arg !== "function") return Promise.all(arg as Promise<unknown>[]);
    const snapDevices = devices.map((d) => ({ ...d, child: { ...d.child } }));
    const snapPings = pings.map((p) => ({ ...p }));
    const snapAlerts = alerts.map((a) => ({ ...a }));
    const snapCommands = commands.map((c) => ({ ...c }));
    try {
      return await (arg as (tx: unknown) => Promise<unknown>)(prismaMock);
    } catch (err) {
      devices.splice(0, devices.length, ...snapDevices);
      pings.splice(0, pings.length, ...snapPings);
      alerts.splice(0, alerts.length, ...snapAlerts);
      commands.splice(0, commands.length, ...snapCommands);
      throw err;
    }
  });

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
    return devices.filter((d) => matchesDeviceWhere(d, where));
  });

  prismaMock.device.update.mockImplementation(
    async ({ where, data }: { where: { id: string }; data: Partial<StoredDevice> }) => {
      const target = devices.find((d) => d.id === where.id);
      if (!target) throw new Error("device not found");
      Object.assign(target, data);
      return target;
    },
  );

  prismaMock.device.updateMany.mockImplementation(
    async ({ where, data }: { where: Record<string, unknown>; data: Partial<StoredDevice> }) => {
      let count = 0;
      for (const d of devices) {
        if (!matchesDeviceWhere(d, where)) continue;
        Object.assign(d, data);
        count++;
      }
      return { count };
    },
  );

  prismaMock.device.deleteMany.mockImplementation(async ({ where }: { where: Record<string, unknown> }) => {
    let count = 0;
    for (let i = devices.length - 1; i >= 0; i--) {
      if (matchesDeviceWhere(devices[i]!, where)) {
        const removed = devices[i]!;
        devices.splice(i, 1);
        // Simulate migration 0002 ON DELETE CASCADE on LocationPing and DeviceCommand!
        for (let j = pings.length - 1; j >= 0; j--) {
          if (pings[j]!.deviceId === removed.id) pings.splice(j, 1);
        }
        for (let j = commands.length - 1; j >= 0; j--) {
          if (commands[j]!.deviceId === removed.id) commands.splice(j, 1);
        }
        count++;
      }
    }
    return { count };
  });

  prismaMock.locationPing.updateMany.mockImplementation(
    async ({ where, data }: { where: { deviceId: string; childId?: string }; data: { deviceId: string } }) => {
      let count = 0;
      for (const p of pings) {
        if (p.deviceId !== where.deviceId) continue;
        if (where.childId && p.childId !== where.childId) continue;
        p.deviceId = data.deviceId;
        count++;
      }
      return { count };
    },
  );

  prismaMock.deviceCommand.updateMany.mockImplementation(
    async ({
      where,
      data,
    }: {
      where: { deviceId: string; type?: string; status?: { in: string[] } };
      data: Partial<StoredCommand>;
    }) => {
      let count = 0;
      for (const c of commands) {
        if (c.deviceId !== where.deviceId) continue;
        if (where.type && c.type !== where.type) continue;
        if (where.status?.in && !where.status.in.includes(c.status)) continue;
        Object.assign(c, data);
        count++;
      }
      return { count };
    },
  );

  prismaMock.alert.findFirst.mockImplementation(async ({ where }: { where?: { dedupeKey?: string } } = {}) => {
    if (!where?.dedupeKey) return null;
    return alerts.find((a) => a.dedupeKey === where.dedupeKey) ?? null;
  });
  prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
    const row = { id: `alert-${alerts.length + 1}`, createdAt: new Date(), lastActivityAt: new Date(), ...data };
    alerts.push(row);
    return row;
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

describe("#1409 + osra-security#114: exact-match re-pair retirement, history preservation, notice, and concurrency", () => {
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

  it("retires prior same-fingerprint row only after first accepted proof, migrates location history, emits parent notice, revokes JWT, and never leaks fingerprint", async () => {
    const oldFlip = makeDevice({ id: "dev-old", deviceFingerprint: FP_FLIP_A, status: "online", model: "SM-F721B" });
    const otherChildSameFp = makeDevice({
      id: "dev-other-child",
      childId: "child-2",
      deviceFingerprint: FP_FLIP_A,
      child: { id: "child-2", familyId: "fam-1", displayName: "Sam" },
    });
    const devices = [oldFlip, otherChildSameFp];
    const pings: StoredPing[] = [
      { id: "ping-1", childId: "child-1", deviceId: "dev-old", lat: 25.2, lng: 55.3 },
      { id: "ping-2", childId: "child-1", deviceId: "dev-old", lat: 25.21, lng: 55.31 },
    ];
    const alerts: Array<Record<string, unknown>> = [];
    wireDeviceStore(devices, pings, alerts);

    const app = await buildApp(deviceRoutes, "/v1/devices", { sessionGuard: true, pairedAtHook: true });

    const { device: pendingDevice, token: newToken } = await runPairFlow(app, "123456", {
      deviceFingerprint: FP_FLIP_A,
    });
    const newId = String(pendingDevice.id);
    expect(pendingDevice).not.toHaveProperty("deviceFingerprint");

    // Still pending (#790): old row and its location pings untouched before proof.
    expect(devices.some((d) => d.id === "dev-old")).toBe(true);
    expect(kv.has("revoked:device:dev-old")).toBe(false);
    expect(alerts).toHaveLength(0);

    // Refused request (400) does NOT retire the old row.
    const refused = await app.inject({
      method: "POST",
      url: `/v1/devices/${newId}/telemetry`,
      headers: { authorization: `Bearer ${newToken}` },
      payload: { batteryPct: "bad" },
    });
    expect(refused.statusCode).toBe(400);
    expect(devices.some((d) => d.id === "dev-old")).toBe(true);

    // First ACCEPTED request proves the new enrollment.
    const accepted = await app.inject({
      method: "GET",
      url: `/v1/devices/${newId}`,
      headers: { authorization: `Bearer ${newToken}` },
    });
    expect(accepted.statusCode).toBe(200);
    expect(devices.some((d) => d.id === "dev-old")).toBe(false);
    expect(devices.some((d) => d.id === newId)).toBe(true);
    expect(devices.some((d) => d.id === "dev-other-child")).toBe(true);
    expect(kv.has("revoked:device:dev-old")).toBe(true);

    // Location history survived deletion by migrating onto the new enrollment!
    expect(pings).toHaveLength(2);
    expect(pings.every((p) => p.deviceId === newId)).toBe(true);

    // Parent-visible replacement notice was raised and never contains deviceFingerprint.
    expect(alerts).toHaveLength(1);
    const notice = alerts[0]!;
    expect(notice.category).toBe("tamper");
    expect(notice.severity).toBe("warning");
    // #2167: it is the same device, so neither text may speak of a new one that replaced another.
    expect(notice.title).toBe("A device was connected again");
    expect(String(notice.body)).toMatch(/^.*SM-F721B.* was connected to OSRA again, and its older entry was removed\./);
    expect((notice.metadata as Record<string, unknown>).type).toBe("device_replaced");
    expect((notice.metadata as Record<string, unknown>).replacedDeviceId).toBe("dev-old");
    expect(JSON.stringify(notice)).not.toContain(FP_FLIP_A);

    // Parent device list shows only the new row and strips deviceFingerprint.
    const list = await app.inject({ method: "GET", url: "/v1/devices", headers: authHeader(app) });
    expect(list.statusCode).toBe(200);
    expect(list.body).not.toContain(FP_FLIP_A);
    const child1Rows = (list.json().devices as Array<{ id: string; childId: string }>).filter((d) => d.childId === "child-1");
    expect(child1Rows.map((d) => d.id)).toEqual([newId]);

    await app.close();
  });

  it("never retires a distinct handset of the same child — whether online, offline, PIN-removed, or legacy fingerprint-less (osra-security#114)", async () => {
    const distinctOnline = makeDevice({ id: "dev-fp-b-online", deviceFingerprint: FP_FLIP_B, status: "online" });
    const distinctOffline = makeDevice({
      id: "dev-fp-b-offline",
      deviceFingerprint: FP_FLIP_B,
      status: "offline",
      lastSeen: new Date(Date.now() - 90 * 60_000),
    });
    const legacyOffline = makeDevice({
      id: "dev-legacy-offline",
      deviceFingerprint: null,
      status: "offline",
      lastSeen: new Date(Date.now() - 90 * 60_000),
    });
    const legacyPinRemoved = makeDevice({
      id: "dev-legacy-pin",
      deviceFingerprint: null,
      protectionRemovedAt: new Date(Date.now() - 5 * 60_000),
      status: "offline",
      lastSeen: new Date(Date.now() - 5 * 60_000),
    });
    const legacyStaleOnline = makeDevice({
      id: "dev-legacy-stale",
      deviceFingerprint: null,
      status: "online",
      lastSeen: new Date(Date.now() - 45 * 60_000),
    });
    const devices = [distinctOnline, distinctOffline, legacyOffline, legacyPinRemoved, legacyStaleOnline];
    const alerts: Array<Record<string, unknown>> = [];
    wireDeviceStore(devices, [], alerts);

    const app = await buildApp(deviceRoutes, "/v1/devices", { sessionGuard: true, pairedAtHook: true });
    const { device: pendingDevice, token: newToken } = await runPairFlow(app, "234567", {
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

    // Every single distinct or legacy handset stays intact and unrevoked (no silent unprotection!).
    for (const keptId of ["dev-fp-b-online", "dev-fp-b-offline", "dev-legacy-offline", "dev-legacy-pin", "dev-legacy-stale", newId]) {
      expect(devices.some((d) => d.id === keptId)).toBe(true);
      expect(kv.has(`revoked:device:${keptId}`)).toBe(false);
    }
    expect(alerts).toHaveLength(0);

    // Ambiguous legacy stale row still surfaces as `offline` on parent reads so the parent can remove it explicitly (#1353).
    const list = await app.inject({ method: "GET", url: "/v1/devices", headers: authHeader(app) });
    const byId = Object.fromEntries((list.json().devices as Array<{ id: string; status: string }>).map((d) => [d.id, d.status]));
    expect(byId["dev-legacy-stale"]).toBe("offline");
    expect(byId["dev-legacy-pin"]).toBe("offline");
    expect(byId["dev-fp-b-offline"]).toBe("offline");
    await app.close();
  });

  it("concurrent same-millisecond and reverse-order first-proof acknowledgments always leave exactly one current row (osra-security#114)", async () => {
    const sameInstant = new Date("2026-12-03T00:00:00.000Z");
    const devA = makeDevice({ id: "dev-a", deviceFingerprint: FP_FLIP_A, pairedAt: sameInstant });
    const devB = makeDevice({ id: "dev-b", deviceFingerprint: FP_FLIP_A, pairedAt: sameInstant });
    const devices = [devA, devB];
    const pings: StoredPing[] = [
      { id: "p-a", childId: "child-1", deviceId: "dev-a", lat: 25.1, lng: 55.1 },
      { id: "p-b", childId: "child-1", deviceId: "dev-b", lat: 25.2, lng: 55.2 },
    ];
    const alerts: Array<Record<string, unknown>> = [];
    wireDeviceStore(devices, pings, alerts);

    const warnLogs: unknown[] = [];
    const fakeLog = { warn: (...args: unknown[]) => warnLogs.push(args) } as unknown as Parameters<typeof retireSupersededDevices>[2];

    // Both enrollments reconcile concurrently at the exact same pairedAt instant:
    // deterministic total order `(pairedAt, id)` ensures dev-a < dev-b, so ONLY dev-b survives.
    await Promise.all([
      retireSupersededDevices("dev-a", sameInstant, fakeLog),
      retireSupersededDevices("dev-b", sameInstant, fakeLog),
    ]);

    expect(devices.map((d) => d.id)).toEqual(["dev-b"]);
    expect(kv.has("revoked:device:dev-a")).toBe(true);
    expect(kv.has("revoked:device:dev-b")).toBe(false);
    expect(pings.every((p) => p.deviceId === "dev-b")).toBe(true);
    expect(alerts).toHaveLength(1);
    expect(JSON.stringify(warnLogs)).not.toContain(FP_FLIP_A);

    // Reverse-order proof: an older enrollment finishing reconciliation AFTER a newer one cannot delete the newer one.
    const devC = makeDevice({
      id: "dev-c",
      deviceFingerprint: FP_FLIP_A,
      pairedAt: new Date(sameInstant.getTime() + 1_000),
    });
    devices.push(devC);
    const retiredByOlder = await retireSupersededDevices("dev-b", new Date(sameInstant.getTime() + 2_000), fakeLog);
    expect(retiredByOlder).toEqual([]);
    expect(devices.map((d) => d.id).sort()).toEqual(["dev-b", "dev-c"]);

    const retiredByNewer = await retireSupersededDevices("dev-c", new Date(sameInstant.getTime() + 2_000), fakeLog);
    expect(retiredByNewer).toEqual(["dev-b"]);
    expect(devices.map((d) => d.id)).toEqual(["dev-c"]);
    expect(pings.every((p) => p.deviceId === "dev-c")).toBe(true);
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

  it("expires un-acked DeviceCommands, migrates command history, and commits device_replaced alert atomically even when Redis fails post-commit (osra-security#114)", async () => {
    const t0 = new Date("2026-12-03T00:00:00.000Z");
    const t1 = new Date("2026-12-03T00:05:00.000Z");
    const oldDev = makeDevice({ id: "dev-old", deviceFingerprint: FP_FLIP_A, pairedAt: t0 });
    const newDev = makeDevice({ id: "dev-new", deviceFingerprint: FP_FLIP_A, pairedAt: t1 });
    const devices = [oldDev, newDev];
    const pings: StoredPing[] = [{ id: "p-1", childId: "child-1", deviceId: "dev-old", lat: 25.2, lng: 55.3 }];
    const commands: StoredCommand[] = [
      { id: "cmd-pending", deviceId: "dev-old", type: "lock", status: "pending" },
      { id: "cmd-delivered", deviceId: "dev-old", type: "pause_internet", status: "delivered" },
      { id: "cmd-acked", deviceId: "dev-old", type: "ring", status: "acked" },
    ];
    const alerts: Array<Record<string, unknown>> = [];
    wireDeviceStore(devices, pings, alerts, commands);

    // Inject transient Redis failure during post-commit `markDeviceRevoked`.
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockRejectedValueOnce(new Error("redis_connection_lost"));
    const warnLogs: unknown[] = [];
    const fakeLog = { warn: (...args: unknown[]) => warnLogs.push(args) } as unknown as Parameters<typeof retireSupersededDevices>[2];

    const retired = await retireSupersededDevices("dev-new", t1, fakeLog);
    expect(retired).toEqual(["dev-old"]);
    expect(devices.map((d) => d.id)).toEqual(["dev-new"]);

    // Location AND command history survived deletion; pending/delivered commands expired so stale locks never fire.
    expect(pings).toEqual([{ id: "p-1", childId: "child-1", deviceId: "dev-new", lat: 25.2, lng: 55.3 }]);
    expect(commands).toEqual([
      {
        id: "cmd-pending",
        deviceId: "dev-new",
        type: "lock",
        status: "expired",
        result: { reason: "not_delivered", cause: "device_repaired", supersededDeviceId: "dev-old" },
      },
      {
        id: "cmd-delivered",
        deviceId: "dev-new",
        type: "pause_internet",
        status: "expired",
        result: { reason: "not_delivered", cause: "device_repaired", supersededDeviceId: "dev-old" },
      },
      { id: "cmd-acked", deviceId: "dev-new", type: "ring", status: "acked" },
    ]);

    // Parent-visible `device_replaced` alert committed durably inside the transaction despite Redis failing!
    expect(alerts).toHaveLength(1);
    expect((alerts[0]!.metadata as Record<string, unknown>).type).toBe("device_replaced");
    expect(JSON.stringify(warnLogs)).not.toContain(FP_FLIP_A);
  });

  it("rolls back LocationPing and DeviceCommand migrations and writes zero alerts when conditional deleteMany matches 0 rows (osra-security#114)", async () => {
    const t0 = new Date("2026-12-03T00:00:00.000Z");
    const t1 = new Date("2026-12-03T00:05:00.000Z");
    const oldDev = makeDevice({ id: "dev-old", deviceFingerprint: FP_FLIP_A, pairedAt: t0 });
    const newDev = makeDevice({ id: "dev-new", deviceFingerprint: FP_FLIP_A, pairedAt: t1 });
    const devices = [oldDev, newDev];
    const pings: StoredPing[] = [{ id: "p-1", childId: "child-1", deviceId: "dev-old", lat: 25.2, lng: 55.3 }];
    const commands: StoredCommand[] = [{ id: "cmd-1", deviceId: "dev-old", type: "lock", status: "pending" }];
    const alerts: Array<Record<string, unknown>> = [];
    wireDeviceStore(devices, pings, alerts, commands);

    // Force guarded deleteMany to return 0 (simulating a concurrent worker winning or order predicate failing).
    prismaMock.device.deleteMany.mockResolvedValueOnce({ count: 0 });

    const retired = await retireSupersededDevices("dev-new", t1);
    expect(retired).toEqual([]);
    // Rollback restored LocationPing and DeviceCommand intact on `dev-old` and created 0 alerts.
    expect(pings).toEqual([{ id: "p-1", childId: "child-1", deviceId: "dev-old", lat: 25.2, lng: 55.3 }]);
    expect(commands).toEqual([{ id: "cmd-1", deviceId: "dev-old", type: "lock", status: "pending" }]);
    expect(alerts).toHaveLength(0);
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
    expect(meRes.body).not.toContain(FP_FLIP_A);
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

  it("touchLastSeen and POST /:id/apps keep a PIN-removed device offline even when a stale pre-read snapshot had protectionRemovedAt: null (osra-security#115)", async () => {
    const storedRow = makeDevice({
      id: "dev-removed",
      status: "offline",
      lastSeen: new Date(Date.now() - 10 * 60_000),
      // Committed concurrently AFTER the request loaded its snapshot.
      protectionRemovedAt: new Date(Date.now() - 1 * 60_000),
    });
    const staleSnapshot = {
      ...storedRow,
      protectionRemovedAt: null,
    };
    const devices = [storedRow];
    wireDeviceStore(devices);

    // 1. touchLastSeen called with stale snapshot (`protectionRemovedAt: null`): DB write MUST keep `status: "offline"` and refresh `lastSeen`.
    const oldLastSeen = storedRow.lastSeen;
    await touchLastSeen(staleSnapshot, new Date());
    expect(storedRow.status).toBe("offline");
    expect(storedRow.lastSeen.getTime()).toBeGreaterThan(oldLastSeen.getTime());

    // 2. POST /:id/apps when requireFamily loaded a stale snapshot (`protectionRemovedAt: null`)
    //    while DB already has `protectionRemovedAt` set: transaction MUST keep `status: "offline"`.
    prismaMock.device.findUnique.mockResolvedValueOnce(staleSnapshot);
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "c1",
      childId: "child-1",
      jurisdiction: "US",
      revokedAt: null,
      expiresAt: null,
    });
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const res = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-removed/apps",
      headers: deviceHeader(app, { deviceId: "dev-removed", childId: "child-1", familyId: "fam-1" }),
      payload: { version: 1, apps: [] },
    });
    expect(res.statusCode).toBe(202);
    expect(storedRow.status).toBe("offline");

    // 3. POST /:id/telemetry when requireFamily loaded a stale snapshot (`protectionRemovedAt: null`)
    //    while DB already has `protectionRemovedAt` set (Ahmed's 4th writer, osra-security#115):
    //    telemetry fields save, but `status` MUST remain `"offline"`.
    prismaMock.device.findUnique.mockResolvedValueOnce(staleSnapshot);
    const telRes = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-removed/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-removed", childId: "child-1", familyId: "fam-1" }),
      payload: { batteryPct: 77 },
    });
    expect(telRes.statusCode).toBe(202);
    expect(storedRow.batteryPct).toBe(77);
    expect(storedRow.status).toBe("offline");

    // 4. Reverse-order race (Codex osra-security#115): normal telemetry read a STALE `protectionRemovedAt`,
    //    then a newer re-grant restored `protectionRemovedAt: null` & `status: "online"` before write:
    //    telemetry MUST keep `status: "online"` (never overwrite with stale `"offline"`).
    const recoveredRow = makeDevice({
      id: "dev-recovered",
      status: "online",
      lastSeen: new Date(Date.now() - 2 * 60_000),
      protectionRemovedAt: null,
    });
    const staleRemovedSnapshot = {
      ...recoveredRow,
      status: "offline",
      protectionRemovedAt: new Date(Date.now() - 10 * 60_000),
    };
    devices.push(recoveredRow);
    prismaMock.device.findUnique.mockResolvedValueOnce(staleRemovedSnapshot);
    const reverseRes = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-recovered/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-recovered", childId: "child-1", familyId: "fam-1" }),
      payload: { batteryPct: 81 },
    });
    expect(reverseRes.statusCode).toBe(202);
    expect(recoveredRow.batteryPct).toBe(81);
    expect(recoveredRow.status).toBe("online");

    // 5. Concurrent newer PIN removal during `adminGranted` telemetry MUST NOT be erased by CAS:
    //    pre-read observed `protectionRemovedAt: null`, but DB now holds a newer removal marker.
    const newlyRemovedAt = new Date(Date.now() - 5_000);
    const regrantRaceRow = makeDevice({
      id: "dev-regrant-race",
      status: "offline",
      protectionRemovedAt: newlyRemovedAt,
      protectionRemovedReason: "parent_pin",
    });
    devices.push(regrantRaceRow);
    prismaMock.device.findUnique.mockResolvedValueOnce({ ...regrantRaceRow, protectionRemovedAt: null, status: "online" });
    const regrantRes = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-regrant-race/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-regrant-race", childId: "child-1", familyId: "fam-1" }),
      payload: {
        batteryPct: 82,
        capabilities: {
          client: { app: "child-android", version: "0.2.0", build: 42, flavour: "full" },
          grants: {
            accessibility: "granted",
            usage_access: "granted",
            overlay: "granted",
            device_admin: "granted",
            web_filter: "granted",
            location: "granted",
            private_dns: "granted", battery: "granted",
          },
          features: {},
        },
      },
    });
    expect(regrantRes.statusCode).toBe(202);
    expect(regrantRaceRow.protectionRemovedAt).toEqual(newlyRemovedAt);
    expect(regrantRaceRow.status).toBe("offline");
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
