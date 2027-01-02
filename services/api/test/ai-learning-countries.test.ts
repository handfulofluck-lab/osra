import { beforeEach, afterEach, describe, expect, it, vi } from "vitest";
import { prismaMock, resetPrismaMock, buildApp, authHeader } from "./helpers.js";

vi.mock("../src/db.js", async () => ({ prisma: (await import("./helpers.js")).prismaMock }));
vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));

import { runMonthlyTrainingBatch } from "../src/jobs/trainingFeedbackBatch.js";
import { APPROVAL2_NOTICE_VERSION } from "../src/lib/approval2Copy.js";
import { chooseFamilyTimeZone } from "../src/lib/familyTimeZone.js";
import { AI_LEARNING_MARKETS, aiLearningCountryOpen, type MarketSignals } from "../src/lib/marketGate.js";
import { decryptSnippet, encryptSnippet } from "../src/lib/snippetVault.js";
import { syncTrainingFeedbackSample } from "../src/lib/trainingFeedback.js";
import { approval2Routes } from "../src/routes/approval2.js";
import { consentCopyRoutes } from "../src/routes/consentCopy.js";
import { approvalsBy } from "./approval2-row.js";

/**
 * Karim, 1 Jan 2027: no data of a family in the US, the EU or the UK is ever used to train or test OSRA's AI. One function
 * decides the country; these rows ask it through every place that offers, saves, stores or exports. Mutant for each
 * block: leave the country check out at that one place.
 */
const at = (region: string | null, timezone: string, timezoneSource = "device"): MarketSignals => ({ region, timezone, timezoneSource });
const PLACES: Array<[string, MarketSignals, boolean]> = [
  ["the Emirates", at("OTHER", "Asia/Dubai"), true],
  ["Pakistan", at("OTHER", "Asia/Karachi"), true],
  ["the US", at("US", "America/New_York"), false],
  ["the EU", at("EU", "Europe/Paris"), false],
  ["the UK", at("UK", "Europe/London"), false],
  ["region elsewhere, clock in the US", at("OTHER", "America/Chicago"), false],
  ["region elsewhere, clock in the EU", at("OTHER", "Indian/Reunion"), false],
  ["region elsewhere, clock in the UK", at("OTHER", "Europe/London"), false],
  ["region EU, clock elsewhere", at("EU", "Asia/Dubai"), false],
  ["region UK, clock elsewhere", at("UK", "Asia/Karachi"), false],
  ["region US, clock elsewhere", at("US", "Asia/Dubai"), false],
  ["a clock nobody has set", at("OTHER", "UTC", "default"), false],
  ["a clock that names no place", at("OTHER", "UTC"), false],
  ["no region", at(null, "Asia/Dubai"), false],
];
const consentRow = (jurisdiction: string | null | undefined) => ({
  id: "cr-1", childId: "child-1", method: "sms_plus", jurisdiction, grantedAt: new Date(), expiresAt: null, revokedAt: null,
});

beforeEach(() => {
  resetPrismaMock();
  vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true");
  prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => fn(prismaMock));
  prismaMock.$queryRaw.mockResolvedValue([{ id: "parent-1" }]);
  prismaMock.parentConsentEvent.findMany.mockResolvedValue([{ purpose: "terms_privacy", action: "granted", createdAt: new Date() }]);
  prismaMock.approval2ConsentEvent.create.mockImplementation(async ({ data }: { data: object }) => ({ id: "a2-new", ...data }));
  prismaMock.child.findMany.mockResolvedValue([{ displayName: "Lina" }]);
  prismaMock.child.findUnique.mockResolvedValue({ birthDate: new Date("2010-06-15T00:00:00Z") });
  prismaMock.parent.findMany.mockResolvedValue([{ displayName: "Dana Example" }]);
});
afterEach(() => vi.unstubAllEnvs());

const vote = (contact = "Zaid") => ({
  socialEventId: "ev-1", parentId: "parent-1", childId: "child-1", familyId: "fam-1", verdict: "concerning" as const,
  previewCipher: encryptSnippet("Zaid says Lina and dana are silly, call 0501234567"), contact, app: "whatsapp", concernTypes: [],
  modelVersion: null, lang: null, topCategory: null, topScore: null, cutoff: null, path: null, severity: null,
  childBirthDate: new Date("2010-06-15T00:00:00Z"),
});

