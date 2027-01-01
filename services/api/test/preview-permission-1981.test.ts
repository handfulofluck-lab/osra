// ADR-0076 and ADR-0090 (#1981): the permission a Play phone must hold before it reads a message preview, the server's check of
// it on every upload, and the rule that a Play preview never becomes training data.
//
// Each case names the mutant that breaks it. All data is made up.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import {
  INCOMING_PREVIEW_APPS, loadPreviewPermission, messagePreviewStatuses, nextPreviewRevisions, previewAppsOn,
  previewDisclosureId, previewToken, readPreviewRevisions,
} from "../src/lib/incomingPreviews.js";
import { defaultRuleSetRow, DEFAULT_RULESET } from "../src/lib/defaultRules.js";
import { issueContextReceipt } from "../src/lib/socialMessageContext.js";
import { encryptSnippet } from "../src/lib/snippetVault.js";
import { evaluateTrainingEligibility } from "../src/lib/trainingFeedback.js";
import { runMonthlyTrainingBatch } from "../src/jobs/trainingFeedbackBatch.js";
import { sanitizeDevice } from "../src/middleware/requireFamily.js";
import { deviceRoutes } from "../src/routes/devices.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { socialRoutes } from "../src/routes/social.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const PLAY = "child-android/1.2.0+2132 (play)";
const FLAGGED_TEXT = "seriously you should kill yourself";
type App = Awaited<ReturnType<typeof buildApp>>;
type Phone = { id: string; previewDisclosureId: string | null; previewAccess: boolean | null; previewRevision: number; previewReportedAt: Date | null };
type World = {
  consent: string | null; rules: Record<string, unknown> | null; family: Record<string, unknown>; phone: Phone;
  flavour: string | null; legacyFullSeenAt: Date | null;
  /** When protection last started again with the consent unchanged. */
  restartedAt: Date | null;
};
let app: App;
let w: World;

const rulesRow = (over: Record<string, unknown> = {}) => {
  const { childId: _c, ...row } = defaultRuleSetRow("child-1");
  return { id: "rules-1", childId: "child-1", ...row, incomingPreviewRevisions: {}, rulesVersion: 7, updatedAt: "2026-12-23T08:00:00Z", ...over };
};

const DUBAI = { timezone: "Asia/Dubai", timezoneSource: "device", region: "OTHER" };
const newPhone = (): Phone => ({ id: "dev-1", previewDisclosureId: null, previewAccess: null, previewRevision: 0, previewReportedAt: null });

beforeEach(async () => {
  resetPrismaMock();
  (getRedis() as unknown as MockRedis).set.mockResolvedValue("OK");
  vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
  vi.stubEnv("INTERNAL_HMAC_SECRET", "test-internal-1981");
  vi.stubEnv("AI_ENGINE_URL", "");
  vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "true");
  w = { consent: "consent-1", rules: rulesRow(), family: DUBAI, phone: newPhone(), flavour: "play", legacyFullSeenAt: null, restartedAt: null };
  prismaMock.child.findUnique.mockImplementation(async () => ({
    id: "child-1", familyId: "fam-1", birthYear: 2012, birthDate: new Date("2012-06-15T00:00:00Z"), displayName: "Omar", protectionRestartedAt: w.restartedAt,
    family: w.family, ruleSet: w.rules, devices: [{ ...w.phone }],
  }));
  prismaMock.consentRecord.findFirst.mockImplementation(async () =>
    w.consent ? { id: w.consent, method: "sms_plus", jurisdiction: w.family.region, grantedAt: new Date(), expiresAt: null } : null);
  prismaMock.ruleSet.findUnique.mockImplementation(async () => w.rules);
  prismaMock.ruleSet.upsert.mockImplementation(async ({ create, update }: Record<string, Record<string, unknown>>) => {
    w.rules = { ...(w.rules ? { ...w.rules, ...update } : { id: "rules-new", ...create }), rulesVersion: Number(w.rules?.rulesVersion ?? 0) + 1, updatedAt: "2026-12-23T08:01:00Z" };
    return w.rules;
  });
  prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1", role: "owner", displayName: "Parent", createdAt: new Date() }]);
  prismaMock.alert.findMany.mockResolvedValue([]);
  prismaMock.device.findMany.mockResolvedValue([]);
  prismaMock.device.findUnique.mockImplementation(async () => ({
    id: "dev-1", childId: "child-1", internalSecret: "device-key-1981", clientFlavour: w.flavour, legacyFullSeenAt: w.legacyFullSeenAt,
  }));
  prismaMock.device.updateMany.mockImplementation(async ({ where, data }: Record<string, Record<string, any>>) => {
    if (!("previewReportedAt" in data)) return { count: 1 };
    if (where.previewRevision !== w.phone.previewRevision) return { count: 0 };
    const { previewRevision, ...rest } = data;
    w.phone = { ...w.phone, ...rest, previewRevision: w.phone.previewRevision + (previewRevision ? 1 : 0) } as Phone;
    return { count: 1 };
  });
  prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-1" });
  prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", createdAt: new Date(), ...data }));
  app = await buildApp(async (instance) => {
    await instance.register(deviceRoutes, { prefix: "/v1/devices" });
    await instance.register(rulesRoutes, { prefix: "/v1/rules" });
    await instance.register(socialRoutes, { prefix: "/v1/social" });
  }, "");
});

