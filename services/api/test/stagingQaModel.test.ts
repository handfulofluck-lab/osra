import { createHash } from "node:crypto";
import { describe, expect, it } from "vitest";
import { DEFAULT_RULESET, defaultRuleSetRow } from "../src/lib/defaultRules.js";
import { OWN_MODEL_MAX_TEXT_CHARS, stagingQaDeadline, stagingQaModel } from "../src/lib/stagingQaModel.js";

const now = Date.parse("2026-11-21T03:35:00Z");
const text = "A synthetic staging fixture.";
const paired = { id: "device-fixture", childId: "child-fixture" };
const capture = { device: paired, deviceId: paired.id, childId: paired.childId, app: "whatsapp", source: "notification", text };
const env = {
  OSRA_DEPLOYMENT_SCOPE: "staging",
  OSRA_STAGING_QA_ANALYZER_ENABLED: "1",
  OSRA_STAGING_QA_DEVICE_ID: paired.id,
  OSRA_STAGING_QA_CHILD_ID: paired.childId,
  OSRA_STAGING_QA_EXPIRES_AT: new Date(now + 15 * 60 * 1000).toISOString(),
  OSRA_STAGING_QA_FIXTURE_SHA256: createHash("sha256").update(text).digest("hex"),
  OSRA_STAGING_QA_ANALYZER_URL: "http://ai-engine.osra-qa.internal:8000",
};

describe("staging QA model gate", () => {
  it("selects one private endpoint and a fresh trace for the exact approved capture", () => {
    const selected = stagingQaModel(capture, env, now);
    expect(selected?.endpoint.href).toBe("http://ai-engine.osra-qa.internal:8000/analyze/staging-qa");
    expect(selected?.fixtureNumber).toBe(1);
    expect(stagingQaModel(capture, env, now)?.traceId).not.toBe(selected?.traceId);
  });

  it("accepts new wording only when the synthetic pair mode is explicitly enabled", () => {
    const sample = { ...capture, text: "A sentence chosen during the test." };
    expect(stagingQaModel(sample, env, now)).toBeNull();
    expect(stagingQaModel(sample, {
      ...env, OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "1",
    }, now)?.fixtureNumber).toBeNull();
  });

  describe("explicit cross-app staging session", () => {
    const apps = ["whatsapp", "instagram", "tiktok", "snapchat", "twitter", "discord", "roblox", "line", "youtube", "telegram", "reddit", "messenger"];
    const matrixEnv = { ...env, OSRA_STAGING_QA_ANDROID_SOURCES: "1", OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "1" };

    // A WhatsApp-only selector or a source-only selector loses part of the matrix.
    it.each(apps)("routes enabled %s notifications and screen scans with fresh wording", (app) => {
      for (const source of ["notification", "screen"]) {
        const sample = { ...capture, app, source, socialMonitoring: { [app]: true }, text: "On prépare le match de demain." };
        expect(stagingQaModel(sample, matrixEnv, now)).toMatchObject({ fixtureNumber: null });
      }
    });

    it("preserves the digest requirement when exploratory wording is off", () => {
      const sample = { ...capture, app: "line", source: "screen", socialMonitoring: { line: true } };
      const exact = { ...env, OSRA_STAGING_QA_ANDROID_SOURCES: "1" };
      expect(stagingQaModel(sample, exact, now)?.fixtureNumber).toBe(1);
      expect(stagingQaModel({ ...sample, text: "Different fixture" }, exact, now)).toBeNull();
    });

    it.each([
      { app: "unlisted", socialMonitoring: { unlisted: true } }, { source: "unknown" },
      { socialMonitoring: undefined }, { socialMonitoring: { discord: false } },
      { socialMonitoring: { discord: "true" } }, { childId: "another-child" }, { deviceId: "another-device" },
    ])("keeps ineligible captures out of cross-app mode %j", override => {
      const sample = { ...capture, app: "discord", source: "screen", socialMonitoring: { discord: true }, ...override };
      expect(stagingQaModel(sample, matrixEnv, now)).toBeNull();
    });

    it("fails closed on an unrecognized source mode and an expired or non-staging window", () => {
      const sample = { ...capture, socialMonitoring: { whatsapp: true } };
      for (const override of [
        { OSRA_STAGING_QA_ANDROID_SOURCES: "yes" }, { OSRA_DEPLOYMENT_SCOPE: "production" },
        { OSRA_STAGING_QA_EXPIRES_AT: new Date(now).toISOString() },
      ]) expect(stagingQaModel(sample, { ...matrixEnv, ...override }, now)).toBeNull();
    });
  });

  it.each([
    { device: null }, { deviceId: undefined }, { childId: "another-child" },
    { app: "sms" }, { source: "screen" }, { text: "A different fixture." },
  ])("does not select mismatched capture %j", (override) => {
    expect(stagingQaModel({ ...capture, ...override }, env, now)).toBeNull();
  });

  it.each([
    { device: null }, { deviceId: "another-device" }, { childId: "another-child" },
    { app: "sms" }, { source: "screen" }, { text: "" }, { text: "🎈".repeat(257) },
  ])("rejects capture outside the synthetic pair mode boundary %j", (override) => {
    expect(stagingQaModel({ ...capture, ...override }, {
      ...env, OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "1",
    }, now)).toBeNull();
  });

  it.each([
    { OSRA_STAGING_QA_ENGINE: "unexpected" }, { OSRA_STAGING_QA_ENGINE: "" },
    { OSRA_DEPLOYMENT_SCOPE: "production" }, { OSRA_STAGING_QA_ANALYZER_ENABLED: "0" },
    { OSRA_STAGING_QA_EXPIRES_AT: new Date(now).toISOString() },
    { OSRA_STAGING_QA_EXPIRES_AT: new Date(now + 61 * 60 * 1000).toISOString() },
    { OSRA_STAGING_QA_FIXTURE_SHA256: "invalid" }, { OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "yes" },
    { OSRA_STAGING_QA_ANALYZER_URL: "https://example.com" },
    { OSRA_STAGING_QA_ANALYZER_URL: "https://ai-engine.osra-qa.internal/unrelated" },
  ])("defaults to no model for invalid deployment config %j", (override) => {
    expect(stagingQaModel(capture, { ...env, ...override }, now)).toBeNull();
  });
});