describe.each(PLACES)("AI learning for a family in %s", (_name, family, open) => {
  beforeEach(() => {
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...family, children: [] });
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", family });
    // A yes that is somehow there, for this very region: the country has to refuse by itself.
    prismaMock.approval2ConsentEvent.findFirst.mockImplementation(approvalsBy(() => ({ region: family.region })));
    prismaMock.consentRecord.findFirst.mockResolvedValue(consentRow(family.region));
  });

  it("1. offers the screen", async () => {
    const app = await buildApp(approval2Routes, "/v1/me");
    expect((await app.inject({ method: "GET", url: "/v1/me/consents/approval2", headers: authHeader(app) })).json().offered).toBe(open);
  });

  it("2. saves a yes, and a no everywhere, from an older text and with the switch off", async () => {
    const app = await buildApp(approval2Routes, "/v1/me");
    const post = (action: string, noticeVersion: string) => app.inject({
      method: "POST", url: "/v1/me/consents/approval2", headers: authHeader(app), payload: { action, noticeVersion, checkboxChecked: true, revision: "none" },
    });
    const yes = await post("consent", APPROVAL2_NOTICE_VERSION);
    expect([yes.statusCode, yes.json().error]).toEqual(open ? [201, undefined] : [409, "approval2_not_offered"]);
    expect(prismaMock.approval2ConsentEvent.create).toHaveBeenCalledTimes(open ? 1 : 0);

    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false");
    for (const [action, state] of [["withdraw", "withdrawn"], ["decline", "declined"]]) {
      prismaMock.trainingFeedbackSample.deleteMany.mockClear();
      expect((await post(action!, "an-older-text")).json().state).toBe(state);
      expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { parentId: "parent-1" } });
    }
  });

  it("3. stores a message, without the names", async () => {
    const result = await syncTrainingFeedbackSample(vote());
    expect(result.stored).toBe(open);
    if (!open) expect(result).toMatchObject({ reason: ["US", null].includes(family.region!) ? "ai_consent_not_granted" : "country_closed" });
    expect(prismaMock.trainingFeedbackSample.upsert).toHaveBeenCalledTimes(open ? 1 : 0);
    if (!open) return expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { socialEventId: "ev-1", parentId: "parent-1" } });
    const { create } = prismaMock.trainingFeedbackSample.upsert.mock.calls[0]![0];
    expect(decryptSnippet(create.messageCipher)).toBe("[NAME] says [NAME] and [NAME] are silly, call [PHONE]");
    expect(JSON.stringify(create)).not.toMatch(/zaid|lina|dana/i);
  });

  it("4. goes into the monthly batch, and is deleted there when the country is closed", async () => {
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([{
      ...vote(), id: "s-1", messageCipher: encryptSnippet("made up"), consentTextVersion: "v1", socialEvent: { origin: null },
      child: { birthDate: new Date("2010-06-15T00:00:00Z"), family },
    }]);
    const run = { monthKey: "2027-01", minVotes: 1, now: new Date("2027-02-01T03:00:00Z") };
    expect(await runMonthlyTrainingBatch({ ...run, dryRun: true })).toMatchObject({ eligibleCount: open ? 1 : 0, excludedCount: open ? 0 : 1 });
    expect(prismaMock.trainingFeedbackSample.deleteMany).not.toHaveBeenCalled();
    prismaMock.trainingFeedbackSample.updateMany.mockResolvedValue({ count: 1 });
    const write = vi.fn(async () => ({ uri: "made-up" }));
    await runMonthlyTrainingBatch({ ...run, writer: { write } });
    expect(write).toHaveBeenCalledTimes(open ? 1 : 0);
    if (open) expect(prismaMock.trainingFeedbackSample.deleteMany).not.toHaveBeenCalled();
    else expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { id: { in: ["s-1"] } } });
  });

  it("5. keeps the stored rows of a family that moves there", async () => {
    if (family.timezoneSource !== "device") return; // nobody can choose the default
    prismaMock.family.findUnique.mockResolvedValue({ ...at(family.region as string, "Asia/Dubai"), children: [] });
    prismaMock.family.update.mockResolvedValue({ id: "fam-1", ...family });
    await chooseFamilyTimeZone({ familyId: "fam-1", parentId: "parent-1", timezone: family.timezone! });
    if (open) expect(prismaMock.trainingFeedbackSample.deleteMany).not.toHaveBeenCalled();
    else expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { familyId: "fam-1" } });
  });
});

