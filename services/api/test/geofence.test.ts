import { beforeEach, describe, expect, it, vi } from "vitest";
import { createHmac } from "node:crypto";
import { signV2 } from "../src/lib/internalAuth.js";
import { geofenceTransition, haversineMeters, isInsideFence, judgePlace, pickTransitionPair, placeAnswer } from "../src/lib/geo.js";
import { locationRoutes } from "../src/routes/location.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";
import { expectKeyedAlertBody } from "./alertBody.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const CHILD_ID = "child-1";
const DEVICE_ID = "device-1";

/** Plan 2.7 F4: a location ping comes from the child's device (a parent JWT is 403), so the ping
 * tests sign a device JWT for the fixture device. */
function pingHeader(app: Parameters<typeof deviceHeader>[0]) {
  return deviceHeader(app, { deviceId: DEVICE_ID, childId: CHILD_ID, familyId: "fam-1" });
}

const HOME_FENCE = {
  id: "fence-1",
  childId: CHILD_ID,
  label: "Home",
  lat: 40.7128,
  lng: -74.006,
  radiusM: 150,
  notifyOnEnter: true,
  notifyOnExit: true,
};

/** Flat Prisma RuleSet row as the findUnique mock would return it. */
function flatRuleSet() {
  return {
    id: "rs-1",
    childId: CHILD_ID,
    dailyLimitMinutes: 180,
    weekendLimitMinutes: 300,
    bedtimeStart: "21:00",
    bedtimeEnd: "07:00",
    schoolHoursStart: "08:00",
    schoolHoursEnd: "15:00",
    schoolDays: [1, 2, 3, 4, 5],
    blockedCategories: ["pornography"],
    allowedDomains: [],
    blockedDomains: [],
    safeSearchEnforced: true,
    appRules: [],
    routines: [{ id: "routine-school", name: "School" }],
    alwaysAllowedApps: [],
    bonusMinutesToday: 0,
    socialMonitoring: {},
    contactAllowlist: [],
    updatedAt: "2026-09-16T00:00:00.000Z",
  };
}

function wireRedis(): MockRedis {
  const redis = getRedis() as unknown as MockRedis;
  redis.publish.mockResolvedValue(1);
  redis.lpush.mockResolvedValue(1);
  redis.ltrim.mockResolvedValue("OK");
  return redis;
}

describe("haversineMeters", () => {
  it("returns 0 for identical coordinates", () => {
    expect(haversineMeters(40.7128, -74.006, 40.7128, -74.006)).toBe(0);
  });

  it("matches known distances", () => {
    // One degree of longitude at the equator is ~111.19 km (R = 6371000 m).
    expect(haversineMeters(0, 0, 0, 1)).toBeCloseTo(111194.9, 0);
    // New York to a point 1 degree east at the same latitude.
    expect(haversineMeters(40.7128, -74.006, 40.7128, -73.006)).toBeCloseTo(84284, -1);
  });

  it("classifies inside/outside a circular fence", () => {
    expect(isInsideFence(40.7128, -74.006, HOME_FENCE)).toBe(true); // center
    expect(isInsideFence(40.7135, -74.006, HOME_FENCE)).toBe(true); // ~78 m north
    expect(isInsideFence(40.72, -74.006, HOME_FENCE)).toBe(false); // ~800 m away
  });
});

