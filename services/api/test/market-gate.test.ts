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
  closeChatCheckSwitches, hasUsConsent, LEGAL_FLAGS, marketOfTimeZone, releaseGatesEnforced, resolveMarket, US_UNDER_13_PAIRING_RELEASED,
  usConsentStepOn, usConsentText,
} from "../src/lib/marketGate.js";
import { filterAgentRules } from "../src/lib/ruleSync.js";
import { evaluateTrainingEligibility } from "../src/lib/trainingFeedback.js";
import { SIGNED_US_CONSENT_TEXT } from "../src/lib/usConsentText.js";
import { CONSENT_METHODS, familyRoutes } from "../src/routes/family.js";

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
    // US_CHILD_CONSENT_ENABLED only counts where the gates don't apply; "#1477 the consent step and the gate" proves it.
    const known = ["NODE_ENV", "OSRA_DEPLOYMENT_SCOPE", "US_CHILD_CONSENT_ENABLED"];
    expect([...gate.matchAll(/\benv\.(\w+)/g)].map((m) => m[1]).filter((v) => !known.includes(v!))).toEqual([]);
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

describe("#1372 child gate (E-06: date of birth and region manipulation)", () => {
  it.each([
    ["US child on the day before turning 13", "2013-12-24", US, "not_yet_available"],
    ["US child on the 13th birthday", "2013-12-23", US, null],
    ["US region with a changed time zone", "2014-06-15", family("US", "Asia/Dubai", "parent"), "not_yet_available"],
    ["region changed to OTHER, phone still in the US", "2014-06-15", family("OTHER", "America/New_York", "device"), "not_yet_available"],
    ["US child with no date of birth", null, US, "not_yet_available"],
    ["child with no date of birth outside the US", null, UAE, "not_yet_available"],
    ["a date that is not a date", "nonsense", UAE, "not_yet_available"],
    ["child under 13 outside the US", "2016-06-15", UAE, null],
    ["the day before the 18th birthday", "2008-12-24", UAE, null],
    ["the 18th birthday", "2008-12-23", UAE, "monitoring_ended"],
    ["date changed to an adult's", "1990-06-15", US, "monitoring_ended"],
  ])("%s", (_name, birth, signals, gate) => {
    expect(childGate(birth === null ? null : new Date(`${birth}T00:00:00Z`), signals, NOW, PROD)).toBe(gate);
  });

  // Mutants: read the UTC day; use the zone although only the column's default is there.
  it("a birthday starts at midnight in the family's own time zone", () => {
    const eighteen = new Date("2008-12-23T00:00:00Z");
    expect(childGate(eighteen, UAE, new Date("2026-12-22T19:59:59Z"), PROD)).toBeNull();
    expect(childGate(eighteen, UAE, new Date("2026-12-22T20:00:00Z"), PROD)).toBe("monitoring_ended");
    const thirteen = new Date("2013-12-23T00:00:00Z");
    expect(childGate(thirteen, US, new Date("2026-12-23T04:59:59Z"), PROD)).toBe("not_yet_available");
    expect(childGate(thirteen, US, new Date("2026-12-23T05:00:00Z"), PROD)).toBeNull();
  });

  it("without a known time zone the block opens last and protection ends first", () => {
    const thirteen = new Date("2013-12-23T00:00:00Z");
    expect(childGate(thirteen, family("US"), new Date("2026-12-23T11:59:59Z"), PROD)).toBe("not_yet_available");
    expect(childGate(thirteen, family("US"), new Date("2026-12-23T12:00:00Z"), PROD)).toBeNull();
    const eighteen = new Date("2008-12-23T00:00:00Z");
    expect(childGate(eighteen, family("OTHER"), new Date("2026-12-22T09:59:59Z"), PROD)).toBeNull();
    expect(childGate(eighteen, family("OTHER"), new Date("2026-12-22T10:00:00Z"), PROD)).toBe("monitoring_ended");
  });

  it("a child born on 29 February has the birthday on 1 March in other years", () => {
    const leap = new Date("2008-02-29T00:00:00Z");
    expect(childGate(leap, UAE, new Date("2026-02-28T12:00:00Z"), PROD)).toBeNull();
    expect(childGate(leap, UAE, new Date("2026-03-01T12:00:00Z"), PROD)).toBe("monitoring_ended");
  });

  it("closes processing even with valid consent, and still shows the parent that record", async () => {
    production();
    const consent = { id: "c1", childId: "child-1", jurisdiction: "US", revokedAt: null, expiresAt: null };
    prismaMock.consentRecord.findFirst.mockResolvedValue(consent);
    prismaMock.child.findUnique.mockResolvedValue({ birthDate: new Date(Date.UTC(new Date().getUTCFullYear() - 10, 5, 15)), family: US });
    expect(await checkActiveConsent("child-1", "US")).toMatchObject({ active: false, reason: "not_yet_available" });
    expect(await checkConsentRecord("child-1", "US")).toMatchObject({ active: true });
    prismaMock.child.findUnique.mockResolvedValue(null);
    expect((await checkActiveConsent("child-1", "US")).active).toBe(false);
    prismaMock.child.findUnique.mockResolvedValue({ birthDate: new Date(Date.UTC(new Date().getUTCFullYear() - 15, 5, 15)), family: US });
    expect((await checkActiveConsent("child-1", "US")).active).toBe(true);
  });
});

