// ADR-0076 (#1981): the permission a Play phone must hold before it reads a message preview, the server's check of
// it on every upload, and the rule that a Play preview never becomes training data.
//
// Each case names the mutant that breaks it. All data is made up.
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { signV2 } from "../src/lib/internalAuth.js";
import { loadPreviewPermission, nextPreviewRevisions, previewToken, readPreviewRevisions } from "../src/lib/incomingPreviews.js";
import { defaultRuleSetRow, DEFAULT_RULESET } from "../src/lib/defaultRules.js";
import { issueContextReceipt } from "../src/lib/socialMessageContext.js";
import { encryptSnippet } from "../src/lib/snippetVault.js";
import { evaluateTrainingEligibility } from "../src/lib/trainingFeedback.js";
import { runMonthlyTrainingBatch } from "../src/jobs/trainingFeedbackBatch.js";
import { sanitizeDevice } from "../src/middleware/requireFamily.js";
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
type World = {
  enabled: boolean; version: number; consent: string | null; rules: Record<string, unknown> | null;
  flavour: string | null; legacyFullSeenAt: Date | null;
};
let app: App;
let w: World;

const rulesRow = (over: Record<string, unknown> = {}) => {
  const { childId: _c, ...row } = defaultRuleSetRow("child-1");
  return { id: "rules-1", childId: "child-1", ...row, incomingPreviews: { whatsapp: true, telegram: true }, incomingPreviewRevisions: {}, rulesVersion: 7, updatedAt: "2026-12-23T08:00:00Z", ...over };
};