afterEach(async () => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  await app.close();
});

const signed = (url: string, body: Record<string, unknown>, client: string | undefined = PLAY, key = "device-key-1981") => {
  const raw = JSON.stringify(body);
  return app.inject({
    method: "POST", url, payload: raw,
    headers: { "content-type": "application/json", "x-familyshield-device-id": "dev-1", ...signV2(key, raw), ...(client ? { "x-osra-client": client } : {}) },
  });
};
type Answer = { tokens: Record<string, string>; disclosureId: string | null };
const ask = async (over: Record<string, unknown> = {}) => (await signed("/v1/social/preview-permission", { deviceId: "dev-1", ...over })).json() as Answer;
/** What the phone does after "Agree and continue": it names the notice that was shown, and the access. */
const agree = async (notificationAccess = true) => ask({ passedDisclosureId: (await ask()).disclosureId, notificationAccess });
/** The answer for a phone that is set up: it tapped "Agree" for the notice in force and has the access. */
const permission = agree;
const loadToken = async (appKey = "whatsapp", deviceId = "dev-1") => previewToken(await loadPreviewPermission("child-1"), deviceId, appKey);
const item = (previewTokenValue: string | undefined, over: Record<string, unknown> = {}) => ({
  childId: "child-1", deviceId: "dev-1", app: "whatsapp", contact: "Test sender", text: FLAGGED_TEXT, source: "notification",
  ...(previewTokenValue === undefined ? {} : { previewToken: previewTokenValue }), ...over,
});
const scan = (body: Record<string, unknown>, client?: string) => signed("/v1/social/scan", body, client ?? PLAY);
const saveApp = (appKey: string, on: boolean) => app.inject({
  method: "PATCH", url: "/v1/rules/child-1", headers: authHeader(app),
  payload: { socialMonitoring: { [appKey]: on } },
});

