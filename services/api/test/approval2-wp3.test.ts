import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { approval2Routes } from "../src/routes/approval2.js";
import { meRoutes } from "../src/routes/me.js";
import {
  APPROVAL2_AWS_REGION,
  APPROVAL2_EN_NOTICE_HASH,
  APPROVAL2_EVENT_TYPE,
  APPROVAL2_NOTICE_VERSION,
  APPROVAL2_PURPOSES,
  APPROVAL2_RETENTION_POLICY,
  APPROVAL2_TRAINING_CATEGORIES,
  approval2CopyFor,
  canonicalApproval2NoticeText,
} from "../src/lib/approval2Copy.js";
import { effectiveApproval2State } from "../src/lib/approval2Consent.js";
import {
  TRAINING_INTAKE_PATH_AVAILABLE,
  evaluateApproval2ConsentDimensions,
  evaluateTrainingIntakeGate,
  verifyTrainingIntakeAtDb,
  type Approval2LedgerSnapshot,
  type TrainingIntakeDimensionInput,
} from "../src/lib/trainingIntakeGate.js";
import { buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("ioredis", async () => ({ Redis: (await import("./helpers.js")).MockRedis }));
vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});

/**
 * #1373 (Legal Pack WP3 — Server Half):
 * Independent Approval 2 verbatim Screen B copy, append-only ledger, 5 lifecycle states,
 * 6-dimension fail-closed training-intake gate (intake + pre-run), US C22 hard-OFF, and E-04
 * proof that no training intake path exists or can be created.
 *
 * Synthetic test data only. Every gate test states the mutant that breaks it (AGENTS.md §3).
 */

const PARENT = { sub: "parent-1", familyId: "fam-1", role: "parent" as const };
const UAE = { region: "OTHER", timezone: "Asia/Dubai", timezoneSource: "device" };
const NOW = new Date("2026-12-01T15:00:00.000Z");

function validSnapshot(overrides: Partial<Approval2LedgerSnapshot> = {}): Approval2LedgerSnapshot {
  return {
    consentId: "consent-uuid-1",
    eventType: APPROVAL2_EVENT_TYPE,
    parentId: "parent-1",
    childId: "child-1",
    state: "consented",
    noticeVersion: APPROVAL2_NOTICE_VERSION,
    noticeHash: APPROVAL2_EN_NOTICE_HASH,
    trainingCategories: [...APPROVAL2_TRAINING_CATEGORIES],
    purposes: [...APPROVAL2_PURPOSES],
    awsRegion: APPROVAL2_AWS_REGION,
    region: "AE",
    verificationStatus: "not_required",
    expiresAt: new Date("2027-12-01T15:00:00.000Z"),
    intakeStoppedAt: null,
    ...overrides,
  };
}

function validDimensionInput(
  overrides: Partial<TrainingIntakeDimensionInput> = {},
): TrainingIntakeDimensionInput {
  return {
    stage: "intake",
    accountId: "parent-1",
    accountActive: true,
    childId: "child-1",
    childFamilyMatchesAccount: true,
    childConsentActive: true,
    contentCategory: "concerning_alert_excerpts",
    purpose: "evaluate_test_benchmark",
    buildVersion: "android-1.9.0+45",
    region: "AE",
    approvedBuilds: ["android-1.9.0+45"],
    approvedRegions: ["AE"],
    legalHoldActive: false,
    unexpectedCapture: false,
    requiresParticipantAuthorization: false,
    participantAuthorized: false,
    requiresEnhancedVerification: false,
    record: validSnapshot(),
    now: NOW,
    ...overrides,
  };
}

beforeEach(() => {
  resetPrismaMock();
  vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true");
  prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...UAE });
  prismaMock.child.findUnique.mockResolvedValue({
    id: "child-1",
    familyId: "fam-1",
    displayName: "Sam",
    family: { region: "AE" },
  });
  prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", family: UAE });
  prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => unknown) => fn(prismaMock));
  prismaMock.$queryRaw.mockResolvedValue([{ id: "parent-1" }]);
  prismaMock.parentConsentEvent.findMany.mockResolvedValue([
    { purpose: "terms_privacy", action: "granted", textVersion: "signup-v1", createdAt: NOW },
  ]);
  prismaMock.approval2ConsentEvent.findFirst.mockResolvedValue(null);
  prismaMock.approval2ConsentEvent.findMany.mockResolvedValue([]);
  prismaMock.approval2ConsentEvent.create.mockImplementation(async ({ data }: { data: Record<string, unknown> }) => ({
    id: "a2-row-1",
    ...data,
  }));
  prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 0 });
});

