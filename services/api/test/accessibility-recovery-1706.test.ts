import { beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { markOpenAccessibilityOffAlertsRestored } from "../src/lib/accessibilityRecovery.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const publishFamilyEvent = vi.fn().mockResolvedValue(undefined);
vi.mock("../src/realtime/gateway.js", () => ({
  publishFamilyEvent: (...args: unknown[]) => publishFamilyEvent(...args),
}));

/**
 * #1706 (Claude ruling 7638064433): When accessibility comes back on after a reported off episode:
 * 1. The child phone NEVER sets `acknowledged: true` on open `accessibility_off` / `accessibility`
 *    alerts — critical tamper alerts remain unread until a parent reviews them.
 * 2. Open accessibility-off alerts are stamped with `metadata.restoredAt` + `metadata.restoredBy`
 *    once (unrelated tamper alerts like `device_admin_removed` untouched).
 * 3. One calm `severity: "info"` alert (`alertTitleAccessibilityRestored` /
 *    `alertBodyAccessibilityRestored`) is stored once per off/on pair (deduped by `dedupeKey`).
 *
 * Mutants:
 * - Set `acknowledged: true` inside `markOpenAccessibilityOffAlertsRestored`:
 *   `keeps open accessibility_off alerts unacknowledged, stamps restoredAt once, and stores one calm info alert` fails.
 * - Drop the `isAccessibilityRestored` canonicalization in `alerts.ts`:
 *   `bodyKey` / `severity: "info"` / `restoredAt` assertions fail.
 */
describe("#1706 accessibility_restored preserves unread off alerts, stamps restoredAt, and records one calm info update", () => {
  beforeEach(() => {
    resetPrismaMock();
    publishFamilyEvent.mockClear();
  });

  it("keeps open accessibility_off alerts unacknowledged, stamps restoredAt once, and stores one calm info alert", async () => {
    const childId = "child-1706";
    const familyId = "fam-1706";
    const deviceId = "dev-1706";
    const createdAt = new Date("2026-12-12T00:10:00Z");

    prismaMock.device.findUnique.mockResolvedValue({
      id: deviceId,
      childId,
      hmacSecret: "dev-secret-1706",
      pairedAt: new Date("2026-12-01T09:00:00Z"),
      setupCompletedAt: new Date("2026-12-01T09:10:00Z"),
      capabilities: null,
      platform: "android",
    });
    prismaMock.child.findUnique.mockResolvedValue({
      id: childId,
      familyId,
      displayName: "Zayd",
      family: { timezone: "Asia/Qatar" },
    });

    const openAlerts: Array<{
      id: string;
      category: string;
      acknowledged: boolean;
      metadata: Record<string, unknown>;
    }> = [
      { id: "a-off", category: "tamper", acknowledged: false, metadata: { type: "accessibility_off" } },
      { id: "a-poll", category: "tamper", acknowledged: false, metadata: { type: "accessibility" } },
      { id: "a-admin", category: "tamper", acknowledged: false, metadata: { type: "device_admin_removed" } },
    ];
    prismaMock.alert.findMany.mockResolvedValue(openAlerts);
    prismaMock.alert.updateMany.mockImplementation(
      async ({ where, data }: { where: { id: string }; data: Record<string, unknown> }) => {
        const target = openAlerts.find((r) => r.id === where.id && !r.acknowledged);
        if (!target) return { count: 0 };
        expect(data.acknowledged).toBeUndefined();
        target.metadata = (data.metadata ?? target.metadata) as Record<string, unknown>;
        return { count: 1 };
      },
    );
    prismaMock.alert.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
      return openAlerts.find((r) => r.id === where.id) ?? null;
    });

    let storedRestored: Record<string, unknown> | null = null;
    prismaMock.alert.findFirst.mockImplementation(async () => storedRestored);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => {
      storedRestored = {
        id: "a-restored",
        createdAt,
        lastActivityAt: createdAt,
        acknowledged: false,
        ...data,
      };
      return storedRestored;
    });

    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const secret = "y".repeat(32);
    process.env.INTERNAL_HMAC_SECRET = secret;
    const body = {
      childId,
      deviceId,
      severity: "critical", // even if caller sends critical, server forces calm info
      category: "tamper",
      title: "Protection is back on",
      body: "Back on",
      metadata: { type: "accessibility_restored" },
      dedupeKey: `${deviceId}|accessibility_restored|1765500000000`,
    };
    const raw = JSON.stringify(body);
    const res = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(secret, raw, { caller: "ai-engine" }) },
      payload: raw,
    });

    expect(res.statusCode).toBe(201);
    const alert = res.json().alert;
    expect(alert.severity).toBe("info");
    expect(alert.title).toBe("Accessibility turned back on");
    expect(alert.body).toBe("Accessibility is back on for this device. Protection has resumed.");
    expect(alert.metadata).toEqual(
      expect.objectContaining({
        type: "accessibility_restored",
        bodyKey: "alertBodyAccessibilityRestored",
        bodyParams: {},
      }),
    );

    // Off alerts MUST stay unread (`acknowledged: false`) — child phone never marks an alert reviewed.
    expect(openAlerts.find((a) => a.id === "a-off")!.acknowledged).toBe(false);
    expect(openAlerts.find((a) => a.id === "a-poll")!.acknowledged).toBe(false);
    expect(openAlerts.find((a) => a.id === "a-admin")!.acknowledged).toBe(false);
    // Both accessibility off alerts carry `restoredAt` + `restoredBy`; unrelated admin alert untouched.
    expect(typeof openAlerts.find((a) => a.id === "a-off")!.metadata.restoredAt).toBe("string");
    expect(openAlerts.find((a) => a.id === "a-off")!.metadata.restoredBy).toBe("accessibility_restored");
    expect(typeof openAlerts.find((a) => a.id === "a-poll")!.metadata.restoredAt).toBe("string");
    expect(openAlerts.find((a) => a.id === "a-admin")!.metadata.restoredAt).toBeUndefined();

    // Repeat delivery for the same off/on pair dedupes (200) and does not re-stamp or create a second row.
    prismaMock.alert.updateMany.mockClear();
    prismaMock.alert.create.mockClear();
    const res2 = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(secret, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res2.statusCode).toBe(200);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.updateMany).not.toHaveBeenCalled();
  });

  it("markOpenAccessibilityOffAlertsRestored stamps restoredBy=telemetry without touching acknowledged", async () => {
    const restoredAt = new Date("2026-12-12T00:10:00Z");
    prismaMock.alert.findMany.mockResolvedValue([
      { id: "a-tel", category: "tamper", acknowledged: false, metadata: { type: "accessibility_off" } },
      {
        id: "a-already",
        category: "tamper",
        acknowledged: false,
        metadata: { type: "accessibility_off", restoredAt: "2026-12-12T00:05:00Z" },
      },
    ]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "a-tel",
      category: "tamper",
      acknowledged: false,
      metadata: { type: "accessibility_off", restoredAt: restoredAt.toISOString(), restoredBy: "telemetry" },
    });

    const stamped = await markOpenAccessibilityOffAlertsRestored({
      deviceId: "dev-1706",
      familyId: "fam-1706",
      restoredAt,
      source: "telemetry",
    });

    expect(stamped).toBe(1);
    expect(prismaMock.alert.updateMany).toHaveBeenCalledTimes(1);
    const callData = prismaMock.alert.updateMany.mock.calls[0][0].data as Record<string, unknown>;
    expect(callData.acknowledged).toBeUndefined();
    expect(callData.metadata).toEqual(
      expect.objectContaining({
        type: "accessibility_off",
        restoredAt: restoredAt.toISOString(),
        restoredBy: "telemetry",
      }),
    );
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
  });
});