describe("geofence transitions on POST /v1/location/ping", () => {
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD_ID });
  });

  function setupApp() {
    return buildApp(locationRoutes, "/v1/location");
  }

  it("raises a geofence alert when the child enters a fence", async () => {
    const app = await setupApp();
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    // Previous ping was outside the fence (~1 km away).
    prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.72, lng: -74.006 });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-1" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({ category: "geofence", title: "Entered Home" }),
      }),
    );
    // Issue #242 review: the alert must name the fence only. A geofence alert is not deleted by the
    // retention job, so coordinates here would outlive the 30-day location window.
    const enterData = prismaMock.alert.create.mock.calls[0][0].data as { metadata: Record<string, unknown> };
    expect(enterData.metadata).toEqual({
      geofenceId: HOME_FENCE.id,
      label: HOME_FENCE.label,
      bodyKey: "alertBodyGeofenceEnter",
      bodyParams: { label: HOME_FENCE.label, radiusM: HOME_FENCE.radiusM },
    });
    expectKeyedAlertBody(enterData, "alertBodyGeofenceEnter", { label: "Home", radiusM: 150 });
    expect(enterData.metadata).not.toHaveProperty("lat");
    expect(enterData.metadata).not.toHaveProperty("lng");
    await app.close();
  });

  it("raises a geofence alert when the child exits a fence", async () => {
    const app = await setupApp();
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    // Previous ping was inside the fence; the new one is far outside.
    prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.7128, lng: -74.006 });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-1" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.72, lng: -74.006, accuracyM: 5 },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({ category: "geofence", title: "Left Home" }),
      }),
    );
    const exitData = prismaMock.alert.create.mock.calls[0][0].data as { metadata: Record<string, unknown> };
    expect(exitData.metadata).toEqual({
      geofenceId: HOME_FENCE.id,
      label: HOME_FENCE.label,
      bodyKey: "alertBodyGeofenceExit",
      bodyParams: { label: HOME_FENCE.label, radiusM: HOME_FENCE.radiusM },
    });
    expectKeyedAlertBody(exitData, "alertBodyGeofenceExit", { label: "Home", radiusM: 150 });
    expect(exitData.metadata).not.toHaveProperty("lat");
    expect(exitData.metadata).not.toHaveProperty("lng");
    await app.close();
  });

  it("does not alert when notifyOnExit is disabled or there is no transition", async () => {
    const app = await setupApp();
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([{ ...HOME_FENCE, notifyOnExit: false }]);
    prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.7128, lng: -74.006 }); // inside

    // Inside -> outside, but notifyOnExit=false.
    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.72, lng: -74.006, accuracyM: 5 },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();

    // No transition (was outside, still outside) with notifyOnEnter/Exit=true.
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.72, lng: -74.006 });
    const res2 = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.721, lng: -74.006, accuracyM: 5 },
    });
    expect(res2.statusCode).toBe(201);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("geofence baseline and stale-gap rule (issue #243)", () => {
  // Claude's decision on #243: keep deriving the transition from pings, but a first ping after a
  // hole is a baseline (no alert, no routine nudge), and a comparison more than 6 h stale says so
  // in the alert. A tight fence at the fence centre, punched in the same coordinates as the
  // existing tests.
  const OUTSIDE = { lat: 40.72, lng: -74.006 };
  const INSIDE = { lat: 40.7128, lng: -74.006 };

  function pingBody(lat: number, lng: number, timestamp?: string) {
    return { childId: CHILD_ID, deviceId: DEVICE_ID, lat, lng, accuracyM: 5, ...(timestamp ? { timestamp } : {}) };
  }

  beforeEach(() => {
    resetPrismaMock();
    // The MockRedis instance is shared across the file and `resetPrismaMock` does not touch it, so
    // clear its call history or an earlier test's publish reads as this test's.
    wireRedis().publish.mockClear();
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD_ID });
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-1" });
  });

  it("treats the first ping after a retention hole as a baseline — no alert and no routine nudge", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    // A routine is bound to the fence: entering would publish the ruleset and queue rules_updated.
    prismaMock.geofence.findMany.mockResolvedValue([{ ...HOME_FENCE, routineId: "routine-school" }]);
    // No previous ping: first ping ever, or retention deleted the history (the 30-day window).
    prismaMock.locationPing.findFirst.mockResolvedValue(null);

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: pingBody(INSIDE.lat, INSIDE.lng),
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    // Feature #23's routine nudge is an enter action too: a baseline must not fire it.
    expect(prismaMock.ruleSet.findUnique).not.toHaveBeenCalled();
    expect(prismaMock.device.findMany).not.toHaveBeenCalled();
    expect(prismaMock.deviceCommand.create).not.toHaveBeenCalled();
    // Issue #253 makes every stored upload publish one `location` family event; that is the only
    // bus write this baseline is allowed. A routine nudge would publish `child:<id>:rules` as well.
    const publishes = (getRedis() as unknown as MockRedis).publish.mock.calls;
    expect(publishes).toHaveLength(1);
    expect(publishes[0][0]).toBe("family:fam-1:events");
    expect(JSON.parse(String(publishes[0][1]))).toMatchObject({
      type: "location",
      payload: { childId: CHILD_ID },
    });
    await app.close();
  });

  it("compares normally when the previous ping is 10 minutes old, with no gap note", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    prismaMock.locationPing.findFirst.mockResolvedValue({ ...OUTSIDE, timestamp: new Date("2026-10-20T11:50:00.000Z") });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: pingBody(INSIDE.lat, INSIDE.lng, "2026-10-20T12:00:00.000Z"),
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { title: string; body: string; metadata: Record<string, unknown> };
    expect(data.title).toBe("Entered Home");
    expect(data.body).not.toMatch(/no location/i);
    expect(data.metadata).toEqual({
      geofenceId: HOME_FENCE.id,
      label: HOME_FENCE.label,
      bodyKey: "alertBodyGeofenceEnter",
      bodyParams: { label: HOME_FENCE.label, radiusM: HOME_FENCE.radiusM },
    });
    await app.close();
  });

  it("names a 14-hour gap when the previous ping is that old", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    prismaMock.locationPing.findFirst.mockResolvedValue({ ...OUTSIDE, timestamp: new Date("2026-10-20T00:00:00.000Z") });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: pingBody(INSIDE.lat, INSIDE.lng, "2026-10-20T14:00:00.000Z"),
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { title: string; body: string; metadata: Record<string, unknown> };
    expect(data.title).toBe("Entered Home");
    expect(data.body).toContain("14 h");
    expect(data.metadata.gapMinutes).toBe(840);
    expectKeyedAlertBody(data, "alertBodyGeofenceEnter", { label: "Home", radiusM: 150, gapMinutes: 840 });
    // F1 from #242 stands: the alert names the gap, never the child's position.
    expect(data.metadata).not.toHaveProperty("lat");
    expect(data.metadata).not.toHaveProperty("lng");
    await app.close();
  });

  // F2 (Claude's review of #243): the agent sends fresh in-memory pings first, then the older
  // Room-buffered ones in ascending order (LocationService.kt:262). The route used to judge
  // `pingsList[pingsList.length - 1]` — the newest of the OLD pings — so after any dropped
  // connection a real arrival never fired.
  it("judges an unordered upload from its newest ping, not the last array element", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    // Stored previous: outside, 40 min before the newest ping in the upload.
    prismaMock.locationPing.findFirst.mockResolvedValue({ ...OUTSIDE, timestamp: new Date("2026-10-20T11:20:00.000Z") });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: {
        childId: CHILD_ID,
        deviceId: DEVICE_ID,
        pings: [
          { lat: INSIDE.lat, lng: INSIDE.lng, accuracyM: 5, timestamp: "2026-10-20T11:55:00.000Z" }, // mem
          { lat: OUTSIDE.lat, lng: OUTSIDE.lng, accuracyM: 10, timestamp: "2026-10-20T11:30:00.000Z" }, // Room
          { lat: OUTSIDE.lat, lng: OUTSIDE.lng, accuracyM: 10, timestamp: "2026-10-20T11:40:00.000Z" }, // Room
        ],
      },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { title: string; body: string; metadata: Record<string, unknown> };
    expect(data.title).toBe("Entered Home");
    // The step before 11:55 is the 11:40 outside ping: 15 min, no quiet period to name.
    expect(data.body).not.toMatch(/no location/i);
    expect(data.metadata).not.toHaveProperty("gapMinutes");
    await app.close();
  });

  // F1 (Claude's corrected rule): the gap is the age of the position we compare against, so a
  // hole INSIDE a buffered batch is named. This replaces the old fourth test, which measured from
  // the batch's earliest ping; the decision changed, not the strength of the check.
  it("names the hole inside a buffered batch, measured to the ping before the judged one", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    prismaMock.locationPing.findFirst.mockResolvedValue({ ...OUTSIDE, timestamp: new Date("2026-10-20T00:00:00.000Z") });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: {
        childId: CHILD_ID,
        deviceId: DEVICE_ID,
        pings: [
          { lat: OUTSIDE.lat, lng: OUTSIDE.lng, accuracyM: 10, timestamp: "2026-10-20T00:10:00.000Z" },
          { lat: INSIDE.lat, lng: INSIDE.lng, accuracyM: 5, timestamp: "2026-10-20T14:00:00.000Z" },
        ],
      },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { title: string; body: string; metadata: Record<string, unknown> };
    expect(data.title).toBe("Entered Home");
    expect(data.body).toContain("13 h 50 min");
    expect(data.metadata.gapMinutes).toBe(830);
    await app.close();
  });

  it("names no gap for a dense buffered batch — the pings themselves cover the time", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    prismaMock.locationPing.findFirst.mockResolvedValue({ ...OUTSIDE, timestamp: new Date("2026-10-20T00:00:00.000Z") });

    // Every 15 min from 00:15 to 14:00, outside until the last entry, which arrives Home.
    const pings = [];
    for (let minute = 15; minute <= 14 * 60; minute += 15) {
      const ts = new Date(Date.UTC(2026, 9, 20, 0, minute)).toISOString();
      const point = minute === 14 * 60 ? INSIDE : OUTSIDE;
      pings.push({ lat: point.lat, lng: point.lng, accuracyM: 10, timestamp: ts });
    }

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, pings },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { title: string; body: string; metadata: Record<string, unknown> };
    expect(data.title).toBe("Entered Home");
    expect(data.body).not.toMatch(/no location/i);
    expect(data.metadata).not.toHaveProperty("gapMinutes");
    await app.close();
  });

  it("does not evaluate an upload that is older than the stored previous ping", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    // What we already stored is newer than anything in this upload: a re-sent or delayed batch.
    prismaMock.locationPing.findFirst.mockResolvedValue({ ...OUTSIDE, timestamp: new Date("2026-10-20T12:00:00.000Z") });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: pingBody(INSIDE.lat, INSIDE.lng, "2026-10-20T11:00:00.000Z"),
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("treats a two-ping upload with no previous ping as a transition, not a baseline", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);
    prismaMock.locationPing.findFirst.mockResolvedValue(null);

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: {
        childId: CHILD_ID,
        deviceId: DEVICE_ID,
        pings: [
          { lat: OUTSIDE.lat, lng: OUTSIDE.lng, accuracyM: 10, timestamp: "2026-10-20T11:30:00.000Z" },
          { lat: INSIDE.lat, lng: INSIDE.lng, accuracyM: 5, timestamp: "2026-10-20T11:55:00.000Z" },
        ],
      },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.alert.create).toHaveBeenCalledTimes(1);
    const data = prismaMock.alert.create.mock.calls[0][0].data as { title: string };
    expect(data.title).toBe("Entered Home");
    await app.close();
  });
});

