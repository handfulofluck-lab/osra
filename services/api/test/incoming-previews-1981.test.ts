// ADR-0076 (#1981): the family switch and the per-app switches for incoming message previews, and the server's
// refusal of a Play-edition preview while either is off.
//
// Each case names the mutant that breaks it.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { INCOMING_PREVIEW_APPS, familyPreviewState, incomingPreviewAllowed, previewToken, readPreviewMap, readPreviewRevisions } from "../src/lib/incomingPreviews.js";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { familyRoutes } from "../src/routes/family.js";
import { rulesRoutes } from "../src/routes/rules.js";
import { socialRoutes } from "../src/routes/social.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, authHeader, buildApp, deviceHeader, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

type App = Awaited<ReturnType<typeof buildApp>>;
const FLAGGED_TEXT = "seriously you should kill yourself";
const PLAY = "child-android/1.2.0+2132 (play)";
const FULL = "child-android/1.2.0+2132 (full)";

let app: App;
/** The token the server would give now, or undefined when previews are off. */
const token = (appKey = "whatsapp") =>
  state.consent
    ? previewToken({
        family: familyPreviewState(state.family), map: readPreviewMap(state.rules?.incomingPreviews),
        revisions: readPreviewRevisions(state.rules?.incomingPreviewRevisions), ruleSetId: String(state.rules?.id ?? ""),
        consentId: state.consentId, consentReason: null,
      }, "dev-1", "child-1", appKey) ?? undefined
    : undefined;
/** What the fake database holds; each case edits it before the request. */
let state: {
  family: { incomingPreviewsEnabled?: unknown; incomingPreviewsVersion?: unknown };
  rules: Record<string, unknown> | null;
  flavour: string | null;
  consent: boolean;
  consentId: string;
  legacyFullSeenAt: Date | null;
};

function storedRules(incomingPreviews: unknown, rulesVersion = 7) {
  const { childId: _c, ...row } = defaultRuleSetRow("child-1");
  return { id: "rules-1", childId: "child-1", ...row, incomingPreviews, rulesVersion, updatedAt: "2026-12-23T08:00:00Z" };
}

beforeEach(async () => {
  resetPrismaMock();
  for (const r of MockRedis.instances) r.publish.mockClear();
  (getRedis() as unknown as MockRedis).set.mockResolvedValue("OK");
  vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
  vi.stubEnv("INTERNAL_HMAC_SECRET", "test-internal-1981");
  vi.stubEnv("AI_ENGINE_URL", "");
  state = {
    family: { incomingPreviewsEnabled: true, incomingPreviewsVersion: 3 },
    rules: storedRules({ whatsapp: true }),
    flavour: "play",
    consent: true,
    consentId: "consent-1",
    legacyFullSeenAt: null,
  };
  prismaMock.child.findUnique.mockImplementation(async () => ({
    id: "child-1", familyId: "fam-1", birthYear: 2012, displayName: "Omar",
    family: { timezone: "Asia/Dubai", region: "US", ...state.family },
    ruleSet: state.rules,
  }));
  prismaMock.consentRecord.findFirst.mockImplementation(async () =>
    state.consent ? { id: state.consentId, method: "sms_plus", jurisdiction: "US", grantedAt: new Date(), expiresAt: null } : null);
  prismaMock.ruleSet.findUnique.mockImplementation(async () => state.rules);
  prismaMock.ruleSet.upsert.mockImplementation(async ({ create, update }: Record<string, Record<string, unknown>>) => ({
    id: "rules-1", updatedAt: "2026-12-23T08:01:00Z",
    ...(state.rules ? { ...state.rules, ...update } : create),
    rulesVersion: 8,
  }));
  prismaMock.family.findUnique.mockImplementation(async () => ({ id: "fam-1", ...state.family }));
  prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1", role: "owner", displayName: "Parent", createdAt: new Date() }]);
  prismaMock.alert.findMany.mockResolvedValue([]);
  prismaMock.device.findMany.mockResolvedValue([]);
  prismaMock.device.findUnique.mockImplementation(async () => ({
    id: "dev-1", childId: "child-1", internalSecret: "device-key-1981", clientFlavour: state.flavour, legacyFullSeenAt: state.legacyFullSeenAt,
  }));
  prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-1" });
  prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", createdAt: new Date(), ...data }));
  app = await buildApp(async (instance) => {
    await instance.register(familyRoutes, { prefix: "/v1/family" });
    await instance.register(rulesRoutes, { prefix: "/v1/rules" });
    await instance.register(socialRoutes, { prefix: "/v1/social" });
  }, "");
});