afterEach(() => { vi.unstubAllEnvs(); });

describe("Schedule 3.4 Screen B verbatim copy & hash", () => {
  it("serves exact verbatim Screen B copy, unticked default, equal-weight buttons, and matching SHA-256", () => {
    // Mutant: alter any word in SCREEN_B_EN_SECTIONS or set defaultChecked=true.
    const copy = approval2CopyFor("en");
    expect(copy.noticeVersion).toBe("approval2-2026-12-24");
    expect(copy.eventType).toBe("approval2_ai_learning");
    expect(copy.defaultChecked).toBe(false);
    expect(copy.screenTitle).toBe("Optional Expanded AI Model Learning Consent — Approval 2");
    expect(copy.consentButton).toBe("I consent to optional AI model learning");
    expect(copy.declineButton).toBe("Decline AI model learning");
    expect(copy.withdrawalRoute).toContain("Settings → Privacy → AI Model Learning");
    expect(copy.withdrawalRoute).toContain("support@osratech.com");
    expect(copy.awsRegion).toBe("eu-central-1");
    expect(copy.retentionPolicy).toBe(APPROVAL2_RETENTION_POLICY);
    expect(copy.modelRightsDisclosed).toBe(true);

    const recomputed = createHash("sha256").update(canonicalApproval2NoticeText(), "utf8").digest("hex");
    expect(copy.noticeHash).toBe(recomputed);
    expect(copy.noticeHash).toMatch(/^[0-9a-f]{64}$/);
  });

  it("falls back to locale='en' for Arabic requests until Arabic Language Bureau approves Screen B", () => {
    // Mutant: return locale="ar" with English text or unapproved Arabic strings.
    const ar = approval2CopyFor("ar");
    const en = approval2CopyFor("en");
    expect(ar.locale).toBe("en");
    expect(ar.noticeHash).toBe(en.noticeHash);
    expect(ar.checkboxWording).toBe(en.checkboxWording);
  });
});