describe("a rough position and a saved place (#1867)", () => {
  const METRE = 1 / 111_194.9; // degrees of latitude, with the radius `haversineMeters` uses
  const place = (radiusM: number) => ({ lat: 0, lng: 0, radiusM });
  const at = (metresAway: number, accuracyM: number | undefined, minute = 0) =>
    ({ lat: metresAway * METRE, lng: 0, accuracyM, timestamp: new Date(Date.UTC(2026, 11, 28, 6, minute)) });

  // Mutants: the radius alone as limit (a 30 m place needs 30 m); no 500 m at most; `<` for `<=`; the accuracy ignored.
  it.each([
    [30, 100, "inside"], [30, 101, "unclear"],
    [250, 250, "inside"], [250, 251, "unclear"],
    [5000, 500, "inside"], [5000, 501, "unclear"],
    [250, 0, "inside"], [250, undefined, "inside"],
  ])("in the middle of a %i m place, ±%s m is %s", (radiusM, accuracyM, answer) => {
    expect(placeAnswer(at(0, accuracyM), place(radiusM))).toBe(answer);
  });

  // Mutants: once the accuracy instead of twice; the accuracy ignored; an unknown accuracy is unclear.
  it.each([
    [449, 100, "unclear"], [451, 100, "outside"],
    [4200, 2000, "unclear"], [4300, 2000, "outside"],
    [251, 0, "outside"], [251, undefined, "outside"],
  ])("%i m from a 250 m place, ±%s m is %s", (metresAway, accuracyM, answer) => {
    expect(placeAnswer(at(metresAway, accuracyM), place(250))).toBe(answer);
  });

  // Mutants: judge the newest position even when it is unclear; compare with an unclear one before it.
  it("one rough position in between raises nothing, on the way out and on the way back", () => {
    const school = at(0, 20, 0), rough = at(2000, 2000, 10), back = at(0, 20, 20), home = at(3000, 20, 30);
    expect(judgePlace(place(250), [school], [rough])).toBeNull();
    expect(judgePlace(place(250), [rough, school], [back])).toBeNull();
    expect(judgePlace(place(250), [rough, school], [home])).toEqual({ kind: "exited", gapMinutes: null, roughMinutes: null });
    expect(judgePlace(place(250), [], [home, rough, school])).toMatchObject({ kind: "exited" });
  });

  // Mutant: one answer for all places. The same position can be clear for one place and unclear for the next.
  it("is judged for each place on its own", () => {
    const upload = [at(3000, 1000, 10)];
    expect(judgePlace(place(250), [at(0, 20)], upload)).toMatchObject({ kind: "exited" });
    expect(judgePlace(place(2500), [at(0, 20)], upload)).toBeNull();
  });

  // Mutants: no first-position rule; the newest stored position, or the oldest clear one, instead of the newest clear one.
  it("the first clear position raises nothing, and one that comes late is judged by its own time", () => {
    const rough = at(2000, 2000, 20);
    expect(judgePlace(place(250), [rough], [at(0, 20, 30)])).toBeNull();
    // Stored: school 06:00, rough 06:20. The position of 06:10 arrives last and is still news.
    expect(judgePlace(place(250), [rough, at(0, 20, 0)], [at(3000, 20, 10)])).toMatchObject({ kind: "exited" });
    // Stored: home 06:30, school 06:00. A late 06:10 is not.
    expect(judgePlace(place(250), [at(3000, 20, 30), at(0, 20, 0)], [at(3000, 20, 10)])).toBeNull();
  });

  // Mutants: keep "No location" next to rough positions; show the sentence for a short time; count rough ones from outside the time.
  it("a long time with only rough positions is named as such, never as no location", () => {
    const school = at(0, 20, 0);
    const home = (minute: number) => at(3000, 20, minute);
    expect(judgePlace(place(250), [at(2000, 2000, 60), school], [home(420)]))
      .toEqual({ kind: "exited", gapMinutes: null, roughMinutes: 420 });
    expect(judgePlace(place(250), [school], [at(2000, 2000, 60), home(180)])).toMatchObject({ roughMinutes: 180 });
    expect(judgePlace(place(250), [at(2000, 2000, 60), school], [home(179)])).toMatchObject({ gapMinutes: null, roughMinutes: null });
    expect(judgePlace(place(250), [school, at(2000, 2000, -60)], [home(420), at(2000, 2000, 430)]))
      .toMatchObject({ gapMinutes: 420, roughMinutes: null });
  });

  describe("on POST /v1/location/ping", () => {
    beforeEach(() => {
      resetPrismaMock();
      wireRedis().publish.mockClear();
      prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD_ID });
      prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
      prismaMock.geofence.findMany.mockResolvedValue([{ ...HOME_FENCE, routineId: "routine-school" }]);
      prismaMock.ruleSet.findUnique.mockResolvedValue(flatRuleSet());
      prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }]);
      prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.75, lng: -74.006, accuracyM: 5 });
    });

    // Mutant: leave the accuracy out of `placeAnswer`: a rough middle inside the school would start the routine.
    it.each([[5, 1], [2000, 0]])("±%i m in the middle of the place starts its routine %i times", async (accuracyM, times) => {
      const app = await buildApp(locationRoutes, "/v1/location");
      const res = await app.inject({
        method: "POST",
        url: "/v1/location/ping",
        headers: pingHeader(app),
        payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: HOME_FENCE.lat, lng: HOME_FENCE.lng, accuracyM },
      });
      expect(res.statusCode).toBe(201);
      expect(prismaMock.alert.create).toHaveBeenCalledTimes(times);
      const rules = (getRedis() as unknown as MockRedis).publish.mock.calls.filter(([channel]) => channel === `child:${CHILD_ID}:rules`);
      expect(rules).toHaveLength(times);
      expect(prismaMock.deviceCommand.create).toHaveBeenCalledTimes(times);
      await app.close();
    });
  });
});