afterEach(async () => {
  vi.unstubAllEnvs();
  vi.unstubAllGlobals();
  await app.close();
});

describe("what counts as on", () => {
  it("starts off: a new child has no preview switch", () => {
    // Mutant: seeding the map like socialMonitoring turns previews on for every child.
    expect(DEFAULT_RULESET.incomingPreviews).toEqual({});
    expect(defaultRuleSetRow("c")).not.toHaveProperty("incomingPreviews");
  });

  it.each([
    ["both on", true, { whatsapp: true }, true],
    ["family off", false, { whatsapp: true }, false],
    ["app off", true, { whatsapp: false }, false],
    ["app missing", true, {}, false],
    ["another app on", true, { telegram: true }, false],
    ["map missing", true, null, false],
    ["map is a list", true, ["whatsapp"], false],
    ["app value is a word", true, { whatsapp: "true" }, false],
    ["app value is 1", true, { whatsapp: 1 }, false],
    ["family missing", undefined, { whatsapp: true }, false],
    ["family value is a word", "true", { whatsapp: true }, false],
  ])("%s", (_label, enabled, map, expected) => {
    // Mutant: a truthiness test instead of `=== true` admits "true" and 1.
    expect(incomingPreviewAllowed({ incomingPreviewsEnabled: enabled }, map, "whatsapp")).toBe(expected);
  });

  it("has no switch for SMS, calls or searches", () => {
    // Mutant: copying the socialMonitoring keys brings sms and in_app_search in.
    expect(INCOMING_PREVIEW_APPS).toHaveLength(14);
    for (const key of ["sms", "calls", "in_app_search", "web_search", "constructor"]) {
      expect(incomingPreviewAllowed({ incomingPreviewsEnabled: true }, { [key]: true }, key)).toBe(false);
    }
    expect(readPreviewMap({ sms: true, whatsapp: true })).toEqual({ whatsapp: true });
  });
});

