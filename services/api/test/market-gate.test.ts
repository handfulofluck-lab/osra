import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { checkActiveConsent, checkConsentRecord } from "../src/lib/consent.js";
import { DEFAULT_RULESET } from "../src/lib/defaultRules.js";
import {
  aiModelLearningReleased, CHAT_CHECK_RELEASED_MARKETS, CHAT_CHECK_RULE_KEYS, chatCheckAvailability, childGate,
  closeChatCheckSwitches, LEGAL_FLAGS, marketOfTimeZone, releaseGatesEnforced, resolveMarket, US_UNDER_13_PAIRING_RELEASED,
} from "../src/lib/marketGate.js";
import { filterAgentRules } from "../src/lib/ruleSync.js";
import { evaluateTrainingEligibility } from "../src/lib/trainingFeedback.js";
import { familyRoutes } from "../src/routes/family.js";

const PROD = { NODE_ENV: "production" } as NodeJS.ProcessEnv;
const NOW = new Date("2026-12-23T12:00:00Z");
const family = (region: string, timezone = "UTC", timezoneSource = "default") => ({ region, timezone, timezoneSource });
const US = family("US", "America/New_York", "device");
const UAE = family("OTHER", "Asia/Dubai", "device");

beforeEach(() => resetPrismaMock());
afterEach(() => vi.unstubAllEnvs());

function production() {
  vi.stubEnv("NODE_ENV", "production");
  vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
}

describe("#1372 reviewed release constants", () => {
  it("has every restricted feature off and no market released", () => {
    expect(LEGAL_FLAGS).toEqual({
      chat_check_us: false, ai_model_learning_us: false, ai_model_learning_other_regions: false,
      third_party_ai_processing: false, external_labeling: false, behavioral_advertising_child_app: false,
      sale_or_third_party_marketing_data: false,
    });
    expect(Object.isFrozen(LEGAL_FLAGS)).toBe(true);
    expect(CHAT_CHECK_RELEASED_MARKETS).toEqual([]);
    expect(US_UNDER_13_PAIRING_RELEASED).toBe(false);
  });

  it("cannot be turned on by the environment: the flag names and the archive appear nowhere else", () => {
    const src = join(import.meta.dirname, "../src");
    const names = [...Object.keys(LEGAL_FLAGS), "pre_consent_training_archive"];
    const hits = readdirSync(src, { recursive: true, encoding: "utf8" })
      .filter((file) => file.endsWith(".ts") && !file.endsWith("marketGate.ts"))
      .filter((file) => {
        const text = readFileSync(join(src, file), "utf8").toLowerCase();
        return names.some((name) => text.includes(name));
      });
    expect(hits).toEqual([]);
    const gate = readFileSync(join(src, "lib/marketGate.ts"), "utf8");
    expect(gate).not.toContain("pre_consent_training_archive");
    expect([...gate.matchAll(/\benv\.(\w+)/g)].map((m) => m[1]).filter((v) => !["NODE_ENV", "OSRA_DEPLOYMENT_SCOPE"].includes(v!))).toEqual([]);
  });

  it("applies in production and only the synthetic stacks are exempt", () => {
    expect(releaseGatesEnforced(PROD)).toBe(true);
    for (const scope of ["", "production", "Staging", "qa"]) {
      expect(releaseGatesEnforced({ ...PROD, OSRA_DEPLOYMENT_SCOPE: scope }), scope).toBe(true);
    }
    expect(releaseGatesEnforced({ ...PROD, OSRA_DEPLOYMENT_SCOPE: "staging" })).toBe(false);
    expect(releaseGatesEnforced({ ...PROD, OSRA_DEPLOYMENT_SCOPE: "loadtest" })).toBe(false);
  });
});

describe("#1372 market resolver", () => {
  it.each([
    ["America/New_York", "US"], ["America/Indiana/Knox", "US"], ["Pacific/Honolulu", "US"], ["US/Eastern", "US"],
    ["Europe/London", "UK"], ["Europe/Paris", "EU"], ["Asia/Karachi", "PK"], ["Asia/Dubai", "OTHER"],
    ["America/Toronto", "OTHER"], ["UTC", null], ["Etc/GMT+5", null], ["Not/AZone", null], [null, null],
  ])("%s is %s", (zone, market) => expect(marketOfTimeZone(zone)).toBe(market));

  it.each([
    ["agreeing signals", US, "US"],
    ["another market", UAE, "OTHER"],
    ["Pakistan, which the region cannot name", family("OTHER", "Asia/Karachi", "parent"), "PK"],
    ["a US zone on an EU family", family("EU", "America/Chicago", "device"), null],
    ["a US zone on an OTHER family", family("OTHER", "America/Chicago", "device"), null],
    ["a zone nobody set", family("EU"), null],
    ["a zone that is only the default", family("UK", "Europe/London", "default"), null],
    ["an unknown region", family("", "Europe/London", "device"), null],
  ])("%s", (_name, signals, market) => expect(resolveMarket(signals)).toBe(market));
});

