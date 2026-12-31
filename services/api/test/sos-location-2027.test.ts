// #2027: the fresh position a phone sends after an SOS reaches the alert, and so the later emails and texts.
import { beforeEach, describe, expect, it, vi } from "vitest";
import { locationRoutes } from "../src/routes/location.js";
import { publishFamilyEvent } from "../src/realtime/gateway.js";
import { refreshOpenSosLocation, withFresherLocation } from "../src/lib/sosLocation.js";
import { runSosReminderSweep } from "../src/jobs/sosReminder.js";
import { buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

const SOS_AT = new Date("2026-12-23T10:00:00.000Z");
const at = (seconds: number) => new Date(SOS_AT.getTime() + seconds * 1000);
const OLD_PLACE = { lat: 25.1, lng: 55.1, accuracyM: 900, takenAt: at(-3600).toISOString(), ageSeconds: 3600 };
const alertRow = (metadata: Record<string, unknown> = OLD_PLACE) => ({
  id: "sos-1",
  childId: "child-1",
  deviceId: "device-1",
  category: "sos",
  acknowledged: false,
  createdAt: SOS_AT,
  metadata: { deviceId: "device-1", sosDeliverySeq: 1, ...metadata },
});
const ping = (seconds: number) => ({ lat: 25.2, lng: 55.3, accuracyM: 12, timestamp: at(seconds) });
const who = { familyId: "fam-1", childId: "child-1", deviceId: "device-1" };

describe("fresh location on an open SOS (#2027)", () => {
  beforeEach(() => {
    resetPrismaMock();
    vi.mocked(publishFamilyEvent).mockClear();
  });

  it("replaces an older place and keeps every other field", () => {
    expect(withFresherLocation(alertRow(), ping(8), at(10))).toEqual({
      deviceId: "device-1",
      sosDeliverySeq: 1,
      lat: 25.2,
      lng: 55.3,
      accuracyM: 12,
      takenAt: at(8).toISOString(),
      ageSeconds: 0,
    });
  });

  it("gives a place to an SOS that had none", () => {
    expect(withFresherLocation(alertRow({}), ping(8), at(10))).toMatchObject({ lat: 25.2, lng: 55.3 });
  });

  // Mutant: take an unknown time for the moment of the SOS. The place nobody can date would stay.
  it("replaces a place whose time is not known, also with a position from just before the SOS", () => {
    const undated = { lat: 25.1, lng: 55.1, ageSeconds: 10_000_000_000_000 };
    expect(withFresherLocation(alertRow(undated), ping(-60), at(10))).toMatchObject({
      lat: 25.2,
      takenAt: at(-60).toISOString(),
      ageSeconds: 60,
    });
  });

  // The phone measured the age at the press, and this SOS waited an hour. Mutant: count it from the arrival.
  it("counts the age of a stored place from the press, and has no time for it when the press is not known", () => {
    const place = (age: number, press?: number) =>
      alertRow({ lat: 25.1, lng: 55.1, ageSeconds: age, ...(press === undefined ? {} : { sosPressedAt: at(press).toISOString() }) });
    expect(withFresherLocation(place(60, -3600), ping(-200), at(10))).toMatchObject({ lat: 25.2, takenAt: at(-200).toISOString() });
    expect(withFresherLocation(place(60, -10), ping(-100), at(10))).toBeNull();
    expect(withFresherLocation(place(60, -10), ping(-50), at(10))).toMatchObject({ lat: 25.2 });
    expect(withFresherLocation(place(60), ping(-200), at(10))).toMatchObject({ lat: 25.2 });
  });

  // Mutant: take whatever ping came last. The phone uploads buffered, older pings too.
  it("ignores a ping that is older than the stored place, long before the SOS, or from the future", () => {
    const fresh = alertRow({ ...OLD_PLACE, takenAt: at(20).toISOString() });
    expect(withFresherLocation(fresh, ping(8), at(30))).toBeNull();
    expect(withFresherLocation(alertRow({}), ping(-600), at(10))).toBeNull();
    expect(withFresherLocation(alertRow(), ping(600), at(10))).toBeNull();
  });

  // The phone corrected its clock between two fixes: the one from before is two minutes ahead.
  it.each([["first", [120, 8]], ["last", [8, 120]]])("takes the newest usable fix of an upload when one from a wrong clock comes %s", async (_place, times) => {
    prismaMock.alert.findMany.mockResolvedValue([alertRow()]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    await refreshOpenSosLocation(who, times.map(ping), at(10));
    expect(prismaMock.alert.updateMany.mock.calls[0][0].data.metadata).toMatchObject({ takenAt: at(8).toISOString() });
  });

  it("changes nothing when every fix of an upload is ahead of the clock, or there is none", async () => {
    prismaMock.alert.findMany.mockResolvedValue([alertRow()]);
    await refreshOpenSosLocation(who, [ping(71), ping(600)], at(10));
    await refreshOpenSosLocation(who, [], at(10));
    expect(prismaMock.alert.updateMany).not.toHaveBeenCalled();
  });

  it("looks only at open SOS alerts from the same phone in the last 30 minutes, and tells the Parent app", async () => {
    prismaMock.alert.findMany.mockResolvedValue([alertRow()]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    await refreshOpenSosLocation(who, [ping(8)], at(10));
    expect(prismaMock.alert.findMany.mock.calls[0][0].where).toEqual({
      childId: "child-1",
      deviceId: "device-1",
      category: "sos",
      acknowledged: false,
      heldDuringSetup: false,
      createdAt: { gte: at(10 - 1800) },
    });
    expect(publishFamilyEvent).toHaveBeenCalledTimes(1);
    expect(publishFamilyEvent).toHaveBeenCalledWith(
      "fam-1",
      expect.objectContaining({ type: "alert", payload: expect.objectContaining({ id: "sos-1" }) }),
    );
  });

  // Mutant: write without comparing. A reminder that ran in between would lose its sequence number.
  it("keeps a reminder's sequence number when both write at once", async () => {
    prismaMock.alert.findMany.mockResolvedValue([alertRow()]);
    prismaMock.alert.updateMany.mockResolvedValueOnce({ count: 0 }).mockResolvedValueOnce({ count: 1 });
    prismaMock.alert.findFirst.mockResolvedValue(alertRow({ ...OLD_PLACE, sosDeliverySeq: 2 }));
    await refreshOpenSosLocation(who, [ping(8)], at(10));
    const [first, second] = prismaMock.alert.updateMany.mock.calls.map((c: unknown[]) => c[0] as any);
    expect(first.where.metadata.equals.sosDeliverySeq).toBe(1);
    expect(second.where.metadata.equals.sosDeliverySeq).toBe(2);
    expect(second.data.metadata).toMatchObject({ sosDeliverySeq: 2, lat: 25.2 });
  });

  it("stops when a parent dismisses the SOS in between", async () => {
    prismaMock.alert.findMany.mockResolvedValue([alertRow()]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 0 });
    prismaMock.alert.findFirst.mockResolvedValue(null);
    await refreshOpenSosLocation(who, [ping(8)], at(10));
    expect(prismaMock.alert.updateMany).toHaveBeenCalledTimes(1);
    expect(publishFamilyEvent).not.toHaveBeenCalled();
  });

  it("takes the newest ping of an upload, and a failure never fails the upload", async () => {
    const now = Date.now();
    const sosAt = new Date(now - 60_000);
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1" });
    prismaMock.device.findUnique.mockResolvedValue({ id: "device-1", childId: "child-1" });
    prismaMock.geofence.findMany.mockResolvedValue([]);
    prismaMock.locationPing.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "p", ...data }));
    prismaMock.alert.findMany.mockResolvedValue([{ ...alertRow({}), createdAt: sosAt }]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    const app = await buildApp(locationRoutes, "/v1/location");
    const send = () =>
      app.inject({
        method: "POST",
        url: "/v1/location/ping",
        headers: deviceHeader(app, { deviceId: "device-1", childId: "child-1", familyId: "fam-1" }),
        payload: {
          pings: [
            { lat: 25.2, lng: 55.3, accuracyM: 12, timestamp: new Date(now - 5_000).toISOString() },
            { lat: 24.0, lng: 54.0, accuracyM: 50, timestamp: new Date(now - 50_000).toISOString() },
          ],
        },
      });
    expect((await send()).statusCode).toBe(201);
    expect(prismaMock.alert.updateMany.mock.calls[0][0].data.metadata).toMatchObject({ lat: 25.2, lng: 55.3 });

    prismaMock.alert.findMany.mockRejectedValue(new Error("db down"));
    expect((await send()).statusCode).toBe(201);
    await app.close();
  });

  // Mutant: write the repeat onto the metadata the sweep began with. The fresh place would be lost.
  it("a repeat keeps a place that arrived while it was being written", async () => {
    const row = { ...alertRow({ ...OLD_PLACE, sosDeliveryId: "11111111-1111-4111-8111-111111111111", sosPlan: 2 }), child: { familyId: "fam-1" } };
    const moved = { ...row, metadata: { ...row.metadata, lat: 25.2, lng: 55.3 } };
    prismaMock.alert.findMany.mockResolvedValue([row]);
    prismaMock.alert.findUnique.mockResolvedValueOnce(row).mockResolvedValue(moved);
    prismaMock.alert.updateMany.mockResolvedValueOnce({ count: 0 }).mockResolvedValueOnce({ count: 1 });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const run = await runSosReminderSweep(at(130));
    expect(run.pushed).toEqual([{ alertId: "sos-1", childId: "child-1", seq: 2 }]);
    const second = prismaMock.alert.updateMany.mock.calls[1][0] as any;
    expect(second.where.metadata.equals).toMatchObject({ lat: 25.2 });
    expect(second.data.metadata).toMatchObject({ lat: 25.2, lng: 55.3, sosDeliverySeq: 2 });
  });

  // Mutant: keep the claim after a write that never landed. The SOS would then stay silent for good.
  it("tries the same repeat again when it could not be written", async () => {
    const row = { ...alertRow({ sosDeliveryId: "11111111-1111-4111-8111-111111111112", sosPlan: 2 }), id: "sos-2", child: { familyId: "fam-1" } };
    prismaMock.alert.findMany.mockResolvedValue([row]);
    prismaMock.alert.findUnique.mockResolvedValue(row);
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 0 });
    expect((await runSosReminderSweep(at(130))).pushed).toHaveLength(0);
    prismaMock.alert.updateMany.mockResolvedValue({ count: 1 });
    expect((await runSosReminderSweep(at(160))).pushed).toHaveLength(1);
  });
});
