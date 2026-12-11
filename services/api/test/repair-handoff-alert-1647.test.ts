import { beforeEach, describe, expect, it, vi } from "vitest";
import { alertsRoutes } from "../src/routes/alerts.js";
import { retireSupersededDevices } from "../src/lib/deviceRetirement.js";
import { encryptSecret } from "../src/lib/secretVault.js";
import { getRedis } from "../src/redis.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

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
});