describe("school-geofence routine auto-apply (Feature #23)", () => {
  beforeEach(() => {
    resetPrismaMock();
    wireRedis();
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD_ID });
  });

  it("entering a fence with routineId publishes the ruleset and queues rules_updated", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([{ ...HOME_FENCE, routineId: "routine-school" }]);
    // Previous ping was outside the fence; the new one is inside (school arrival).
    prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.72, lng: -74.006 });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-1" });
    prismaMock.ruleSet.findUnique.mockResolvedValue(flatRuleSet());
    prismaMock.device.findMany.mockResolvedValue([{ id: "dev-1" }, { id: "dev-2" }]);

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(res.statusCode).toBe(201);

    const redis = getRedis() as unknown as MockRedis;
    // The child's ruleset is published for agents to consume.
    expect(redis.publish).toHaveBeenCalledWith(
      `child:${CHILD_ID}:rules`,
      expect.stringContaining(`"childId":"${CHILD_ID}"`),
    );
    // Every device is nudged to re-fetch the rules.
    for (const deviceId of ["dev-1", "dev-2"]) {
      expect(prismaMock.deviceCommand.create).toHaveBeenCalledWith(
        expect.objectContaining({ data: expect.objectContaining({ deviceId, type: "rules_updated", payload: { reason: "geofence_routine" } }) }),
      );
    }
    await app.close();
  });

  it("entering a fence without routineId does not touch rules or devices", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]); // no routineId
    prismaMock.locationPing.findFirst.mockResolvedValue({ lat: 40.72, lng: -74.006 });
    prismaMock.alert.create.mockResolvedValue({ id: "alert-1" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(res.statusCode).toBe(201);
    expect(prismaMock.ruleSet.findUnique).not.toHaveBeenCalled();
    expect(prismaMock.device.findMany).toHaveBeenCalledTimes(1); // the name for the notice (#2230), no read for the rules
    await app.close();
  });
});