describe("family switch", () => {
  const patch = (body: unknown) =>
    app.inject({ method: "PATCH", url: "/v1/family/incoming-previews", headers: authHeader(app), payload: body as object });

  it("changes the value and raises the version in one conditional write, touching no child's rules", async () => {
    // Mutant: dropping the version from the where clause lets a stale screen win.
    state.family = { incomingPreviewsEnabled: false, incomingPreviewsVersion: 0 };
    prismaMock.family.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.child.findMany.mockResolvedValue([
      { id: "child-1", ruleSet: state.rules, devices: [{ id: "dev-1" }, { id: "dev-2" }] },
      { id: "child-2", ruleSet: null, devices: [{ id: "dev-3" }] },
    ]);
    const res = await patch({ incomingPreviewsEnabled: true, incomingPreviewsVersion: 0 });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ incomingPreviewsEnabled: true, incomingPreviewsVersion: 1 });
    const write = prismaMock.family.updateMany.mock.calls[0][0];
    expect(write.where).toEqual({ id: "fam-1", incomingPreviewsVersion: 0, incomingPreviewsEnabled: false });
    expect(write.data).toMatchObject({ incomingPreviewsEnabled: true, incomingPreviewsVersion: { increment: 1 }, incomingPreviewsChangedBy: "parent-1" });
    for (const op of ["create", "update", "updateMany", "upsert"]) expect(prismaMock.ruleSet[op]).not.toHaveBeenCalled();
    // Mutant: skipping a child on default rules leaves its phone unaware of the change.
    const published = MockRedis.instances.flatMap((r) => r.publish.mock.calls.map(([channel]) => channel));
    expect(published).toEqual(expect.arrayContaining(["child:child-1:rules", "child:child-2:rules"]));
  });

  it("answers 409 with the current state for a stale version", async () => {
    // Mutant: answering 200 on a zero count tells the owner a change happened that did not.
    prismaMock.family.updateMany.mockResolvedValue({ count: 0 });
    const res = await patch({ incomingPreviewsEnabled: false, incomingPreviewsVersion: 2 });
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "incoming_previews_version_conflict", incomingPreviewsEnabled: true, incomingPreviewsVersion: 3 });
    expect(prismaMock.child.findMany).not.toHaveBeenCalled();
  });

  it("does nothing when the value is already the one asked for", async () => {
    prismaMock.family.updateMany.mockResolvedValue({ count: 0 });
    const res = await patch({ incomingPreviewsEnabled: true, incomingPreviewsVersion: 3 });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ incomingPreviewsEnabled: true, incomingPreviewsVersion: 3 });
    expect(prismaMock.child.findMany).not.toHaveBeenCalled();
  });

  it("is the owner's: another adult with every permission is refused, and can still read it", async () => {
    // Mutant: requirePermission("rules") instead of requireOwner lets a guardian turn it on.
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "co-parent", permissions: ["rules", "social"] });
    const res = await patch({ incomingPreviewsEnabled: false, incomingPreviewsVersion: 3 });
    expect(res.statusCode).toBe(403);
    expect(prismaMock.family.updateMany).not.toHaveBeenCalled();
    const read = await app.inject({ method: "GET", url: "/v1/family/incoming-previews", headers: authHeader(app) });
    expect(read.json()).toEqual({ incomingPreviewsEnabled: true, incomingPreviewsVersion: 3 });
  });

  it.each([
    {}, { incomingPreviewsEnabled: true }, { incomingPreviewsVersion: 3 },
    { incomingPreviewsEnabled: "true", incomingPreviewsVersion: 3 },
    { incomingPreviewsEnabled: true, incomingPreviewsVersion: "3" },
    { incomingPreviewsEnabled: true, incomingPreviewsVersion: 3, childId: "child-1" },
  ])("refuses the body %j", async (body) => {
    const res = await patch(body);
    expect(res.statusCode).toBe(400);
    expect(prismaMock.family.updateMany).not.toHaveBeenCalled();
  });

  it("keeps the stored change when the notice to the phones fails", async () => {
    // Mutant: awaiting the notice without a catch turns a stored change into a 500.
    prismaMock.family.updateMany.mockResolvedValue({ count: 1 });
    prismaMock.child.findMany.mockRejectedValue(new Error("synthetic"));
    expect((await patch({ incomingPreviewsEnabled: false, incomingPreviewsVersion: 3 })).statusCode).toBe(200);
  });
});