describe("the permission check", () => {
  it("answers one token per app whose Social monitoring is on, and nothing about the others", async () => {
    await saveApp("telegram", false);
    await agree();
    const res = await signed("/v1/social/preview-permission", { deviceId: "dev-1" });
    expect(res.statusCode).toBe(200);
    expect(res.headers["cache-control"]).toBe("no-store");
    const tokens = Object.keys(res.json().tokens);
    expect(tokens).toHaveLength(13);
    expect(tokens).not.toContain("telegram");
    // An SMS or a search switch is no chat app. Mutant: one token per key of the stored map.
    expect(tokens).not.toContain("sms");
    // Mutant: an unkeyed or readable token tells the phone the versions behind it.
    expect(res.body).not.toMatch(/consent-1|rules-1/);
  });

  it.each([
    ["previews are not released on the server", () => { vi.stubEnv("INCOMING_PREVIEWS_ENABLED", ""); }],
    ["the setting has another value", () => { vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "1"); }],
    ["the family is in the United States", () => { w.family = { timezone: "America/New_York", timezoneSource: "device", region: "US" }; }],
    ["the region and the time zone disagree", () => { w.family = { ...DUBAI, region: "US" }; }],
    ["the country is not known: nobody set the time zone", () => { w.family = { ...DUBAI, timezoneSource: "default" }; }],
    ["the country is not known: the zone says nothing", () => { w.family = { ...DUBAI, timezone: "UTC" }; }],
    ["no consent", () => { w.consent = null; }],
  ])("offers no notice and gives no token: %s", async (_label, arrange) => {
    await agree();
    expect(Object.keys((await ask()).tokens)).toHaveLength(14);
    arrange();
    expect(await ask()).toEqual({ tokens: {}, disclosureId: null, repeatsKnown: true });
  });

  it("says that a message sent a second time raises no second alert, so a phone may send one again after a restart", async () => {
    const res = await signed("/v1/social/preview-permission", { deviceId: "dev-1" });
    expect(res.statusCode).toBe(200);
    expect(res.json().repeatsKnown).toBe(true);
  });

  it("gives a connected phone nothing until the notice was passed on it", async () => {
    // Point 3 of the decision. Mutant: treating "never said" as agreed switches every connected child on.
    const first = await ask();
    expect(first).toEqual({ tokens: {}, disclosureId: expect.any(String), repeatsKnown: true });
    expect((await ask({ passedDisclosureId: null, notificationAccess: true })).tokens).toEqual({});
    expect((await ask({ passedDisclosureId: "from-another-pairing", notificationAccess: true })).tokens).toEqual({});
    expect((await ask({ passedDisclosureId: first.disclosureId, notificationAccess: false })).tokens).toEqual({});
    expect(Object.keys((await ask({ passedDisclosureId: first.disclosureId, notificationAccess: true })).tokens)).toHaveLength(14);
  });

  it("stores nothing for a phone that leaves the notice or the access out", async () => {
    await ask();
    await ask({ notificationAccess: true });
    await ask({ passedDisclosureId: "x" });
    expect(w.phone).toEqual(newPhone());
  });

  it("stops when the access is taken away, and starts with a new token when it comes back", async () => {
    const before = (await agree()).tokens.whatsapp;
    expect((await agree(false)).tokens).toEqual({});
    const after = (await agree()).tokens.whatsapp;
    expect(after).toEqual(expect.any(String));
    // Mutant: leaving the phone's revision out lets previews from before the stop through.
    expect(after).not.toBe(before);
  });

  it("writes an unchanged report again only after ten minutes", async () => {
    const id = (await agree()).disclosureId;
    const writes = () => prismaMock.device.updateMany.mock.calls.filter(([c]) => "previewReportedAt" in c.data).length;
    expect(writes()).toBe(1);
    await ask({ passedDisclosureId: id, notificationAccess: true });
    expect(writes()).toBe(1);
    w.phone.previewReportedAt = new Date(Date.now() - 11 * 60_000);
    const token = await loadToken();
    expect((await ask({ passedDisclosureId: id, notificationAccess: true })).tokens.whatsapp).toBe(token);
    expect(writes()).toBe(2);
    expect(Date.now() - w.phone.previewReportedAt!.getTime()).toBeLessThan(60_000);
  });

  it.each([
    ["not released", () => { vi.stubEnv("INCOMING_PREVIEWS_ENABLED", ""); }],
    ["in the United States", () => { w.family = { timezone: "America/New_York", timezoneSource: "device", region: "US" }; }],
    ["country not known", () => { w.family = { ...DUBAI, timezoneSource: "default" }; }],
    ["no consent", () => { w.consent = null; }],
  ])("stores nothing while previews are not offered: %s", async (_label, arrange) => {
    // Mutant: writing first keeps every Play phone's notification access before anybody may use it.
    arrange();
    await ask({ passedDisclosureId: null, notificationAccess: true });
    await ask({ passedDisclosureId: "x", notificationAccess: false });
    expect(w.phone).toEqual(newPhone());
  });

  it("gives a phone running Full nothing, and stores nothing about it", async () => {
    // Mutant: issuing tokens to Full makes its notification checks look switched.
    w.flavour = "full";
    const res = await signed("/v1/social/preview-permission", { deviceId: "dev-1", passedDisclosureId: null, notificationAccess: true }, "child-android/1.2.0+2132 (full)");
    expect(res.json()).toEqual({ tokens: {}, disclosureId: null });
    expect(w.phone).toEqual(newPhone());
  });

  it("refuses a bad signature, a body about another phone and any extra field", async () => {
    expect((await signed("/v1/social/preview-permission", { deviceId: "dev-1" }, PLAY, "wrong")).statusCode).toBe(401);
    expect((await signed("/v1/social/preview-permission", { deviceId: "dev-2" })).statusCode).toBe(400);
    // Mutant: a non-strict body lets a phone attach the message to the check.
    expect((await signed("/v1/social/preview-permission", { deviceId: "dev-1", text: "hello" })).statusCode).toBe(400);
    const raw = JSON.stringify({ deviceId: "dev-1" });
    const service = await app.inject({
      method: "POST", url: "/v1/social/preview-permission", payload: raw,
      headers: { "content-type": "application/json", ...signV2("test-internal-1981", raw, { caller: "ai-engine" }) },
    });
    expect(service.statusCode).toBe(403);
  });

  it("changes the disclosure id with the pairing and the consent, not with a switch", async () => {
    const first = (await ask()).disclosureId;
    await saveApp("telegram", false);
    expect((await ask()).disclosureId).toBe(first);
    const state = await loadPreviewPermission("child-1");
    const other = { ...state, phones: new Map([["dev-2", { ...newPhone(), id: "dev-2" }]]) };
    expect(previewDisclosureId(other, "dev-2")).not.toBe(first);
    expect(previewDisclosureId(other, "dev-1")).toBeNull();
    w.consent = "consent-2";
    expect((await ask()).disclosureId).not.toBe(first);
  });
});

describe("which apps are on", () => {
  it.each([
    ["no rules row: the defaults", null, 14],
    ["a stored false", { whatsapp: false }, 13],
    ["the old name of X", { x: false }, 13],
    ["a damaged value under the old name of X", { x: "no" }, 13],
    // The Parent app shows a missing app as on, and the phone reads it as on.
    ["an empty map", {}, 14],
    ["a value that is not a yes", { whatsapp: "true", telegram: 1 }, 12],
    ["a damaged map", ["whatsapp"], 0],
    ["no map", null, 0],
  ])("%s", (label, socialMonitoring, expected) => {
    expect(previewAppsOn(label.startsWith("no rules") ? null : { socialMonitoring }).size).toBe(expected);
  });
});