const HMAC_SECRET = "test-internal-secret";
const sign = (raw: string) => createHmac("sha256", HMAC_SECRET).update(raw).digest("hex");

describe("location ping validation & auth", () => {
  beforeEach(() => {
    resetPrismaMock();
    prismaMock.device.findUnique.mockResolvedValue({ id: DEVICE_ID, childId: CHILD_ID });
    process.env.INTERNAL_HMAC_SECRET = HMAC_SECRET;
  });

  it("rejects out-of-range coordinates and bad field types with 400", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    const base = { childId: CHILD_ID, deviceId: DEVICE_ID, accuracyM: 5 };
    const cases: unknown[] = [
      { ...base, lat: 91, lng: -74.006 },
      { ...base, lat: -90.1, lng: -74.006 },
      { ...base, lat: 40.7128, lng: 181 },
      { ...base, lat: 40.7128, lng: -180.5 },
      { ...base, lat: "40.7", lng: -74.006 },
      { ...base, lat: 40.7128, lng: -74.006, accuracyM: -3 },
      // Plan 2.7 F4: the former `{ deviceId, lat, lng }` case (no childId -> 400) needed a parent caller,
      // whose identity came from the body. A device JWT always carries its childId, so that body is a
      // valid ping now; parents are refused outright (location-auth.test.ts).
    ];
    for (const payload of cases) {
      const res = await app.inject({
        method: "POST",
        url: "/v1/location/ping",
        headers: pingHeader(app),
        payload: payload as Record<string, unknown>,
      });
      expect(res.statusCode).toBe(400);
    }
    expect(prismaMock.locationPing.createManyAndReturn).not.toHaveBeenCalled();
    await app.close();
  });

  it("accepts boundary coordinates lat ±90 / lng ±180 (201)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 90, lng: -180, accuracyM: 0 },
    });
    expect(res.statusCode).toBe(201);
    await app.close();
  });

  it("returns 401 without a JWT or a valid HMAC signature", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(res.statusCode).toBe(401);

    const badSig = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: { "x-familyshield-signature": "deadbeef" },
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(badSig.statusCode).toBe(401);
    expect(prismaMock.locationPing.createManyAndReturn).not.toHaveBeenCalled();
    await app.close();
  });

  it("accepts a correctly HMAC-signed ping without any JWT (201)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([]);

    const raw = JSON.stringify({ childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 });
    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: { "content-type": "application/json", ...signV2(HMAC_SECRET, raw, { caller: "ai-engine" }) },
      payload: raw,
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().ping.id).toBe("ping-1");
    await app.close();
  });

  it("returns 404 for an unknown child and 403 when the JWT family differs", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue(null);
    const missing = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: "child-9", deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(missing.statusCode).toBe(404);
    expect(missing.json().error).toBe("child_not_found");

    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-2" });
    const foreign = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: pingHeader(app),
      payload: { childId: CHILD_ID, deviceId: DEVICE_ID, lat: 40.7128, lng: -74.006, accuracyM: 5 },
    });
    expect(foreign.statusCode).toBe(403);
    expect(prismaMock.locationPing.createManyAndReturn).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("location latest & history", () => {
  beforeEach(() => {
    resetPrismaMock();
  });

  it("returns the child's most recent ping (200)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.locationPing.findFirst.mockResolvedValue({ id: "ping-7", lat: 40.7128, lng: -74.006 });

    const res = await app.inject({ method: "GET", url: `/v1/location/${CHILD_ID}/latest`, headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().latest.id).toBe("ping-7");
    expect(prismaMock.locationPing.findFirst).toHaveBeenCalledWith({
      where: { childId: CHILD_ID },
      orderBy: { timestamp: "desc" },
    });
    await app.close();
  });

  it("returns 404 from /latest when the child has no pings", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.locationPing.findFirst.mockResolvedValue(null);

    const res = await app.inject({ method: "GET", url: `/v1/location/${CHILD_ID}/latest`, headers: authHeader(app) });
    expect(res.statusCode).toBe(404);
    expect(res.json().error).toBe("no_pings");
    await app.close();
  });

  it("returns 403 from /latest for another family's child", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-2" });

    const res = await app.inject({
      method: "GET",
      url: `/v1/location/${CHILD_ID}/latest`,
      headers: authHeader(app, "fam-1"),
    });
    expect(res.statusCode).toBe(403);
    expect(prismaMock.locationPing.findFirst).not.toHaveBeenCalled();
    await app.close();
  });

  it("filters history by the from/to window and caps at 500 rows", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.locationPing.findMany.mockResolvedValue([{ id: "ping-1" }]);

    const from = "2026-09-01T00:00:00.000Z";
    const to = "2026-09-14T23:59:59.000Z";
    const res = await app.inject({
      method: "GET",
      url: `/v1/location/${CHILD_ID}/history?from=${from}&to=${to}`,
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(res.json().pings).toHaveLength(1);
    expect(prismaMock.locationPing.findMany).toHaveBeenCalledWith({
      where: { childId: CHILD_ID, timestamp: { gte: new Date(from), lte: new Date(to) } },
      orderBy: { timestamp: "desc" },
      take: 500,
    });
    await app.close();
  });

  it("omits the timestamp filter when no window is given", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.locationPing.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "GET",
      url: `/v1/location/${CHILD_ID}/history`,
      headers: authHeader(app),
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.locationPing.findMany).toHaveBeenCalledWith({
      where: { childId: CHILD_ID },
      orderBy: { timestamp: "desc" },
      take: 500,
    });
    await app.close();
  });

  it("rejects malformed from/to datetimes with 400 (not 500)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });

    for (const query of ["from=not-a-date", "to=yesterday", "from=2026-13-01T00:00:00Z"]) {
      const res = await app.inject({
        method: "GET",
        url: `/v1/location/${CHILD_ID}/history?${query}`,
        headers: authHeader(app),
      });
      expect(res.statusCode).toBe(400);
    }
    expect(prismaMock.locationPing.findMany).not.toHaveBeenCalled();
    await app.close();
  });
});