describe("staging model request budget", () => {
  it.each([
    ["own", 10000], ["both", 2600], ["bedrock", 2600], [undefined, 2600],
  ] as const)("sets the bounded deadline for %s", (mode, expected) => {
    const qa = stagingQaModel(capture, { ...env, OSRA_STAGING_QA_ENGINE: mode }, now)!;
    // Mutant: widening all provider modes would change the existing Bedrock behavior.
    const budget = stagingQaDeadline(qa, now + 25000, now) - now;
    expect(budget).toBe(expected);
    if (mode === "own") {
      expect(budget).toBeGreaterThan(9000);
      expect(budget).toBeLessThan(30000);
      expect(stagingQaDeadline(qa, now + 300, now)).toBe(now + 300);
      expect(stagingQaDeadline(qa, now - 1, now)).toBeLessThan(now);
    }
    expect(stagingQaDeadline({ ...qa, expiresAt: now + 100 }, Infinity, now)).toBe(now + 100);
  });
});

describe("socialMonitoring missing-key contract (#1024)", () => {
  it("fails closed on missing keys ({}) while server-default (#1142) and explicit true enable staging cross-app mode", () => {
    expect(DEFAULT_RULESET.socialMonitoring.whatsapp).toBe(true);
    const row = defaultRuleSetRow(paired.childId);
    expect(row.socialMonitoring.whatsapp).toBe(true);

    const crossAppEnv = { ...env, OSRA_STAGING_QA_ANDROID_SOURCES: "1", OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "1" };
    // Missing key (empty map) still fails closed on the staging private-analyzer gate.
    expect(stagingQaModel({ ...capture, socialMonitoring: {} }, crossAppEnv, now)).toBeNull();
    // Server-default map (#1142) and explicit true both enable the staging gate for that app.
    expect(stagingQaModel({ ...capture, socialMonitoring: row.socialMonitoring }, crossAppEnv, now)).not.toBeNull();
    expect(stagingQaModel({ ...capture, socialMonitoring: { whatsapp: true } }, crossAppEnv, now)).not.toBeNull();
  });
});

describe("Parent-saved X / twitter socialMonitoring key (#1036)", () => {
  it("accepts a Parent-saved twitter=true capture on staging cross-app mode and rejects twitter=false", () => {
    const crossAppEnv = { ...env, OSRA_STAGING_QA_ANDROID_SOURCES: "1", OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "1" };
    for (const source of ["notification", "screen"]) {
      expect(stagingQaModel({ ...capture, app: "twitter", source, socialMonitoring: { twitter: true } }, crossAppEnv, now)).not.toBeNull();
      expect(stagingQaModel({ ...capture, app: "twitter", source, socialMonitoring: { twitter: false } }, crossAppEnv, now)).toBeNull();
    }
  });
});