describe("the token changes with every accepted change", () => {
  // Each step is one accepted change, made the way the product makes it.
  const steps: Record<string, () => Promise<void>> = {
    app: async () => { await saveApp("whatsapp", (w.rules?.socialMonitoring as Record<string, boolean>).whatsapp === false); },
    consent: async () => { w.consent = w.consent ? null : `consent-${Math.random()}`; },
    access: async () => { await agree(w.phone.previewAccess !== true); },
    agree: async () => { await agree(); },
    restart: async () => { w.restartedAt = new Date((w.restartedAt?.getTime() ?? Date.parse("2026-12-01T00:00:00Z")) + 1); },
  };
  const names = Object.keys(steps);
  const histories = (length: number): string[][] => length === 0 ? [[]] : histories(length - 1).flatMap((h) => names.map((n) => [...h, n]));

  it("never returns to an earlier value in any history of up to four changes", async () => {
    // Mutants: leaving any of the consent id, the app's revision, the phone's revision or the period out of the token.
    let endedOn = 0;
    for (const history of [1, 2, 3, 4].flatMap(histories)) {
      w = { ...w, consent: "consent-1", rules: rulesRow(), phone: newPhone(), restartedAt: null };
      await agree();
      let last = await loadToken();
      const seen = new Set([last]);
      expect(last).not.toBeNull();
      for (const step of history) {
        await steps[step]!();
        const now = await loadToken();
        if (now !== null && now !== last) {
          expect(seen.has(now), history.join(",")).toBe(false);
          seen.add(now);
        }
        last = now;
      }
      if (seen.size > 1) endedOn += 1;
    }
    expect(endedOn).toBeGreaterThan(20);
  });

  it("stays the same when nothing changed, and differs per phone, child and app", async () => {
    await agree();
    const base = await loadToken();
    expect(await loadToken("WhatsApp")).toBe(base);
    const state = await loadPreviewPermission("child-1");
    const twin = { ...state, childId: "child-2" };
    twin.phones = new Map([["dev-1", { ...w.phone, previewDisclosureId: previewDisclosureId(twin, "dev-1") }]]);
    expect(new Set([base, previewToken(twin, "dev-1", "whatsapp"), await loadToken("telegram")]).size).toBe(3);
    // Another phone of the same child needs its own tap.
    expect(await loadToken("whatsapp", "dev-2")).toBeNull();
  });

  it.each(["PUT", "PATCH"] as const)("moves through a real %s: off and on again is a new token, the other app keeps its own", async (method) => {
    const save = async (on: boolean) => {
      const { bonusMinutesToday: _b, ...full } = DEFAULT_RULESET;
      const res = await app.inject({
        method, url: "/v1/rules/child-1", headers: authHeader(app),
        payload: { ...(method === "PUT" ? full : {}), socialMonitoring: { ...DEFAULT_RULESET.socialMonitoring, whatsapp: on } },
      });
      expect(res.statusCode).toBe(200);
    };
    const before = (await agree()).tokens;
    await save(false);
    const { whatsapp: _w, ...others } = before;
    // Mutant: one number for the whole child would drop the other apps' waiting previews.
    expect((await ask()).tokens).toEqual(others);
    await save(true);
    const after = (await ask()).tokens;
    expect(after.whatsapp).toEqual(expect.any(String));
    expect(after.whatsapp).not.toBe(before.whatsapp);
    expect(after.telegram).toBe(before.telegram);
  });

  it("is a new token when protection started again, with the consent, the switch and the notice unchanged", async () => {
    const { tokens: before, disclosureId } = await agree();
    w.restartedAt = new Date("2026-12-20T08:00:00Z");
    const old = await scan(item(before.whatsapp));
    // Mutant: the period is left out of the token.
    expect(old.json()).toEqual({ error: "preview_not_current" });
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    const after = await ask();
    // The notice was passed for this consent and stays passed.
    expect(after.disclosureId).toBe(disclosureId);
    expect(Object.keys(after.tokens)).toHaveLength(14);
    for (const key of INCOMING_PREVIEW_APPS) expect(after.tokens[key], key).not.toBe(before[key]);
    expect((await scan(item(after.tokens.whatsapp))).json()).toMatchObject({ flagged: true });
  });

  it("stays the same for as long as protection never stopped", async () => {
    // Mutant: a period made from the present time gives every question its own token, and no preview is ever read.
    const before = (await agree()).tokens;
    vi.useFakeTimers({ now: Date.now() + 40 * 24 * 60 * 60_000, toFake: ["Date"] });
    try {
      const state = await loadPreviewPermission("child-1");
      for (const key of INCOMING_PREVIEW_APPS) expect(previewToken(state, "dev-1", key), key).toBe(before[key]);
    } finally {
      vi.useRealTimers();
    }
  });

  it("gives no token while no settings period runs", async () => {
    await agree();
    const state = await loadPreviewPermission("child-1");
    expect(previewToken(state, "dev-1", "whatsapp")).toEqual(expect.any(String));
    expect(previewToken({ ...state, period: null }, "dev-1", "whatsapp")).toBeNull();
  });

  it("is a new token when the rules row was deleted and made again", async () => {
    const before = (await agree()).tokens.whatsapp;
    w.rules = rulesRow({ id: "rules-2" });
    expect((await ask()).tokens.whatsapp).not.toBe(before);
  });
});