describe("geofence CRUD", () => {
  beforeEach(() => {
    resetPrismaMock();
  });

  it("lists a child's geofences (200)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([HOME_FENCE]);

    const res = await app.inject({ method: "GET", url: `/v1/location/geofences/${CHILD_ID}`, headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json().geofences).toHaveLength(1);
    expect(res.json().geofences[0].label).toBe("Home");
    await app.close();
  });

  it("creates a geofence for a child of the family (201)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.create.mockResolvedValue(HOME_FENCE);

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app),
      payload: {
        childId: CHILD_ID,
        label: "Home",
        lat: 40.7128,
        lng: -74.006,
        radiusM: 150,
        notifyOnEnter: true,
        notifyOnExit: true,
      },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().geofence.id).toBe("fence-1");
    expect(prismaMock.geofence.create).toHaveBeenCalledWith({
      data: {
        childId: CHILD_ID,
        label: "Home",
        lat: 40.7128,
        lng: -74.006,
        radiusM: 150,
        notifyOnEnter: true,
        notifyOnExit: true,
      },
    });
    await app.close();
  });

  it("creates a geofence bound to a routine (201, Feature #23)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    prismaMock.geofence.create.mockResolvedValue({ ...HOME_FENCE, id: "fence-school", label: "School", routineId: "routine-school" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app),
      payload: {
        childId: CHILD_ID,
        label: "School",
        lat: 40.7128,
        lng: -74.006,
        radiusM: 200,
        notifyOnEnter: true,
        notifyOnExit: false,
        routineId: "routine-school",
      },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().geofence.routineId).toBe("routine-school");
    expect(prismaMock.geofence.create).toHaveBeenCalledWith({
      data: expect.objectContaining({ label: "School", routineId: "routine-school" }),
    });
    await app.close();
  });

  it("rejects an invalid geofence body with 400", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-1" });
    const base = { childId: CHILD_ID, label: "Home", lat: 40.7128, lng: -74.006 };

    const tooSmall = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app),
      payload: { ...base, radiusM: 5 }, // below the 10 m minimum
    });
    expect(tooSmall.statusCode).toBe(400);

    const tooBig = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app),
      payload: { ...base, radiusM: 100001 },
    });
    expect(tooBig.statusCode).toBe(400);

    const badLat = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app),
      payload: { ...base, lat: 91, radiusM: 150 },
    });
    expect(badLat.statusCode).toBe(400);
    expect(prismaMock.geofence.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("rejects geofence creation for another family's child (403) and a missing childId (400)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: CHILD_ID, familyId: "fam-2" });
    const foreign = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app, "fam-1"),
      payload: { childId: CHILD_ID, label: "Home", lat: 40.7128, lng: -74.006, radiusM: 150 },
    });
    expect(foreign.statusCode).toBe(403);

    const noChild = await app.inject({
      method: "POST",
      url: "/v1/location/geofences",
      headers: authHeader(app),
      payload: { label: "Home", lat: 40.7128, lng: -74.006, radiusM: 150 },
    });
    expect(noChild.statusCode).toBe(400);
    expect(prismaMock.geofence.create).not.toHaveBeenCalled();
    await app.close();
  });

  it("deletes a geofence (200), 404 for an unknown id, 403 for another family's", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.geofence.findUnique.mockResolvedValue({ id: "fence-1", childId: CHILD_ID, child: { familyId: "fam-1" } });
    prismaMock.geofence.delete.mockResolvedValue({ id: "fence-1" });

    const res = await app.inject({ method: "DELETE", url: "/v1/location/geofences/fence-1", headers: authHeader(app) });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ deleted: true, id: "fence-1" });

    prismaMock.geofence.findUnique.mockResolvedValue(null);
    const missing = await app.inject({ method: "DELETE", url: "/v1/location/geofences/fence-9", headers: authHeader(app) });
    expect(missing.statusCode).toBe(404);

    prismaMock.geofence.findUnique.mockResolvedValue({ id: "fence-1", childId: CHILD_ID, child: { familyId: "fam-2" } });
    const foreign = await app.inject({
      method: "DELETE",
      url: "/v1/location/geofences/fence-1",
      headers: authHeader(app, "fam-1"),
    });
    expect(foreign.statusCode).toBe(403);
    await app.close();
  });

  it("rejects geofence deletion with a device token (403) — parent-only mutation", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    const res = await app.inject({
      method: "DELETE",
      url: "/v1/location/geofences/fence-1",
      headers: deviceHeader(app),
    });
    expect(res.statusCode).toBe(403);
    expect(prismaMock.geofence.findUnique).not.toHaveBeenCalled();
    await app.close();
  });

  it("accepts a batched location ping envelope from a device token deriving identity claims (201) (BUG-001)", async () => {
    const app = await buildApp(locationRoutes, "/v1/location");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
    prismaMock.geofence.findMany.mockResolvedValue([]);

    const res = await app.inject({
      method: "POST",
      url: "/v1/location/ping",
      headers: deviceHeader(app),
      payload: {
        pings: [
          { lat: 40.7128, lng: -74.006, accuracyM: 10, timestamp: "2026-10-11T12:00:00Z" },
          { lat: 40.7138, lng: -74.007, accuracyM: 5, timestamp: "2026-10-11T12:01:00Z" },
        ],
      },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json().count).toBe(2);
    expect(res.json().ping).toBeDefined();
    await app.close();
  });
});

