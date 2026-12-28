import { randomBytes } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { PushProvider } from "../src/lib/push/types.js";
import { setPushProviders } from "../src/lib/push/notify.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { incompleteDedupeKey, legacyIncompleteDedupeKey, permissionTurnedOff } from "../src/lib/deviceSetup.js";
import {
  alertMissingPermissionsFromReport,
  completeDeviceSetupIfReady,
  evaluateDeviceSetupIncomplete,
  runDeviceSetupCheck,
  SETUP_NOTICE_REPORT_WAIT_MS,
  setupNoticeWaitKey,
} from "../src/lib/deviceSetupTransitions.js";
import { getRedis } from "../src/redis.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { buildApp, deviceHeader, MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

// Synthetic only: no real family, child, message or device data.
const CHILD = { id: "child-1", familyId: "fam-1", displayName: "Child One" };
const SECRET = randomBytes(32).toString("hex");
const START = new Date(Date.now() - 31 * 60_000);
const EXPIRY = new Date(START.getTime() + 30 * 60_000);
const EIGHT = {
  accessibility: "granted",
  usage_access: "granted",
  overlay: "granted",
  device_admin: "granted",
  web_filter: "granted",
  location: "granted",
  private_dns: "granted", battery: "granted",
} as const;
const FULL_STEPS = [...Object.keys(EIGHT), "notification_listener"] as const;

function caps(grants: Record<string, string>, flavour: "full" | "play" = "full") {
  return { client: { app: "child-android", version: "0.2.0", build: 42, flavour }, grants, features: {} };
}

/** The family and child rows a writer locks before the device. */
const ownerRow = (strings: TemplateStringsArray) =>
  Array.from(strings ?? []).join("").includes("FOR KEY SHARE") ? [{ id: "locked" }] : [];

type Row = Record<string, unknown> & { id: string };