describe("the revision belongs to the server", () => {
  it.each(["PUT", "PATCH"] as const)("%s cannot write it, and no answer shows it", async (method) => {
    w.rules = rulesRow({ incomingPreviewRevisions: { whatsapp: 4 } });
    const { bonusMinutesToday: _b, ...full } = DEFAULT_RULESET;
    const res = await app.inject({
      method, url: "/v1/rules/child-1", headers: authHeader(app),
      // The two old switches are ignored: a client that still sends them changes nothing.
      payload: { ...(method === "PUT" ? full : {}), incomingPreviewRevisions: { whatsapp: 0 }, incomingPreviews: { whatsapp: true }, alwaysAllowedApps: ["com.example"] },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert.mock.calls[0][0].update.incomingPreviewRevisions).toEqual({ whatsapp: 4 });
    expect(prismaMock.ruleSet.upsert.mock.calls[0][0].update).not.toHaveProperty("incomingPreviews");
    const read = await app.inject({ method: "GET", url: "/v1/rules/child-1", headers: authHeader(app) });
    const published = JSON.stringify(MockRedis.instances.flatMap((r) => r.publish.mock.calls));
    // Mutant: spreading the row into the answer gives the Parent app a number it must not see.
    for (const text of [res.body, read.body, published]) expect(text).not.toContain("incomingPreview");
  });

  it("counts a change in either direction, and only for the app that changed", () => {
    const stored = (socialMonitoring: Record<string, boolean>, whatsapp: number) => ({ socialMonitoring, incomingPreviewRevisions: { whatsapp } });
    expect(nextPreviewRevisions(stored({ whatsapp: true }, 2), { whatsapp: false, telegram: true })).toEqual({ whatsapp: 3 });
    expect(nextPreviewRevisions(stored({ whatsapp: false }, 3), {})).toEqual({ whatsapp: 4 });
    expect(nextPreviewRevisions(stored({}, 4), { whatsapp: true })).toEqual({ whatsapp: 4 });
    expect(nextPreviewRevisions(null, { whatsapp: false })).toEqual({ whatsapp: 1 });
  });

  it("reads damaged values as zero", () => {
    expect(readPreviewRevisions({ whatsapp: "4", telegram: -1, sms: 3, instagram: 2 })).toEqual({ instagram: 2 });
    expect(readPreviewRevisions(null)).toEqual({});
  });
});

describe("what the parent is told", () => {
  const NOW = new Date("2026-12-26T08:00:00Z");
  const play = { id: "dev-1", childId: "child-1", platform: "android", clientFlavour: "play" };
  const status = async (device: Record<string, unknown> = {}) => (await messagePreviewStatuses([{ ...play, ...device }], NOW)).get("dev-1") ?? null;
  const setUp = async () => { await agree(); w.phone.previewReportedAt = new Date(NOW.getTime() - 60_000); };

  it("says running only for a phone that is set up", async () => {
    await setUp();
    expect(await status()).toBe("running");
  });

  it.each([
    ["the phone never said anything", async () => { w.phone = newPhone(); }, "not_confirmed"],
    ["the phone has been silent for more than a day", async () => { w.phone.previewReportedAt = new Date(NOW.getTime() - 24 * 3_600_000 - 1); }, "not_confirmed"],
    ["a new pairing asked, and nobody tapped Agree", async () => { w.phone = { ...newPhone(), previewAccess: true, previewReportedAt: NOW }; }, "needs_notice"],
    ["consent was withdrawn and given again", async () => { w.consent = "consent-2"; }, "needs_notice"],
    ["notification access was taken away", async () => { w.phone.previewAccess = false; }, "needs_access"],
    ["the family is in the United States", async () => { w.family = { timezone: "America/New_York", timezoneSource: "device", region: "US" }; }, "not_available"],
    ["the country is not known", async () => { w.family = { ...DUBAI, timezoneSource: "default" }; }, "not_available"],
  ])("never says running when %s", async (_label, arrange, expected) => {
    await setUp();
    await arrange();
    expect(await status()).toBe(expected);
  });

  it.each([
    ["previews are not released", {}, () => { vi.stubEnv("INCOMING_PREVIEWS_ENABLED", ""); }],
    ["protection is off", {}, () => { w.consent = null; }],
    ["every chat app is off", {}, () => { w.rules = rulesRow({ socialMonitoring: Object.fromEntries(INCOMING_PREVIEW_APPS.map((a) => [a, false])) }); }],
    ["the phone runs Full", { clientFlavour: "full" }, () => {}],
    ["it is an iPhone", { platform: "ios" }, () => {}],
  ])("says nothing when %s", async (_label, device, arrange) => {
    await setUp();
    arrange();
    expect(await status(device)).toBeNull();
  });

  it("reads nothing more from the database while previews are not released", async () => {
    vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "");
    prismaMock.child.findUnique.mockClear();
    await status();
    expect(prismaMock.child.findUnique).not.toHaveBeenCalled();
  });

  it("reaches the parent as one word, without the stored values behind it", async () => {
    await agree();
    prismaMock.device.findMany.mockResolvedValue([{ ...play, ...w.phone, status: "online", lastSeen: new Date(), capabilities: null, capabilitiesReportedAt: null }]);
    const res = await app.inject({ method: "GET", url: "/v1/devices", headers: authHeader(app) });
    expect(res.json().devices[0]).toMatchObject({ id: "dev-1", messagePreviews: "running" });
    // Mutant: passing the row through shows the notice id and the revision.
    expect(res.body).not.toMatch(/previewDisclosureId|previewAccess|previewRevision|previewReportedAt/);
  });
});