describe("#1372 Chat Check", () => {
  it("is closed everywhere in production until a market is released", () => {
    for (const signals of [US, UAE, family("EU", "Europe/Paris", "device"), family("UK", "Europe/London", "device")]) {
      expect(chatCheckAvailability(signals, PROD)).toEqual({ available: false, reason: "market_not_released" });
    }
    expect(chatCheckAvailability(family("OTHER"), PROD)).toEqual({ available: false, reason: "market_unknown" });
  });

  it("opens only the listed market, and never the US through the list alone", () => {
    expect(chatCheckAvailability(UAE, PROD, ["OTHER", "US"]).available).toBe(true);
    expect(chatCheckAvailability(US, PROD, ["OTHER", "US"]).available).toBe(false);
    expect(chatCheckAvailability(family("OTHER", "Asia/Karachi", "device"), PROD, ["OTHER"]).available).toBe(false);
    expect(chatCheckAvailability(family("OTHER", "America/Denver", "device"), PROD, ["OTHER"]).available).toBe(false);
  });

  it("sends the phone every chat switch explicitly off and keeps the other choices", () => {
    const sent = closeChatCheckSwitches({ whatsapp: true, web_search: true, in_app_search: false });
    for (const key of CHAT_CHECK_RULE_KEYS) expect(sent[key], key).toBe(false);
    expect(sent).toMatchObject({ web_search: true, in_app_search: false });
    expect(closeChatCheckSwitches(null).sms).toBe(false);
  });

  it("covers every app the Android agent can read", () => {
    const kotlin = readFileSync(join(import.meta.dirname,
      "../../../apps/child-android/app/src/main/java/com/familyshield/agent/social/MonitoredApps.kt"), "utf8");
    const keys = [...kotlin.split("APP_KEYS: Set<String> = setOf(")[1]!.split(")")[0]!.matchAll(/"([a-z_]+)"/g)].map((m) => m[1]!);
    expect(keys.length).toBeGreaterThanOrEqual(14);
    expect(keys.filter((key) => !CHAT_CHECK_RULE_KEYS.includes(key))).toEqual([]);
  });

  it("projects the closed switches into the rules a phone receives, in production only", async () => {
    prismaMock.child.findUnique.mockResolvedValue({ familyId: "fam-1", family: UAE });
    prismaMock.parent.findMany.mockResolvedValue([]);
    prismaMock.alert.findMany.mockResolvedValue([]);
    const rules = { ...DEFAULT_RULESET, socialMonitoring: { whatsapp: true, web_search: true } };
    expect((await filterAgentRules("child-1", rules)).socialMonitoring).toMatchObject({ whatsapp: true });
    production();
    const sent = (await filterAgentRules("child-1", rules)).socialMonitoring as Record<string, boolean>;
    expect(sent).toMatchObject({ whatsapp: false, sms: false, web_search: true });
    expect(rules.socialMonitoring.whatsapp).toBe(true);
  });

  // Mutants: send the stored preview switch from a closed market; or drop the family switch where it is open.
  it.each([[true, false], [false, false]])("message previews (family switch %s) are off on the phone where Chat Check is closed", async (stored, closed) => {
    prismaMock.child.findUnique.mockResolvedValue({
      familyId: "fam-1", family: { ...UAE, incomingPreviewsEnabled: stored, incomingPreviewsVersion: 3 },
    });
    prismaMock.parent.findMany.mockResolvedValue([]);
    const rules = { socialMonitoring: {}, incomingPreviews: { whatsapp: true } };
    expect(await filterAgentRules("child-1", rules)).toMatchObject({ incomingPreviewsEnabled: stored, incomingPreviewsVersion: 3 });
    production();
    expect(await filterAgentRules("child-1", rules)).toMatchObject({ incomingPreviewsEnabled: closed, incomingPreviewsVersion: 3 });
  });
});

