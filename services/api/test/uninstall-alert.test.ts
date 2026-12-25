import { beforeEach, describe, expect, it, vi } from "vitest";
import { ALERT_BODY_KEYS } from "@familyshield/shared-types";
import {
  notifyDeviceWake,
  notifyParentsOfAlert,
  setDeviceWakeSender,
  setPushProviders,
} from "../src/lib/push/notify.js";
import type { PushMessage, PushProvider, PushResult } from "../src/lib/push/types.js";
import { runDeviceSilenceCheck, uninstallProbeStep } from "../src/jobs/deviceSilence.js";
import {
  buildAppUninstalledAlertInput,
  isAppUninstalledAlert,
  raiseAppUninstalledAlert,
  uninstallDedupeKey,
  type RaiseUninstallAlertInput,
} from "../src/lib/uninstallAlert.js";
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
const EXPECTED_TITLE = "OSRA Kids may have been removed";
const EXPECTED_BODY_LINA =
  "Check OSRA Kids on Lina's Redmi Note 13. Protection may have stopped. Open the app on that device to check.";

/**
 * #1305 Item 23 (Batch B4): prompt critical parent alert when OSRA can no longer reach a child's
 * device (push UNREGISTERED or post-admin-removal silence), with Claude's wording ruling
 * (7318672427) and atomic persistence + retry semantics on both wake and silence paths (Codex
 * 7315246535, 7318677781).
 *
 * Mutants covered:
 * - M-U1: skipping `app_uninstalled` alert creation on FCM `UNREGISTERED` / APNs `410 Unregistered`
 *         in `notifyDeviceWake` breaks the immediate detection tests.
 * - M-U2: honouring `DigestPrefs.pushEnabled === false` for `app_uninstalled` breaks the
 *         all-parents bypass-prefs delivery test.
 * - M-U3: raising `app_uninstalled` when compare-and-clear `updateMany` returns `count: 0`
 *         (rotated token race) or on transient/non-unregistered errors breaks the false-positive guards.
 * - M-U4: omitting proactive wake probe on quiet devices or admin-removed-then-silent escalation
 *         breaks the silence-watch tests.
 * - M-U5: the copy is the wording settled on osra-security#213 (Claude lead 7986473843, owner
 *         confirmation 7987995695): "OSRA Kids may have been removed" /
 *         "Check OSRA Kids on {childName}'s {model}. Protection may have stopped. Open the app on
 *         that device to check."; changing it breaks the wording assertions.
 * - M-U6: clearing `pushToken` outside the transaction before inserting the alert (and swallowing
 *         insert failure) breaks the transient-insert-failure atomic rollback + retry test.
 * - M-U7: marking a post-admin-removal silent device `offline` before inserting the alert or
 *         keeping the Redis silence claim after a transient insert failure breaks the silence
 *         escalation failure-then-retry test.
 */