describe("consented staging own-model scoring", () => {
  const { OSRA_STAGING_QA_EXPIRES_AT: _expiry, OSRA_STAGING_QA_FIXTURE_SHA256: _fixtures, ...base } = env;
  const broad = {
    ...base,
    OSRA_STAGING_AI_ALL_CHILDREN: "1",
    OSRA_STAGING_QA_ENGINE: "own",
    OSRA_OWN_MODEL_REGION: "eu-north-1",
  };
  const other = {
    id: "second-paired-device",
    childId: "second-test-child",
  };
  const sample = {
    ...capture, device: other, deviceId: other.id, childId: other.childId,
    app: "discord", source: "screen", socialMonitoring: { discord: true },
  };

  it("selects the existing private analyzer for a second opted-in pairing without fixture expiry", () => {
    const selected = stagingQaModel(sample, broad, now);
    expect(selected).toMatchObject({ providerMode: "own", allChildren: true, fixtureNumber: null });
    expect(selected?.endpoint.pathname).toBe("/analyze/staging-qa");
    expect(stagingQaDeadline(selected!, now + 25_000, now)).toBe(now + 10_000);
  });

  it.each([
    { OSRA_DEPLOYMENT_SCOPE: "production" },
    { OSRA_DEPLOYMENT_SCOPE: undefined },
    { OSRA_STAGING_AI_ALL_CHILDREN: undefined },
    { OSRA_STAGING_QA_ANALYZER_ENABLED: "0" },
    { OSRA_STAGING_QA_ENGINE: "both" },
    { OSRA_STAGING_QA_ENGINE: "bedrock" },
    { OSRA_OWN_MODEL_REGION: "eu-central-1" },
    { AWS_REGION: "eu-central-1" },
    { OSRA_STAGING_QA_ANALYZER_URL: "http://qa.local" },
    { OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: "1" },
    { OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: "true" },
  ])("fails closed when the broad deployment setting is invalid: %j", (override) => {
    expect(stagingQaModel(sample, { ...broad, ...override }, now)).toBeNull();
  });

  it.each([
    { socialMonitoring: { discord: false } }, { socialMonitoring: { discord: "true" } },
    { socialMonitoring: {} }, { childId: "unpaired-child" }, { device: null },
    { source: undefined }, { app: "unlisted", socialMonitoring: { unlisted: true } },
    { app: "sms", source: "screen", socialMonitoring: { sms: true } },
    { app: "discord", source: "sms", socialMonitoring: { discord: true } },
    { text: "م".repeat(OWN_MODEL_MAX_TEXT_CHARS + 1) }, { text: "   " },
  ])("does not authorize an ineligible capture: %j", (override) => {
    expect(stagingQaModel({ ...sample, ...override }, broad, now)).toBeNull();
  });

  it.each([513, 4_000, OWN_MODEL_MAX_TEXT_CHARS])("sends a long text to our own models: %i Arabic letters", (length) => {
    // Mutant: a limit in bytes stops Arabic and Urdu at half the length of English.
    expect(stagingQaModel({ ...sample, text: "م".repeat(length) }, broad, now)).toMatchObject({ providerMode: "own" });
  });

  it("counts UTF-16 units, so the longest text of emoji is half as many characters", () => {
    // Mutant: a count in code points here would let twice as many bytes of emoji through as the limit means.
    const emoji = (count: number) => stagingQaModel({ ...sample, text: "\u{1F600}".repeat(count) }, broad, now);
    expect(emoji(OWN_MODEL_MAX_TEXT_CHARS / 2)).toMatchObject({ providerMode: "own" });
    expect(emoji(OWN_MODEL_MAX_TEXT_CHARS / 2 + 1)).toBeNull();
  });

  it("restricts screen captures to OSRA_STAGING_QA_SCREEN_APPS while keeping notifications unchanged", () => {
    // Mutant: ignoring OSRA_STAGING_QA_SCREEN_APPS in all-children mode would allow screen+instagram.
    const whatsappOnly = { ...broad, OSRA_STAGING_QA_SCREEN_APPS: "whatsapp" };
    expect(stagingQaModel({ ...sample, app: "whatsapp", source: "screen", socialMonitoring: { whatsapp: true } }, whatsappOnly, now)).not.toBeNull();
    expect(stagingQaModel({ ...sample, app: "instagram", source: "screen", socialMonitoring: { instagram: true } }, whatsappOnly, now)).toBeNull();
    expect(stagingQaModel({ ...sample, app: "instagram", source: "notification", socialMonitoring: { instagram: true } }, whatsappOnly, now)).not.toBeNull();
    expect(stagingQaModel({ ...sample, app: "whatsapp", source: "screen", socialMonitoring: { whatsapp: false } }, whatsappOnly, now)).toBeNull();
  });
});

