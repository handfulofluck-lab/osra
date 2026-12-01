import { beforeEach, describe, expect, it, vi } from "vitest";
import { ALERT_BODY_KEYS } from "@familyshield/shared-types";
import {
  notifyDeviceWake,
  notifyParentsOfAlert,
  setDeviceWakeSender,
  setPushProviders,
} from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider, PushResult } from "../src/lib/push/types.js";
import { runDeviceSilenceCheck } from "../src/jobs/deviceSilence.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";
import { expectKeyedAlertBody } from "./alertBody.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

class FakeProvider implements PushProvider {
  readonly sent: Array<{ token: string; message: PushMessage }> = [];
  constructor(
    private readonly responder: (token: string, message: PushMessage) => PushResult = () => ({ ok: true }),
    readonly platform: "android" | "ios" = "android",
    readonly canWakeDevices = true,
  ) {}
  async send(token: string, message: PushMessage): Promise<PushResult> {
    this.sent.push({ token, message });
    return this.responder(token, message);
  }
}

const NOW = new Date("2026-12-01T08:00:00.000Z");

/**
 * #1305 Item 23 (Batch B3): explicit uninstall alert to every parent.
 *
 * Mutants covered:
 * - M-U1: skipping `app_uninstalled` alert creation on FCM `UNREGISTERED` / APNs `410 Unregistered`
 *         in `notifyDeviceWake` breaks the immediate uninstall detection tests.
 * - M-U2: honouring `DigestPrefs.pushEnabled === false` for `app_uninstalled` breaks the
 *         all-parents bypass-prefs delivery test.
 * - M-U3: raising `app_uninstalled` when compare-and-clear `updateMany` returns `count: 0`
 *         (rotated token race) or on transient/non-unregistered errors breaks the false-positive guards.
 * - M-U4: omitting proactive wake probe on quiet devices or admin-removed-then-silent escalation
 *         breaks the silence-watch uninstall tests.
 */
