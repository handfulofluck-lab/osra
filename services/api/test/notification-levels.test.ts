import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { FastifyInstance } from "fastify";
import { meRoutes } from "../src/routes/me.js";
import { buildParentAlertMessage, notifyParentsOfAlert, setPushProviders } from "../src/lib/push/notify.js";
import { FcmProvider } from "../src/lib/push/fcm.js";
import { effectiveLevels, levelFor, mergeLevels, NOTIFICATION_CATEGORIES } from "../src/lib/notificationLevels.js";
import type { PushMessage, PushProvider, PushResult } from "../src/lib/push/types.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

class FakeProvider implements PushProvider {
  readonly platform = "android" as const;
  sent: Array<{ token: string; message: PushMessage }> = [];
  async send(token: string, message: PushMessage): Promise<PushResult> {
    this.sent.push({ token, message });
    return { ok: true };
  }
}

describe("notification levels: pure rules", () => {
  it("reads a missing, broken or unknown value as alert (the safe direction)", () => {
    // Mutant: defaulting to "app_only" or trusting any string would silence parents who never chose.
    expect(levelFor(undefined, "geofence")).toBe("alert");
    expect(levelFor(null, "geofence")).toBe("alert");
    expect(levelFor(["quiet"], "geofence")).toBe("alert");
    expect(levelFor({ geofence: "loud" }, "geofence")).toBe("alert");
    expect(levelFor({ geofence: "quiet" }, "geofence")).toBe("quiet");
    expect(levelFor({ geofence: "app_only" }, "geofence")).toBe("app_only");
  });

  it("never lowers SOS or tamper, even if a stored map says so", () => {
    // Mutant: dropping the locked check lets a hand-edited row silence an SOS.
    expect(levelFor({ sos: "app_only", tamper: "quiet" }, "sos")).toBe("alert");
    expect(levelFor({ sos: "app_only", tamper: "quiet" }, "tamper")).toBe("alert");
  });

  it("lists every category and stores only non-default, unlocked entries", () => {
    expect(Object.keys(effectiveLevels({}))).toEqual([...NOTIFICATION_CATEGORIES]);
    expect(mergeLevels({ geofence: "quiet", sos: "app_only" }, { geofence: "alert", app_blocked: "app_only" })).toEqual({
      app_blocked: "app_only",
    });
  });

  it("#1066 B: app_first_used is notifiable and not locked", () => {
    // Additive category: a parent who has never chosen gets the safe default (a push), and the
    // first-use notice is ordinary news rather than a safety event, so it can be quieted.
    expect(NOTIFICATION_CATEGORIES).toContain("app_first_used");
    expect(levelFor({}, "app_first_used")).toBe("alert");
    expect(levelFor({ app_first_used: "app_only" }, "app_first_used")).toBe("app_only");
  });
});

describe("GET/PUT /v1/me/notification-levels", () => {
  let app: FastifyInstance;
  beforeEach(async () => {
    resetPrismaMock();
    app = await buildApp(meRoutes, "/v1/me");
  });
  afterEach(async () => app.close());

  it("answers every category, all alert by default, with SOS and tamper locked", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ familyId: "fam-1", notificationLevels: {} });
    const res = await app.inject({ method: "GET", url: "/v1/me/notification-levels", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    const body = res.json();
    expect(body.categories).toEqual(NOTIFICATION_CATEGORIES.filter((category) => category !== "suggestive_site"));
    expect(Object.values(body.levels).every((v) => v === "alert")).toBe(true);
    expect(body.locked).toEqual(["sos", "tamper", "device_pin_reset"]);
    expect(body.allowedLevels).toEqual(["alert", "quiet", "app_only"]);
    expect(body.familyPushMuted).toBe(false);
    expect(body.receivesAlerts).toBe(true);
  });

  it("tells the screen when nothing will arrive: family mute, or a guardian without alerts", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ familyId: "fam-1", notificationLevels: {}, role: "guardian", permissions: ["location"] });
    prismaMock.digestPrefs.findUnique.mockResolvedValue({ pushEnabled: false });
    const res = await app.inject({ method: "GET", url: "/v1/me/notification-levels", headers: authHeader(app) });
    expect(res.json().familyPushMuted).toBe(true);
    expect(res.json().receivesAlerts).toBe(false);
  });

  it("merges a partial write into this parent's own row only", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ familyId: "fam-1", notificationLevels: { geofence: "quiet" } });
    prismaMock.parent.update.mockResolvedValue({});
    const res = await app.inject({
      method: "PUT",
      url: "/v1/me/notification-levels",
      headers: authHeader(app, "fam-1", "parent-7"),
      payload: { levels: { app_blocked: "app_only" } },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.parent.update).toHaveBeenCalledWith({
      where: { id: "parent-7" },
      data: { notificationLevels: { app_blocked: "app_only", geofence: "quiet" }, notificationLevelsOnSince: {} },
    });
    expect(res.json().levels.app_blocked).toBe("app_only");
    expect(res.json().levels.geofence).toBe("quiet");
  });

  it("stamps the time a category is turned back on from app_only, and keeps earlier stamps (Codex #1512)", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ familyId: "fam-1",
      notificationLevels: { geofence: "app_only", app_blocked: "app_only" },
      notificationLevelsOnSince: { web_threat: "2026-12-01T00:00:00.000Z", bogus: "x" },
    });
    prismaMock.parent.update.mockResolvedValue({});
    const before = Date.now();
    const res = await app.inject({
      method: "PUT",
      url: "/v1/me/notification-levels",
      headers: authHeader(app, "fam-1", "parent-7"),
      payload: { levels: { geofence: "alert", vpn_detected: "quiet" } },
    });
    expect(res.statusCode).toBe(200);
    const onSince = res.json().onSince as Record<string, string>;
    // geofence went app_only -> alert: stamped now. vpn_detected was never off: no stamp. app_blocked untouched.
    expect(Object.keys(onSince).sort()).toEqual(["geofence", "web_threat"]);
    expect(Date.parse(onSince.geofence)).toBeGreaterThanOrEqual(before);
    expect(onSince.web_threat).toBe("2026-12-01T00:00:00.000Z");
    expect(prismaMock.parent.update.mock.calls[0][0].data.notificationLevelsOnSince).toEqual(onSince);
  });

  it("GET returns the on-since map", async () => {
    prismaMock.parent.findUnique.mockResolvedValue({ familyId: "fam-1",
      notificationLevels: {},
      notificationLevelsOnSince: { geofence: "2026-12-06T10:00:00.000Z", sos: "2026-12-06T10:00:00.000Z" },
    });
    const res = await app.inject({ method: "GET", url: "/v1/me/notification-levels", headers: authHeader(app, "fam-1", "parent-7") });
    expect(res.json().onSince).toEqual({ geofence: "2026-12-06T10:00:00.000Z" });
  });

  it.each([
    [{ levels: { sos: "quiet" } }, "a locked category"],
    [{ levels: { tamper: "app_only" } }, "a locked category"],
    [{ levels: { nonsense: "quiet" } }, "an unknown category"],
    [{ levels: { geofence: "loud" } }, "an unknown level"],
    [{ levels: {} }, "an empty map"],
  ])("refuses %j (%s) with 400 and writes nothing", async (payload) => {
    const res = await app.inject({ method: "PUT", url: "/v1/me/notification-levels", headers: authHeader(app), payload });
    expect(res.statusCode).toBe(400);
    expect(prismaMock.parent.update).not.toHaveBeenCalled();
  });

  it("requires a signed-in parent", async () => {
    const res = await app.inject({ method: "GET", url: "/v1/me/notification-levels" });
    expect(res.statusCode).toBe(401);
  });
});

