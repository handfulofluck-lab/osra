import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { isCallOrTextContactAlert } from "../src/lib/callTextList.js";
import { DEFAULT_RULESET, newChildRuleSetRow } from "../src/lib/defaultRules.js";
import { signV2 } from "../src/lib/internalAuth.js";
import { filterAgentRules } from "../src/lib/ruleSync.js";
import { getRedis } from "../src/redis.js";
import { alertsRoutes } from "../src/routes/alerts.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

const DUBAI = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" };
const US = { region: "US", timezone: "UTC", timezoneSource: "default" };
const CALL = { type: "call", payload: { number: "+10000000250", durationSec: 9, direction: "incoming" } };
const SMS = { type: "sms", payload: { number: "+10000000252", bodyPreview: "synthetic words" } };
const LOCK = { type: "lock_period", payload: { attempts: 1 } };
const rules = (socialMonitoring: unknown) => ({ socialMonitoring });

/**
 * OSRA Kids Full: the list of calls and texts exists only after a parent's yes.
 *
 * Mutants:
 * - Leave the switch out of the upload route -> the rows without a yes are stored.
 * - Read a missing answer as on -> "not answered yet", "no rules" and the new child fail.
 * - Take the switch of the safety check (`sms`) for it -> "only the safety check is on" fails.
 * - Leave the switch out of the alert route -> the alert about a call is stored.
 * - End the alerts of chat apps too -> the "via whatsapp" alert is lost.
 * - Leave the key out of `withStoredInAppSearch` -> an older Parent app changes the answer.
 * - Keep the key in `sameSocialMonitoring` -> answering changes the origin of the app choice.
 * - Leave the country or the released markets out of `textFeaturesFor` -> the Parent app is told something else.
 * - Leave the country out of `filterAgentRules` -> a phone in the US is told to read calls and texts.
 */