beforeEach(async () => {
  resetPrismaMock();
  (getRedis() as unknown as MockRedis).set.mockResolvedValue("OK");
  vi.stubEnv("VAULT_KEY", Buffer.alloc(32, 7).toString("base64"));
  vi.stubEnv("INTERNAL_HMAC_SECRET", "test-internal-1981");
  vi.stubEnv("AI_ENGINE_URL", "");
  w = { enabled: true, version: 3, consent: "consent-1", rules: rulesRow(), flavour: "play", legacyFullSeenAt: null };
  prismaMock.child.findUnique.mockImplementation(async () => ({
    id: "child-1", familyId: "fam-1", birthYear: 2012, birthDate: new Date("2012-06-15T00:00:00Z"), displayName: "Omar",
    family: { timezone: "Asia/Dubai", region: "US", incomingPreviewsEnabled: w.enabled, incomingPreviewsVersion: w.version },
    ruleSet: w.rules,
  }));
  prismaMock.consentRecord.findFirst.mockImplementation(async () =>
    w.consent ? { id: w.consent, method: "sms_plus", jurisdiction: "US", grantedAt: new Date(), expiresAt: null } : null);
  prismaMock.family.findUnique.mockImplementation(async () => ({ id: "fam-1", incomingPreviewsEnabled: w.enabled, incomingPreviewsVersion: w.version }));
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
  prismaMock.device.updateMany.mockResolvedValue({ count: 1 });
  prismaMock.socialEvent.create.mockResolvedValue({ id: "ev-1" });
  prismaMock.alert.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({ id: "alert-1", createdAt: new Date(), ...data }));
  app = await buildApp(async (instance) => {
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
const permission = async () => (await signed("/v1/social/preview-permission", { deviceId: "dev-1" })).json() as { tokens: Record<string, string>; disclosureId: string | null };
const item = (previewTokenValue: string | undefined, over: Record<string, unknown> = {}) => ({
  childId: "child-1", deviceId: "dev-1", app: "whatsapp", contact: "Test sender", text: FLAGGED_TEXT, source: "notification",
  ...(previewTokenValue === undefined ? {} : { previewToken: previewTokenValue }), ...over,
});
const scan = (body: Record<string, unknown>, client?: string) => signed("/v1/social/scan", body, client ?? PLAY);
const saveApp = (appKey: string, on: boolean) => app.inject({
  method: "PATCH", url: "/v1/rules/child-1", headers: authHeader(app),
  payload: { incomingPreviews: { [appKey]: on }, expectedRulesVersion: w.rules?.rulesVersion ?? 0, expectedIncomingPreviewsVersion: w.version },
});

describe("the permission check", () => {
  it("answers one token per allowed app and nothing about the others", async () => {
    w.rules = rulesRow({ incomingPreviews: { whatsapp: true, telegram: false } });
    const res = await signed("/v1/social/preview-permission", { deviceId: "dev-1" });
    expect(res.statusCode).toBe(200);
    expect(res.headers["cache-control"]).toBe("no-store");
    expect(Object.keys(res.json().tokens)).toEqual(["whatsapp"]);
    expect(res.json().disclosureId).toEqual(expect.any(String));
    // Mutant: an unkeyed or readable token tells the phone the versions behind it.
    expect(res.body).not.toMatch(/consent-1|rules-1/);
  });

  it.each([
    ["family switch off", () => { w.enabled = false; }],
    ["no consent", () => { w.consent = null; }],
    ["no rules row", () => { w.rules = null; }],
  ])("gives no token: %s", async (_label, arrange) => {
    arrange();
    expect((await permission()).tokens).toEqual({});
  });

  it("gives a phone running Full nothing", async () => {
    // Mutant: issuing tokens to Full makes its notification checks look switched.
    w.flavour = "full";
    const res = await signed("/v1/social/preview-permission", { deviceId: "dev-1" }, "child-android/1.2.0+2132 (full)");
    expect(res.json()).toEqual({ tokens: {}, disclosureId: null });
  });

  it("refuses a bad signature, a body about another phone and any extra field", async () => {
    expect((await signed("/v1/social/preview-permission", { deviceId: "dev-1" }, PLAY, "wrong")).statusCode).toBe(401);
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
    const first = (await permission()).disclosureId;
    w.version += 1;
    await saveApp("telegram", false);
    expect((await permission()).disclosureId).toBe(first);
    w.consent = "consent-2";
    expect((await permission()).disclosureId).not.toBe(first);
  });
});

describe("the token changes with every accepted change", () => {
  // Each step is one accepted change, made the way the product makes it.
  const steps: Record<string, () => Promise<void>> = {
    family: async () => { w.enabled = !w.enabled; w.version += 1; },
    consent: async () => { w.consent = w.consent ? null : `consent-${Math.random()}`; },
    app: async () => {
      // The parent can only switch an app on while the family switch is on, so read the map, not the answer.
      const on = (w.rules?.incomingPreviews as Record<string, boolean>).whatsapp === true;
      w.rules = { ...w.rules, incomingPreviews: { whatsapp: !on, telegram: true },
        incomingPreviewRevisions: nextPreviewRevisions(readPreviewRevisions(w.rules?.incomingPreviewRevisions), { whatsapp: on, telegram: true }, { whatsapp: !on, telegram: true }) };
    },
  };
  const names = Object.keys(steps);
  const histories = (length: number): string[][] => length === 0 ? [[]] : histories(length - 1).flatMap((h) => names.map((n) => [...h, n]));

  it("never returns to an earlier value in any history of up to four changes", async () => {
    // Mutants: leaving any of the consent id, the family version or the revision out of the token.
    let endedOn = 0;
    for (const history of [1, 2, 3, 4].flatMap(histories)) {
      w = { ...w, enabled: true, version: 3, consent: "consent-1", rules: rulesRow() };
      const seen = new Set([previewToken(await loadPreviewPermission("child-1"), "dev-1", "child-1", "whatsapp")]);
      expect(seen.has(null)).toBe(false);
      for (const step of history) {
        await steps[step]!();
        const now = previewToken(await loadPreviewPermission("child-1"), "dev-1", "child-1", "whatsapp");
        if (now !== null) {
          expect(seen.has(now), history.join(",")).toBe(false);
          seen.add(now);
        }
      }
      if (seen.size > 1) endedOn += 1;
    }
    expect(endedOn).toBeGreaterThan(20);
  });

  it("stays the same when nothing changed, and differs per phone, child and app", async () => {
    const state = await loadPreviewPermission("child-1");
    const base = previewToken(state, "dev-1", "child-1", "whatsapp");
    expect(previewToken(await loadPreviewPermission("child-1"), "dev-1", "child-1", "WhatsApp")).toBe(base);
    expect(new Set([base, previewToken(state, "dev-2", "child-1", "whatsapp"), previewToken(state, "dev-1", "child-2", "whatsapp"), previewToken(state, "dev-1", "child-1", "telegram")]).size).toBe(4);
  });

  it("moves through the real save: off and on again is a new token, the other app keeps its own", async () => {
    const before = (await permission()).tokens;
    expect((await saveApp("whatsapp", false)).statusCode).toBe(200);
    expect((await permission()).tokens).toEqual({ telegram: before.telegram });
    expect((await saveApp("whatsapp", true)).statusCode).toBe(200);
    const after = (await permission()).tokens;
    expect(after.whatsapp).not.toBe(before.whatsapp);
    // Mutant: one number for the whole child would drop the other app's waiting previews.
    expect(after.telegram).toBe(before.telegram);
  });

  it("is a new token when the rules row was deleted and made again", async () => {
    const before = (await permission()).tokens.whatsapp;
    w.rules = rulesRow({ id: "rules-2" });
    expect((await permission()).tokens.whatsapp).not.toBe(before);
  });
});

describe("the revision belongs to the server", () => {
  it.each(["PUT", "PATCH"] as const)("%s cannot write it, and no answer shows it", async (method) => {
    w.rules = rulesRow({ incomingPreviewRevisions: { whatsapp: 4 } });
    const { incomingPreviews: _i, bonusMinutesToday: _b, ...full } = DEFAULT_RULESET;
    const res = await app.inject({
      method, url: "/v1/rules/child-1", headers: authHeader(app),
      payload: { ...(method === "PUT" ? full : {}), incomingPreviewRevisions: { whatsapp: 0 }, alwaysAllowedApps: ["com.example"] },
    });
    expect(res.statusCode).toBe(200);
    expect(prismaMock.ruleSet.upsert.mock.calls[0][0].update.incomingPreviewRevisions).toEqual({ whatsapp: 4 });
    // Mutant: spreading the row into the answer gives the Parent app a number it must not see.
    expect(res.body).not.toContain("incomingPreviewRevisions");
    const read = await app.inject({ method: "GET", url: "/v1/rules/child-1", headers: authHeader(app) });
    expect(read.body).not.toContain("incomingPreviewRevisions");
    const published = JSON.stringify(MockRedis.instances.flatMap((r) => r.publish.mock.calls));
    expect(published).not.toContain("incomingPreviewRevisions");
  });

  it("counts a change in either direction, and only for the app that changed", () => {
    expect(nextPreviewRevisions({ whatsapp: 2 }, { whatsapp: true }, { whatsapp: false, telegram: false })).toEqual({ whatsapp: 3 });
    expect(nextPreviewRevisions({ whatsapp: 3 }, { whatsapp: false }, { whatsapp: true })).toEqual({ whatsapp: 4 });
    expect(nextPreviewRevisions({ whatsapp: 4 }, { whatsapp: true }, { whatsapp: true })).toEqual({ whatsapp: 4 });
  });

  it("reads damaged values as zero", () => {
    expect(readPreviewRevisions({ whatsapp: "4", telegram: -1, sms: 3, instagram: 2 })).toEqual({ instagram: 2 });
    expect(readPreviewRevisions(null)).toEqual({});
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
    ["no token", async () => undefined],
    ["another app's token", async () => (await permission()).tokens.telegram],
    ["a made-up token", async () => "x".repeat(43)],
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

  it("keeps nothing when a switch goes off and on while the model is answering", async () => {
    // Mutant: checking only that the switches are on the second time stores a preview from before the stop.
    const value = (await permission()).tokens.whatsapp;
    vi.stubEnv("AI_ENGINE_URL", "http://ai-engine:8000");
    vi.stubGlobal("fetch", vi.fn(async () => {
      w.version += 2;
      return { ok: true, json: async () => ({ flagged: true, severity: "critical", categories: { self_harm: 0.9 } }) };
    }));
    const res = await scan(item(value));
    expect(res.json()).toEqual({ error: "preview_not_current" });
    nothingKept();
  });

  it("leaves screen items and Full alone, without a token or a mark on the event", async () => {
    expect((await scan(item(undefined, { source: "screen" }))).statusCode).toBe(200);
    w.flavour = "full";
    w.enabled = false;
    expect((await scan(item(undefined), "child-android/1.2.0+2132 (full)")).statusCode).toBe(200);
    for (const [call] of prismaMock.socialEvent.create.mock.calls) expect(call.data).not.toHaveProperty("origin");
    expect(prismaMock.socialEvent.create).toHaveBeenCalledTimes(2);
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
        : [{ id: "child-1", familyId: "fam-1", region: "US" }]);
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
      messageCipher: encryptSnippet(`made up ${id}`), app: "whatsapp", concernTypes: [], modelVersion: null, lang: null, topCategory: null,
      topScore: null, cutoff: null, path: null, severity: "warning", consentTextVersion: "v1",
      child: { birthDate: new Date("2005-06-15T00:00:00Z"), family: { region: "US" } }, socialEvent: { origin },
    });
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([sample("a", null), sample("b", "play_preview")]);
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([{ purpose: "ai_improvement", action: "granted", textVersion: "v1", createdAt: new Date() }]);
    const result = await runMonthlyTrainingBatch({ monthKey: "2026-11", now: new Date("2026-12-01T03:00:00Z"), dryRun: true });
    expect(prismaMock.trainingFeedbackSample.findMany.mock.calls[0][0].include.socialEvent).toEqual({ select: { origin: true } });
    expect(result).toMatchObject({ eligibleCount: 1, excludedCount: 1 });
  });
});