describe("Schedule 3.6 Approval 2 routes & append-only ledger", () => {
  it("GET /v1/me/consents/approval2 returns Screen B copy, null current state, and trainingIntakeAvailable=false", async () => {
    const app = await buildApp(approval2Routes, "/v1/me");
    const token = app.jwt.sign(PARENT);

    const res = await app.inject({
      method: "GET",
      url: "/v1/me/consents/approval2?locale=ar",
      headers: { authorization: `Bearer ${token}` },
    });
    expect(res.statusCode).toBe(200);
    expect(res.headers["cache-control"]).toBe("no-store");
    const body = res.json();
    expect(body.copy.locale).toBe("en");
    expect(body.copy.defaultChecked).toBe(false);
    expect(body.copy.consentButton).toBe("I consent to optional AI model learning");
    expect(body.copy.declineButton).toBe("Decline AI model learning");
    expect(body.current).toBeNull();
    expect(body.trainingIntakeAvailable).toBe(false);
  });

  it("enforces family isolation on childId across GET, POST, and history", async () => {
    // Mutant: omit child.familyId !== user.familyId check.
    prismaMock.child.findUnique.mockResolvedValue({ id: "other-child", familyId: "fam-other", displayName: "Sam" });
    const app = await buildApp(approval2Routes, "/v1/me");
    const token = app.jwt.sign(PARENT);

    const g = await app.inject({
      method: "GET",
      url: "/v1/me/consents/approval2?childId=other-child",
      headers: { authorization: `Bearer ${token}` },
    });
    expect(g.statusCode).toBe(404);

    const p = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "decline",
        noticeVersion: APPROVAL2_NOTICE_VERSION,
        childId: "other-child",
      },
    });
    expect(p.statusCode).toBe(404);

    const h = await app.inject({
      method: "GET",
      url: "/v1/me/consents/approval2/history?childId=other-child",
      headers: { authorization: `Bearer ${token}` },
    });
    expect(h.statusCode).toBe(404);
    expect(prismaMock.approval2ConsentEvent.create).not.toHaveBeenCalled();
  });

  it("refuses consent when checkbox is unticked, noticeVersion is outdated, or Approval 1 is missing", async () => {
    // Mutant: accept action="consent" without checkboxChecked===true or without Approval 1.
    const app = await buildApp(approval2Routes, "/v1/me");
    const token = app.jwt.sign(PARENT);

    const unticked = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "consent",
        noticeVersion: APPROVAL2_NOTICE_VERSION,
        checkboxChecked: false,
        surface: "post_approval1",
      },
    });
    expect(unticked.statusCode).toBe(400);
    expect(unticked.json().error).toBe("approval2_checkbox_required");

    const outdated = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "consent",
        noticeVersion: "approval2-stale",
        checkboxChecked: true,
        surface: "post_approval1",
      },
    });
    expect(outdated.statusCode).toBe(400);
    expect(outdated.json().error).toBe("approval2_notice_outdated");

    prismaMock.parentConsentEvent.findMany.mockResolvedValue([]);
    const noApproval1 = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "consent",
        noticeVersion: APPROVAL2_NOTICE_VERSION,
        revision: "none",
        checkboxChecked: true,
        surface: "post_approval1",
      },
    });
    expect(noApproval1.statusCode).toBe(409);
    expect(noApproval1.json().error).toBe("approval1_required");
    expect(prismaMock.approval2ConsentEvent.create).not.toHaveBeenCalled();
  });

  it("records separate eventType + consentId for a consent", async () => {
    const app = await buildApp(approval2Routes, "/v1/me");
    const token = app.jwt.sign(PARENT);

    const aeRes = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "consent",
        noticeVersion: APPROVAL2_NOTICE_VERSION,
        revision: "none",
        checkboxChecked: true,
        surface: "post_approval1",
      },
    });
    expect(aeRes.statusCode).toBe(201);
    const aeBody = aeRes.json();
    expect(aeBody.eventType).toBe("approval2_ai_learning");
    expect(aeBody.consentId).toMatch(/^[0-9a-f-]{36}$/);
    expect(aeBody.state).toBe("consented");
    expect(aeBody.noticeHash).toBe(APPROVAL2_EN_NOTICE_HASH);
    expect(aeBody.trainingIntakeAvailable).toBe(false);
    expect(prismaMock.parentConsentEvent.create).not.toHaveBeenCalled();
  });

  // Mutants: drop the US rule; drop the switch; drop the region's release; let the offer decide over a withdrawal too.
  it.each([
    ["a US family, also on the test server", "US", "true", "test"],
    ["the switch is off", "OTHER", "false", "test"],
    ["production, where the screen has no release", "OTHER", "true", "production"],
    ["the region is unknown", null, "true", "test"],
  ])("isn't offered and refuses a yes: %s. Declining and withdrawing still work", async (_name, region, visible, nodeEnv) => {
    const app = await buildApp(approval2Routes, "/v1/me");
    vi.stubEnv("NODE_ENV", nodeEnv);
    vi.stubEnv("OSRA_DEPLOYMENT_SCOPE", "");
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", visible);
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", ...UAE, region });
    prismaMock.parent.findUnique.mockResolvedValue({ id: "parent-1", familyId: "fam-1", role: "owner", family: { ...UAE, region } });
    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => unknown) => fn(prismaMock));
    prismaMock.$queryRaw.mockResolvedValue([{ id: "parent-1" }]);
    const headers = { authorization: `Bearer ${app.jwt.sign(PARENT)}` };
    const url = "/v1/me/consents/approval2";
    expect((await app.inject({ method: "GET", url, headers })).json().offered).toBe(false);
    const post = (action: string) => app.inject({
      method: "POST", url, headers, payload: { action, noticeVersion: APPROVAL2_NOTICE_VERSION, checkboxChecked: true },
    });
    const yes = await post("consent");
    expect([yes.statusCode, yes.json().error]).toEqual([409, "approval2_not_offered"]);
    expect(prismaMock.approval2ConsentEvent.create).not.toHaveBeenCalled();
    expect((await post("decline")).json().state).toBe("declined");
    expect((await post("withdraw")).json().state).toBe("withdrawn");
  });

  // Mutants: always null; report a withdrawn one; read the old yes as a yes to this text.
  it("an old yes to the retired box is named for turning off, and is no yes to this text", async () => {
    const app = await buildApp(async (instance) => {
      await instance.register(meRoutes);
      await instance.register(approval2Routes);
    }, "/v1/me");
    const headers = { authorization: `Bearer ${app.jwt.sign(PARENT)}` };
    const row = (action: string) => ({ purpose: "ai_improvement", action, textVersion: "signup-v1", createdAt: NOW });
    const get = async () => (await app.inject({ method: "GET", url: "/v1/me/consents/approval2?locale=ar", headers })).json();

    expect((await get()).earlierYes).toBeNull();
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([row("withdrawn"), row("granted")]);
    expect((await get()).earlierYes).toBeNull();
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([row("granted")]);
    const body = await get();
    expect(body.current?.effectiveState ?? null).toBeNull();

    // The version it names is the one the withdrawal accepts.
    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => unknown) => fn(prismaMock));
    prismaMock.$queryRaw.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue(row("granted"));
    const off = await app.inject({
      method: "PUT", url: "/v1/me/consents/ai_improvement", headers,
      payload: { granted: false, textVersion: body.earlierYes.textVersion, locale: "ar" },
    });
    expect([off.statusCode, off.json().granted]).toEqual([201, false]);
  });

  // The signed text is the published one. Mutant: change one word of any part.
  it("every sentence is on the published schedules page", () => {
    const html = readFileSync(join(import.meta.dirname, "../../../site/legal/schedules/index.html"), "utf8")
      .replace(/<[^>]+>/g, "").replaceAll("&amp;", "&").replace(/\s+/g, " ");
    const copy = approval2CopyFor("en");
    for (const part of [
      copy.screenTitle, copy.expandedNotice, copy.trainingContent, copy.purposes, copy.processingAndProviders, copy.deIdentification,
      copy.retentionAndModels, copy.otherPeopleAndLimitations, copy.checkboxWording, copy.consentButton, copy.declineButton, copy.withdrawalRoute,
    ]) expect(html).toContain(`“${part}”`);
  });

  it("withdrawal stamps intakeStoppedAt, reuses consentId, purges pending training samples, and never affects core Approval 1", async () => {
    // Mutant: skip purgeTrainingFeedbackForParent on withdraw or mutate parentConsentEvent.
    prismaMock.approval2ConsentEvent.findFirst.mockResolvedValue({ consentId: "existing-consent-uuid" });
    prismaMock.$queryRaw.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 3 });

    const app = await buildApp(async (instance) => {
      await instance.register(meRoutes);
      await instance.register(approval2Routes);
    }, "/v1/me");
    const token = app.jwt.sign(PARENT);

    const withdrawRes = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "withdraw",
        noticeVersion: APPROVAL2_NOTICE_VERSION,
        surface: "settings_privacy_ai_learning",
      },
    });
    expect(withdrawRes.statusCode).toBe(201);
    const wBody = withdrawRes.json();
    expect(wBody.state).toBe("withdrawn");
    expect(wBody.consentId).toBe("existing-consent-uuid");
    expect(wBody.intakeStoppedAt).toBeTruthy();
    // The record names the button the app shows for this, not the one for a first no.
    expect(prismaMock.approval2ConsentEvent.create.mock.calls[0]![0].data.buttonWording).toBe("Turn off AI model learning");
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({
      where: { parentId: "parent-1" },
    });
    expect(prismaMock.parentConsentEvent.create).not.toHaveBeenCalled();
    expect(prismaMock.consentRecord.updateMany).not.toHaveBeenCalled();

    // Core Approval 1 remains unaffected after Approval 2 decline/withdraw.
    const coreRes = await app.inject({
      method: "GET",
      url: "/v1/me/consents",
      headers: { authorization: `Bearer ${token}` },
    });
    expect(coreRes.statusCode).toBe(200);
    expect(coreRes.json().requiresAcceptance).toBe(false);
    expect(coreRes.json().purposes[0]).toMatchObject({ key: "terms_privacy", granted: true });
  });

  it("decline records state='declined' without requiring checkbox and never blocks core services", async () => {
    const app = await buildApp(approval2Routes, "/v1/me");
    const token = app.jwt.sign(PARENT);

    const res = await app.inject({
      method: "POST",
      url: "/v1/me/consents/approval2",
      headers: { authorization: `Bearer ${token}` },
      payload: {
        action: "decline",
        noticeVersion: APPROVAL2_NOTICE_VERSION,
        surface: "post_approval1",
      },
    });
    expect(res.statusCode).toBe(201);
    expect(res.json()).toMatchObject({
      eventType: "approval2_ai_learning",
      state: "declined",
      trainingIntakeAvailable: false,
    });
    expect(res.json().intakeStoppedAt).toBeTruthy();
    expect(prismaMock.parentConsentEvent.create).not.toHaveBeenCalled();
  });

  it("effectiveApproval2State marks past-expiry consented rows as expired", () => {
    // Mutant: ignore expiresAt in effectiveApproval2State.
    expect(
      effectiveApproval2State(
        { state: "consented", expiresAt: new Date("2026-11-30T00:00:00Z"), intakeStoppedAt: null },
        NOW,
      ),
    ).toBe("expired");
    expect(
      effectiveApproval2State(
        { state: "consented", expiresAt: new Date("2027-01-01T00:00:00Z"), intakeStoppedAt: null },
        NOW,
      ),
    ).toBe("consented");
  });
});