describe("OSRA_STAGING_QA_SCREEN_APPS allowlist (#1305 item 6 fallback)", () => {
  it("routes listed screen apps in QA-device mode while keeping notification behaviour unchanged", () => {
    // Mutant: dropping screenApps handling when OSRA_STAGING_QA_ANDROID_SOURCES is unset/0 would return null for screen+whatsapp.
    const qaScreenEnv = { ...env, OSRA_STAGING_QA_SCREEN_APPS: "whatsapp" };
    expect(stagingQaModel({ ...capture, app: "whatsapp", source: "screen" }, qaScreenEnv, now)?.fixtureNumber).toBe(1);
    expect(stagingQaModel({ ...capture, app: "instagram", source: "screen" }, qaScreenEnv, now)).toBeNull();
    expect(stagingQaModel({ ...capture, app: "whatsapp", source: "notification" }, qaScreenEnv, now)?.fixtureNumber).toBe(1);
    expect(stagingQaModel({ ...capture, app: "instagram", source: "notification" }, qaScreenEnv, now)).toBeNull();
    // Explicit "0" behaves the same as unset for OSRA_STAGING_QA_ANDROID_SOURCES.
    expect(stagingQaModel({ ...capture, app: "whatsapp", source: "screen" }, { ...qaScreenEnv, OSRA_STAGING_QA_ANDROID_SOURCES: "0" }, now)?.fixtureNumber).toBe(1);
  });

  it("restricts screen captures in cross-app mode (OSRA_STAGING_QA_ANDROID_SOURCES=1) without altering notifications", () => {
    // Mutant: skipping the screenApps check when androidSources==="1" would allow screen+instagram.
    const crossAppScreenEnv = {
      ...env,
      OSRA_STAGING_QA_ANDROID_SOURCES: "1",
      OSRA_STAGING_QA_ALLOW_SYNTHETIC_PAIR_TEXT: "1",
      OSRA_STAGING_QA_SCREEN_APPS: "whatsapp, telegram",
    };
    expect(stagingQaModel({ ...capture, app: "whatsapp", source: "screen", socialMonitoring: { whatsapp: true } }, crossAppScreenEnv, now)).not.toBeNull();
    expect(stagingQaModel({ ...capture, app: "telegram", source: "screen", socialMonitoring: { telegram: true } }, crossAppScreenEnv, now)).not.toBeNull();
    expect(stagingQaModel({ ...capture, app: "instagram", source: "screen", socialMonitoring: { instagram: true } }, crossAppScreenEnv, now)).toBeNull();
    expect(stagingQaModel({ ...capture, app: "instagram", source: "notification", socialMonitoring: { instagram: true } }, crossAppScreenEnv, now)).not.toBeNull();
    expect(stagingQaModel({ ...capture, app: "whatsapp", source: "notification", socialMonitoring: { whatsapp: true } }, crossAppScreenEnv, now)).not.toBeNull();
  });

  it.each(["", "   ", "unknown", "whatsapp,unknown", "whatsapp,"])(
    "fails closed for screen captures on empty or invalid OSRA_STAGING_QA_SCREEN_APPS=%j while keeping notifications unchanged",
    (badValue) => {
      // Mutant: ignoring invalid/empty values instead of failing closed would allow screen captures through.
      const qaBad = { ...env, OSRA_STAGING_QA_SCREEN_APPS: badValue };
      expect(stagingQaModel({ ...capture, app: "whatsapp", source: "screen" }, qaBad, now)).toBeNull();
      expect(stagingQaModel({ ...capture, app: "whatsapp", source: "notification" }, qaBad, now)?.fixtureNumber).toBe(1);

      const crossBad = { ...env, OSRA_STAGING_QA_ANDROID_SOURCES: "1", OSRA_STAGING_QA_SCREEN_APPS: badValue };
      expect(stagingQaModel({ ...capture, app: "whatsapp", source: "screen", socialMonitoring: { whatsapp: true } }, crossBad, now)).toBeNull();
      expect(stagingQaModel({ ...capture, app: "whatsapp", source: "notification", socialMonitoring: { whatsapp: true } }, crossBad, now)?.fixtureNumber).toBe(1);
    },
  );
});

describe("OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED window gating", () => {
  it("enables hybridSecondLook only for expiring own-mode fixture windows and fails closed on invalid values", () => {
    // Mutants: enabling hybridSecondLook by default, outside own mode, or on invalid flag values breaks this.
    const ownEnv = { ...env, OSRA_STAGING_QA_ENGINE: "own" };
    expect(stagingQaModel(capture, ownEnv, now)?.hybridSecondLook).toBeUndefined();
    expect(stagingQaModel(capture, { ...ownEnv, OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: "0" }, now)?.hybridSecondLook).toBeUndefined();
    expect(stagingQaModel(capture, { ...ownEnv, OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: "1" }, now)?.hybridSecondLook).toBe(true);
    expect(stagingQaModel(capture, { ...env, OSRA_STAGING_QA_ENGINE: "both", OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: "1" }, now)?.hybridSecondLook).toBeUndefined();
    expect(stagingQaModel(capture, { ...ownEnv, OSRA_STAGING_QA_HYBRID_SECOND_LOOK_ENABLED: "yes" }, now)).toBeNull();
  });
});
