import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { protectionRunningSince } from "../src/lib/consent.js";
import { awaitingRestart, type RestartDevice } from "../src/lib/deviceRestart.js";
import { familyRoutes } from "../src/routes/family.js";

/**
 * #1372: protection starts again on the server, and a phone that doesn't come back must not look protected.
 * Synthetic rows only.
 */
const HOUR = 3_600_000;
const NOW = new Date("2026-12-24T12:00:00.000Z");
const ago = (hours: number) => new Date(NOW.getTime() - hours * HOUR);
const report = (state: string) => ({
  client: { app: "child-ios", version: "1.0.0", build: 1, flavour: "appstore" }, grants: { family_controls: state }, features: {},
});
const phone = (over: Partial<RestartDevice> = {}): RestartDevice =>
  ({ platform: "android", pairedAt: ago(500), lastSeen: ago(30), capabilities: null, capabilitiesReportedAt: null, ...over });
const iphone = (state: string, reportedAt: Date, over: Partial<RestartDevice> = {}) =>
  phone({ platform: "ios", lastSeen: ago(1), capabilities: report(state), capabilitiesReportedAt: reportedAt, ...over });

describe("a device that has not come back since the new start", () => {
  // Mutants: go by the online status; let a report from before the new start count; treat an iPhone like the others.
  const rows: [string, RestartDevice, Date | null, boolean][] = [
    ["protection never stopped", phone(), null, false],
    ["not seen since the new start", phone(), ago(2), true],
    ["seen since the new start", phone({ lastSeen: ago(1) }), ago(2), false],
    ["paired after the new start", phone({ pairedAt: ago(1), lastSeen: ago(1) }), ago(2), false],
    ["Windows, not seen", phone({ platform: "windows" }), ago(2), true],
    ["iPhone, seen, Screen Time still missing", iphone("missing", ago(1)), ago(2), true],
    ["iPhone, seen, the permission is from before", iphone("granted", ago(30)), ago(2), true],
    ["iPhone, seen, Screen Time allowed again", iphone("granted", ago(1)), ago(2), false],
    ["iPhone, seen, a report that can't be read", iphone("granted", ago(1), { capabilities: { broken: true } }), ago(2), true],
  ];
  it.each(rows)("%s", (_name, device, restartedAt, expected) => {
    expect(awaitingRestart(device, restartedAt)).toBe(expected);
  });
});