describe("per-app switches in a rules save", () => {
  const full = () => {
    const { incomingPreviews: _i, bonusMinutesToday: _b, ...rest } = DEFAULT_RULESET;
    return rest;
  };
  const save = (method: "PUT" | "PATCH", extra: Record<string, unknown>) =>
    app.inject({ method, url: "/v1/rules/child-1", headers: authHeader(app), payload: method === "PUT" ? { ...full(), ...extra } : extra });
  const written = () => prismaMock.ruleSet.upsert.mock.calls[0]?.[0];

  describe.each(["PUT", "PATCH"] as const)("%s", (method) => {
    it("keeps the stored map when the save does not carry one", async () => {
      // Mutant: `data.incomingPreviews ?? {}` lets an older Parent build wipe the choices.
      const res = await save(method, { alwaysAllowedApps: ["com.example"] });
      expect(res.statusCode).toBe(200);
      expect(written().update.incomingPreviews).toEqual({ whatsapp: true });
    });

    it.each([
      ["the stored map", { whatsapp: true }],
      ["an empty map", {}],
      ["an explicit off for an app that is already off", { telegram: false }],
    ])("accepts %s with no version, as a client that sends the whole object back does", async (_label, incomingPreviews) => {
      // Mutant: asking for a rules version whenever the map is present breaks every such save.
      const res = await save(method, { incomingPreviews });
      expect(res.statusCode).toBe(200);
      expect(written().update.incomingPreviews).toEqual({ whatsapp: true, ...incomingPreviews });
    });

    it("refuses an unversioned save that would turn an app off", async () => {
      const res = await save(method, { incomingPreviews: { whatsapp: false } });
      expect(res.statusCode).toBe(400);
      expect(res.json().error).toBe("rules_version_required");
      expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    });

    it("turns one app on and keeps the others", async () => {
      const res = await save(method, { incomingPreviews: { telegram: true }, expectedRulesVersion: 7, expectedIncomingPreviewsVersion: 3 });
      expect(res.statusCode).toBe(200);
      expect(res.json().incomingPreviews).toEqual({ whatsapp: true, telegram: true });
    });

    it.each([
      ["no rules version", { expectedIncomingPreviewsVersion: 3 }, 400, "rules_version_required"],
      ["no family version", { expectedRulesVersion: 7 }, 400, "incoming_previews_version_required"],
      ["stale family version", { expectedRulesVersion: 7, expectedIncomingPreviewsVersion: 1 }, 409, "incoming_previews_version_conflict"],
      ["both stale, child first", { expectedRulesVersion: 6, expectedIncomingPreviewsVersion: 1 }, 409, "rules_version_conflict"],
    ])("refuses to turn an app on with %s", async (_label, versions, status, error) => {
      // Mutant: comparing only the current switch lets a screen from before an off-and-on switch an app on.
      const res = await save(method, { incomingPreviews: { telegram: true }, ...versions });
      expect(res.statusCode).toBe(status);
      expect(res.json().error).toBe(error);
      expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    });

    it("refuses to turn an app on while the family switch is off, even at the right versions", async () => {
      state.family = { incomingPreviewsEnabled: false, incomingPreviewsVersion: 4 };
      const res = await save(method, { incomingPreviews: { telegram: true }, expectedRulesVersion: 7, expectedIncomingPreviewsVersion: 4 });
      expect(res.statusCode).toBe(409);
      expect(res.json()).toMatchObject({ error: "incoming_previews_family_off", incomingPreviewsEnabled: false, incomingPreviewsVersion: 4 });
      expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    });

    it("turns an app off, or repeats a stored choice, without the family version", async () => {
      // Mutant: asking for the family version on every save makes switching off fail on a stale screen.
      state.family = { incomingPreviewsEnabled: false, incomingPreviewsVersion: 9 };
      expect((await save(method, { incomingPreviews: { whatsapp: true }, expectedRulesVersion: 7 })).statusCode).toBe(200);
      const res = await save(method, { incomingPreviews: { whatsapp: false }, expectedRulesVersion: 7 });
      expect(res.statusCode).toBe(200);
      expect(res.json().incomingPreviews).toEqual({ whatsapp: false });
    });

    it.each([{ sms: true }, { unknown_app: true }, { whatsapp: "true" }, ["whatsapp"]])("refuses the map %j", async (map) => {
      const res = await save(method, { incomingPreviews: map, expectedRulesVersion: 7, expectedIncomingPreviewsVersion: 3 });
      expect(res.statusCode).toBe(400);
      expect(prismaMock.ruleSet.upsert).not.toHaveBeenCalled();
    });

    it("ignores a family value sent inside a rules save", async () => {
      expect((await save(method, { incomingPreviewsEnabled: true, incomingPreviewsVersion: 9 })).statusCode).toBe(200);
      expect(prismaMock.family.updateMany).not.toHaveBeenCalled();
      expect(prismaMock.family.update).not.toHaveBeenCalled();
      expect(written().update).not.toHaveProperty("incomingPreviewsEnabled");
    });
  });

  it("stores the choice of a child that has no rules row yet", async () => {
    // Mutant: writing the map only in the update branch loses the first save.
    state.rules = null;
    const res = await save("PUT", { incomingPreviews: { whatsapp: true }, expectedRulesVersion: 0, expectedIncomingPreviewsVersion: 3 });
    expect(res.statusCode).toBe(200);
    expect(written().create.incomingPreviews).toEqual({ whatsapp: true });
  });
});

describe("what the phone receives", () => {
  const read = async () => (await app.inject({ method: "GET", url: "/v1/rules/child-1", headers: deviceHeader(app) })).json();

  it("carries the child's map, the family value and the family version", async () => {
    expect(await read()).toMatchObject({ incomingPreviews: { whatsapp: true }, incomingPreviewsEnabled: true, incomingPreviewsVersion: 3 });
  });

  it("reads off for a child with no rules row and a family with no value", async () => {
    state.rules = null;
    state.family = {};
    expect(await read()).toMatchObject({ incomingPreviews: {}, incomingPreviewsEnabled: false, incomingPreviewsVersion: 0 });
  });
});