describe("a preview upload", () => {
  const nothingKept = () => {
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.alert.create).not.toHaveBeenCalled();
  };

  it("is assessed under the current token and marked as a Play preview", async () => {
    const res = await scan(item((await permission()).tokens.whatsapp));
    expect(res.json()).toMatchObject({ flagged: true });
    expect(prismaMock.socialEvent.create.mock.calls[0][0].data.origin).toBe("play_preview");
  });

  it.each([
    ["no token", async () => { await agree(); return undefined; }],
    ["another app's token", async () => (await permission()).tokens.telegram],
    ["a made-up token", async () => { await agree(); return "x".repeat(43); }],
    ["the notice of another consent", async () => { await agree(); const old = await loadToken(); w.phone.previewDisclosureId = "older"; return old; }],
    ["access that was taken away", async () => { const old = (await agree()).tokens.whatsapp; await agree(false); return old; }],
    ["a token from before an off and on", async () => {
      const old = (await permission()).tokens.whatsapp;
      await saveApp("whatsapp", false);
      await saveApp("whatsapp", true);
      return old;
    }],
    ["a token from before consent was given again", async () => {
      const old = (await permission()).tokens.whatsapp;
      w.consent = "consent-2";
      return old;
    }],
  ])("is refused before the model with a lasting reason: %s", async (_label, make) => {
    const value = await make();
    const analyzer = vi.fn();
    vi.stubGlobal("fetch", analyzer);
    vi.stubEnv("AI_ENGINE_URL", "http://ai-engine:8000");
    const res = await scan(item(value));
    expect(res.statusCode).toBe(403);
    expect(res.json()).toEqual({ error: "preview_not_current" });
    const batch = await scan({ deviceId: "dev-1", items: [item(value)] });
    expect(batch.json().results).toEqual([{ ok: false, reason: "preview_not_current" }]);
    expect(analyzer).not.toHaveBeenCalled();
    expect(prismaMock.aiScanUsage.upsert).not.toHaveBeenCalled();
    nothingKept();
  });

  it("keeps nothing when the app goes off and on while the model is answering", async () => {
    // Mutant: checking only that the switches are on the second time stores a preview from before the stop.
    const value = (await permission()).tokens.whatsapp;
    vi.stubEnv("AI_ENGINE_URL", "http://ai-engine:8000");
    vi.stubGlobal("fetch", vi.fn(async () => {
      await saveApp("whatsapp", false);
      await saveApp("whatsapp", true);
      return { ok: true, json: async () => ({ flagged: true, severity: "critical", categories: { self_harm: 0.9 } }) };
    }));
    const res = await scan(item(value));
    expect(res.json()).toEqual({ error: "preview_not_current" });
    nothingKept();
  });

  it("leaves screen items and Full alone, without a token or a mark on the event", async () => {
    expect((await scan(item(undefined, { source: "screen" }))).statusCode).toBe(200);
    w.flavour = "full";
    vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "");
    expect((await scan(item(undefined), "child-android/1.2.0+2132 (full)")).statusCode).toBe(200);
    for (const [call] of prismaMock.socialEvent.create.mock.calls) expect(call.data).not.toHaveProperty("origin");
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(2);
  });
});

describe("a preview upload that is off", () => {
  const off = async (body: Record<string, unknown>, status: number) => {
    const analyzer = vi.fn();
    vi.stubGlobal("fetch", analyzer);
    vi.stubEnv("AI_ENGINE_URL", "http://ai-engine:8000");
    const res = await scan(body);
    expect(res.statusCode).toBe(status);
    expect(analyzer).not.toHaveBeenCalled();
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    return res.json();
  };

  it.each([
    ["not released", async () => { vi.stubEnv("INCOMING_PREVIEWS_ENABLED", ""); }],
    ["in the United States", async () => { w.family = { timezone: "America/New_York", timezoneSource: "device", region: "US" }; }],
    ["country not known", async () => { w.family = { ...DUBAI, timezoneSource: "default" }; }],
    ["app switched off", async () => { await saveApp("whatsapp", false); }],
  ])("is refused before the model with a lasting reason: %s", async (_label, arrange) => {
    const token = (await agree()).tokens.whatsapp;
    await arrange();
    expect(await off(item(token), 403)).toEqual({ error: "incoming_previews_off" });
  });

  it("answers 428 without consent", async () => {
    const token = (await agree()).tokens.whatsapp;
    w.consent = null;
    await off(item(token), 428);
  });

  it.each([
    // stored edition, client line, held to the preview rules
    ["play", PLAY, true],
    ["play", "child-android/1.2.0+2132 (full)", true], // Mutant: trusting the client line lets a Play phone call itself Full.
    ["full", PLAY, true],
    [null, PLAY, true],
    ["full", "child-android/1.2.0+2132 (full)", false], // Mutant: applying the rules to Full silences its notification checks.
  ])("stored edition %s with client line %s: refused = %s", async (stored, client, refused) => {
    vi.stubEnv("INCOMING_PREVIEWS_ENABLED", "");
    w.flavour = stored;
    expect((await scan(item(undefined), client)).statusCode).toBe(refused ? 403 : 200);
  });
});

