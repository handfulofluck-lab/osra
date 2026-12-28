import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { deviceLifecycleLockKey, enqueueDeviceCommand } from "../src/lib/deviceCommands.js";
import { retireSupersededDevices } from "../src/lib/deviceRetirement.js";
import { protectionOffAt } from "../src/lib/deviceSetup.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { getRedis } from "../src/redis.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { MockRedis, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});

vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const FP_FLIP = "c".repeat(64);
const DEV_TEST_KEY = "b".repeat(64);
const INTERNAL_TEST_HMAC = "a".repeat(32);

const ADMIN_GRANTED_CAPS = {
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
};

describe("#1647 Part 2: unpaired_by_parent_pin alert + pending Lock/Ring disposition on re-pair retirement", () => {
  beforeEach(() => {
    resetPrismaMock();
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");
    redis.get.mockResolvedValue(null);
    redis.del.mockResolvedValue(1);
    redis.publish.mockResolvedValue(1);
  });

  it("marks device offline, backfills null fingerprint, strips fingerprint from alert, and raises critical parent alert on unpaired_by_parent_pin", async () => {
    const devRow: Record<string, unknown> = {
      id: "dev-legacy-1",
      childId: "child-1",
      platform: "android",
      model: "SM-F721B",
      status: "online",
      pairedAt: new Date(Date.now() - 3_600_000),
      setupCompletedAt: new Date(Date.now() - 3_500_000),
      protectionRemovedAt: null,
      protectionRemovedReason: null,
      deviceFingerprint: null,
      internalSecret: encryptSecret(DEV_TEST_KEY),
    };
    const createdAlerts: Array<Record<string, unknown>> = [];

    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      where.id === devRow.id ? { ...devRow } : null,
    );
    prismaMock.device.update.mockImplementation(async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
      if (where.id === devRow.id) Object.assign(devRow, data);
      return { ...devRow };
    });
    prismaMock.device.updateMany.mockImplementation(async ({ where, data }: { where: Record<string, unknown>; data: Record<string, unknown> }) => {
      if (where.id === devRow.id && where.deviceFingerprint === null && devRow.deviceFingerprint === null) {
        Object.assign(devRow, data);
        return { count: 1 };
      }
      return { count: 0 };
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Zayd",
      family: { timezone: "Asia/Dubai" },
    });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const row = { id: "alert-unpair-1", createdAt: new Date(), lastActivityAt: new Date(), ...data };
      createdAlerts.push(row);
      return row;
    });
    prismaMock.parent.findMany.mockResolvedValue([]);

    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const payload = {
      childId: "child-1",
      deviceId: "dev-legacy-1",
      severity: "critical",
      category: "tamper",
      title: "Phone disconnected",
      body: "Disconnected",
      dedupeKey: "dev-legacy-1|unpaired_by_parent_pin|1765450000000",
      metadata: {
        type: "unpaired_by_parent_pin",
        deviceFingerprint: FP_FLIP,
      },
    };
    const rawBody = JSON.stringify(payload);
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2(DEV_TEST_KEY, rawBody, { caller: "device:dev-legacy-1" }),
      },
      payload: rawBody,
    });

    expect(res.statusCode, res.body).toBe(201);
    expect(devRow.status).toBe("offline");
    expect(devRow.protectionRemovedReason).toBe("unpaired_by_parent_pin");
    expect(devRow.protectionRemovedAt).toBeInstanceOf(Date);
    expect(devRow.deviceFingerprint).toBe(FP_FLIP);

    expect(createdAlerts).toHaveLength(1);
    const alert = createdAlerts[0]!;
    expect(alert.category).toBe("tamper");
    expect(alert.severity).toBe("critical");
    expect(alert.title).toBe("Phone disconnected");
    expect(String(alert.body)).toContain("Zayd's phone was disconnected");
    expect(JSON.stringify(alert)).not.toContain(FP_FLIP);
    const meta = alert.metadata as Record<string, unknown>;
    expect(meta.type).toBe("unpaired_by_parent_pin");
    expect(meta.bodyKey).toBe("alertBodyUnpairedByParentPin");
    expect(meta.bodyParams).toEqual({ childName: "Zayd" });
    await app.close();
  });

  it("retires the old device on re-pair, marks pending Lock/Ring commands expired with reason not_delivered, migrates them, and reports the undelivered count", async () => {
    const oldPaired = new Date("2026-12-10T20:00:00.000Z");
    const newPaired = new Date("2026-12-10T20:30:00.000Z");
    const devices: Array<Record<string, unknown>> = [
      {
        id: "dev-old-flip",
        childId: "child-1",
        platform: "android",
        model: "SM-F721B",
        displayName: null,
        pairedAt: oldPaired,
        deviceFingerprint: FP_FLIP,
        child: { familyId: "fam-1", displayName: "Zayd" },
      },
      {
        id: "dev-new-flip",
        childId: "child-1",
        platform: "android",
        model: "SM-F721B",
        displayName: null,
        pairedAt: newPaired,
        deviceFingerprint: FP_FLIP,
        child: { familyId: "fam-1", displayName: "Zayd" },
      },
    ];
    const commands: Array<Record<string, unknown>> = [
      { id: "cmd-lock-1", deviceId: "dev-old-flip", type: "lock", status: "pending", result: null },
      { id: "cmd-ring-1", deviceId: "dev-old-flip", type: "ring", status: "pending", result: null },
      { id: "cmd-acked-1", deviceId: "dev-old-flip", type: "lock", status: "acked", result: { ok: true } },
    ];
    const alerts: Array<Record<string, unknown>> = [];

    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => fn(prismaMock));
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      devices.find((d) => d.id === where.id) ?? null,
    );
    prismaMock.device.findMany.mockImplementation(async ({ where }: { where: Record<string, unknown> }) =>
      devices.filter((d) => d.childId === where.childId && d.id !== (where.id as { not?: string })?.not && d.deviceFingerprint === where.deviceFingerprint),
    );
    prismaMock.locationPing.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.deviceCommand.findMany.mockImplementation(
      async ({ where }: { where: { deviceId: string; status?: { in: string[] } } }) =>
        commands.filter((c) => c.deviceId === where.deviceId && (!where.status?.in || where.status.in.includes(String(c.status)))),
    );
    prismaMock.deviceCommand.updateMany.mockImplementation(
      async ({ where, data }: { where: { deviceId: string; status?: { in: string[] } }; data: Record<string, unknown> }) => {
        let count = 0;
        for (const c of commands) {
          if (c.deviceId !== where.deviceId) continue;
          if (where.status?.in && !where.status.in.includes(String(c.status))) continue;
          Object.assign(c, data);
          count++;
        }
        return { count };
      },
    );
    prismaMock.device.deleteMany.mockImplementation(async ({ where }: { where: { id: string } }) => {
      const idx = devices.findIndex((d) => d.id === where.id);
      if (idx === -1) return { count: 0 };
      devices.splice(idx, 1);
      return { count: 1 };
    });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const row = { id: `alert-${alerts.length + 1}`, createdAt: new Date(), lastActivityAt: new Date(), ...data };
      alerts.push(row);
      return row;
    });
    prismaMock.parent.findMany.mockResolvedValue([]);

    const retired = await retireSupersededDevices("dev-new-flip", newPaired);

    expect(retired).toEqual(["dev-old-flip"]);
    expect(devices.map((d) => d.id)).toEqual(["dev-new-flip"]);
    // Pending lock + ring are expired with explicit `not_delivered` reason and migrated to new device; acked stays acked.
    expect(commands.every((c) => c.deviceId === "dev-new-flip")).toBe(true);
    expect(commands.find((c) => c.id === "cmd-lock-1")).toMatchObject({
      status: "expired",
      result: { reason: "not_delivered", cause: "device_repaired", supersededDeviceId: "dev-old-flip" },
    });
    expect(commands.find((c) => c.id === "cmd-ring-1")).toMatchObject({
      status: "expired",
      result: { reason: "not_delivered", cause: "device_repaired", supersededDeviceId: "dev-old-flip" },
    });
    expect(commands.find((c) => c.id === "cmd-acked-1")?.status).toBe("acked");

    expect(alerts).toHaveLength(1);
    const meta = alerts[0]!.metadata as Record<string, unknown>;
    expect(meta.notDeliveredCommandCount).toBe(2);
    expect(meta.notDeliveredCommandTypes).toEqual(["lock", "ring"]);
    expect(String(alerts[0]!.body)).toContain("2 pending commands (lock, ring) were not delivered before re-pair.");
  });

  it("rejects non-device HMAC callers sending metadata.type = unpaired_by_parent_pin with 403 and writes nothing", async () => {
    process.env.INTERNAL_HMAC_SECRET = INTERNAL_TEST_HMAC;
    // Stub a valid child/consent/alert sink so removing the guard would genuinely persist a 201 alert.
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Zayd",
      family: { timezone: "Asia/Dubai" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockResolvedValue({ id: "alert-spoofed", createdAt: new Date(), lastActivityAt: new Date() });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const rawBody = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-legacy-1",
      severity: "critical",
      category: "tamper",
      title: "Spoofed disconnect",
      body: "Spoofed body",
      metadata: { type: "unpaired_by_parent_pin" },
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2(INTERNAL_TEST_HMAC, rawBody, { caller: "ai-engine" }),
      },
      payload: rawBody,
    });

    expect(res.statusCode, res.body).toBe(403);
    expect(res.json()).toMatchObject({ error: "unpaired_by_parent_pin_device_only" });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects device-authenticated unpaired_by_parent_pin alerts with a non-tamper category (400)", async () => {
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-legacy-1",
      childId: "child-1",
      internalSecret: encryptSecret(DEV_TEST_KEY),
    });
    prismaMock.child.findUnique.mockResolvedValue({
      id: "child-1",
      familyId: "fam-1",
      displayName: "Zayd",
      family: { timezone: "Asia/Dubai" },
    });
    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockResolvedValue({ id: "alert-wrong-cat", createdAt: new Date(), lastActivityAt: new Date() });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const rawBody = JSON.stringify({
      childId: "child-1",
      deviceId: "dev-legacy-1",
      severity: "critical",
      category: "ai_concern",
      title: "Wrong category",
      body: "Wrong category body",
      metadata: { type: "unpaired_by_parent_pin" },
    });
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: {
        "content-type": "application/json",
        ...signV2(DEV_TEST_KEY, rawBody, { caller: "device:dev-legacy-1" }),
      },
      payload: rawBody,
    });

    expect(res.statusCode, res.body).toBe(400);
    expect(res.json()).toMatchObject({ error: "unpaired_by_parent_pin_requires_tamper" });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(prismaMock.device.update).not.toHaveBeenCalled();
    await app.close();
  });

  it("keeps unpaired_by_parent_pin sticky offline during the 60 s handoff window (+5 s), recovers after +90 s if unpair was interrupted, and preserves parent_pin recovery", async () => {
    const nowMs = Date.now();
    const recentRemovedAt = new Date(nowMs - 5_000);
    const elapsedRemovedAt = new Date(nowMs - 90_000);
    expect(protectionOffAt(recentRemovedAt, true, "unpaired_by_parent_pin", new Date(nowMs))).toBe(true);
    expect(protectionOffAt(elapsedRemovedAt, true, "unpaired_by_parent_pin", new Date(nowMs))).toBe(false);
    expect(protectionOffAt(recentRemovedAt, true, "parent_pin", new Date(nowMs))).toBe(false);
    expect(protectionOffAt(recentRemovedAt, false, "parent_pin", new Date(nowMs))).toBe(true);
    expect(protectionOffAt(null, true, "unpaired_by_parent_pin", new Date(nowMs))).toBe(false);

    const matchWhere = (row: Record<string, unknown>, where: Record<string, unknown>): boolean => {
      if (where.id !== undefined && row.id !== where.id) return false;
      if (where.protectionRemovedAt === null && row.protectionRemovedAt !== null) return false;
      if (where.protectionRemovedAt instanceof Date) {
        const cur = row.protectionRemovedAt as Date | null;
        if (!cur || cur.getTime() !== where.protectionRemovedAt.getTime()) return false;
      } else if (where.protectionRemovedAt && typeof where.protectionRemovedAt === "object") {
        const cond = where.protectionRemovedAt as { not?: unknown; lte?: Date };
        if ("not" in cond && row.protectionRemovedAt === null) return false;
        if (cond.lte instanceof Date) {
          const cur = row.protectionRemovedAt as Date | null;
          if (!cur || cur.getTime() > cond.lte.getTime()) return false;
        }
      }
      if (where.protectionRemovedReason === null && row.protectionRemovedReason !== null) return false;
      if (
        where.protectionRemovedReason &&
        typeof where.protectionRemovedReason === "object" &&
        "not" in where.protectionRemovedReason
      ) {
        const notVal = (where.protectionRemovedReason as { not: unknown }).not;
        if (row.protectionRemovedReason === null || row.protectionRemovedReason === notVal) return false;
      }
      if (Array.isArray(where.OR)) {
        if (!(where.OR as Record<string, unknown>[]).some((c) => matchWhere(row, c))) return false;
      }
      return true;
    };

    const unpairedRecentRow: Record<string, unknown> = {
      id: "dev-unpaired-5s",
      childId: "child-1",
      platform: "android",
      model: "SM-F721B",
      status: "offline",
      pairedAt: new Date(nowMs - 86_400_000),
      setupCompletedAt: new Date(nowMs - 86_000_000),
      protectionRemovedAt: recentRemovedAt,
      protectionRemovedReason: "unpaired_by_parent_pin",
      child: { id: "child-1", familyId: "fam-1", displayName: "Zayd" },
    };
    const unpairedElapsedRow: Record<string, unknown> = {
      id: "dev-unpaired-90s",
      childId: "child-1",
      platform: "android",
      model: "SM-F721B",
      status: "offline",
      pairedAt: new Date(nowMs - 86_400_000),
      setupCompletedAt: new Date(nowMs - 86_000_000),
      protectionRemovedAt: elapsedRemovedAt,
      protectionRemovedReason: "unpaired_by_parent_pin",
      child: { id: "child-1", familyId: "fam-1", displayName: "Zayd" },
    };
    const pinRemovedRow: Record<string, unknown> = {
      id: "dev-pin-removed-1",
      childId: "child-1",
      platform: "android",
      model: "SM-F721B",
      status: "offline",
      pairedAt: new Date(nowMs - 86_400_000),
      setupCompletedAt: new Date(nowMs - 86_000_000),
      protectionRemovedAt: recentRemovedAt,
      protectionRemovedReason: "parent_pin",
      child: { id: "child-1", familyId: "fam-1", displayName: "Zayd" },
    };
    const raceRow: Record<string, unknown> = {
      id: "dev-race-1",
      childId: "child-1",
      platform: "android",
      model: "SM-F721B",
      status: "offline",
      pairedAt: new Date(nowMs - 86_400_000),
      setupCompletedAt: new Date(nowMs - 86_000_000),
      protectionRemovedAt: recentRemovedAt,
      protectionRemovedReason: "unpaired_by_parent_pin",
      child: { id: "child-1", familyId: "fam-1", displayName: "Zayd" },
    };
    const rows = new Map<string, Record<string, unknown>>([
      [String(unpairedRecentRow.id), unpairedRecentRow],
      [String(unpairedElapsedRow.id), unpairedElapsedRow],
      [String(pinRemovedRow.id), pinRemovedRow],
      [String(raceRow.id), raceRow],
    ]);

    prismaMock.consentRecord.findFirst.mockResolvedValue({ id: "consent-1", revokedAt: null });
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
      const r = rows.get(where.id);
      return r ? { ...r } : null;
    });
    prismaMock.device.update.mockImplementation(async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
      const r = rows.get(where.id);
      if (r) Object.assign(r, data);
      return r ? { ...r } : null;
    });
    prismaMock.device.updateMany.mockImplementation(async ({ where, data }: { where: Record<string, unknown>; data: Record<string, unknown> }) => {
      let count = 0;
      for (const r of rows.values()) {
        if (matchWhere(r, where)) {
          Object.assign(r, data);
          count++;
        }
      }
      return { count };
    });

    const app = await buildApp(deviceRoutes, "/v1/devices");

    // 1. Report at +5 s with adminGranted stays offline and preserves the disconnect marker.
    const res5s = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-unpaired-5s/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-unpaired-5s", childId: "child-1", familyId: "fam-1" }),
      payload: { batteryPct: 80, capabilities: ADMIN_GRANTED_CAPS },
    });
    expect(res5s.statusCode, res5s.body).toBe(202);
    expect(unpairedRecentRow.status).toBe("offline");
    expect(unpairedRecentRow.protectionRemovedAt).toEqual(recentRemovedAt);
    expect(unpairedRecentRow.protectionRemovedReason).toBe("unpaired_by_parent_pin");

    // 2. Report at +90 s with adminGranted proves the phone kept its credentials (unpair interrupted)
    //    and recovers to online, clearing protectionRemovedAt / protectionRemovedReason atomically.
    const res90s = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-unpaired-90s/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-unpaired-90s", childId: "child-1", familyId: "fam-1" }),
      payload: { batteryPct: 81, capabilities: ADMIN_GRANTED_CAPS },
    });
    expect(res90s.statusCode, res90s.body).toBe(202);
    expect(unpairedElapsedRow.status).toBe("online");
    expect(unpairedElapsedRow.protectionRemovedAt).toBeNull();
    expect(unpairedElapsedRow.protectionRemovedReason).toBeNull();

    // 3. Concurrent race at +5 s: pre-read saw `parent_pin`, but DB transitioned to
    //    `unpaired_by_parent_pin` before the conditional `updateMany` ran — marker MUST NOT be cleared.
    prismaMock.device.findUnique.mockResolvedValueOnce({
      ...raceRow,
      protectionRemovedReason: "parent_pin",
    });
    const resRace = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-race-1/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-race-1", childId: "child-1", familyId: "fam-1" }),
      payload: { batteryPct: 79, capabilities: ADMIN_GRANTED_CAPS },
    });
    expect(resRace.statusCode, resRace.body).toBe(202);
    expect(raceRow.status).toBe("offline");
    expect(raceRow.protectionRemovedAt).toEqual(recentRemovedAt);
    expect(raceRow.protectionRemovedReason).toBe("unpaired_by_parent_pin");

    // 4. Control (#1419): `parent_pin` removal at +5 s with `adminGranted: true` still recovers immediately.
    const resPin = await app.inject({
      method: "POST",
      url: "/v1/devices/dev-pin-removed-1/telemetry",
      headers: deviceHeader(app, { deviceId: "dev-pin-removed-1", childId: "child-1", familyId: "fam-1" }),
      payload: { batteryPct: 85, capabilities: ADMIN_GRANTED_CAPS },
    });
    expect(resPin.statusCode, resPin.body).toBe(202);
    expect(pinRemovedRow.status).toBe("online");
    expect(pinRemovedRow.protectionRemovedAt).toBeNull();
    expect(pinRemovedRow.protectionRemovedReason).toBeNull();

    await app.close();
  });

  it("serializes enqueueDeviceCommand and retireSupersededDevices on the same per-device advisory lock and counts only actually-expired rows", async () => {
    const lockKeysSeen: string[] = [];
    prismaMock.$executeRaw.mockImplementation(async (_strings: TemplateStringsArray, ...values: unknown[]) => {
      for (const v of values) {
        if (typeof v === "string") lockKeysSeen.push(v);
      }
      return 0;
    });
    const now = new Date("2026-12-11T16:00:00.000Z");
    prismaMock.deviceCommand.create.mockResolvedValue({
      id: "cmd-enq-1",
      deviceId: "dev-old-lock",
      type: "lock",
      payload: {},
      status: "pending",
      createdAt: now,
      expiresAt: new Date(now.getTime() + 60_000),
      attempts: 0,
    });
    await enqueueDeviceCommand("dev-old-lock", "lock", {});
    expect(lockKeysSeen).toContain(deviceLifecycleLockKey("dev-old-lock"));

    // Now simulate a concurrent ack settling `cmd-ring-1` between candidate read and updateMany:
    // the replacement notice MUST report count=1 / ["lock"], NOT the earlier read of 2 rows.
    lockKeysSeen.length = 0;
    const oldPaired = new Date("2026-12-10T20:00:00.000Z");
    const newPaired = new Date("2026-12-10T20:30:00.000Z");
    const devices: Array<Record<string, unknown>> = [
      {
        id: "dev-old-lock",
        childId: "child-1",
        platform: "android",
        model: "SM-F721B",
        displayName: null,
        pairedAt: oldPaired,
        deviceFingerprint: FP_FLIP,
        child: { familyId: "fam-1", displayName: "Zayd" },
      },
      {
        id: "dev-new-lock",
        childId: "child-1",
        platform: "android",
        model: "SM-F721B",
        displayName: null,
        pairedAt: newPaired,
        deviceFingerprint: FP_FLIP,
        child: { familyId: "fam-1", displayName: "Zayd" },
      },
    ];
    const commands: Array<Record<string, unknown>> = [
      { id: "cmd-lock-1", deviceId: "dev-old-lock", type: "lock", status: "pending", result: null },
      { id: "cmd-ring-1", deviceId: "dev-old-lock", type: "ring", status: "delivered", result: null },
    ];
    const alerts: Array<Record<string, unknown>> = [];
    let simulatedConcurrentAck = false;

    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => fn(prismaMock));
    prismaMock.device.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) =>
      devices.find((d) => d.id === where.id) ?? null,
    );
    prismaMock.device.findMany.mockImplementation(async ({ where }: { where: Record<string, unknown> }) =>
      devices.filter((d) => d.childId === where.childId && d.id !== (where.id as { not?: string })?.not && d.deviceFingerprint === where.deviceFingerprint),
    );
    prismaMock.locationPing.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.deviceCommand.findMany.mockImplementation(
      async ({ where }: { where: { deviceId: string; id?: { in: string[] }; status?: string | { in: string[] } } }) =>
        commands.filter((c) => {
          if (c.deviceId !== where.deviceId) return false;
          if (where.id?.in && !where.id.in.includes(String(c.id))) return false;
          if (typeof where.status === "string" && c.status !== where.status) return false;
          if (where.status && typeof where.status === "object" && where.status.in && !where.status.in.includes(String(c.status))) {
            return false;
          }
          return true;
        }),
    );
    prismaMock.deviceCommand.updateMany.mockImplementation(
      async ({
        where,
        data,
      }: {
        where: { deviceId: string; id?: { in: string[] }; status?: { in: string[] } };
        data: Record<string, unknown>;
      }) => {
        // Right before the targeted expire update, simulate a concurrent device ack settling `cmd-ring-1`.
        if (!simulatedConcurrentAck && where.id?.in) {
          simulatedConcurrentAck = true;
          const ring = commands.find((c) => c.id === "cmd-ring-1");
          if (ring) ring.status = "acked";
        }
        let count = 0;
        for (const c of commands) {
          if (c.deviceId !== where.deviceId) continue;
          if (where.id?.in && !where.id.in.includes(String(c.id))) continue;
          if (where.status?.in && !where.status.in.includes(String(c.status))) continue;
          Object.assign(c, data);
          count++;
        }
        return { count };
      },
    );
    prismaMock.device.deleteMany.mockImplementation(async ({ where }: { where: { id: string } }) => {
      const idx = devices.findIndex((d) => d.id === where.id);
      if (idx === -1) return { count: 0 };
      devices.splice(idx, 1);
      return { count: 1 };
    });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      const row = { id: `alert-${alerts.length + 1}`, createdAt: new Date(), lastActivityAt: new Date(), ...data };
      alerts.push(row);
      return row;
    });
    prismaMock.parent.findMany.mockResolvedValue([]);

    const retired = await retireSupersededDevices("dev-new-lock", newPaired);

    expect(retired).toEqual(["dev-old-lock"]);
    expect(lockKeysSeen).toContain(deviceLifecycleLockKey("dev-old-lock"));
    expect(commands.find((c) => c.id === "cmd-lock-1")?.status).toBe("expired");
    expect(commands.find((c) => c.id === "cmd-ring-1")?.status).toBe("acked");
    expect(alerts).toHaveLength(1);
    const meta = alerts[0]!.metadata as Record<string, unknown>;
    expect(meta.notDeliveredCommandCount).toBe(1);
    expect(meta.notDeliveredCommandTypes).toEqual(["lock"]);
    expect(String(alerts[0]!.body)).toContain("1 pending command (lock) were not delivered before re-pair.");
  });
});