describe("preview upload from the Play edition", () => {
  const item = (over: Record<string, unknown> = {}) => ({
    previewToken: token(),
    childId: "child-1", deviceId: "dev-1", app: "whatsapp", contact: "Test sender", text: FLAGGED_TEXT, source: "notification", ...over,
  });
  const post = (body: Record<string, unknown>, client?: string) => {
    const raw = JSON.stringify(body);
    return app.inject({
      method: "POST", url: "/v1/social/scan", payload: raw,
      headers: { "content-type": "application/json", "x-familyshield-device-id": "dev-1", ...signV2("device-key-1981", raw), ...(client ? { "x-osra-client": client } : {}) },
    });
  };
  const expectNothingKept = () => {
    for (const [model, op] of [["socialEvent", "create"], ["alert", "create"], ["stagingScanOutcome", "create"]] as const) {
      expect(prismaMock[model][op]).not.toHaveBeenCalled();
    }
  };

  it("is assessed when consent and both switches are on", async () => {
    const res = await post(item(), PLAY);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toMatchObject({ flagged: true, severity: "critical" });
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(1);
  });

  it.each([
    ["family switch off", () => { state.family.incomingPreviewsEnabled = false; }],
    ["app switch off", () => { state.rules = storedRules({ whatsapp: false }); }],
    ["only another app on", () => { state.rules = storedRules({ telegram: true }); }],
    ["no rules row", () => { state.rules = null; }],
    ["no family value", () => { state.family = {}; }],
  ])("is refused with a lasting reason: %s", async (_label, arrange) => {
    // Mutant: checking after the analyzer sends the text to the model and counts it.
    arrange();
    const analyzer = vi.fn();
    vi.stubGlobal("fetch", analyzer);
    vi.stubEnv("AI_ENGINE_URL", "http://ai-engine:8000");
    const single = await post(item(), PLAY);
    expect(single.statusCode).toBe(403);
    expect(single.json()).toEqual({ error: "incoming_previews_off" });
    const batch = await post({ deviceId: "dev-1", items: [item(), item({ source: "screen", text: "see you at lunch" })] }, PLAY);
    expect(batch.json().results[0]).toEqual({ ok: false, reason: "incoming_previews_off" });
    // The screen item of the same batch keeps its own rules.
    expect(batch.json().results[1]).toMatchObject({ ok: true });
    expect(analyzer).toHaveBeenCalledTimes(1);
    expect(prismaMock.aiScanUsage.upsert).toHaveBeenCalledTimes(1);
    expectNothingKept();
  });

  it("answers 428 without consent, whatever the switches say", async () => {
    state.consent = false;
    expect((await post(item(), PLAY)).statusCode).toBe(428);
    expectNothingKept();
  });

  it.each([
    ["the family switch goes off", () => { state.family.incomingPreviewsEnabled = false; }, 403],
    ["consent is withdrawn", () => { state.consent = false; }, 428],
  ])("keeps nothing when %s while the model is answering", async (_label, stop, status) => {
    // Mutant: removing the second check stores a preview after the stop.
    vi.stubEnv("AI_ENGINE_URL", "http://ai-engine:8000");
    vi.stubGlobal("fetch", vi.fn(async () => {
      stop();
      return { ok: true, json: async () => ({ flagged: true, severity: "critical", categories: { self_harm: 0.9 } }) };
    }));
    expect((await post(item(), PLAY)).statusCode).toBe(status);
    expectNothingKept();
  });

  it.each([
    // stored edition, client line, refused while the switches are off
    ["play", PLAY, true],
    ["play", FULL, true], // Mutant: trusting the client line lets a Play phone call itself Full.
    ["play", undefined, true],
    ["full", PLAY, true],
    [null, PLAY, true],
    ["full", FULL, false], // Mutant: applying the switches to Full silences its notification checks.
    ["full", undefined, false],
    [null, undefined, false], // An older Full phone that never named its edition keeps working.
  ])("stored edition %s with client line %s: refused = %s", async (stored, client, refused) => {
    state.family.incomingPreviewsEnabled = false;
    state.flavour = stored;
    expect((await post(item(), client)).statusCode).toBe(refused ? 403 : 200);
  });

  it("does not touch a screen capture from the Play edition", async () => {
    state.family.incomingPreviewsEnabled = false;
    expect((await post(item({ source: "screen" }), PLAY)).statusCode).toBe(200);
  });
});