describe("Schedule 3.7 6-dimension fail-closed gate & E-04 no-intake-path proof", () => {
  it("E-04: TRAINING_INTAKE_PATH_AVAILABLE is false and evaluateTrainingIntakeGate ALWAYS fails closed at intake and pre_run", () => {
    // Mutant: set TRAINING_INTAKE_PATH_AVAILABLE = true or allow evaluateTrainingIntakeGate to return allowed=true.
    expect(TRAINING_INTAKE_PATH_AVAILABLE).toBe(false);

    // Even when all 6 synthetic dimensions are satisfied, BOTH stages fail closed with no_training_intake_path.
    for (const stage of ["intake", "pre_run"] as const) {
      const dims = evaluateApproval2ConsentDimensions(validDimensionInput({ stage }));
      expect(dims.eligible).toBe(true);

      const gate = evaluateTrainingIntakeGate(validDimensionInput({ stage }));
      expect(gate.allowed).toBe(false);
      expect(gate.stage).toBe(stage);
      expect(gate.reason).toBe("no_training_intake_path");
      expect(gate.checks).toEqual({
        account: true,
        child: true,
        category: true,
        purpose: true,
        build: true,
        region: true,
        intakePathAvailable: false,
      });
    }
  });

  it.each([
    ["missing record", { record: null }, "approval2_missing"],
    ["wrong event type (Approval 1 leakage)", { record: validSnapshot({ eventType: "terms_privacy" }) }, "approval2_invalid_event_type"],
    ["declined state", { record: validSnapshot({ state: "declined" }) }, "approval2_declined"],
    ["pending_verification state", { record: validSnapshot({ state: "pending_verification" }) }, "approval2_pending_verification"],
    ["withdrawn state", { record: validSnapshot({ state: "withdrawn" }) }, "approval2_withdrawn"],
    ["intakeStoppedAt stamped", { record: validSnapshot({ intakeStoppedAt: NOW }) }, "approval2_withdrawn"],
    ["explicit expired state", { record: validSnapshot({ state: "expired" }) }, "approval2_expired"],
    ["past expiresAt timestamp", { record: validSnapshot({ expiresAt: new Date("2026-11-30T00:00:00Z") }) }, "approval2_expired"],
    ["unknown state", { record: validSnapshot({ state: "assumed_yes" }) }, "approval2_invalid_state"],
    ["notice version mismatch", { record: validSnapshot({ noticeVersion: "old-v1" }) }, "approval2_notice_mismatch"],
    ["notice hash mismatch", { record: validSnapshot({ noticeHash: "0".repeat(64) }) }, "approval2_notice_mismatch"],
    ["inactive account", { accountActive: false }, "account_inactive"],
    ["account mismatch", { record: validSnapshot({ parentId: "parent-other" }) }, "account_mismatch"],
    ["child not in account family", { childFamilyMatchesAccount: false }, "child_missing"],
    ["child mismatch", { record: validSnapshot({ childId: "child-other" }) }, "child_mismatch"],
    ["inactive child monitoring consent", { childConsentActive: false }, "child_consent_inactive"],
    ["category not consented", { contentCategory: "unapproved_biometrics" }, "category_not_consented"],
    ["category missing from record", { record: validSnapshot({ trainingCategories: ["safety_labels_and_corrections"] }) }, "category_not_consented"],
    ["purpose not consented", { purpose: "behavioral_advertising" }, "purpose_not_consented"],
    ["purpose missing from record", { record: validSnapshot({ purposes: ["protect_security"] }) }, "purpose_not_consented"],
    ["build not in allowlist", { approvedBuilds: [] }, "build_not_approved"],
    ["US region hard-OFF even if in approvedRegions (C22)", { region: "US", approvedRegions: ["US"], record: validSnapshot({ region: "US" }) }, "region_us_c22_blocked"],
    ["US-CA region hard-OFF (C22)", { region: "US-CA", approvedRegions: ["US-CA"], record: validSnapshot({ region: "US-CA" }) }, "region_us_c22_blocked"],
    ["region mismatch vs record", { region: "GB", approvedRegions: ["GB"], record: validSnapshot({ region: "AE" }) }, "region_mismatch"],
    ["region not approved", { approvedRegions: [] }, "region_not_approved"],
    ["non-OSRA AWS region", { record: validSnapshot({ awsRegion: "us-east-1" }) }, "aws_region_mismatch"],
    ["enhanced/COPPA verification incomplete", { requiresEnhancedVerification: true, record: validSnapshot({ verificationStatus: "pending" }) }, "coppa_verification_incomplete"],
    ["legal hold excluded", { legalHoldActive: true }, "legal_hold_excluded"],
    ["unexpected capture excluded", { unexpectedCapture: true }, "unexpected_capture_excluded"],
    ["unauthorized third-party participant excluded", { requiresParticipantAuthorization: true, participantAuthorized: false }, "participant_authorization_missing"],
  ] as Array<[string, Partial<TrainingIntakeDimensionInput>, string]>)(
    "fails closed for %s (%s)",
    (_label, overrides, expectedReason) => {
      // Mutant: relax any of the 6 dimension checks or exclusion guards.
      for (const stage of ["intake", "pre_run"] as const) {
        const res = evaluateTrainingIntakeGate(validDimensionInput({ stage, ...overrides }));
        expect(res.allowed).toBe(false);
        expect(res.reason).toBe(expectedReason);
      }
    },
  );

  it("DB-backed verifyTrainingIntakeAtDb never reads ParentConsentEvent and respects child-scoped withdrawal over account-level consent", async () => {
    // Mutant: fall back to ParentConsentEvent (Approval 1) or ignore child-scoped withdrawal row.
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-1",
      childId: "child-1",
      jurisdiction: "AE",
      revokedAt: null,
      expiresAt: null,
    });
    // Child-scoped row is withdrawn while account-level would have been consented.
    prismaMock.approval2ConsentEvent.findFirst.mockResolvedValueOnce(
      validSnapshot({ state: "withdrawn", intakeStoppedAt: NOW }),
    );

    const withdrawnDecision = await verifyTrainingIntakeAtDb({
      stage: "pre_run",
      parentId: "parent-1",
      childId: "child-1",
      contentCategory: "concerning_alert_excerpts",
      purpose: "evaluate_test_benchmark",
      buildVersion: "android-1.9.0+45",
      region: "AE",
      approvedBuilds: ["android-1.9.0+45"],
      approvedRegions: ["AE"],
      now: NOW,
    });
    expect(withdrawnDecision.allowed).toBe(false);
    expect(withdrawnDecision.reason).toBe("approval2_withdrawn");
    expect(prismaMock.parentConsentEvent.findMany).not.toHaveBeenCalled();
    expect(prismaMock.parentConsentEvent.findFirst).not.toHaveBeenCalled();

    // Even with a valid DB consented record, E-04 still blocks with no_training_intake_path.
    prismaMock.approval2ConsentEvent.findFirst.mockResolvedValueOnce(validSnapshot());
    const e04Decision = await verifyTrainingIntakeAtDb({
      stage: "intake",
      parentId: "parent-1",
      childId: "child-1",
      contentCategory: "concerning_alert_excerpts",
      purpose: "evaluate_test_benchmark",
      buildVersion: "android-1.9.0+45",
      region: "AE",
      approvedBuilds: ["android-1.9.0+45"],
      approvedRegions: ["AE"],
      now: NOW,
    });
    expect(e04Decision.allowed).toBe(false);
    expect(e04Decision.reason).toBe("no_training_intake_path");
    expect(prismaMock.parentConsentEvent.findMany).not.toHaveBeenCalled();
  });
});
