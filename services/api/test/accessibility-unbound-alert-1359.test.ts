import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { setPushProviders, type PushMessage, type PushProvider, type PushResult } from "../src/lib/push/notify.js";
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

class RecordingFcmProvider implements PushProvider {
  readonly platform = "android" as const;
  readonly canWakeDevices = true;
  readonly sent: Array<{ token: string; message: PushMessage }> = [];
  async send(token: string, message: PushMessage): Promise<PushResult> {
    this.sent.push({ token, message });
    return { ok: true };
  }
}

describe("#1359 MIUI enabled-but-not-bound accessibility tamper alert reaches every parent on both parent apps", () => {
  beforeEach(() => {
    resetPrismaMock();
    publishFamilyEvent.mockClear();
  });

  afterEach(() => {
    setPushProviders([]);
  });

  it("delivers critical accessibility enabled_but_not_bound tamper alert to every eligible parent (Android + iOS) even when pushEnabled=false", async () => {
    // Mutant: omitting `accessibilityState === "enabled_but_not_bound"` from isCriticalPrefsBypassAlert
    // skips push (`skipped: "prefs"`) when a family has `digestPrefs.pushEnabled === false`.
    const fcm = new RecordingFcmProvider();
    setPushProviders([fcm]);

    const childId = "child-1359";
    const familyId = "fam-1359";
    const deviceId = "dev-1359";
    const createdAt = new Date("2026-12-03T09:00:00Z");

    prismaMock.device.findUnique.mockResolvedValue({
      id: deviceId,
      childId,
      hmacSecret: "dev-secret-1359",
      pairedAt: new Date("2026-12-01T09:00:00Z"),
      setupCompletedAt: new Date("2026-12-01T09:10:00Z"),
      capabilities: null,
      platform: "android",
    });
    prismaMock.child.findUnique.mockResolvedValue({
      id: childId,
      familyId,
      displayName: "Zayd",
      family: { timezone: "Asia/Dubai" },
    });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-1359",
      createdAt,
      lastActivityAt: createdAt,
      acknowledged: false,
      ...data,
    }));
    // Family has routine digest push muted; critical enabled_but_not_bound tamper alert MUST still reach every parent.
    prismaMock.digestPrefs.findUnique.mockResolvedValue({
      familyId,
      pushEnabled: false,
      dailyEmail: false,
      weeklyEmail: false,
      emails: [],
    });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "owner-1", sessionVersion: 1 },
      { id: "coparent-2", sessionVersion: 1 },
      { id: "guardian-alerts-3", sessionVersion: 1 },
    ]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-owner-android", parentId: "owner-1", token: "tok-owner-android", platform: "android", sessionVersion: 1 },
      { id: "t-coparent-ios", parentId: "coparent-2", token: "tok-coparent-ios", platform: "ios", sessionVersion: 1 },
      { id: "t-guardian-android", parentId: "guardian-alerts-3", token: "tok-guardian-android", platform: "android", sessionVersion: 1 },
    ]);

    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const secret = "x".repeat(32);
    process.env.INTERNAL_HMAC_SECRET = secret;
    const body = {
      childId,
      deviceId,
      severity: "critical",
      category: "tamper",
      title: "Protection was disabled",
      body: "The OSRA accessibility service was turned off on this device",
      metadata: {
        type: "accessibility_off",
        accessibilityState: "enabled_but_not_bound",
        recoveryRoute: "autostart_then_accessibility",
      },
      dedupeKey: `${deviceId}|accessibility_off|1764752400000`,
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
    expect(alert.metadata).toEqual(
      expect.objectContaining({
        type: "accessibility_off",
        accessibilityState: "enabled_but_not_bound",
        recoveryRoute: "autostart_then_accessibility",
      }),
    );
    expect(publishFamilyEvent).toHaveBeenCalledWith(
      familyId,
      expect.objectContaining({ type: "alert", payload: expect.objectContaining({ id: "alert-1359" }) }),
    );
    // Every eligible parent on BOTH Android and iOS parent apps received the content-free wake push.
    expect(fcm.sent.map((s) => s.token).sort()).toEqual([
      "tok-coparent-ios",
      "tok-guardian-android",
      "tok-owner-android",
    ]);
    const iosMsg = fcm.sent.find((s) => s.token === "tok-coparent-ios")!.message;
    expect(iosMsg.locKeys).toEqual({ titleKey: "PUSH_ALERT_TITLE", bodyKey: "PUSH_ALERT_BODY" });
    expect(iosMsg.data).toEqual({ w: "1" });
    const androidMsg = fcm.sent.find((s) => s.token === "tok-owner-android")!.message;
    expect(androidMsg.dataOnly).toBe(true);
    expect(androidMsg.data).toEqual({ w: "1" });
  });
});
