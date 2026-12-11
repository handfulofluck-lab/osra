import { beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { clearOpenAccessibilityOffAlerts } from "../src/lib/accessibilityRecovery.js";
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
 * #1706: When accessibility comes back on after a reported off alert, the server clears open
 * `accessibility_off` / `accessibility` tamper alerts for that device (idempotently, without
 * creating a bogus unlocalized alert or touching unrelated tamper alerts) and broadcasts the
 * cleared alert state to parent clients.
 *
 * Mutants:
 * - Remove the `accessibility_restored` branch in `services/api/src/routes/alerts.ts`:
 *   `clears open accessibility_off alerts on accessibility_restored without inserting a new alert row` fails.
 * - Drop the `isAccessibilityOffTamperAlert` filter in `clearOpenAccessibilityOffAlerts`:
 *   unrelated tamper alert `device_admin_removed` gets cleared and the assertion fails.
 */
describe("#1706 accessibility_restored clears parent accessibility-off status", () => {
  beforeEach(() => {
    resetPrismaMock();
    publishFamilyEvent.mockClear();
  });

  it("clears open accessibility_off and accessibility tamper alerts without touching unrelated alerts or creating a new alert row", async () => {
    const childId = "child-1706";
    const familyId = "fam-1706";
    const deviceId = "dev-1706";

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

    const openAlerts = [
      { id: "a-off", category: "tamper", acknowledged: false, metadata: { type: "accessibility_off" } },
      { id: "a-poll", category: "tamper", acknowledged: false, metadata: { type: "accessibility" } },
      { id: "a-admin", category: "tamper", acknowledged: false, metadata: { type: "device_admin_removed" } },
    ];
    prismaMock.alert.findMany.mockResolvedValue(openAlerts);
    prismaMock.alert.updateMany.mockImplementation(async ({ where }: { where: { id: string } }) => {
      const target = openAlerts.find((r) => r.id === where.id && !r.acknowledged);
      if (!target) return { count: 0 };
      target.acknowledged = true;
      return { count: 1 };
    });
    prismaMock.alert.findUnique.mockImplementation(async ({ where }: { where: { id: string } }) => {
      const target = openAlerts.find((r) => r.id === where.id);
      return target ?? null;
    });

    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const secret = "y".repeat(32);
    process.env.INTERNAL_HMAC_SECRET = secret;
    const body = {
      childId,
      deviceId,
      severity: "info",
      category: "tamper",
      title: "Protection is back on",
      body: "The OSRA accessibility service is back on for this device.",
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

    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ restored: true, cleared: 2 });
    // Must not insert a new tamper alert row.
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    // Both accessibility alerts acknowledged; unrelated device_admin_removed untouched.
    expect(openAlerts.find((a) => a.id === "a-off")!.acknowledged).toBe(true);
    expect(openAlerts.find((a) => a.id === "a-poll")!.acknowledged).toBe(true);
    expect(openAlerts.find((a) => a.id === "a-admin")!.acknowledged).toBe(false);
    // Parent realtime clients notified for each cleared alert.
    expect(publishFamilyEvent).toHaveBeenCalledTimes(2);

    // Second call (retry / duplicate rebind) is idempotent: 0 cleared, 0 extra broadcasts.
    publishFamilyEvent.mockClear();
    prismaMock.alert.findMany.mockResolvedValue(openAlerts.filter((a) => !a.acknowledged));
    const res2 = await app.inject({
      method: "POST",
      url: "/v1/alerts/internal",
      headers: { "content-type": "application/json", ...signV2(secret, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res2.statusCode).toBe(200);
    expect(res2.json()).toEqual({ restored: true, cleared: 0 });
    expect(publishFamilyEvent).not.toHaveBeenCalled();
  });

  it("clearOpenAccessibilityOffAlerts stamps restoredBy=telemetry when invoked from telemetry backstop", async () => {
    const restoredAt = new Date("2026-12-12T00:10:00Z");
    prismaMock.alert.findMany.mockResolvedValue([
      { id: "a-tel", category: "tamper", acknowledged: false, metadata: { type: "accessibility_off" } },
    ]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findUnique.mockResolvedValue({
      id: "a-tel",
      category: "tamper",
      acknowledged: true,
      metadata: { type: "accessibility_off", restoredAt: restoredAt.toISOString(), restoredBy: "telemetry" },
    });

    const cleared = await clearOpenAccessibilityOffAlerts({
      deviceId: "dev-1706",
      familyId: "fam-1706",
      restoredAt,
      source: "telemetry",
    });

    expect(cleared).toBe(1);
    expect(prismaMock.alert.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { id: "a-tel", acknowledged: false },
        data: expect.objectContaining({
          acknowledged: true,
          metadata: expect.objectContaining({
            type: "accessibility_off",
            restoredAt: restoredAt.toISOString(),
            restoredBy: "telemetry",
          }),
        }),
      }),
    );
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
  });
});