describe("Item 23: explicit uninstall alert to every parent (#1305)", () => {
  beforeEach(() => {
    resetPrismaMock();
    setPushProviders(null);
    setDeviceWakeSender(null);
    delete process.env.PUSH_MIN_SEVERITY;
  });

  it("includes alertBodyAppUninstalled in shared ALERT_BODY_KEYS", () => {
    expect(ALERT_BODY_KEYS as readonly string[]).toContain("alertBodyAppUninstalled");
  });

  it("raises explicit critical app_uninstalled alert and pushes every parent (bypassing muted prefs) when child FCM token is UNREGISTERED", async () => {
    const childToken = "fcm-child-uninstalled-token-0001";
    const provider = new FakeProvider((tok) =>
      tok === childToken
        ? { ok: false, invalidToken: true, reason: "HTTP 404 UNREGISTERED" }
        : { ok: true, messageId: "msg-parent-ok" },
    );
    setPushProviders([provider]);

    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-redmi",
      pushToken: childToken,
      platform: "android",
      status: "online",
      childId: "child-1",
      model: "Redmi Note 13",
      child: { familyId: "fam-1", displayName: "Lina" },
    });
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-uninstall-1",
      ...data,
    }));
    // Even with family routine push muted, every eligible parent MUST be notified of uninstall.
    prismaMock.digestPrefs.findUnique.mockResolvedValue({
      familyId: "fam-1",
      pushEnabled: false,
      dailyEmail: true,
      weeklyEmail: true,
      emails: [],
    });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "parent-owner", sessionVersion: 1 },
      { id: "parent-coparent", sessionVersion: 1 },
      { id: "parent-guardian-alerts", sessionVersion: 1 },
    ]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "pt-1", parentId: "parent-owner", token: "tok-owner-android", platform: "android", sessionVersion: 1 },
      { id: "pt-2", parentId: "parent-coparent", token: "tok-coparent-ios", platform: "ios", sessionVersion: 1 },
      { id: "pt-3", parentId: "parent-guardian-alerts", token: "tok-guardian-android", platform: "android", sessionVersion: 1 },
    ]);

    const outcome = await notifyDeviceWake("dev-redmi", "cmd-uninstall-detect");
    expect(outcome).toEqual({ delivered: 0, clearedToken: true, skipped: null });

    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const created = prismaMock.alert.create.mock.calls[0][0].data;
    expect(created).toMatchObject({
      childId: "child-1",
      deviceId: "dev-redmi",
      severity: "critical",
      category: "tamper",
      title: "OSRA was uninstalled",
      body: "OSRA was uninstalled from Lina's Redmi Note 13.",
      heldDuringSetup: false,
      metadata: expect.objectContaining({
        type: "app_uninstalled",
        signal: "push_unregistered",
        model: "Redmi Note 13",
      }),
    });
    expectKeyedAlertBody(created, "alertBodyAppUninstalled", {
      childName: "Lina",
      model: "Redmi Note 13",
    });
    // Every parent's token (owner Android, co-parent iOS, alerts guardian) received a wake push.
    const parentTokensSent = provider.sent.filter((s) => s.token !== childToken).map((s) => s.token).sort();
    expect(parentTokensSent).toEqual(["tok-coparent-ios", "tok-guardian-android", "tok-owner-android"]);
  });

  it("does not raise app_uninstalled on rotated-token race (count=0) or non-unregistered provider errors", async () => {
    const childToken = "fcm-child-race-token-0002";
    setPushProviders([
      new FakeProvider(() => ({ ok: false, invalidToken: true, reason: "HTTP 404 UNREGISTERED" })),
    ]);
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-race",
      pushToken: childToken,
      platform: "android",
      status: "online",
      childId: "child-1",
      model: "Galaxy A14",
      child: { familyId: "fam-1", displayName: "Lina" },
    });
    // Token rotated mid-flight so compare-and-clear matched 0 rows.
    prismaMock.device.updateMany.mockResolvedValue({ count: 0 });
    await notifyDeviceWake("dev-race", "cmd-race");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    // Non-unregistered error (e.g. BadDeviceToken / INVALID_ARGUMENT / HTTP 500) must not claim uninstall.
    setPushProviders([
      new FakeProvider(() => ({ ok: false, invalidToken: true, reason: "HTTP 400 INVALID_ARGUMENT" })),
    ]);
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    await notifyDeviceWake("dev-race", "cmd-bad-arg");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  });

  it("bypasses DigestPrefs push mute when notifyParentsOfAlert is called directly for app_uninstalled", async () => {
    const provider = new FakeProvider(() => ({ ok: true }));
    setPushProviders([provider]);
    prismaMock.digestPrefs.findUnique.mockResolvedValue({
      familyId: "fam-1",
      pushEnabled: false,
      dailyEmail: false,
      weeklyEmail: false,
      emails: [],
    });
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-1", sessionVersion: 0 },
      { id: "p-2", sessionVersion: 0 },
    ]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t-1", parentId: "p-1", token: "tok-p1", platform: "android", sessionVersion: 0 },
      { id: "t-2", parentId: "p-2", token: "tok-p2", platform: "ios", sessionVersion: 0 },
    ]);

    const res = await notifyParentsOfAlert("fam-1", {
      id: "alert-u1",
      childId: "child-1",
      severity: "critical",
      category: "tamper",
      title: "OSRA was uninstalled",
      body: "OSRA was uninstalled from Lina's Redmi Note 13.",
      metadata: { type: "app_uninstalled" },
    });
    expect(res).toEqual({ recipients: 2, delivered: 2, pruned: 0, skipped: null });
  });

  it("escalates silence to explicit app_uninstalled when device admin was removed beforehand", async () => {
    const lastSeen = new Date(NOW.getTime() - 40 * 60_000);
    prismaMock.device.findMany.mockResolvedValue([
      {
        id: "dev-admin-removed",
        status: "online",
        lastSeen,
        childId: "child-1",
        model: "Redmi Note 13",
        platform: "android",
        child: { familyId: "fam-1", displayName: "Lina" },
      },
    ]);
    prismaMock.alert.findFirst.mockResolvedValueOnce({
      id: "alert-admin-1",
      category: "tamper",
      metadata: { type: "protection_removed_for_uninstall" },
      createdAt: new Date(NOW.getTime() - 42 * 60_000),
    }).mockResolvedValueOnce(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-escalated-1",
      ...data,
    }));
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");

    const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(run).toEqual({ checked: 1, alerted: ["dev-admin-removed"] });
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const created = prismaMock.alert.create.mock.calls[0][0].data;
    expect(created).toMatchObject({
      severity: "critical",
      category: "tamper",
      title: "OSRA was uninstalled",
      body: "OSRA was uninstalled from Lina's Redmi Note 13.",
      metadata: expect.objectContaining({
        type: "app_uninstalled",
        signal: "admin_removed_then_silent",
      }),
    });
    expectKeyedAlertBody(created, "alertBodyAppUninstalled", {
      childName: "Lina",
      model: "Redmi Note 13",
    });
  });

  it("proactively probes quiet online devices with push tokens before the 30-min silence window", async () => {
    const quietLastSeen = new Date(NOW.getTime() - 7 * 60_000);
    const probed: Array<{ deviceId: string; commandId?: string }> = [];
    setPushProviders([new FakeProvider(() => ({ ok: true }))]);
    setDeviceWakeSender(async (deviceId, commandId) => {
      probed.push({ deviceId, commandId });
      return { delivered: 0, clearedToken: true, skipped: null };
    });

    // First findMany (proactive probe) returns the 7-min quiet device; second findMany (30-min silence) returns empty.
    prismaMock.device.findMany
      .mockResolvedValueOnce([{ id: "dev-quiet-7m", lastSeen: quietLastSeen, pushToken: "tok-alive-or-dead" }])
      .mockResolvedValueOnce([]);
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");

    await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(probed).toEqual([{ deviceId: "dev-quiet-7m", commandId: "uninstall-probe" }]);
  });
});