describe("a phone with no stored edition", () => {
  const bare = (over: Record<string, unknown> = {}) => {
    const raw = JSON.stringify(item(undefined, over));
    return app.inject({ method: "POST", url: "/v1/social/scan", payload: raw, headers: { "content-type": "application/json", "x-familyshield-device-id": "dev-1", ...signV2("device-key-1981", raw) } });
  };

  it("is marked as Full by its first notification item, once, and stays checked as today", async () => {
    w.flavour = null;
    expect((await bare()).statusCode).toBe(200);
    expect(prismaMock.device.updateMany).toHaveBeenCalledWith({ where: { id: "dev-1", legacyFullSeenAt: null }, data: { legacyFullSeenAt: expect.any(Date) } });
    prismaMock.device.updateMany.mockClear();
    w.legacyFullSeenAt = new Date();
    expect((await bare()).statusCode).toBe(200);
    expect(prismaMock.device.updateMany.mock.calls.filter(([c]) => "legacyFullSeenAt" in c.data)).toEqual([]);
  });

  it.each([
    ["a screen item", null, { source: "screen" }, ""],
    ["a phone stored as Play", "play", { source: "sms", app: "sms" }, ""],
    ["a phone that calls itself Play", null, {}, PLAY],
  ])("is not marked by %s", async (_label, flavour, over, client) => {
    // Mutant: marking on any source lets a Play phone earn Full's rules.
    w.flavour = flavour;
    await (client ? scan(item(undefined, over), client) : bare(over));
    expect(prismaMock.device.updateMany.mock.calls.filter(([c]) => "legacyFullSeenAt" in c.data)).toEqual([]);
  });

  it("is marked by an SMS item, but not if the request calls itself Play or the Store listener has shipped", async () => {
    // Mutants: ignoring the client line, or still marking after the release, lets a Play phone earn Full's rules.
    const marks = () => prismaMock.device.updateMany.mock.calls.filter(([c]) => "legacyFullSeenAt" in c.data);
    const sms = { source: "sms", app: "sms", text: "see you at lunch" };
    w.flavour = null;
    w.rules = rulesRow({ socialMonitoring: { sms: true } });
    expect((await scan(item(undefined, sms), PLAY)).statusCode).toBe(200);
    expect(marks()).toEqual([]);
    vi.stubEnv("OSRA_STORE_LISTENER_RELEASED", "1");
    expect((await bare(sms)).statusCode).toBe(200);
    expect(marks()).toEqual([]);
    vi.stubEnv("OSRA_STORE_LISTENER_RELEASED", "");
    expect((await bare(sms)).statusCode).toBe(200);
    expect(marks()).toHaveLength(1);
  });

  it("still gets its message checked when the mark cannot be written", async () => {
    w.flavour = null;
    prismaMock.device.updateMany.mockRejectedValue(new Error("synthetic"));
    expect((await bare()).json()).toMatchObject({ flagged: true });
  });

  it("is refused after the Store listener ships unless it was marked before", async () => {
    vi.stubEnv("OSRA_STORE_LISTENER_RELEASED", "1");
    w.flavour = null;
    const refused = await bare();
    expect(refused.statusCode).toBe(403);
    expect(refused.json()).toEqual({ error: "edition_unconfirmed" });
    // Mutant: still marking after the release lets the refused phone in on its second try.
    expect(prismaMock.device.updateMany.mock.calls.filter(([c]) => "legacyFullSeenAt" in c.data)).toEqual([]);
    expect(prismaMock.socialEvent.create).not.toHaveBeenCalled();
    w.legacyFullSeenAt = new Date();
    expect((await bare()).statusCode).toBe(200);
    w.legacyFullSeenAt = null;
    w.flavour = "full";
    expect((await bare()).statusCode).toBe(200);
  });

  it("never shows the mark to a parent", () => {
    expect(sanitizeDevice({ id: "dev-1", legacyFullSeenAt: new Date() })).toEqual({ id: "dev-1" });
  });
});