describe("Item 23: explicit device-unreachable / uninstall-risk alert to every parent (#1305)", () => {
  beforeEach(() => {
    resetPrismaMock();
    setPushProviders(null);
    setDeviceWakeSender(null);
    delete process.env.PUSH_MIN_SEVERITY;
  });

  it("includes alertBodyAppUninstalled in shared ALERT_BODY_KEYS", () => {
    expect(ALERT_BODY_KEYS as readonly string[]).toContain("alertBodyAppUninstalled");
  });

  it("raises honest critical alert atomically and pushes every parent (bypassing muted prefs) when child FCM token is UNREGISTERED", async () => {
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
    // Even with family routine push muted, every eligible parent MUST be notified.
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

    // Track each transaction boundary so we distinguish the wake-persistence transaction
    // (token clear + alert insert in notifyDeviceWake) from the family audience/token snapshot
    // transaction in notifyParentsOfAlert (push/notify.ts:384), and prove parent push dispatch
    // happens strictly post-commit.
    const txSummaries: Array<{
      clearedDevice: boolean;
      createdAlert: boolean;
      readParents: boolean;
      parentPushesAtCommit: number;
    }> = [];
    prismaMock.$transaction.mockImplementation(async (arg: unknown) => {
      if (typeof arg !== "function") return Promise.all(arg as Promise<unknown>[]);
      const clearsBefore = prismaMock.device.updateMany.mock.calls.length;
      const alertsBefore = prismaMock.alert.create.mock.calls.length;
      const parentsBefore = prismaMock.parent.findMany.mock.calls.length;
      const res = await (arg as (tx: unknown) => Promise<unknown>)(prismaMock);
      txSummaries.push({
        clearedDevice: prismaMock.device.updateMany.mock.calls.length > clearsBefore,
        createdAlert: prismaMock.alert.create.mock.calls.length > alertsBefore,
        readParents: prismaMock.parent.findMany.mock.calls.length > parentsBefore,
        parentPushesAtCommit: provider.sent.filter((s) => s.token !== childToken).length,
      });
      return res;
    });

    const outcome = await notifyDeviceWake("dev-redmi", "cmd-uninstall-detect");
    expect(outcome).toEqual({ delivered: 0, clearedToken: true, skipped: null });

    expect(txSummaries).toEqual([
      { clearedDevice: true, createdAlert: true, readParents: false, parentPushesAtCommit: 0 },
      { clearedDevice: false, createdAlert: false, readParents: true, parentPushesAtCommit: 0 },
    ]);

    expect(prismaMock.device.updateMany).toHaveBeenCalledTimes(1);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const created = prismaMock.alert.create.mock.calls[0][0].data;
    expect(created).toMatchObject({
      childId: "child-1",
      deviceId: "dev-redmi",
      severity: "critical",
      category: "tamper",
      title: EXPECTED_TITLE,
      body: EXPECTED_BODY_LINA,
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

  it("still-installed app with expired registration token: alerts parents with the approved uninstall copy", async () => {
    const expiredToken = "fcm-expired-still-installed-token-0009";
    const provider = new FakeProvider((tok) =>
      tok === expiredToken
        ? { ok: false, invalidToken: true, reason: "HTTP 404 UNREGISTERED" }
        : { ok: true, messageId: "msg-parent-ok" },
    );
    setPushProviders([provider]);
    prismaMock.device.findUnique.mockResolvedValue({
      id: "dev-still-installed",
      pushToken: expiredToken,
      platform: "android",
      status: "online",
      childId: "child-1",
      model: "Redmi Note 13",
      child: { familyId: "fam-1", displayName: "Lina" },
    });
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
      id: "alert-expired-1",
      ...data,
    }));

    const outcome = await notifyDeviceWake("dev-still-installed", "uninstall-probe");
    expect(outcome).toEqual({ delivered: 0, clearedToken: true, skipped: null });
    const created = prismaMock.alert.create.mock.calls[0][0].data;
    expect(created.title).toBe(EXPECTED_TITLE);
    expect(created.body).toBe(EXPECTED_BODY_LINA);
  });

  it("transient alert insert failure rolls back token clear atomically so retry persists the alert exactly once (Codex 7315246535)", async () => {
    // Stateful in-memory DB simulation of transactional rollback: if alert.create throws inside
    // $transaction, `storedPushToken` is NOT mutated, so the second wake retries and stores once.
    const childToken = "fcm-transient-fail-token-0007";
    let storedPushToken: string | null = childToken;
    let storedStatus = "online";
    const persistedAlerts: Array<Record<string, unknown>> = [];
    let failNextInsert = true;

    const provider = new FakeProvider((tok) =>
      tok === childToken
        ? { ok: false, invalidToken: true, reason: "HTTP 404 UNREGISTERED" }
        : { ok: true, messageId: "msg-ok" },
    );
    setPushProviders([provider]);

    prismaMock.device.findUnique.mockImplementation(async () => ({
      id: "dev-atomic",
      pushToken: storedPushToken,
      platform: "android",
      status: storedStatus,
      childId: "child-1",
      model: "Redmi Note 13",
      child: { familyId: "fam-1", displayName: "Lina" },
    }));

    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => {
      const snapToken = storedPushToken;
      const snapStatus = storedStatus;
      const snapCount = persistedAlerts.length;
      const tx = {
        // The family, the child and the device are there and belong together.
        $queryRaw: vi.fn(async () => [{ id: "locked" }]),
        device: {
          updateMany: vi.fn(async ({ where, data }: { where: { pushToken: string }; data: { pushToken: null; status: string } }) => {
            if (storedPushToken !== where.pushToken) return { count: 0 };
            storedPushToken = data.pushToken;
            storedStatus = data.status;
            return { count: 1 };
          }),
        },
        alert: {
          findFirst: vi.fn(async ({ where }: { where: { dedupeKey: string } }) =>
            persistedAlerts.find((a) => a.dedupeKey === where.dedupeKey) ?? null,
          ),
          create: vi.fn(async ({ data }: { data: Record<string, unknown> }) => {
            if (failNextInsert) {
              failNextInsert = false;
              throw new Error("transient DB connection reset");
            }
            const row = { id: `alert-${persistedAlerts.length + 1}`, ...data };
            persistedAlerts.push(row);
            return row;
          }),
        },
      };
      try {
        return await fn(tx);
      } catch (err) {
        // Real Postgres transaction rollback restores token, status, and alert rows.
        storedPushToken = snapToken;
        storedStatus = snapStatus;
        persistedAlerts.length = snapCount;
        throw err;
      }
    });

    // Attempt 1: transient alert insert fails -> transaction rolls back, token stays intact, 0 alerts stored.
    const first = await notifyDeviceWake("dev-atomic", "uninstall-probe");
    expect(first).toEqual({ delivered: 0, clearedToken: false, skipped: null });
    expect(storedPushToken).toBe(childToken);
    expect(storedStatus).toBe("online");
    expect(persistedAlerts).toHaveLength(0);

    // Attempt 2: retry succeeds -> token cleared, device offline, alert stored ONCE.
    const second = await notifyDeviceWake("dev-atomic", "uninstall-probe");
    expect(second).toEqual({ delivered: 0, clearedToken: true, skipped: null });
    expect(storedPushToken).toBeNull();
    expect(storedStatus).toBe("offline");
    expect(persistedAlerts).toHaveLength(1);

    // Attempt 3: token is now null -> skipped no_token, alert count remains 1 (never duplicated).
    const third = await notifyDeviceWake("dev-atomic", "uninstall-probe");
    expect(third).toEqual({ delivered: 0, clearedToken: false, skipped: "no_token" });
    expect(persistedAlerts).toHaveLength(1);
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

    // Non-unregistered error (e.g. BadDeviceToken / INVALID_ARGUMENT / HTTP 500) must not raise this alert.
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
      title: EXPECTED_TITLE,
      body: EXPECTED_BODY_LINA,
      metadata: { type: "app_uninstalled" },
    });
    expect(res).toEqual({ recipients: 2, delivered: 2, pruned: 0, skipped: null });
  });

  it("still-installed device offline after protection removal: raises critical honest alert without claiming definitive uninstall", async () => {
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
    prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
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
      title: EXPECTED_TITLE,
      body: EXPECTED_BODY_LINA,
      metadata: expect.objectContaining({
        type: "app_uninstalled",
        signal: "admin_removed_then_silent",
      }),
    });
    expect(String(created.body)).toContain("Check OSRA Kids on Lina's Redmi Note 13.");
    expectKeyedAlertBody(created, "alertBodyAppUninstalled", {
      childName: "Lina",
      model: "Redmi Note 13",
    });
  });

  it("post-admin-removal silence escalation rolls back offline status and releases Redis claim on transient alert insert failure so next tick retries once (Codex 7318677781)", async () => {
    const lastSeen = new Date(NOW.getTime() - 40 * 60_000);
    let storedStatus: "online" | "offline" = "online";
    const persistedAlerts: Array<Record<string, unknown>> = [];
    const claims = new Set<string>();
    let failNextInsert = true;

    prismaMock.device.findMany.mockImplementation(async () =>
      storedStatus === "online"
        ? [
            {
              id: "dev-admin-atomic",
              status: storedStatus,
              lastSeen,
              childId: "child-1",
              model: "Redmi Note 13",
              platform: "android",
              child: { familyId: "fam-1", displayName: "Lina" },
            },
          ]
        : [],
    );
    // hadRecentAdminRemoval reads the recent tamper alert outside the transaction.
    prismaMock.alert.findFirst.mockResolvedValue({
      id: "alert-admin-precursor",
      category: "tamper",
      metadata: { type: "protection_removed_for_uninstall" },
      createdAt: new Date(NOW.getTime() - 42 * 60_000),
    });

    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockImplementation(async (key: string) => {
      if (claims.has(key)) return null;
      claims.add(key);
      return "OK";
    });
    redis.del.mockImplementation(async (key: string) => {
      return claims.delete(key) ? 1 : 0;
    });

    prismaMock.$transaction.mockImplementation(async (arg: unknown) => {
      if (typeof arg !== "function") return Promise.all(arg as Promise<unknown>[]);
      const snapStatus = storedStatus;
      const snapCount = persistedAlerts.length;
      const tx = {
        // The family, the child and the device are there and belong together.
        $queryRaw: vi.fn(async () => [{ id: "locked" }]),
        device: {
          updateMany: vi.fn(async ({ where, data }: { where: { id: string; status: string }; data: { status: "offline" } }) => {
            if (storedStatus !== where.status) return { count: 0 };
            storedStatus = data.status;
            return { count: 1 };
          }),
        },
        alert: {
          findFirst: vi.fn(async ({ where }: { where: { dedupeKey: string } }) =>
            persistedAlerts.find((a) => a.dedupeKey === where.dedupeKey) ?? null,
          ),
          create: vi.fn(async ({ data }: { data: Record<string, unknown> }) => {
            if (failNextInsert) {
              failNextInsert = false;
              throw new Error("transient DB insert failure");
            }
            const row = { id: `alert-silence-${persistedAlerts.length + 1}`, ...data };
            persistedAlerts.push(row);
            return row;
          }),
        },
      };
      try {
        return await (arg as (t: unknown) => Promise<unknown>)(tx);
      } catch (err) {
        storedStatus = snapStatus;
        persistedAlerts.length = snapCount;
        throw err;
      }
    });

    // Tick 1: alert insert throws -> offline status rolls back to online, claim is released, 0 alerts stored.
    const first = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(first).toEqual({ checked: 1, alerted: [] });
    expect(storedStatus).toBe("online");
    expect(persistedAlerts).toHaveLength(0);
    expect(claims.size).toBe(0);
    expect(redis.del).toHaveBeenCalledWith(`jobs:device-silent:dev-admin-atomic:${lastSeen.toISOString()}`);

    // Tick 2: candidate still qualifies -> transaction commits offline + alert once, claim held.
    const second = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(second).toEqual({ checked: 1, alerted: ["dev-admin-atomic"] });
    expect(storedStatus).toBe("offline");
    expect(persistedAlerts).toHaveLength(1);
    expect(persistedAlerts[0]).toMatchObject({
      title: EXPECTED_TITLE,
      body: EXPECTED_BODY_LINA,
      metadata: expect.objectContaining({
        type: "app_uninstalled",
        signal: "admin_removed_then_silent",
      }),
    });
    expect(claims.size).toBe(1);

    // Tick 3: device is now offline -> no duplicate alerts.
    const third = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);
    expect(third).toEqual({ checked: 0, alerted: [] });
    expect(persistedAlerts).toHaveLength(1);
  });

  it("does not mark a device offline when its heartbeat arrived after the silence scan", async () => {
    // Mutant: omit lastSeen from the update predicate and the recently seen device is marked offline.
    const scannedLastSeen = new Date(NOW.getTime() - 40 * 60_000);
    let online = true;
    prismaMock.device.findMany.mockResolvedValue([{
      id: "dev-heartbeat-race",
      status: "online",
      lastSeen: scannedLastSeen,
      childId: "child-1",
      model: "Redmi Note 13",
      platform: "android",
      child: { familyId: "fam-1", displayName: "Lina" },
    }]);
    prismaMock.alert.findFirst.mockResolvedValueOnce({
      metadata: { type: "protection_removed_for_uninstall" },
    }).mockResolvedValueOnce(null);
    prismaMock.device.updateMany.mockImplementation(async ({ where }) => {
      // At write time the database sees a fresh heartbeat. An update without the column check wins.
      if (where.lastSeen && where.lastSeen.getTime() !== NOW.getTime()) return { count: 0 };
      online = false;
      return { count: 1 };
    });
    prismaMock.alert.create.mockImplementation(async ({ data }) => ({ id: "unexpected-alert", ...data }));
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");

    const run = await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" });

    expect(run).toEqual({ checked: 1, alerted: [] });
    expect(online).toBe(true);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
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

  it("1499 fail 5: probes offline devices too, once per ladder step, so a late UNREGISTERED still alerts", async () => {
    const quietLastSeen = new Date(NOW.getTime() - 45 * 60_000);
    const probed: string[] = [];
    setPushProviders([new FakeProvider(() => ({ ok: true }))]);
    setDeviceWakeSender(async (deviceId) => {
      probed.push(deviceId);
      return { delivered: 1, clearedToken: false, skipped: null };
    });
    prismaMock.device.findMany.mockResolvedValueOnce([
      { id: "dev-offline-45m", lastSeen: quietLastSeen, pushToken: "tok" },
    ]).mockResolvedValueOnce([]);
    const redis = getRedis() as unknown as MockRedis;
    redis.set.mockResolvedValue("OK");

    await runDeviceSilenceCheck(NOW, { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv);

    expect(probed).toEqual(["dev-offline-45m"]);
    const calls = prismaMock.device.findMany.mock.calls;
    const where = calls.map((c: any[]) => c[0].where).filter((w: any) => w.pushToken).pop();
    expect(where.status).toEqual({ in: ["online", "offline"] });
    const claimKey = redis.set.mock.calls.filter((c: unknown[]) => String(c[0]).startsWith("jobs:uninstall-probe:dev-offline")).pop()?.[0];
    // 45 min quiet: past 5, 10, 20 and 40 -> step 3.
    expect(claimKey).toBe(`jobs:uninstall-probe:dev-offline-45m:${quietLastSeen.toISOString()}:3`);
  });

  it("uninstallProbeStep widens: none before 5 min, then one step per ladder rung", () => {
    const min = 60_000;
    expect(uninstallProbeStep(4 * min, 5)).toBe(-1);
    expect(uninstallProbeStep(5 * min, 5)).toBe(0);
    expect(uninstallProbeStep(12 * min, 5)).toBe(1);
    expect(uninstallProbeStep(25 * 60 * min, 5)).toBe(8);
    // A longer first step skips the rungs below it.
    expect(uninstallProbeStep(15 * min, 15)).toBe(0);
    expect(uninstallProbeStep(21 * min, 15)).toBe(1);
  });

  it("osra-security#213 wording: severity, delivery, dedupe, keys and params are unchanged", () => {
    const base: RaiseUninstallAlertInput = {
      deviceId: "dev-redmi",
      childId: "child-1",
      familyId: "fam-1",
      childName: "Lina",
      model: "Redmi Note 13",
      signal: "push_unregistered",
      discriminator: "cmd-1",
    };
    const input = buildAppUninstalledAlertInput(base);
    expect(input).toMatchObject({
      deviceId: "dev-redmi",
      childId: "child-1",
      familyId: "fam-1",
      severity: "critical",
      category: "tamper",
      title: "OSRA Kids may have been removed",
      body: "Check OSRA Kids on Lina's Redmi Note 13. Protection may have stopped. Open the app on that device to check.",
      bodyKey: "alertBodyAppUninstalled",
      params: { childName: "Lina", model: "Redmi Note 13" },
      metadata: { type: "app_uninstalled", signal: "push_unregistered", model: "Redmi Note 13" },
      childName: "Lina",
      dedupeKey: "app_uninstalled:dev-redmi:cmd-1",
      heldDuringSetup: false,
    });
    expect(uninstallDedupeKey("dev-redmi", "cmd-1")).toBe("app_uninstalled:dev-redmi:cmd-1");
    // Delivery flags stay absent: no skipPush, no parent exclusion, no aggregate count.
    expect(input.skipPush).toBeUndefined();
    expect(input.excludeParentId).toBeUndefined();
    expect(input.attemptCount).toBeUndefined();
    // Every signal keeps the same critical type and dedupe key shape.
    for (const signal of ["push_unregistered", "admin_removed_then_silent", "agent_reported"] as const) {
      const built = buildAppUninstalledAlertInput({ ...base, signal });
      expect(built.severity).toBe("critical");
      expect(built.category).toBe("tamper");
      expect(built.dedupeKey).toBe("app_uninstalled:dev-redmi:cmd-1");
      expect(built.metadata).toMatchObject({ type: "app_uninstalled", signal });
    }
    // Blank params fall back exactly as before.
    const blank = buildAppUninstalledAlertInput({ ...base, childName: "  ", model: "" });
    expect(blank.params).toEqual({ childName: "your child", model: "device" });
    expect(blank.body).toBe(
      "Check OSRA Kids on your child's device. Protection may have stopped. Open the app on that device to check.",
    );
    expect(isAppUninstalledAlert({ category: "tamper", metadata: input.metadata })).toBe(true);
  });

  it("osra-security#213 wording: a repeat with the same discriminator deduplicates without creating or pushing again", async () => {
    const existing = {
      id: "alert-existing",
      childId: "child-1",
      familyId: "fam-1",
      deviceId: "dev-redmi",
      severity: "critical",
      category: "tamper",
      title: EXPECTED_TITLE,
      body: EXPECTED_BODY_LINA,
      dedupeKey: "app_uninstalled:dev-redmi:cmd-1",
      attemptCount: 1,
      metadata: {
        type: "app_uninstalled",
        signal: "push_unregistered",
        model: "Redmi Note 13",
        bodyKey: "alertBodyAppUninstalled",
        bodyParams: { childName: "Lina", model: "Redmi Note 13" },
      },
      createdAt: NOW,
    };
    prismaMock.alert.findFirst.mockResolvedValue(existing);
    const provider = new FakeProvider(() => ({ ok: true }));
    setPushProviders([provider]);

    const result = await raiseAppUninstalledAlert({
      deviceId: "dev-redmi",
      childId: "child-1",
      familyId: "fam-1",
      childName: "Lina",
      model: "Redmi Note 13",
      signal: "push_unregistered",
      discriminator: "cmd-1",
    });

    expect(result.deduplicated).toBe(true);
    expect(result.alert.id).toBe("alert-existing");
    expect(prismaMock.alert.findFirst).toHaveBeenCalledWith({
      where: { deviceId: "dev-redmi", category: "tamper", dedupeKey: "app_uninstalled:dev-redmi:cmd-1" },
    });
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.update).not.toHaveBeenCalled();
    expect(provider.sent).toHaveLength(0);
    expect(isAppUninstalledAlert(existing)).toBe(true);
  });
});