describe("notifyParentsOfAlert honours each parent's level", () => {
  let provider: FakeProvider;
  beforeEach(() => {
    resetPrismaMock();
    provider = new FakeProvider();
    setPushProviders([provider]);
    prismaMock.digestPrefs.findUnique.mockResolvedValue(null);
  });
  afterEach(() => setPushProviders(null));

  const geofence = { id: "a-1", childId: "c-1", severity: "warning", category: "geofence", title: "t", body: "b" };

  it("app_only sends nothing to that parent but still pushes the other parent", async () => {
    prismaMock.parent.findMany.mockResolvedValue([
      { id: "p-quiet", notificationLevels: { geofence: "app_only" } },
      { id: "p-loud", notificationLevels: {} },
    ]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([
      { id: "t1", parentId: "p-quiet", token: "tok-quiet", platform: "android" },
      { id: "t2", parentId: "p-loud", token: "tok-loud", platform: "android" },
    ]);
    const out = await notifyParentsOfAlert("fam-1", geofence);
    // Mutant: ignoring the level would send to both tokens.
    expect(provider.sent.map((s) => s.token)).toEqual(["tok-loud"]);
    expect(out.delivered).toBe(1);
  });

  it("reports skipped=prefs when every recipient chose app_only", async () => {
    prismaMock.parent.findMany.mockResolvedValue([{ id: "p-1", notificationLevels: { geofence: "app_only" } }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "t1", parentId: "p-1", token: "tok", platform: "ios" }]);
    const out = await notifyParentsOfAlert("fam-1", geofence);
    expect(provider.sent).toHaveLength(0);
    expect(out.skipped).toBe("prefs");
  });

  it("quiet sends an iOS passive alert with no sound", async () => {
    prismaMock.parent.findMany.mockResolvedValue([{ id: "p-1", notificationLevels: { geofence: "quiet" } }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "t1", parentId: "p-1", token: "tok", platform: "ios" }]);
    await notifyParentsOfAlert("fam-1", geofence);
    expect(provider.sent).toHaveLength(1);
    expect(provider.sent[0].message.interruptionLevel).toBe("passive");
  });

  it("an SOS ignores app_only and quiet: it always wakes the parent", async () => {
    prismaMock.parent.findMany.mockResolvedValue([{ id: "p-1", notificationLevels: { sos: "app_only" } }]);
    prismaMock.parentPushToken.findMany.mockResolvedValue([{ id: "t1", parentId: "p-1", token: "tok", platform: "ios" }]);
    await notifyParentsOfAlert("fam-1", { ...geofence, category: "sos", severity: "critical" });
    expect(provider.sent).toHaveLength(1);
    expect(provider.sent[0].message.interruptionLevel).not.toBe("passive");
  });
});

describe("FCM wire format for a quiet iOS alert", () => {
  it("sets interruption-level passive and carries no sound key; a loud alert is unchanged", () => {
    const quiet = FcmProvider.buildMessage("tok", buildParentAlertMessage("ios", { category: "geofence", metadata: {} }, {}, "quiet"));
    const aps = quiet.message.apns.payload.aps as Record<string, unknown>;
    // Mutant: keeping `sound: "default"` on a passive alert makes "Quiet" ring.
    expect(aps["interruption-level"]).toBe("passive");
    expect(aps).not.toHaveProperty("sound");
    const loud = FcmProvider.buildMessage("tok", buildParentAlertMessage("ios", { category: "geofence", metadata: {} }, {}, "alert"));
    const loudAps = loud.message.apns.payload.aps as Record<string, unknown>;
    expect(loudAps).not.toHaveProperty("interruption-level");
    expect(loudAps.sound).toBe("default");
  });
});