describe("the parent's switch for the list of calls and texts", () => {
  beforeEach(() => {
    resetPrismaMock();
    const redis = getRedis() as unknown as MockRedis;
    redis.get.mockResolvedValue(null);
    redis.set.mockResolvedValue("OK");
  });
  afterEach(() => vi.unstubAllEnvs());

  async function upload(family: object, ruleSet: unknown) {
    const app = await buildApp(deviceRoutes, "/v1/devices");
    prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", family, ruleSet });
    const res = await app.inject({
      method: "POST", url: "/v1/devices/dev-1/activity", headers: deviceHeader(app), payload: { events: [CALL, SMS, LOCK] },
    });
    await app.close();
    const stored = prismaMock.activityEvent.createMany.mock.calls
      .flatMap(([arg]) => (arg as { data: Array<{ type: string }> }).data.map((row) => row.type));
    return { res, stored };
  }

  it.each([
    ["not answered yet", rules({ whatsapp: true })],
    ["the parent said no", rules({ call_text_list: false })],
    ["only the safety check is on", rules({ sms: true })],
    ["a value that is not a yes", rules({ call_text_list: "true" })],
    ["no rules", null],
    ["rules that cannot be read", rules(null)],
  ])("stores no call and no text: %s", async (_name, ruleSet) => {
    const { res, stored } = await upload(DUBAI, ruleSet);
    expect(res.statusCode).toBe(202);
    expect(res.json()).toEqual({ accepted: 1, refused: 2, refusedReasons: { calls_and_texts_off: 2 } });
    expect(res.body).not.toContain("synthetic words");
    expect(stored).toEqual(["lock_period"]);
  });

  it("stores them after a yes, and never in the United States", async () => {
    expect((await upload(DUBAI, rules({ call_text_list: true, sms: false }))).stored).toEqual(["call", "sms", "lock_period"]);
    prismaMock.activityEvent.createMany.mockClear();
    const { res, stored } = await upload(US, rules({ call_text_list: true }));
    expect(res.json().refusedReasons).toEqual({ calls_and_texts_not_available: 2 });
    expect(stored).toEqual(["lock_period"]);
  });

  async function contactAlert(ruleSet: unknown, body: string, category = "unknown_contact") {
    vi.stubEnv("INTERNAL_HMAC_SECRET", "test-internal-secret");
    const app = await buildApp(alertsRoutes, "/v1/alerts");
    prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", family: DUBAI, ruleSet });
    prismaMock.alert.create.mockResolvedValue({ id: "a-new", category });
    const raw = JSON.stringify({ childId: "child-1", severity: "info", category, title: "Unknown contact", body, metadata: { contact: "10000000250" } });
    const res = await app.inject({
      method: "POST", url: "/v1/alerts/internal", payload: raw,
      headers: { "content-type": "application/json", ...signV2("test-internal-secret", raw, { caller: "ai-engine" }) },
    });
    await app.close();
    return res;
  }
  const FROM_CALL = "Child contacted/received from 10000000250";

  it("ends the unknown contact alert of calls and texts without a yes", async () => {
    for (const ruleSet of [rules({ call_text_list: false }), rules({}), null]) {
      const res = await contactAlert(ruleSet, FROM_CALL);
      expect([res.statusCode, res.json()]).toEqual([403, { error: "calls_and_texts_off" }]);
    }
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
    expect((await contactAlert(rules({ call_text_list: true }), FROM_CALL)).statusCode).toBe(201);
  });

  it("keeps the same alert from a chat app, and every other alert", async () => {
    expect((await contactAlert(rules({}), `${FROM_CALL} via whatsapp`)).statusCode).toBe(201);
    expect((await contactAlert(rules({}), FROM_CALL, "tamper")).statusCode).toBe(201);
  });

  it("knows the alert of a chat app by the phone's own words only", () => {
    expect(isCallOrTextContactAlert("unknown_contact", FROM_CALL)).toBe(true);
    expect(isCallOrTextContactAlert("unknown_contact", "Test")).toBe(true);
    expect(isCallOrTextContactAlert("unknown_contact", `${FROM_CALL} via telegram`)).toBe(false);
    expect(isCallOrTextContactAlert("tamper", FROM_CALL)).toBe(false);
  });

  it("starts without an answer for a new child", () => {
    expect(newChildRuleSetRow("child-1").socialMonitoring).not.toHaveProperty("call_text_list");
    expect(DEFAULT_RULESET.socialMonitoring).not.toHaveProperty("call_text_list");
  });

  it("tells the Parent app what this family can have, and never the phone", async () => {
    const read = async (family: object | null, header: (app: Awaited<ReturnType<typeof buildApp>>) => Record<string, string>) => {
      const app = await buildApp(rulesRoutes, "/v1/rules");
      prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", consentStatus: "granted", family });
      prismaMock.device.findUnique.mockResolvedValue({ id: "dev-1", childId: "child-1", child: { familyId: "fam-1" } });
      prismaMock.ruleSet.findUnique.mockResolvedValue(null);
      const res = await app.inject({ method: "GET", url: "/v1/rules/child-1", headers: header(app) });
      await app.close();
      expect(res.statusCode).toBe(200);
      return res.json().textFeatures;
    };
    expect(await read(DUBAI, authHeader)).toEqual({ callTextList: true, textCheck: true });
    expect((await read(US, authHeader)).callTextList).toBe(false);
    expect(await read(null, authHeader)).toEqual({ callTextList: false, textCheck: false });
    expect(await read(DUBAI, deviceHeader)).toBeUndefined();
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "production");
    expect(await read(DUBAI, authHeader)).toEqual({ callTextList: true, textCheck: true });
    const paris = { region: "EU", timezone: "Europe/Paris", timezoneSource: "device" };
    expect((await read(paris, authHeader)).textCheck).toBe(false);
  });

  it("tells the phone the answer, and no in the United States", async () => {
    const seen = async (family: object, map: Record<string, boolean>) => {
      prismaMock.child.findUnique.mockResolvedValue({ familyId: "fam-1", family });
      prismaMock.parent.findMany.mockResolvedValue([]);
      return (await filterAgentRules("child-1", { socialMonitoring: map })).socialMonitoring;
    };
    expect(await seen(DUBAI, { call_text_list: true })).toMatchObject({ call_text_list: true });
    expect(await seen(DUBAI, { call_text_list: false })).toMatchObject({ call_text_list: false });
    expect(await seen(DUBAI, { sms: true })).not.toHaveProperty("call_text_list");
    expect(await seen(US, { call_text_list: true })).toMatchObject({ call_text_list: false });
  });

  describe("who can change it", () => {
    async function save(method: "PUT" | "PATCH", sent: Record<string, boolean>, stored: Record<string, boolean>, extra: object = {}, permissions = ["rules"]) {
      const app = await buildApp(rulesRoutes, "/v1/rules");
      prismaMock.child.findUnique.mockResolvedValue({ id: "child-1", familyId: "fam-1", birthYear: 2012, consentRecord: { id: "c-1", withdrawnAt: null } });
      prismaMock.device.findMany.mockResolvedValue([]);
      prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
      prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "co-parent", permissions });
      const row = {
        ...newChildRuleSetRow("child-1"), id: "rs-1", socialMonitoring: stored, socialMonitoringOrigin: "seeded", rulesVersion: 2,
        updatedAt: new Date("2026-12-28T00:00:00Z"),
      };
      prismaMock.ruleSet.findUnique.mockResolvedValue(row);
      prismaMock.ruleSet.upsert.mockResolvedValue({ ...row, rulesVersion: 3 });
      const res = await app.inject({
        method, url: "/v1/rules/child-1", headers: authHeader(app),
        payload: method === "PUT" ? { ...DEFAULT_RULESET, socialMonitoring: sent, ...extra } : { socialMonitoring: sent, ...extra },
      });
      await app.close();
      const update = prismaMock.ruleSet.upsert.mock.calls.at(-1)?.[0].update as Record<string, unknown> | undefined;
      return { status: res.statusCode, map: update?.socialMonitoring, origin: update?.socialMonitoringOrigin };
    }

    it("a save that knows the current rules turns it on and off", async () => {
      expect(await save("PUT", { whatsapp: true, call_text_list: true }, { whatsapp: true }, { expectedRulesVersion: 2 }))
        .toEqual({ status: 200, map: { whatsapp: true, call_text_list: true }, origin: "seeded" });
      expect(await save("PUT", { whatsapp: true, call_text_list: false }, { whatsapp: true, call_text_list: true }, { expectedRulesVersion: 2 }))
        .toEqual({ status: 200, map: { whatsapp: true, call_text_list: false }, origin: "seeded" });
    });

    it("a parent who may not change the rules cannot", async () => {
      expect(await save("PUT", { call_text_list: true }, {}, { expectedRulesVersion: 2 }, ["alerts"])).toMatchObject({ status: 403, map: undefined });
    });

    it("a save with an old version changes nothing", async () => {
      expect(await save("PUT", { call_text_list: true }, {}, { expectedRulesVersion: 1 })).toMatchObject({ status: 409, map: undefined });
    });

    it.each(["PUT", "PATCH"] as const)("an older Parent app cannot change it (%s)", async (method) => {
      expect((await save(method, { whatsapp: false }, { whatsapp: true, call_text_list: true })).map).toEqual({ whatsapp: false, call_text_list: true });
      expect((await save(method, { call_text_list: true }, { call_text_list: false })).map).toEqual({ call_text_list: false });
      expect((await save(method, { whatsapp: true, call_text_list: true }, { whatsapp: true })).map).toEqual({ whatsapp: true });
    });
  });
});