describe("#1208 / osra-security#82: one setup notice per pairing, protection only at the last grant", () => {
  const send = vi.fn(async (_token: string) => ({ ok: true }));
  const provider: PushProvider = { platform: "android", send };
  let alerts: Row[];
  let deviceRow: Record<string, unknown>;
  let kv: Map<string, string>;

  const setupNotices = () => alerts.filter((a) =>
    a.dedupeKey === incompleteDedupeKey("dev-1") || a.dedupeKey === legacyIncompleteDedupeKey("dev-1", START));
  const protectedNotices = () => alerts.filter((a) => (a.title as string) === "Phone is protected");
  const transitionDevice = () => ({ ...deviceRow, child: CHILD }) as never;

  // The notice exactly as #1208's TamperAlertWorker serializes it at a79a1748 (TYPE_SETUP_INCOMPLETE):
  // severity warning, category tamper, its title and body, metadata {type, missingGrants}, key setup_incomplete:<id>.
  function phoneNotice() {
    const raw = JSON.stringify({
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "warning",
      category: "tamper",
      title: "Setup is not finished yet",
      body: "Some required permissions are still missing on this device. Protection will start once setup finishes.",
      metadata: { type: "setup_incomplete_permissions", missingGrants: "notification_listener" },
      dedupeKey: incompleteDedupeKey("dev-1"),
    });
    return { raw, headers: { "content-type": "application/json", ...signV2(SECRET, raw) } };
  }

  beforeEach(() => {
    resetPrismaMock();
    setPushProviders([provider]);
    send.mockClear();
    for (const redis of MockRedis.instances) redis.publish.mockClear();
    // A small key-value store for the pending-notice wait key (SET NX EX, GET, DEL).
    kv = new Map();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockImplementation(async (key: string) => kv.get(key) ?? null);
    redis.set.mockImplementation(async (...args: unknown[]) => {
      const [key, value] = args as [string, string];
      if (args.includes("NX") && kv.has(key)) return null;
      kv.set(key, value);
      return "OK";
    });
    redis.del.mockImplementation(async (...keys: string[]) => keys.filter((key) => kv.delete(key)).length);
    alerts = [];
    deviceRow = {
      id: "dev-1",
      childId: CHILD.id,
      platform: "android",
      model: "Test Phone",
      internalSecret: SECRET,
      pairedAt: START,
      setupCompletedAt: null,
      capabilities: caps({ ...EIGHT, notification_listener: "missing" }),
    };
    prismaMock.child.findUnique.mockResolvedValue(CHILD);
    prismaMock.device.findUnique.mockImplementation(async () => ({ ...deviceRow }));
    prismaMock.device.updateMany.mockImplementation(async ({ where, data }) => {
      if (where.id !== deviceRow.id) return { count: 0 };
      if ("setupCompletedAt" in where && where.setupCompletedAt !== deviceRow.setupCompletedAt) return { count: 0 };
      Object.assign(deviceRow, data);
      return { count: 1 };
    });
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ familyId: "fam-1", pushEnabled: true });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "token-1", parentId: "parent-1", platform: "android", token: "token" }]);
    // In-memory alert table keyed the way the partial unique index is: one row per dedupe key.
    // The Device row lock read (#1230) sees the committed completion state, not a caller's snapshot.
    prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) =>
      Array.from(strings ?? []).join("").includes("FOR NO KEY UPDATE")
        ? [{
            setupCompletedAt: deviceRow.setupCompletedAt,
            capabilities: deviceRow.capabilities,
            capabilitiesReportedAt: deviceRow.capabilitiesReportedAt ?? null,
            protectionRemovedAt: deviceRow.protectionRemovedAt ?? null,
            pairedAt: deviceRow.pairedAt ?? null,
          }]
        : ownerRow(strings));
    prismaMock.alert.findFirst.mockImplementation(async ({ where }) =>
      alerts.find((a) =>
        (typeof where.dedupeKey === "object" && where.dedupeKey !== null
          ? (where.dedupeKey.in as string[]).includes(a.dedupeKey as string)
          : a.dedupeKey === where.dedupeKey) &&
        (where.category === undefined || a.category === where.category) &&
        (typeof where.heldDuringSetup !== "boolean" || a.heldDuringSetup === where.heldDuringSetup)) ?? null);
    prismaMock.alert.create.mockImplementation(async ({ data }) => {
      const row = { id: `alert-${alerts.length + 1}`, heldDuringSetup: false, attemptCount: 1, createdAt: new Date(), ...data } as Row;
      alerts.push(row);
      return row;
    });
    prismaMock.alert.update.mockImplementation(async ({ where, data }) => {
      const row = alerts.find((a) => a.id === where.id)!;
      Object.assign(row, data);
      return row;
    });
  });

  afterEach(() => {
    setPushProviders(null);
  });

  it("M5 reports a missing Android permission from telemetry to both family parents once", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    const alertsApp = await buildApp(alertsRoutes, "/v1/alerts");
    deviceRow.child = CHILD;
    deviceRow.setupCompletedAt = new Date(START.getTime() + 1_000);
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "granted" });
    prismaMock.device.update.mockImplementation(async ({ data }) => {
      Object.assign(deviceRow, data);
      return deviceRow;
    });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }, { id: "parent-2" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "token-1", parentId: "parent-1", platform: "android", token: "owner-token" },
      { id: "token-2", parentId: "parent-2", platform: "android", token: "co-parent-token" },
      { id: "token-3", parentId: "other-family", platform: "android", token: "unrelated-token" },
    ]);
    try {
      const telemetry = {
        method: "POST" as const,
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: { capabilities: caps({ ...EIGHT, accessibility: "missing", notification_listener: "granted" }) },
      };
      expect((await app.inject(telemetry)).statusCode).toBe(202);
      expect((await app.inject(telemetry)).statusCode).toBe(202);
      const { raw, headers } = phoneNotice();
      expect((await alertsApp.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw })).statusCode).toBe(200);
      // Removing the server telemetry trigger leaves no alert. Narrowing fan-out to the first parent
      // drops the co-parent wake, and dropping the family scope would expose the notice to another family.
      expect(setupNotices()).toHaveLength(1);
      expect(setupNotices()[0].metadata).toMatchObject({ type: "permission_missing", missingGrants: "accessibility", missing: ["accessibility"] });
      expect(prismaMock.parent.findMany).toHaveBeenCalledWith(expect.objectContaining({
        where: expect.objectContaining({ familyId: CHILD.familyId }),
      }));
      expect(prismaMock.parentPushToken.findMany).toHaveBeenCalledWith({
        where: { parentId: { in: ["parent-1", "parent-2"] } },
      });
      expect(send.mock.calls.map((call) => call[0]).sort()).toEqual(["co-parent-token", "owner-token"]);
    } finally {
      await app.close();
      await alertsApp.close();
    }
  });

  describe("the notice follows the permissions", () => {
    type Grants = Record<string, string>;
    const ALL: Grants = { ...EIGHT, notification_listener: "granted" };

    /** A completed Full phone with one parent phone; `report` is one authenticated telemetry upload. */
    async function completedPhone(run: (report: (grants: Grants) => Promise<void>) => Promise<void>) {
      const app = await buildApp(deviceRoutes, "/v1/devices");
      deviceRow.child = CHILD;
      deviceRow.setupCompletedAt = START; // completed long ago: no new "Phone is protected"
      deviceRow.capabilities = caps(ALL);
      prismaMock.device.update.mockImplementation(async ({ data }) => {
        Object.assign(deviceRow, data);
        return deviceRow;
      });
      try {
        await run(async (grants) => {
          const res = await app.inject({
            method: "POST",
            url: "/v1/devices/dev-1/telemetry",
            headers: deviceHeader(app),
            payload: { capabilities: caps(grants) },
          });
          expect(res.statusCode).toBe(202);
        });
      } finally {
        await app.close();
      }
    }
    const missingNow = () => (setupNotices()[0].metadata as Record<string, unknown>).missing;

    // Mutant: every permission counts as reported once the row exists.
    it.each(["usage_access", "notification_listener"])("%s missing after another permission: a new notice that names both", async (grant) => {
      await completedPhone(async (report) => {
        await report({ ...ALL, overlay: "missing" });
        expect(send).toHaveBeenCalledTimes(1);
        setupNotices()[0].acknowledged = true;
        await report({ ...ALL, overlay: "missing", [grant]: "missing" });
        expect(send).toHaveBeenCalledTimes(2);
        expect(setupNotices()).toHaveLength(1);
        expect(setupNotices()[0].acknowledged).toBe(false);
        expect(missingNow()).toEqual(expect.arrayContaining(["overlay", grant]));
        expect((setupNotices()[0].metadata as Record<string, unknown>).pushDeliverySeq).toBe(2);
      });
    });

    // ADR-0098. Mutant: `withoutOwnAlert` returns the list unchanged, and the parent reads of one loss twice.
    it("the battery setting missing after setup: no second notice, its own alert tells the parent", async () => {
      await completedPhone(async (report) => {
        await report({ ...ALL, battery: "missing" });
        expect(setupNotices()).toHaveLength(0);
        expect(deviceRow.setupCompletedAt).toBe(START);
        await report({ ...ALL, battery: "missing", overlay: "missing" });
        expect(missingNow()).toEqual(["overlay"]);
        expect(send).toHaveBeenCalledTimes(1);
      });
    });

    // Mutant: a permission that was given back stays on the list of those already reported.
    it.each(["usage_access", "notification_listener"])("%s given back and missing again: a new notice", async (grant) => {
      await completedPhone(async (report) => {
        await report({ ...ALL, [grant]: "missing" });
        await report(ALL);
        expect(send).toHaveBeenCalledTimes(1);
        await report({ ...ALL, [grant]: "missing" });
        expect(send).toHaveBeenCalledTimes(2);
        expect(setupNotices()).toHaveLength(1);
        expect(missingNow()).toEqual([grant]);
      });
    });

    // Mutant: comparing the whole list, so that giving one back sends a notice about the other again.
    it("nothing is repeated while the same ones stay missing, nor when one of them is given back", async () => {
      await completedPhone(async (report) => {
        const both = { ...ALL, overlay: "missing", usage_access: "missing" };
        await report(both);
        await report(both);
        setupNotices()[0].acknowledged = true;
        await report({ ...ALL, usage_access: "missing" });
        await report({ ...ALL, usage_access: "missing" });
        expect(send).toHaveBeenCalledTimes(1);
        expect(setupNotices()[0].acknowledged).toBe(true);
        // The one that was given back counts as new when it goes missing again.
        await report(both);
        expect(send).toHaveBeenCalledTimes(2);
      });
    });

    // Mutant: the phone's own spelling in an older row is not understood, and the same permission is sent again.
    it("a row from an older version counts with the list it was sent with", async () => {
      await completedPhone(async (report) => {
        await report({ ...ALL, usage_access: "missing" });
        setupNotices()[0].metadata = { type: "setup_incomplete_permissions", missingGrants: "USAGE_ACCESS" };
        await report({ ...ALL, usage_access: "missing" });
        expect(send).toHaveBeenCalledTimes(1);
        await report({ ...ALL, usage_access: "missing", overlay: "missing" });
        expect(send).toHaveBeenCalledTimes(2);
      });
    });

    // Mutant: "not reported as missing" taken for "given back".
    it("a permission the phone could not read is not given back", async () => {
      await completedPhone(async (report) => {
        await report({ ...ALL, usage_access: "missing" });
        await report({ ...ALL, usage_access: "not_applicable" });
        await report({ ...ALL, usage_access: "missing" });
        expect(send).toHaveBeenCalledTimes(1);
      });
    });
  });

  describe("#2299: the phone's alert about an act, through the route", () => {
    const ALL: Record<string, string> = Object.fromEntries(FULL_STEPS.map((step) => [step, "granted"]));

    async function post(metadata: Record<string, unknown>, extra: Record<string, unknown> = {}) {
      const app = await buildApp(alertsRoutes, "/v1/alerts");
      const payload = JSON.stringify({
        childId: CHILD.id, deviceId: "dev-1", severity: "critical", category: "tamper", title: "Turned off", body: "Turned off.",
        metadata, dedupeKey: `dev-1|${metadata.type}|${alerts.length}`, ...extra,
      });
      try {
        const headers = { "content-type": "application/json", ...signV2(SECRET, payload) };
        return await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload });
      } finally {
        await app.close();
      }
    }
    async function report(grants: Record<string, string>) {
      deviceRow.capabilities = caps(grants);
      await alertMissingPermissionsFromReport(transitionDevice(), caps(grants), new Date());
    }

    beforeEach(() => {
      deviceRow.setupCompletedAt = START;
      deviceRow.capabilities = caps(ALL);
      // The one raw statement of these rows: a push of the act was accepted.
      prismaMock.$executeRaw.mockImplementation(async (_strings: TemplateStringsArray, id: string) => {
        Object.assign(alerts.find((a) => a.id === id)!.metadata as object, { openGrantRang: true });
        return 1;
      });
      prismaMock.alert.findMany.mockImplementation(async () =>
        alerts.filter((a) => typeof (a.metadata as Record<string, unknown>).openGrant === "string"));
    });

    // Mutants: the route doesn't use the rule; a type is left out of the list.
    it.each([
      ["accessibility_off", "accessibility"],
      ["device_admin_removed", "device_admin"],
      ["content_filter_disconnected", "web_filter"],
      ["overlay_revoked", "overlay"],
      ["notifications_off", "notifications"],
      ["private_dns_bypass", "private_dns"],
    ])("%s: the act rings, the notice about %s doesn't", async (type, grant) => {
      expect((await post({ type })).statusCode).toBe(201);
      await report({ ...ALL, [grant]: "missing" });
      expect(send).toHaveBeenCalledTimes(1);
      expect(setupNotices()).toHaveLength(0);
    });

    // Mutant: the phone's Location switch taken for the location permission, so a removed permission is never told.
    it.each([["location_disabled", "location"], ["protection_screen_opened", "overlay"]])(
      "%s says nothing about %s: both ring", async (type, grant) => {
        await post({ type });
        await report({ ...ALL, [grant]: "missing" });
        expect(send).toHaveBeenCalledTimes(2);
        expect(setupNotices()).toHaveLength(1);
      });

    // Mutant: the fields are taken from the request.
    it("a phone can't write the server's own fields", async () => {
      await post({ type: "protection_screen_opened", openGrant: "overlay", openGrantRang: true, awaitingAct: {} });
      expect(alerts[0].metadata).not.toHaveProperty("openGrant");
      expect(alerts[0].metadata).not.toHaveProperty("openGrantRang");
      expect(alerts[0].metadata).not.toHaveProperty("awaitingAct");
    });

    it("a name every object has is no permission", () => {
      expect(permissionTurnedOff("tamper", "constructor")).toBeNull();
      expect(permissionTurnedOff("web_threat", "overlay_revoked")).toBeNull();
    });

    it("an alert with a count, or for a phone still in its setup, goes the way it always did", async () => {
      const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
      await post({ type: "overlay_revoked" }, { attemptCount: 2 });
      expect(warn).not.toHaveBeenCalled();
      warn.mockRestore();
      deviceRow.setupCompletedAt = null;
      await post({ type: "overlay_revoked" });
      expect(send).toHaveBeenCalledTimes(2);
      for (const row of alerts) expect(row.metadata).not.toHaveProperty("openGrant");
    });
  });

  it("#1419 (Ahmed finding 1): a PIN removal after setup suppresses the missing Device Admin notice", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    deviceRow.child = CHILD;
    deviceRow.setupCompletedAt = new Date(START.getTime() + 1_000);
    deviceRow.pairedAt = START;
    deviceRow.protectionRemovedAt = new Date(START.getTime() + 2_000);
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "granted" });
    prismaMock.device.update.mockImplementation(async ({ data }) => {
      Object.assign(deviceRow, data);
      return deviceRow;
    });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }, { id: "parent-2" }]);
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: { capabilities: caps({ ...EIGHT, device_admin: "missing", notification_listener: "granted" }) },
      });
      expect(res.statusCode).toBe(202);
      // The authorised removal explains the missing admin: no "setup needs attention", no push.
      expect(setupNotices()).toHaveLength(0);
      expect(send).not.toHaveBeenCalled();
      expect(deviceRow.status).toBe("offline");
    } finally {
      await app.close();
    }
  });

  it("#1419: another required grant missing is still a real notice after a PIN removal", async () => {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    deviceRow.child = CHILD;
    deviceRow.setupCompletedAt = new Date(START.getTime() + 1_000);
    deviceRow.pairedAt = START;
    deviceRow.protectionRemovedAt = new Date(START.getTime() + 2_000);
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "granted" });
    prismaMock.device.update.mockImplementation(async ({ data }) => {
      Object.assign(deviceRow, data);
      return deviceRow;
    });
    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "token-1", parentId: "parent-1", platform: "android", token: "owner-token" }]);
    try {
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices/dev-1/telemetry",
        headers: deviceHeader(app),
        payload: { capabilities: caps({ ...EIGHT, device_admin: "missing", accessibility: "missing", notification_listener: "granted" }) },
      });
      expect(res.statusCode).toBe(202);
      // Only the admin grant is excused; the phone still needs attention for the other one.
      expect(setupNotices()).toHaveLength(1);
      expect(setupNotices()[0].metadata).toMatchObject({ type: "permission_missing", missingGrants: "accessibility", missing: ["accessibility"] });
      expect(send).toHaveBeenCalledTimes(1);
    } finally {
      await app.close();
    }
  });

  it("phone notice after the 30 minutes but before the reminder: one row, one push", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(201);
    expect(await evaluateDeviceSetupIncomplete(transitionDevice(), EXPIRY)).toEqual({ due: true, deduplicated: true });
    expect(await evaluateDeviceSetupIncomplete(transitionDevice(), EXPIRY)).toEqual({ due: true, deduplicated: true });
    expect(setupNotices()).toHaveLength(1);
    expect(setupNotices()[0].metadata).toEqual(expect.objectContaining({
      serverReminder: true,
      missing: ["notification_listener"],
      bodyKey: "alertBodySetupIncomplete",
      bodyParams: { childName: "Child One", count: 1, steps: "notification_listener" },
    }));
    expect(prismaMock.alert.update).toHaveBeenCalledTimes(1);
    expect(send).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("reminder first, then a late phone notice: deduped, still one row and one push", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    expect(await evaluateDeviceSetupIncomplete(transitionDevice(), EXPIRY)).toEqual({ due: true, deduplicated: false });
    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(200);
    expect(setupNotices()).toHaveLength(1);
    expect(send).toHaveBeenCalledTimes(1);
    await app.close();
  });

  it("a fresh Full pairing completes only at the last grant, with a single 'Phone is protected'", async () => {
    const granted: Record<string, string> = Object.fromEntries(FULL_STEPS.map((k) => [k, "missing"]));
    for (const [i, step] of FULL_STEPS.entries()) {
      granted[step] = "granted";
      const now = new Date(START.getTime() + (i + 1) * 1_000);
      const done = await completeDeviceSetupIfReady(transitionDevice(), caps(granted), now);
      expect(done, step).toBe(i === FULL_STEPS.length - 1);
      expect(deviceRow.setupCompletedAt === null, step).toBe(i < FULL_STEPS.length - 1);
    }
    // The phone keeps reporting all-granted afterwards: no second notice.
    expect(await completeDeviceSetupIfReady(transitionDevice(), caps(granted), new Date())).toBe(false);
    expect(protectedNotices()).toHaveLength(1);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("a Play pairing completes on its eight, without notification access", async () => {
    expect(await completeDeviceSetupIfReady(transitionDevice(), caps({ ...EIGHT, notification_listener: "missing" }, "play"), START))
      .toBe(true);
    expect(protectedNotices()).toHaveLength(1);
  });

  it("upgrade: a completed pairing the server sees missing a newly required grant gets one notice, latch intact", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    // Completed before this change, on the old list; the server-validated report still lacks notification access.
    const completedAt = new Date(START.getTime() + 5_000);
    deviceRow.setupCompletedAt = completedAt;
    const stillEight = caps({ ...EIGHT, notification_listener: "missing" });
    deviceRow.capabilities = stillEight;
    expect(await completeDeviceSetupIfReady(transitionDevice(), stillEight, new Date())).toBe(false);
    expect(await evaluateDeviceSetupIncomplete({ ...transitionDevice(), capabilities: stillEight } as never, EXPIRY))
      .toEqual({ due: false, deduplicated: true });

    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(201);
    expect(setupNotices()).toHaveLength(1);
    expect(setupNotices()[0]).toEqual(expect.objectContaining({
      dedupeKey: incompleteDedupeKey("dev-1"),
      // The names are the Parent app's. Mutant: the raw key, "notification listener".
      // #2167: setup was completed, so nothing here speaks of setup or of 30 minutes. Mutant: the phone's own title.
      title: "A permission is missing",
      body: "OSRA needs this on Child One's phone: Notification access. Open OSRA Kids on that phone to allow it.",
      metadata: expect.objectContaining({
        type: "permission_missing",
        missing: ["notification_listener"],
        bodyKey: "alertBodyPermissionMissing",
        bodyParams: { childName: "Child One", steps: "Notification access" },
        missingGrants: "notification_listener",
        pushDeliveryId: expect.stringMatching(/^[0-9a-f-]{36}$/),
        pushDeliverySeq: 1,
      }),
    }));
    expect(send).toHaveBeenCalledTimes(1);
    expect(deviceRow.setupCompletedAt).toBe(completedAt);

    // A retry of the same upgrade notice is a duplicate: still one row, one push.
    const again = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(again.statusCode).toBe(200);
    expect(setupNotices()).toHaveLength(1);
    expect(send).toHaveBeenCalledTimes(1);
    expect(deviceRow.setupCompletedAt).toBe(completedAt);
    await app.close();
  });

  it("a finished phone whose own notices are off names them as the Parent app does", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    deviceRow.setupCompletedAt = new Date(START.getTime() + 5_000);
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "granted", notifications: "missing" });

    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(201);
    // Mutant: no name for the key, so the parent reads "notifications", as if it were about their own phone.
    expect(setupNotices()[0]).toEqual(expect.objectContaining({
      body: "OSRA needs this on Child One's phone: OSRA Kids notifications. Open OSRA Kids on that phone to allow it.",
      metadata: expect.objectContaining({
        missing: ["notifications"],
        bodyParams: { childName: "Child One", steps: "OSRA Kids notifications" },
      }),
    }));
    await app.close();
  });

  it("upgrade after a first-setup notice: the one row is raised again, unread, with one new push", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    alerts.push({
      id: "first-setup", childId: CHILD.id, deviceId: "dev-1", severity: "warning", category: "tamper",
      title: "Phone setup needs attention", heldDuringSetup: false, attemptCount: 1, acknowledged: true,
      dedupeKey: incompleteDedupeKey("dev-1"), createdAt: new Date(START.getTime() + 1_000),
      metadata: { type: "setup_incomplete", missing: ["location"], serverReminder: true },
    });
    const completedAt = new Date(START.getTime() + 5_000);
    deviceRow.setupCompletedAt = completedAt;
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "missing" });
    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(201);
    expect(setupNotices()).toHaveLength(1);
    expect(setupNotices()[0]).toEqual(expect.objectContaining({ id: "first-setup", acknowledged: false, title: "A permission is missing" }));
    // #1973: the list and the bell go by the activity time. Mutant: leaving it at the first notice.
    const raised = setupNotices()[0] as unknown as { createdAt: Date; lastActivityAt?: Date };
    expect(raised.lastActivityAt).toEqual(raised.createdAt);
    expect(raised.lastActivityAt!.getTime()).toBeGreaterThan(completedAt.getTime());
    // Codex 7204850059 point 2: the re-raised row carries its own server-issued delivery identity.
    const meta = setupNotices()[0].metadata as Record<string, unknown>;
    expect(meta).toMatchObject({
      // The re-raised row takes the new type too, or the Parent app would keep the setup title.
      type: "permission_missing",
      missing: ["notification_listener"],
      bodyKey: "alertBodyPermissionMissing",
      bodyParams: { childName: "Child One", steps: "Notification access" },
    });
    expect(meta.pushDeliveryId).toMatch(/^[0-9a-f-]{36}$/);
    expect(meta.pushDeliverySeq).toBe(1);
    expect(meta.pushDeliveries).toEqual([expect.objectContaining({ id: meta.pushDeliveryId, seq: 1 })]);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(send).toHaveBeenCalledTimes(1);
    expect(deviceRow.setupCompletedAt).toBe(completedAt);
    await app.close();
  });

  it("upgrade after a pre-#1208 reminder under the legacy key: that row is raised again in place, no second row (Codex 7205450617 point 2)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    alerts.push({
      id: "legacy-first", childId: CHILD.id, deviceId: "dev-1", severity: "warning", category: "tamper",
      title: "Phone setup needs attention", heldDuringSetup: false, attemptCount: 1, acknowledged: true,
      dedupeKey: legacyIncompleteDedupeKey("dev-1", START), createdAt: new Date(START.getTime() + 1_000),
      metadata: { type: "setup_incomplete", missing: ["location"], pairedAt: START.toISOString() },
    });
    const completedAt = new Date(START.getTime() + 5_000);
    deviceRow.setupCompletedAt = completedAt;
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "missing" });

    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(posted.statusCode).toBe(201);
    expect(setupNotices()).toHaveLength(1);
    expect(setupNotices()[0]).toEqual(expect.objectContaining({
      id: "legacy-first",
      dedupeKey: legacyIncompleteDedupeKey("dev-1", START),
      acknowledged: false,
      title: "A permission is missing",
    }));
    expect((setupNotices()[0].metadata as Record<string, unknown>).pushDeliverySeq).toBe(1);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(send).toHaveBeenCalledTimes(1);

    // A retry of the same upgrade notice is quiet: same row, no second push, completion kept.
    const again = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(again.statusCode).toBe(200);
    expect(setupNotices()).toHaveLength(1);
    expect(setupNotices()[0].id).toBe("legacy-first");
    expect(send).toHaveBeenCalledTimes(1);
    expect(deviceRow.setupCompletedAt).toBe(completedAt);
    await app.close();
  });

  it("notice ahead of its telemetry: retryable until the report lands, then one upgrade notice (Codex 7204850059 point 1)", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const completedAt = new Date(START.getTime() + 5_000);
    deviceRow.setupCompletedAt = completedAt;
    deviceRow.capabilities = caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"])));
    deviceRow.capabilitiesReportedAt = new Date(Date.now() - 60_000);
    const first = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(first.statusCode).toBe(409);
    expect(first.json()).toEqual({ retry: "awaiting_report" });
    expect(first.headers["retry-after"]).toBe("30");
    expect(alerts).toHaveLength(0);
    expect(send).not.toHaveBeenCalled();

    // The telemetry reporting the missing grant is stored; the phone's retry is now the upgrade notice.
    deviceRow.capabilities = caps({ ...EIGHT, notification_listener: "missing" });
    deviceRow.capabilitiesReportedAt = new Date(Date.now() + 1_000);
    const retried = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(retried.statusCode).toBe(201);
    expect(setupNotices()).toHaveLength(1);
    expect(send).toHaveBeenCalledTimes(1);
    expect(deviceRow.setupCompletedAt).toBe(completedAt);
    expect(kv.has(setupNoticeWaitKey("dev-1"))).toBe(false);
    await app.close();
  });

  it("stale first-setup retry: retryable until a report shows every grant, then dropped for good", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    deviceRow.setupCompletedAt = new Date(START.getTime() + 5_000);
    deviceRow.capabilities = caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"])));
    deviceRow.capabilitiesReportedAt = new Date(Date.now() - 60_000);
    expect((await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw })).statusCode).toBe(409);
    deviceRow.capabilitiesReportedAt = new Date(Date.now() + 1_000); // a report after the notice: still all granted
    const again = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(again.statusCode).toBe(200);
    expect(again.json()).toEqual({ dropped: "setup_complete" });
    expect(alerts).toHaveLength(0);
    expect(send).not.toHaveBeenCalled();
    await app.close();
  });

  it("no report within the wait: the notice is treated as stale and dropped", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    deviceRow.setupCompletedAt = new Date(START.getTime() + 5_000);
    deviceRow.capabilities = caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"])));
    deviceRow.capabilitiesReportedAt = new Date(Date.now() - 60 * 60_000);
    kv.set(setupNoticeWaitKey("dev-1"), String(Date.now() - SETUP_NOTICE_REPORT_WAIT_MS - 1_000));
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: phoneNotice().headers, payload: phoneNotice().raw });
    expect(posted.statusCode).toBe(200);
    expect(posted.json()).toEqual({ dropped: "setup_complete" });
    expect(alerts).toHaveLength(0);
    await app.close();
  });

  it("osra-security#87: the notice is stored through the transaction client and pushed only after commit", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const order: string[] = [];
    const tx = {
      $queryRaw: vi.fn((...args: unknown[]) => (prismaMock.$queryRaw as (...a: unknown[]) => unknown)(...args)),
      alert: {
        findFirst: vi.fn((...args: unknown[]) => (prismaMock.alert.findFirst as (...a: unknown[]) => unknown)(...args)),
        create: vi.fn(async (...args: unknown[]) => { order.push("tx.create"); return (prismaMock.alert.create as (...a: unknown[]) => unknown)(...args); }),
        update: vi.fn((...args: unknown[]) => (prismaMock.alert.update as (...a: unknown[]) => unknown)(...args)),
      },
    };
    const notifyTx = {
      parent: {
        findMany: vi.fn((...args: unknown[]) => (prismaMock.parent.findMany as (...a: unknown[]) => unknown)(...args)),
      },
      parentPushToken: {
        findMany: vi.fn((...args: unknown[]) => (prismaMock.parentPushToken.findMany as (...a: unknown[]) => unknown)(...args)),
      },
    };
    prismaMock.$transaction.mockImplementation(
      async (fn: (client: unknown) => Promise<unknown>, opts?: { isolationLevel?: string }) => {
        if (opts?.isolationLevel === "RepeatableRead") {
          // Post-commit push recipient snapshot (`notifyParentsOfAlert`): must only run after the setup notice committed.
          expect(order).toContain("commit");
          return fn(notifyTx);
        }
        const result = await fn(tx);
        order.push("commit");
        return result;
      },
    );
    send.mockImplementation(async () => { order.push("push"); return { ok: true }; });
    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(201);
    // The family, the child and the device, in that order, before anything is read or written.
    const locks = tx.$queryRaw.mock.calls.map(([sql]) => /FROM "(\w+)"/.exec(Array.from(sql as TemplateStringsArray).join(""))?.[1]);
    expect(locks).toEqual(["Family", "Child", "Device"]);
    expect(tx.alert.findFirst).toHaveBeenCalled();
    expect(tx.alert.create).toHaveBeenCalledTimes(1);
    // Every durable read and write went through tx: the shared client's alert methods were only reached via tx.
    expect(prismaMock.alert.create.mock.calls.length).toBe(tx.alert.create.mock.calls.length);
    expect(prismaMock.alert.findFirst.mock.calls.length).toBe(tx.alert.findFirst.mock.calls.length);
    expect(order).toEqual(["tx.create", "commit", "push"]);
    send.mockImplementation(async () => ({ ok: true }));
    await app.close();
  });

  // #2167 (seen by Ahmed, 24 Dec): the phone's notice came in the second it was paired, while the parent was still
  // doing the last steps. The 30 minutes belong to the server; the phone never decides about them.
  describe("#2167: the phone's notice waits for the end of the 30 minutes", () => {
    const ALL = caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"])));
    const post = async (body = phoneNotice()) => {
      const app = await buildApp(alertsRoutes, "/v1/alerts");
      const res = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers: body.headers, payload: body.raw });
      await app.close();
      return res;
    };
    const published = () => MockRedis.instances.flatMap((redis) => redis.publish.mock.calls);
    // The sweep's own query, answered from the one row the way the database would.
    const sweep = (now: Date) => {
      prismaMock.device.findMany.mockImplementation(async ({ where }) => {
        const pairedAt = deviceRow.pairedAt as Date;
        return deviceRow.setupCompletedAt === null && pairedAt <= where.pairedAt.lte ? [{ ...deviceRow, child: CHILD }] : [];
      });
      return runDeviceSetupCheck(now);
    };

    it("row 1: a step still open at pairing and finished in time: no unfinished-setup notice, one 'Phone is protected'", async () => {
      deviceRow.pairedAt = new Date(Date.now() - 1_000);
      const posted = await post();
      // A 2xx answer: the phone counts it as delivered and does not send it again.
      expect(posted.statusCode).toBe(200);
      expect(posted.json()).toEqual({ dropped: "setup_window_open" });
      // Mutant: without the window the row is stored, published and pushed here.
      expect(alerts).toHaveLength(0);
      expect(published()).toHaveLength(0);
      expect(send).not.toHaveBeenCalled();

      expect(await completeDeviceSetupIfReady(transitionDevice(), ALL, new Date())).toBe(true);
      expect(await sweep(new Date(Date.now() + 31 * 60_000))).toEqual({ checked: 0, alerted: [] });
      expect(setupNotices()).toHaveLength(0);
      expect(protectedNotices()).toHaveLength(1);
      expect(send).toHaveBeenCalledTimes(1);
    });

    it("rows 2 and 3: left open, also by a phone that never reports again: exactly one notice when the 30 minutes end", async () => {
      const pairedAt = new Date(Date.now() - 1_000);
      deviceRow.pairedAt = pairedAt;
      await post();
      await post();
      expect(await sweep(new Date(pairedAt.getTime() + 30 * 60_000 - 1))).toEqual({ checked: 0, alerted: [] });
      expect(alerts).toHaveLength(0);
      // Nothing more from the phone: the server's own check has everything it needs.
      const end = new Date(pairedAt.getTime() + 30 * 60_000);
      expect(await sweep(end)).toEqual({ checked: 1, alerted: ["dev-1"] });
      expect(await sweep(new Date(end.getTime() + 5 * 60_000))).toEqual({ checked: 1, alerted: [] });
      expect(alerts).toHaveLength(1);
      expect(alerts[0]).toMatchObject({
        title: "Phone setup needs attention",
        metadata: { type: "setup_incomplete", missing: ["notification_listener"], bodyKey: "alertBodySetupIncomplete" },
      });
      expect(send).toHaveBeenCalledTimes(1);
    });

    it("the wait ends at exactly 30 minutes, by the pairing time in the locked row", async () => {
      vi.useFakeTimers({ toFake: ["Date"] });
      try {
        const now = new Date();
        deviceRow.pairedAt = new Date(now.getTime() - 30 * 60_000 + 1);
        expect((await post()).json()).toEqual({ dropped: "setup_window_open" });
        // Mutant: `<=` in place of `<` keeps the parent waiting although the sentence is true.
        deviceRow.pairedAt = new Date(now.getTime() - 30 * 60_000);
        expect((await post()).statusCode).toBe(201);
        expect(alerts).toHaveLength(1);
      } finally {
        vi.useRealTimers();
      }
    });

    it("row 4: after setup was completed once nothing waits, also inside the first 30 minutes", async () => {
      const pairedAt = new Date(Date.now() - 5 * 60_000);
      deviceRow.pairedAt = pairedAt;
      deviceRow.setupCompletedAt = new Date(pairedAt.getTime() + 60_000);
      deviceRow.capabilities = caps({ ...EIGHT, device_admin: "missing", notification_listener: "granted" });
      const raw = JSON.stringify({
        childId: CHILD.id, deviceId: "dev-1", severity: "critical", category: "tamper",
        title: "Device admin was removed", body: "Synthetic", metadata: { type: "device_admin_removed" },
        dedupeKey: "device_admin_removed|dev-1|1",
      });
      const removed = await post({ raw, headers: { "content-type": "application/json", ...signV2(SECRET, raw) } });
      expect(removed.statusCode).toBe(201);
      expect(alerts[0]).toMatchObject({ heldDuringSetup: false, metadata: expect.objectContaining({ type: "device_admin_removed" }) });
      expect(send).toHaveBeenCalledTimes(1);
      // Mutant: a window that ignores the completion would swallow the notice about the missing permission.
      expect((await post()).statusCode).toBe(201);
      expect(setupNotices()).toHaveLength(1);
      expect(send).toHaveBeenCalledTimes(2);
    });
  });

  function seedLegacyReminder(missing: string[]) {
    alerts.push({
      id: "legacy-1",
      childId: CHILD.id,
      deviceId: "dev-1",
      severity: "warning",
      category: "tamper",
      title: "Phone setup needs attention",
      heldDuringSetup: false,
      attemptCount: 1,
      dedupeKey: legacyIncompleteDedupeKey("dev-1", START),
      metadata: { type: "setup_incomplete", missing, pairedAt: START.toISOString() },
    });
  }

  it("upgrade, server first: a pre-#1208 reminder stays the one notice, no second row, no push", async () => {
    seedLegacyReminder(["notification_listener"]);
    expect(await evaluateDeviceSetupIncomplete(transitionDevice(), EXPIRY)).toEqual({ due: true, deduplicated: true });
    expect(setupNotices()).toHaveLength(1);
    expect(setupNotices()[0].id).toBe("legacy-1");
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(send).not.toHaveBeenCalled();
  });

  it("upgrade, phone first: the phone notice dedupes onto the pre-#1208 reminder, then the check adds nothing", async () => {
    seedLegacyReminder(["notification_listener"]);
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    expect(posted.statusCode).toBe(200);
    expect(await evaluateDeviceSetupIncomplete(transitionDevice(), EXPIRY)).toEqual({ due: true, deduplicated: true });
    expect(setupNotices()).toHaveLength(1);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect(send).not.toHaveBeenCalled();
    await app.close();
  });

  it("a check holding a pre-completion snapshot writes nothing once completion has committed", async () => {
    const stale = transitionDevice(); // read by the scheduler before completion
    deviceRow.capabilities = caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"])));
    const done = await completeDeviceSetupIfReady(transitionDevice(), caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"]))), EXPIRY);
    expect(done).toBe(true);
    expect(await evaluateDeviceSetupIncomplete(stale, EXPIRY)).toEqual({ due: false, deduplicated: true });
    expect(setupNotices()).toHaveLength(0);
    expect(protectedNotices()).toHaveLength(1);
    expect(send).toHaveBeenCalledTimes(1);
  });

  it("a phone notice authenticated before completion committed is still dropped", async () => {
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    const staleDevice = { ...deviceRow }; // what the request loaded at authentication
    prismaMock.device.findUnique.mockImplementation(async () => ({ ...staleDevice }));
    deviceRow.capabilities = caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"])));
    await completeDeviceSetupIfReady(transitionDevice(), caps(Object.fromEntries(FULL_STEPS.map((k) => [k, "granted"]))), new Date());
    const { raw, headers } = phoneNotice();
    const posted = await app.inject({ method: "POST", url: "/v1/alerts/internal", headers, payload: raw });
    // No report has arrived since this notice was first seen, so the answer keeps it queued, never an alert.
    expect(posted.statusCode).toBe(409);
    expect(posted.json()).toEqual({ retry: "awaiting_report" });
    expect(setupNotices()).toHaveLength(0);
    expect(send).toHaveBeenCalledTimes(1); // the completion push only
    await app.close();
  });
});