describe("#1372 child gate (E-06: birth year and region manipulation)", () => {
  it.each([
    ["US child aged 12", 2014, US, "not_yet_available"],
    ["US child who may still be 12", 2013, US, "not_yet_available"],
    ["US child past 13", 2012, US, null],
    ["US region with a changed time zone", 2014, family("US", "Asia/Dubai", "parent"), "not_yet_available"],
    ["region changed to OTHER, phone still in the US", 2014, family("OTHER", "America/New_York", "device"), "not_yet_available"],
    ["US child with no birth year", null, US, "not_yet_available"],
    ["US child with an impossible birth year", -1, US, "not_yet_available"],
    ["child under 13 outside the US", 2016, UAE, null],
    ["the year a child turns 18", 2008, UAE, "monitoring_ended"],
    ["the year before", 2009, UAE, null],
    ["birth year changed to an adult's", 1990, US, "monitoring_ended"],
  ])("%s", (_name, birthYear, signals, gate) => expect(childGate(birthYear, signals, NOW, PROD)).toBe(gate));

  it("closes processing even with valid consent, and still shows the parent that record", async () => {
    production();
    const consent = { id: "c1", childId: "child-1", jurisdiction: "US", revokedAt: null, expiresAt: null };
    prismaMock.consentRecord.findFirst.mockResolvedValue(consent);
    prismaMock.child.findUnique.mockResolvedValue({ birthYear: new Date().getUTCFullYear() - 10, family: US });
    expect(await checkActiveConsent("child-1", "US")).toMatchObject({ active: false, reason: "not_yet_available" });
    expect(await checkConsentRecord("child-1", "US")).toMatchObject({ active: true });
    prismaMock.child.findUnique.mockResolvedValue(null);
    expect((await checkActiveConsent("child-1", "US")).active).toBe(false);
    prismaMock.child.findUnique.mockResolvedValue({ birthYear: new Date().getUTCFullYear() - 15, family: US });
    expect((await checkActiveConsent("child-1", "US")).active).toBe(true);
  });
});

describe("#1372 a new birth year on PATCH /children/:id", () => {
  const thisYear = new Date().getUTCFullYear();
  async function patchYear(storedYear: number, newYear: number, signals: typeof US) {
    production();
    const app = await buildApp(familyRoutes, "/v1/family");
    const row = { id: "child-1", familyId: "fam-1", birthYear: storedYear, family: signals };
    prismaMock.child.findUnique.mockResolvedValue(row);
    prismaMock.child.update.mockImplementation(async ({ data }: { data: object }) => ({ ...row, ...data }));
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", permissions: [] });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...signals });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "consent-1", childId: "child-1", method: "checkbox_attestation", jurisdiction: signals.region,
      grantedAt: new Date(), expiresAt: null, revokedAt: null,
    });
    const res = await app.inject({
      method: "PATCH", url: "/v1/family/children/child-1", headers: authHeader(app),
      payload: { displayName: "Sara", birthYear: newYear },
    });
    await app.close();
    return res;
  }

  // Mutants: drop the check; or save the name and leave out only the year.
  it.each([
    ["an adult's year", 10, 40, UAE],
    ["the year a child turns 18", 10, 18, UAE],
    ["a year that may be under 13 in the US", 15, 12, US],
  ])("refuses %s, changes nothing, and the child stays open", async (_name, storedAge, newAge, signals) => {
    const res = await patchYear(thisYear - storedAge, thisYear - newAge, signals);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "birth_year_closes_child" });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect((await checkActiveConsent("child-1", signals.region)).active).toBe(true);
  });

  it("does not open a closed US child with a new year", async () => {
    const res = await patchYear(thisYear - 10, thisYear - 15, US);
    expect(res.statusCode).toBe(428);
    expect(res.json()).toMatchObject({ error: "not_yet_available" });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect((await checkActiveConsent("child-1", "US")).active).toBe(false);
  });

  it("still saves an ordinary correction", async () => {
    expect((await patchYear(thisYear - 10, thisYear - 11, UAE)).statusCode).toBe(200);
    expect(prismaMock.child.update).toHaveBeenCalledWith({
      where: { id: "child-1" }, data: { displayName: "Sara", birthYear: thisYear - 11 },
    });
  });
});

describe("#1372 AI learning", () => {
  const input = {
    aiConsentGranted: true, aiConsentTextVersion: "v1", childConsentActive: true, childJurisdiction: "OTHER",
    familyRegion: "OTHER", childBirthYear: 2010, messageText: "synthetic text", now: NOW,
  };
  it("stays off in every region even when the parent consented", () => {
    for (const region of ["US", "EU", "UK", "OTHER", null]) expect(aiModelLearningReleased([region], PROD)).toBe(false);
    expect(evaluateTrainingEligibility(input).eligible).toBe(true);
    production();
    expect(evaluateTrainingEligibility(input)).toEqual({ eligible: false, reason: "region_not_released" });
  });

  // Mutants: dropping either rule in the merge of #2013 and #2008 lets one of these messages into training.
  it("keeps the region rule and the Play preview rule side by side", () => {
    const preview = { ...input, origin: "play_preview" };
    expect(evaluateTrainingEligibility(preview)).toEqual({ eligible: false, reason: "play_preview_excluded" });
    production();
    expect(evaluateTrainingEligibility({ ...input, origin: null })).toEqual({ eligible: false, reason: "region_not_released" });
    expect(evaluateTrainingEligibility(preview).eligible).toBe(false);
  });
});