describe("the messages around a flagged Play preview", () => {
  beforeEach(() => {
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "staging");
    vi.stubEnv("SOCIAL_MESSAGE_CONTEXT_ENABLED", "true");
  });
  const upload = async (origin: string | null, over: Record<string, unknown> = {}) => {
    prismaMock.$queryRaw.mockImplementation(async (strings: TemplateStringsArray) =>
      strings.join("").includes('"SocialEvent"')
        ? [{ id: "ev-1", childId: "child-1", app: "whatsapp", origin, contextCipher: null, createdAt: new Date() }]
        : [{ id: "child-1", familyId: "fam-1", region: w.family.region }]);
    prismaMock.socialEvent.update.mockResolvedValue({});
    return signed("/v1/social/context", {
      deviceId: "dev-1", receipt: issueContextReceipt({ eventId: "ev-1", childId: "child-1", deviceId: "dev-1" }),
      before: [{ text: "made-up line", direction: "inbound" }], ...over,
    });
  };

  it("are never stored, whatever the phone sends along; those of any other event are", async () => {
    // Mutant: accepting them with a current token keeps previews the family was told are not kept.
    for (const over of [{}, { previewToken: (await permission()).tokens.whatsapp }]) {
      const refused = await upload("play_preview", over);
      expect(refused.statusCode).toBe(403);
      expect(refused.json()).toEqual({ error: "preview_context_not_kept" });
    }
    expect(prismaMock.socialEvent.update).not.toHaveBeenCalled();
    expect((await upload(null)).statusCode).toBe(200);
    expect(prismaMock.socialEvent.update).toHaveBeenCalledTimes(1);
  });

  it("are not asked for: a flagged preview gets no receipt, the same message from Full does", async () => {
    // Mutant: a receipt for a preview invites the phone to send its neighbours.
    const preview = await scan(item((await permission()).tokens.whatsapp));
    expect(preview.json()).toMatchObject({ flagged: true });
    expect(preview.json()).not.toHaveProperty("contextReceipt");
    w.flavour = "full";
    const full = await scan(item(undefined), "child-android/1.2.0+2132 (full)");
    expect(full.json()).toMatchObject({ flagged: true, contextReceipt: expect.any(String) });
  });
});

describe("training data (TF1)", () => {
  // An adult's sample in a released region, so only the origin can keep it out.
  beforeEach(() => {
    w.family = { timezone: "America/New_York", timezoneSource: "device", region: "US" };
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", region: "US" });
  });

  const eligible = { aiConsentGranted: true, aiConsentTextVersion: "v1", childConsentActive: true, childJurisdiction: "AE", familyRegion: "AE", childBirthYear: 2012, messageText: "made up" };

  it("refuses a Play preview whatever the consents say, and nothing else", () => {
    expect(evaluateTrainingEligibility({ ...eligible, origin: "play_preview" })).toEqual({ eligible: false, reason: "play_preview_excluded" });
    expect(evaluateTrainingEligibility({ ...eligible, origin: null }).eligible).toBe(true);
  });

  it.each([["play_preview", false], [null, true]])("a vote on an event with origin %s: vote kept, sample written = %s", async (origin, written) => {
    // Mutant: dropping the origin on the way from the vote to the gate stores the message for training.
    const vote = { id: "fb-1", socialEventId: "ev-1", parentId: "parent-1", verdict: "concerning", parent: { displayName: "Parent" }, firstVotedAt: new Date(), lastChangedAt: new Date(), changeCount: 0 };
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: ["social"] });
    prismaMock.socialEvent.findUnique.mockResolvedValue({
      id: "ev-1", childId: "child-1", app: "whatsapp", previewCipher: encryptSnippet("made up"), concernTypes: ["grooming"], severity: "critical",
      modelVersion: null, lang: null, topCategory: null, topScore: null, cutoff: null, path: null, origin,
      child: { id: "child-1", familyId: "fam-1", birthDate: new Date("2005-06-15T00:00:00Z") },
    });
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
    prismaMock.socialEventFeedback.findUniqueOrThrow.mockResolvedValue(vote);
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(vote);
    prismaMock.$queryRaw.mockResolvedValue([vote]);
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([{ purpose: "ai_improvement", action: "granted", textVersion: "v1", createdAt: new Date() }]);
    prismaMock.trainingFeedbackSample.upsert.mockResolvedValue({ id: "tfs-1" });
    const res = await app.inject({ method: "POST", url: "/v1/social/events/ev-1/feedback", headers: authHeader(app), payload: { verdict: "concerning" } });
    expect(res.statusCode).toBe(200);
    expect(res.json().feedback).toMatchObject({ verdict: "concerning" });
    expect(prismaMock.trainingFeedbackSample.upsert).toHaveBeenCalledTimes(written ? 1 : 0);
  });

  it("leaves a sample out of the export when its event came from a Play preview", async () => {
    // Mutant: checking only at the vote exports a row written before the check existed.
    const sample = (id: string, origin: string | null) => ({
      id, socialEventId: `ev-${id}`, parentId: "parent-1", childId: "child-1", familyId: "fam-1", verdict: "concerning",
      app: "whatsapp", concernTypes: [], modelVersion: null, lang: null, topCategory: null,
      topScore: null, cutoff: null, path: null, severity: "warning", consentTextVersion: "v1",
      child: { birthDate: new Date("2005-06-15T00:00:00Z"), family: { region: "US" } }, socialEvent: { origin, previewCipher: encryptSnippet(`made up ${id}`) },
    });
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([sample("a", null), sample("b", "play_preview")]);
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([{ purpose: "ai_improvement", action: "granted", textVersion: "v1", createdAt: new Date() }]);
    const result = await runMonthlyTrainingBatch({ monthKey: "2026-11", now: new Date("2026-12-01T03:00:00Z"), dryRun: true });
    expect(prismaMock.trainingFeedbackSample.findMany.mock.calls[0][0].include.socialEvent).toEqual({ select: { origin: true, previewCipher: true } });
    expect(result).toMatchObject({ eligibleCount: 1, excludedCount: 1 });
  });
});