describe("AI learning, what no setting changes", () => {
  it("has only the two open markets in the list, and none of the environment opens another", () => {
    expect(AI_LEARNING_MARKETS).toEqual(["OTHER", "PK"]);
    expect(Object.isFrozen(AI_LEARNING_MARKETS)).toBe(true);
    for (const scope of ["staging", "loadtest", ""]) {
      vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", scope);
      for (const [name, family, open] of PLACES) expect(aiLearningCountryOpen(family), name).toBe(open);
    }
    expect(aiLearningCountryOpen(null)).toBe(false);
  });

  it("closes for a child whose consent was given for a closed or an unknown place", () => {
    const dubai = at("OTHER", "Asia/Dubai");
    for (const place of ["US", "EU", "UK", "eu ", "", null, undefined, "somewhere"]) expect(aiLearningCountryOpen(dubai, [place]), String(place)).toBe(false);
    expect(aiLearningCountryOpen(dubai, ["OTHER"])).toBe(true);
  });

  it("asks for the country again before the row is written: a move in between stores nothing", async () => {
    prismaMock.consentRecord.findFirst.mockResolvedValue(consentRow("OTHER"));
    prismaMock.approval2ConsentEvent.findFirst.mockImplementation(approvalsBy());
    prismaMock.family.findUnique.mockResolvedValueOnce(at("OTHER", "Asia/Dubai")).mockResolvedValue(at("OTHER", "Europe/Paris"));
    expect(await syncTrainingFeedbackSample(vote())).toEqual({ stored: false, reason: "country_closed" });
    expect(prismaMock.trainingFeedbackSample.upsert).not.toHaveBeenCalled();
  });

  it.each([["corrected to under 13", { birthDate: new Date("2016-06-15T00:00:00Z") }], ["gone", null]])(
    "asks for the date of birth again before the row is written: %s", async (_case, child) => {
      prismaMock.consentRecord.findFirst.mockResolvedValue(consentRow("OTHER"));
      prismaMock.approval2ConsentEvent.findFirst.mockImplementation(approvalsBy());
      prismaMock.family.findUnique.mockResolvedValue(at("OTHER", "Asia/Dubai"));
      prismaMock.child.findUnique.mockResolvedValue(child);
      expect(await syncTrainingFeedbackSample(vote())).toEqual({ stored: false, reason: "under_13_excluded" });
      expect(prismaMock.trainingFeedbackSample.upsert).not.toHaveBeenCalled();
    });

  // Mutant: take every parent's yes. A co-parent can still say no.
  it.each(["co-parent", "viewer", undefined])("takes a yes only from the owner: %s", async (role) => {
    const family = at("OTHER", "Asia/Dubai");
    prismaMock.family.findUnique.mockResolvedValue(family);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role, family });
    const app = await buildApp(approval2Routes, "/v1/me");
    const url = "/v1/me/consents/approval2";
    expect((await app.inject({ method: "GET", url, headers: authHeader(app) })).json().offered).toBe(false);
    const post = (action: string) => app.inject({
      method: "POST", url, headers: authHeader(app), payload: { action, noticeVersion: APPROVAL2_NOTICE_VERSION, checkboxChecked: true },
    });
    expect((await post("consent")).json()).toEqual({ error: "approval2_not_offered" });
    expect((await post("decline")).json().state).toBe("declined");
  });

  // The box may open long before collecting does. Mutants: note every yes the same way; store on a waiting yes.
  it("notes a yes as waiting while nothing is collected, and stores nothing on it", async () => {
    const gate = await import("../src/lib/marketGate.js");
    const family = at("OTHER", "Asia/Dubai");
    prismaMock.family.findUnique.mockResolvedValue(family);
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", family });
    prismaMock.consentRecord.findFirst.mockResolvedValue(consentRow("OTHER"));
    const app = await buildApp(approval2Routes, "/v1/me");
    const url = "/v1/me/consents/approval2";
    const yes = async () => {
      expect((await app.inject({
        method: "POST", url, headers: authHeader(app), payload: { action: "consent", noticeVersion: APPROVAL2_NOTICE_VERSION, checkboxChecked: true, revision: "none" },
      })).statusCode).toBe(201);
      return prismaMock.approval2ConsentEvent.create.mock.lastCall![0].data;
    };
    expect(await yes()).toMatchObject({ state: "consented", verificationStatus: "not_required" });
    const closed = vi.spyOn(gate, "aiLearningCollectionReleased").mockReturnValue(false);
    try {
      const waiting = await yes();
      expect(waiting).toMatchObject({ state: "consented", verificationStatus: "pending_release" });
      expect((await app.inject({ method: "GET", url, headers: authHeader(app) })).json()).toMatchObject({ offered: true, collecting: false });
      prismaMock.approval2ConsentEvent.findFirst.mockImplementation(approvalsBy(() => ({ verificationStatus: waiting.verificationStatus })));
      expect(await syncTrainingFeedbackSample(vote())).toEqual({ stored: false, reason: "collection_not_released" });
    } finally {
      closed.mockRestore();
    }
    expect((await syncTrainingFeedbackSample(vote())).stored).toBe(true);
  });

  // A date of birth can be corrected after the vote. Mutants: export it; leave the row stored.
  it("deletes a stored message in the monthly batch when the child turns out to be under 13", async () => {
    prismaMock.consentRecord.findFirst.mockResolvedValue(consentRow("OTHER"));
    prismaMock.approval2ConsentEvent.findFirst.mockImplementation(approvalsBy());
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([{
      ...vote(), id: "s-young", messageCipher: encryptSnippet("made up"), consentTextVersion: "v1", socialEvent: { origin: null },
      child: { birthDate: new Date("2016-06-15T00:00:00Z"), family: at("OTHER", "Asia/Dubai") },
    }]);
    const write = vi.fn(async () => ({ uri: "made-up" }));
    await runMonthlyTrainingBatch({ monthKey: "2027-01", minVotes: 1, now: new Date("2027-02-01T03:00:00Z"), writer: { write } });
    expect(write).not.toHaveBeenCalled();
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { id: { in: ["s-young"] } } });
  });

  it("never shows the box in the public sign-up text", async () => {
    const app = await buildApp(consentCopyRoutes, "/v1");
    expect((await app.inject({ method: "GET", url: "/v1/consent-copy" })).json().purposes).toHaveLength(1);
  });
});