describe("the family answer", () => {
  beforeEach(() => { resetPrismaMock(); });
  const consent = (over: object = {}) => ({ childId: "c1", grantedAt: new Date(Date.now() - 2 * HOUR), expiresAt: null, revokedAt: null, ...over });

  async function me(restartedAt: Date | null) {
    const seen = new Date(Date.now() - 30 * HOUR);
    prismaMock.family.findUnique.mockResolvedValue({
      id: "fam-1", name: "F", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "parent",
      parents: [{ id: "parent-1", role: "owner", email: "a@example.test" }],
      children: [{
        id: "c1", displayName: "Layla", birthDate: new Date("2016-06-15"), protectionEndConfirmedAt: null, protectionRestartedAt: restartedAt, ruleSet: null,
        devices: [{ id: "dev-1", childId: "c1", platform: "android", status: "online", pairedAt: seen, lastSeen: seen, capabilities: null, capabilitiesReportedAt: null }],
      }],
    });
    const app = await buildApp(familyRoutes, "/v1/family");
    const res = await app.inject({ method: "GET", url: "/v1/family/me", headers: authHeader(app) });
    await app.close();
    expect(res.statusCode).toBe(200);
    return res;
  }

  it("marks the device, and doesn't answer the time itself", async () => {
    prismaMock.consentRecord.findMany.mockResolvedValue([consent()]);
    const res = await me(new Date(Date.now() - 2 * HOUR));
    expect(res.json().devices[0].awaitingRestart).toBe(true);
    expect(res.body).not.toContain("protectionRestartedAt");
  });

  // Codex, review of #2047. Mutant: answer the stored row as it is, in any of the three.
  it("creating, reading and editing one child never answer the server's own fields", async () => {
    const child = {
      id: "c1", familyId: "fam-1", displayName: "Layla", birthYear: 2016, birthDate: new Date("2016-06-15"),
      protectionEndConfirmedAt: new Date(), protectionEndConfirmedBy: "parent-1", protectionRestartedAt: new Date(),
    };
    const family = { id: "fam-1", region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "parent" };
    const valid = { ...consent(), id: "consent-1", method: "checkbox_attestation", jurisdiction: "OTHER" };
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue(family);
    prismaMock.child.findUnique.mockResolvedValue({ ...child, family });
    prismaMock.child.create.mockResolvedValue(child);
    prismaMock.child.update.mockResolvedValue(child);
    prismaMock.consentRecord.create.mockResolvedValue(valid);
    prismaMock.consentRecord.findFirst.mockResolvedValue(valid);
    prismaMock.device.findMany.mockResolvedValue([]);
    const app = await buildApp(familyRoutes, "/v1/family");
    const headers = authHeader(app);
    const answers = [
      await app.inject({
        method: "POST", url: "/v1/family/children", headers,
        payload: { displayName: "Layla", birthDate: "2016-06-15", consent: { method: "checkbox_attestation", jurisdiction: "OTHER", childAgreed: true } },
      }),
      await app.inject({ method: "GET", url: "/v1/family/children/c1", headers }),
      await app.inject({ method: "PATCH", url: "/v1/family/children/c1", headers, payload: { displayName: "Layla" } }),
    ];
    await app.close();
    expect(answers.map((r) => r.statusCode)).toEqual([201, 200, 200]);
    for (const { body } of answers) {
      expect(body).toContain('"displayName":"Layla"');
      expect(body).not.toMatch(/protectionRestartedAt|protectionEndConfirmed/);
    }
  });

  // Mutants: mark it while protection is off; mark a family where nothing ever stopped.
  it("not while protection is off, and not when it never stopped", async () => {
    prismaMock.consentRecord.findMany.mockResolvedValue([consent({ revokedAt: new Date() })]);
    expect((await me(new Date(Date.now() - 2 * HOUR))).json().devices[0]).not.toHaveProperty("awaitingRestart");
    prismaMock.consentRecord.findMany.mockResolvedValue([consent()]);
    expect((await me(null)).json().devices[0]).not.toHaveProperty("awaitingRestart");
  });

  // Mutants: write nothing, so a removed app looks normal; write it for consent that is only renewed.
  it.each([[null, 1], [{ jurisdiction: "OTHER", expiresAt: null, revokedAt: null }, 0]])(
    "consent given while protection is off stores the new start (active record: %s)", async (active, writes) => {
      prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", region: "OTHER" });
      prismaMock.child.findUnique.mockResolvedValue({ id: "c1", familyId: "fam-1", birthDate: new Date("2016-06-15"), family: { region: "OTHER" } });
      prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner" });
      prismaMock.consentRecord.findFirst.mockResolvedValue(active);
      prismaMock.device.findMany.mockResolvedValue([]);
      const app = await buildApp(familyRoutes, "/v1/family");
      const res = await app.inject({
        method: "POST", url: "/v1/family/children/c1/consent", headers: authHeader(app),
        payload: { method: "sms_plus", jurisdiction: "OTHER", childAgreed: true },
      });
      await app.close();
      expect(res.statusCode).toBe(201);
      const starts = prismaMock.child.update.mock.calls.filter(([c]: [{ data: object }]) => "protectionRestartedAt" in c.data);
      expect(starts).toHaveLength(writes);
    });
});

describe("the silence rule also follows the age rules", () => {
  beforeEach(() => {
    resetPrismaMock();
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
    prismaMock.consentRecord.findMany.mockResolvedValue([{ childId: "c1", grantedAt: ago(1000), expiresAt: null, revokedAt: null }]);
  });
  afterEach(() => vi.unstubAllEnvs());
  const since = async (birthDate: string | null, family: object, protectionRestartedAt: Date | null = null) => {
    prismaMock.child.findMany.mockResolvedValue([{ id: "c1", birthDate: birthDate && new Date(birthDate), protectionRestartedAt, family }]);
    return (await protectionRunningSince(["c1"], NOW)).get("c1");
  };
  const dubai = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "parent" };
  const newYork = { region: "US", timezone: "America/New_York", timezoneSource: "parent" };

  // Mutants: look at consent alone; ignore the new start; ignore the birthday.
  it("a child closed by age or zone counts as off", async () => {
    expect(await since("2000-01-01", dubai)).toBeUndefined();
    expect(await since("2016-06-15", newYork)).toBeUndefined();
    expect(await since(null, dubai)).toBeUndefined();
  });
  it("an open child runs since its consent, or since the new start when that is later", async () => {
    expect(await since("2016-06-15", dubai)).toEqual(ago(1000));
    expect(await since("2016-06-15", dubai, ago(3))).toEqual(ago(3));
    expect(await since("2016-06-15", dubai, ago(2000))).toEqual(ago(1000));
  });
  it("on the 13th birthday in the US the phone gets time to report", async () => {
    expect(await since("2013-12-24", newYork)).toEqual(NOW);
    expect(await since("2013-12-20", newYork)).toEqual(ago(1000));
  });
});