describe("#1477 the consent step and the gate", () => {
  const under10 = new Date(Date.UTC(new Date().getUTCFullYear() - 9, 0, 1));
  const staging = { NODE_ENV: "production", OSRA_DEPLOYMENT_SCOPE: "staging" };

  // The release constant and the signed text are the only way in production. Mutant: read the setting first.
  it("no setting opens it in production, not even for a stored consent", () => {
    expect(SIGNED_US_CONSENT_TEXT).toBeNull();
    const env = { ...PROD, US_CHILD_CONSENT_ENABLED: "1" };
    expect([usConsentStepOn(env), usConsentText(env)]).toEqual([false, null]);
    expect(childGate(under10, US, new Date(), env, true)).toBe("not_yet_available");
  });

  it("elsewhere the setting closes the child until the parent consents, and without it nothing changes", () => {
    const on = { ...staging, US_CHILD_CONSENT_ENABLED: "1" };
    expect(childGate(under10, US, new Date(), staging)).toBeNull();
    expect(childGate(under10, US, new Date(), on)).toBe("not_yet_available");
    expect(childGate(under10, US, new Date(), on, true)).toBeNull();
    expect(childGate(under10, UAE, new Date(), on)).toBeNull();
    expect(usConsentText(on)?.version).toMatch(/^placeholder/);
  });

  it("only the server's own method counts, while it is neither withdrawn nor expired", () => {
    const record = { method: "store_payment_notice", revokedAt: null, expiresAt: null };
    expect(hasUsConsent([record])).toBe(true);
    for (const over of [{ method: "checkbox_attestation" }, { method: "credit_card" }, { revokedAt: new Date() }, { expiresAt: new Date(0) }]) {
      expect(hasUsConsent([{ ...record, ...over }])).toBe(false);
    }
    expect(hasUsConsent(undefined)).toBe(false);
    expect(CONSENT_METHODS as readonly string[]).not.toContain(record.method); // no app can send it
  });
});

describe("#1372 a new date of birth on PATCH /children/:id", () => {
  const today = new Date();
  /** A child whose birthday is six months from now, so no row depends on the day the test runs. */
  const aged = (years: number) => new Date(Date.UTC(today.getUTCFullYear() - years - 1, today.getUTCMonth() + 6, 1));
  async function patchDate(storedDate: Date, newDate: Date, signals: typeof US) {
    production();
    const app = await buildApp(familyRoutes, "/v1/family");
    const row = { id: "child-1", familyId: "fam-1", birthYear: storedDate.getUTCFullYear(), birthDate: storedDate, family: signals };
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
      payload: { displayName: "Sara", birthDate: newDate.toISOString().slice(0, 10) },
    });
    await app.close();
    return res;
  }

  // Mutants: drop the check; or save the name and leave out only the date.
  it.each([
    ["an adult's date", 10, 40, UAE],
    ["the date of a child who has turned 18", 10, 18, UAE],
    ["a date under 13 in the US", 15, 12, US],
  ])("refuses %s, changes nothing, and the child stays open", async (_name, storedAge, newAge, signals) => {
    const res = await patchDate(aged(storedAge), aged(newAge), signals);
    expect(res.statusCode).toBe(409);
    expect(res.json()).toEqual({ error: "birth_date_closes_child", otherParents: false });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect((await checkActiveConsent("child-1", signals.region)).active).toBe(true);
  });

  it("does not open a closed US child with a new date", async () => {
    const res = await patchDate(aged(10), aged(15), US);
    expect(res.statusCode).toBe(428);
    expect(res.json()).toMatchObject({ error: "not_yet_available" });
    expect(prismaMock.child.update).not.toHaveBeenCalled();
    expect((await checkActiveConsent("child-1", "US")).active).toBe(false);
  });

  it("still saves an ordinary correction", async () => {
    expect((await patchDate(aged(10), aged(11), UAE)).statusCode).toBe(200);
    expect(prismaMock.child.update).toHaveBeenCalledWith({
      where: { id: "child-1" }, data: {
        displayName: "Sara", birthDate: aged(11), birthYear: aged(11).getUTCFullYear(),
        protectionEndConfirmedAt: null, protectionEndConfirmedBy: null,
      },
    });
  });
});

describe("#1372 AI learning", () => {
  const input = {
    aiConsentGranted: true, aiConsentTextVersion: "v1", childConsentActive: true, childJurisdiction: "OTHER",
    familyRegion: "OTHER", childBirthDate: new Date("2010-06-15T00:00:00Z"), messageText: "synthetic text", now: NOW,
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
