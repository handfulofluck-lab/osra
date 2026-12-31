import { beforeEach, describe, expect, it, vi } from "vitest";
import { runDeviceSilenceCheck } from "../src/jobs/deviceSilence.js";
import { protectionRunningSince } from "../src/lib/consent.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});
vi.mock("../src/lib/push/notify.js", () => ({ notifyParentsOfAlert: vi.fn(async () => undefined) }));
vi.mock("../src/realtime/gateway.js", () => ({ publishFamilyEvent: vi.fn(async () => undefined) }));

/**
 * While protection is off the server refuses a phone's reports, so its silence says nothing. After a new start the
 * phone gets the normal time to report.
 *
 * Mutants: leave out the skip while protection is off; count from `lastSeen` alone after a new start; take the newest
 * consent record as the start even when it only renewed a running one.
 */
const MIN = 60_000;
const DAY = 24 * 60 * MIN;
const T0 = new Date("2026-10-17T12:00:00.000Z").getTime();
const at = (ms: number) => new Date(T0 + ms);
const ENV = { DEVICE_SILENT_MINUTES: "30" } as NodeJS.ProcessEnv;

interface Consent { childId: string; grantedAt: Date; expiresAt: Date | null; revokedAt: Date | null }
const consent = (from: number, over: Partial<Consent> = {}): Consent =>
  ({ childId: "child-1", grantedAt: at(from), expiresAt: null, revokedAt: null, ...over });

let phone: { status: string; lastSeen: Date };
let consents: Consent[];
let claims: Set<string>;

/** One run of the five-minute tick, `ms` after protection ended at T0. */
const tick = async (ms: number) => (await runDeviceSilenceCheck(at(ms), ENV)).alerted.length;
/** Every tick from `from` to `to`; returns how many alerts they raised together. */
const ticks = async (from: number, to: number, step = 5 * MIN) => {
  let alerts = 0;
  for (let t = from; t <= to; t += step) alerts += await tick(t);
  return alerts;
};

describe("the silence alert around an end of protection", () => {
  beforeEach(() => {
    resetPrismaMock();
    phone = { status: "online", lastSeen: at(-MIN) };
    consents = [consent(-30 * DAY, { revokedAt: at(0) })];
    claims = new Set();
    prismaMock.device.findMany.mockImplementation(async ({ where }: { where: { status: unknown; lastSeen?: { lt: Date } } }) =>
      where.status === phone.status && where.lastSeen && phone.lastSeen < where.lastSeen.lt
        ? [{ id: "dev-1", childId: "child-1", model: "SM-A546B", platform: "android", ...phone, child: { familyId: "fam-1", displayName: "Alex" } }]
        : []);
    prismaMock.device.updateMany.mockImplementation(async ({ where, data }: { where: typeof phone; data: Partial<typeof phone> }) => {
      if (where.status !== phone.status || where.lastSeen !== phone.lastSeen) return { count: 0 };
      Object.assign(phone, data);
      return { count: 1 };
    });
    prismaMock.consentRecord.findMany.mockImplementation(async ({ where }: { where: { childId: { in: string[] } } }) =>
      consents.filter((c) => where.childId.in.includes(c.childId)).sort((a, b) => b.grantedAt.getTime() - a.grantedAt.getTime()));
    prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", ...data }));
    (getRedis() as unknown as MockRedis).set.mockImplementation(async (key: string) => (claims.has(key) ? null : (claims.add(key), "OK")));
  });

  it("protection off for a day: no alert, and the status stays", async () => {
    expect(await ticks(5 * MIN, DAY, 30 * MIN)).toBe(0);
    expect(phone.status).toBe("online");
    expect(prismaMock.device.updateMany).not.toHaveBeenCalled();
  });

  it("on again and the phone reports: no alert", async () => {
    consents.push(consent(DAY));
    expect(await ticks(DAY + MIN, DAY + 26 * MIN)).toBe(0);
    phone.lastSeen = at(DAY + 27 * MIN);
    expect(await ticks(DAY + 31 * MIN, DAY + 56 * MIN)).toBe(0);
  });

  it("on again and the phone stays silent: exactly one alert, after the normal time", async () => {
    consents.push(consent(DAY));
    expect(await tick(DAY + 30 * MIN)).toBe(0);
    expect(await tick(DAY + 31 * MIN)).toBe(1);
    expect(await ticks(DAY + 36 * MIN, 2 * DAY, 30 * MIN)).toBe(0);
    const { data } = prismaMock.alert.create.mock.calls[0]![0];
    expect(data).toMatchObject({ severity: "critical", metadata: { type: "device_silent" } });
    // It counts from the new start: the server itself refused the reports before that.
    expect(data.body).toContain("has not reported for 31 minutes");
  });

  it("a phone that was already silent before the end keeps its alert and gets no second one", async () => {
    phone.lastSeen = at(-2 * 60 * MIN);
    consents = [consent(-30 * DAY)];
    expect(await tick(-60 * MIN)).toBe(1);
    expect(phone.status).toBe("offline");
    consents = [consent(-30 * DAY, { revokedAt: at(0) }), consent(DAY)];
    expect(await ticks(5 * MIN, 2 * DAY, 30 * MIN)).toBe(0);
    expect(phone.status).toBe("offline");
  });

  it("consent renewed while it still runs is no new start", async () => {
    phone.lastSeen = at(-31 * MIN);
    consents = [consent(-30 * DAY), consent(-5 * MIN)];
    expect(await tick(0)).toBe(1);
  });

  it("consent that has run out counts as off", async () => {
    consents = [consent(-30 * DAY, { expiresAt: at(0) })];
    expect(await tick(60 * MIN)).toBe(0);
  });
});

describe("protectionRunningSince", () => {
  beforeEach(() => resetPrismaMock());
  const since = async (...rows: Consent[]) => {
    prismaMock.consentRecord.findMany.mockResolvedValue([...rows].sort((a, b) => b.grantedAt.getTime() - a.grantedAt.getTime()));
    return (await protectionRunningSince(["child-1", "child-2"], at(0))).get("child-1");
  };

  it("joins records that follow each other without a gap, and starts anew after a gap", async () => {
    expect(await since(consent(-30 * DAY, { expiresAt: at(-5 * DAY) }), consent(-10 * DAY))).toEqual(at(-30 * DAY));
    expect(await since(consent(-30 * DAY, { expiresAt: at(-15 * DAY) }), consent(-10 * DAY))).toEqual(at(-10 * DAY));
    expect(await since(consent(-30 * DAY, { revokedAt: at(-DAY) }))).toBeUndefined();
  });

  it("asks nothing when no phone is quiet", async () => {
    expect((await protectionRunningSince([])).size).toBe(0);
    expect(prismaMock.consentRecord.findMany).not.toHaveBeenCalled();
  });
});