describe("geofence transition gap with a timestamp-less ping (issue #247)", () => {
  // Claude's row D on #246: a ping without a `timestamp` was sorted as "received now" but had no
  // timestamp for the gap, so a real 14-hour silence went unmentioned. The pair now carries the
  // millisecond value it was ordered by, so the note cannot disagree with the comparison.
  const HOME = { lat: 40.7128, lng: -74.006, radiusM: 200 };
  const OUTSIDE = { lat: 40.72, lng: -74.006 }; // ~800 m away
  const INSIDE = { lat: 40.7128, lng: -74.006 };
  const MIN = 60_000;

  it("names a 14-hour gap when the new ping has no timestamp", () => {
    const now = new Date("2026-10-20T14:00:00Z");
    const previous = { ...OUTSIDE, timestamp: new Date(now.getTime() - 840 * MIN) };
    const pair = pickTransitionPair(previous, [{ ...INSIDE }], now.getTime());
    expect(pair).not.toBeNull();
    if (pair === null || "baseline" in pair) throw new Error("expected a pair");
    const transition = geofenceTransition(pair.before, pair.now, HOME);
    expect(transition).toEqual({ kind: "entered", gapMinutes: 840 });
  });

  it("says nothing when a timestamp-less ping follows a 10-minute-old position", () => {
    const now = new Date("2026-10-20T14:00:00Z");
    const previous = { ...OUTSIDE, timestamp: new Date(now.getTime() - 10 * MIN) };
    const pair = pickTransitionPair(previous, [{ ...INSIDE }], now.getTime());
    if (pair === null || "baseline" in pair) throw new Error("expected a pair");
    expect(geofenceTransition(pair.before, pair.now, HOME)).toEqual({ kind: "entered", gapMinutes: null });
  });

  it("claims nothing when neither ping has a usable time", () => {
    // Previous without a timestamp is ordered as -Infinity: its age is unknown, so no note.
    const pair = pickTransitionPair({ ...OUTSIDE }, [{ ...INSIDE }], Date.now());
    if (pair === null || "baseline" in pair) throw new Error("expected a pair");
    expect(geofenceTransition(pair.before, pair.now, HOME)).toEqual({ kind: "entered", gapMinutes: null });
  });

  it("keeps the timestamped behaviour unchanged", () => {
    const now = new Date("2026-10-20T14:00:00Z");
    const previous = { ...OUTSIDE, timestamp: new Date(now.getTime() - 840 * MIN) };
    const upload = [{ ...INSIDE, timestamp: now }];
    const pair = pickTransitionPair(previous, upload, now.getTime());
    if (pair === null || "baseline" in pair) throw new Error("expected a pair");
    expect(geofenceTransition(pair.before, pair.now, HOME)).toEqual({ kind: "entered", gapMinutes: 840 });
  });
});
