import { createHash } from "node:crypto";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { authRoutes } from "../src/routes/auth.js";
import { consentCopyRoutes } from "../src/routes/consentCopy.js";
import { meRoutes } from "../src/routes/me.js";
import { consentCopyFor } from "../src/lib/consentCopy.js";
import { authHeader, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

/**
 * #1371 (WP1 / M1 server): Approval 1 copy contract, additive ledger fields, and re-accept.
 *
 * Verbatim English Schedule 3.3 strings from `docs/legal/final/OSRA-FINAL-PRODUCTION-IMPLEMENTATION-PACK.md`
 * (FINAL-2026-11-29, SHA-256 `3e73a685c332b5ebddea9fcd5417effaa55793aec70a0a125e08abc8027ac762`).
 */
const APPROVAL1_VERSION = "FINAL-2026-11-29";
const FINAL_PACK_SHA256 = "3e73a685c332b5ebddea9fcd5417effaa55793aec70a0a125e08abc8027ac762";

const VERBATIM_TITLE_EN = "Required Service and Safety Processing Acceptance";
const VERBATIM_NOTICE_EN =
  "To create and use an OSRA account, you must accept the Terms of Use and acknowledge the Privacy Policy. This Approval 1 covers the core processing needed to provide, secure and support your selected service. It does not consent to AI model learning. Location, Chat Check and other optional features have separate notices and permissions. AI model learning has a separate optional Approval 2 that you may decline without losing unrelated core services.";
const VERBATIM_CHECKBOX_EN =
  "I accept the Terms of Use, acknowledge the Privacy Policy and confirm that I am legally an adult and have current lawful authority for each child and device I add. I authorize the disclosed core service and safety processing. I understand that this Approval 1 does not authorize AI model learning.";
const VERBATIM_ACCEPT_EN = "Accept and continue";

const sha256 = (text: string) => createHash("sha256").update(text, "utf8").digest("hex");

function registerBody(overrides: Record<string, unknown> = {}) {
  return {
    email: "approval1-parent@example.com",
    password: "CorrectHorseBatteryStaple!2026",
    displayName: "Parent A",
    familyName: "Family A",
    region: "EU",
    consents: {
      termsPrivacy: true,
      textVersion: APPROVAL1_VERSION,
      locale: "en",
    },
    ...overrides,
  };
}

describe("M1 / #1371 Approval 1 server contract", () => {
  let copyApp: Awaited<ReturnType<typeof buildApp>>;
  let authApp: Awaited<ReturnType<typeof buildApp>>;
  let meApp: Awaited<ReturnType<typeof buildApp>>;

  beforeEach(async () => {
    resetPrismaMock();
    vi.unstubAllEnvs();
    prismaMock.parent.findUnique.mockResolvedValue(null);
    prismaMock.family.create.mockResolvedValue({ id: "fam-1" });
    prismaMock.family.findUnique.mockResolvedValue({ id: "fam-1", region: "UK" });
    prismaMock.parent.create.mockResolvedValue({ id: "parent-1", familyId: "fam-1" });
    prismaMock.parentConsentEvent.create.mockResolvedValue({ id: "pce-1" });
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([]);
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue(null);
    prismaMock.emailVerificationToken.create.mockResolvedValue({ id: "evt-1" });
    prismaMock.emailVerificationToken.deleteMany.mockResolvedValue({ count: 0 });
    copyApp = await buildApp(consentCopyRoutes, "/v1");
    authApp = await buildApp(authRoutes, "/v1/auth");
    meApp = await buildApp(meRoutes, "/v1/me");
  });

  afterEach(() => {
    vi.unstubAllEnvs();
  });

  const writtenRows = () =>
    (prismaMock.parentConsentEvent.create.mock.calls as Array<[{ data: Record<string, unknown> }]>).map(([arg]) => arg.data);

  it("flag off (default): omits the approval1 key completely so legacy signup-v1 stays active", async () => {
    // Mutant: serialize `approval1: null` when disabled -> K31's `json.containsKey('approval1')` treats it as broken pack;
    // `"approval1" in body` catches it immediately.
    vi.stubEnv("CONSENT_APPROVAL1_ENABLED", "false");
    const pub = (await copyApp.inject({ method: "GET", url: "/v1/consent-copy?locale=en" })).json();
    expect(pub.textVersion).toBe("signup-v1");
    expect("approval1" in pub).toBe(false);

    const me = (await meApp.inject({ method: "GET", url: "/v1/me/consents?locale=en", headers: authHeader(meApp) })).json();
    expect("approval1" in me).toBe(false);
  });

  it("flag on: GET /v1/consent-copy?locale=en serves verbatim Schedule 3.3 Approval 1 with document labels, hrefs, versions and hashes", async () => {
    // Mutant: alter any verbatim Screen A string, drop `documents.coreDataFlow.label`, or mismatch `textHash`
    // between `approval1` and `purposes[0]` -> assertions below fail.
    vi.stubEnv("CONSENT_APPROVAL1_ENABLED", "true");
    const res = await copyApp.inject({ method: "GET", url: "/v1/consent-copy?locale=en" });
    expect(res.statusCode).toBe(200);
    expect(res.headers["cache-control"]).toBe("no-store");

    const body = res.json();
    expect(body.textVersion).toBe(APPROVAL1_VERSION);
    expect(body.locale).toBe("en");
    expect(body.approval1).toBeDefined();
    expect(body.approval1).toMatchObject({
      textVersion: APPROVAL1_VERSION,
      locale: "en",
      title: VERBATIM_TITLE_EN,
      notice: VERBATIM_NOTICE_EN,
      checkboxLabel: VERBATIM_CHECKBOX_EN,
      acceptLabel: VERBATIM_ACCEPT_EN,
      documents: {
        terms: {
          label: "Terms of Use",
          href: "https://osratech.com/terms",
          version: APPROVAL1_VERSION,
          sha256: FINAL_PACK_SHA256,
        },
        privacy: {
          label: "Privacy Policy",
          href: "https://osratech.com/privacy",
          version: APPROVAL1_VERSION,
          sha256: FINAL_PACK_SHA256,
        },
        coreDataFlow: {
          label: "Core data-flow notice",
          href: "https://osratech.com/privacy#data-flow",
          version: APPROVAL1_VERSION,
          sha256: FINAL_PACK_SHA256,
        },
      },
    });
    expect(body.approval1.textHash).toMatch(/^[0-9a-f]{64}$/);
    expect(body.approval1.textHash).toBe(body.purposes[0].textHash);
    // Optional billing entry and addendum are omitted when no billing applies.
    expect("billing" in body.approval1.documents).toBe(false);
    expect("billingAddendum" in body.approval1).toBe(false);
  });

  it("flag on: ?locale=ar serves effective locale 'en' with English hash until Bureau-approved Approval 1 Arabic exists", async () => {
    // Mutant: report `approval1.locale = "ar"` while serving English text -> locale and hash would disagree.
    vi.stubEnv("CONSENT_APPROVAL1_ENABLED", "true");
    const en = (await copyApp.inject({ method: "GET", url: "/v1/consent-copy?locale=en" })).json();
    const ar = (await copyApp.inject({ method: "GET", url: "/v1/consent-copy?locale=ar" })).json();
    expect(ar.locale).toBe("en");
    expect(ar.approval1.locale).toBe("en");
    expect(ar.approval1.textHash).toBe(en.approval1.textHash);
    expect(ar.approval1.title).toBe(VERBATIM_TITLE_EN);
  });

  it("flag on: POST /v1/auth/register rejects signup-v1 and records full Approval 1 ledger fields at FINAL-2026-11-29", async () => {
    // Mutant: accept `signup-v1` while Approval 1 is enabled, omit `eventType`/`documentHashes`/`region`,
    // or falsify `authEvent: "authenticated_session"` before email verification -> assertions below fail.
    vi.stubEnv("CONSENT_APPROVAL1_ENABLED", "true");

    const stale = await authApp.inject({
      method: "POST",
      url: "/v1/auth/register",
      payload: registerBody({ consents: { termsPrivacy: true, textVersion: "signup-v1", locale: "en" } }),
    });
    expect(stale.statusCode).toBe(400);
    expect(stale.json().error).toBe("consent_text_outdated");
    expect(prismaMock.parent.create).not.toHaveBeenCalled();

    const ok = await authApp.inject({
      method: "POST",
      url: "/v1/auth/register",
      payload: registerBody(),
    });
    expect(ok.statusCode).toBe(202);
    const served = consentCopyFor("en");
    const rows = writtenRows();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      parentId: "parent-1",
      purpose: "terms_privacy",
      action: "granted",
      eventType: "approval_1",
      textVersion: APPROVAL1_VERSION,
      documentVersion: `terms:${APPROVAL1_VERSION},privacy:${APPROVAL1_VERSION},coreDataFlow:${APPROVAL1_VERSION}`,
      locale: "en",
      textHash: served.approval1!.textHash,
      surface: "app_signup",
      authEvent: "registration_unverified_email",
      authorityConfirmed: true,
      region: "EU",
      documentHashes: served.approval1!.documents,
    });
    expect(typeof rows[0].exactWording).toBe("string");
    expect(String(rows[0].exactWording)).toContain(VERBATIM_TITLE_EN);
    expect(String(rows[0].exactWording)).toContain(VERBATIM_CHECKBOX_EN);
    expect(sha256(String(rows[0].exactWording))).toBe(served.approval1!.textHash);
  });

  it("flag on: existing signup-v1 parent gets requiresAcceptance=true + approval1 block, re-accept appends approval_1 and never creates Approval 2", async () => {
    // Mutant: check `requiresAcceptance` against hardcoded `signup-v1`, omit `approval1` on `/v1/me/consents`,
    // write wrong `authEvent`/`surface`, or create an `ai_improvement` row -> assertions below fail.
    vi.stubEnv("CONSENT_APPROVAL1_ENABLED", "true");
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false");

    const priorRow = {
      purpose: "terms_privacy",
      action: "granted",
      textVersion: "signup-v1",
      locale: "en",
      surface: "app_signup",
      createdAt: new Date("2026-11-17T06:00:00Z"),
    };
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([priorRow]);

    const before = (await meApp.inject({ method: "GET", url: "/v1/me/consents?locale=en", headers: authHeader(meApp) })).json();
    expect(before.requiresAcceptance).toBe(true);
    expect(before.approval1).toBeDefined();
    expect(before.approval1.textVersion).toBe(APPROVAL1_VERSION);
    expect(before.purposes.map((p: { key: string }) => p.key)).toEqual(["terms_privacy"]);

    // Stale re-accept with signup-v1 is refused.
    const stalePut = await meApp.inject({
      method: "PUT",
      url: "/v1/me/consents/terms_privacy",
      headers: authHeader(meApp),
      payload: { granted: true, textVersion: "signup-v1", locale: "en" },
    });
    expect(stalePut.statusCode).toBe(400);
    expect(stalePut.json().error).toBe("consent_text_outdated");
    expect(prismaMock.parentConsentEvent.create).not.toHaveBeenCalled();

    // Valid re-accept at FINAL-2026-11-29 appends a new row (prior row untouched) with authenticated_session provenance.
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({
      action: "granted",
      textVersion: "signup-v1",
      locale: "en",
    });
    const accepted = await meApp.inject({
      method: "PUT",
      url: "/v1/me/consents/terms_privacy",
      headers: authHeader(meApp),
      payload: { granted: true, textVersion: APPROVAL1_VERSION, locale: "en" },
    });
    expect(accepted.statusCode).toBe(201);
    expect(accepted.json()).toEqual({
      purpose: "terms_privacy",
      granted: true,
      textVersion: APPROVAL1_VERSION,
      recorded: true,
    });
    const rows = writtenRows();
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      parentId: "parent-1",
      purpose: "terms_privacy",
      action: "granted",
      eventType: "approval_1",
      textVersion: APPROVAL1_VERSION,
      locale: "en",
      surface: "app_reaccept",
      authEvent: "authenticated_session",
      authorityConfirmed: true,
      region: "UK",
    });
    expect(prismaMock.parentConsentEvent.deleteMany).not.toHaveBeenCalled();
    expect(prismaMock.parentConsentEvent.update).not.toHaveBeenCalled();

    // After re-accept, requiresAcceptance flips to false and an identical repeat is a 200 no-op.
    const newRow = {
      purpose: "terms_privacy",
      action: "granted",
      textVersion: APPROVAL1_VERSION,
      locale: "en",
      surface: "app_reaccept",
      createdAt: new Date("2026-12-01T14:30:00Z"),
    };
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([newRow, priorRow]);
    const after = (await meApp.inject({ method: "GET", url: "/v1/me/consents?locale=en", headers: authHeader(meApp) })).json();
    expect(after.requiresAcceptance).toBe(false);

    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({
      action: "granted",
      textVersion: APPROVAL1_VERSION,
      locale: "en",
    });
    const repeat = await meApp.inject({
      method: "PUT",
      url: "/v1/me/consents/terms_privacy",
      headers: authHeader(meApp),
      payload: { granted: true, textVersion: APPROVAL1_VERSION, locale: "en" },
    });
    expect(repeat.statusCode).toBe(200);
    expect(repeat.json().recorded).toBe(false);
    expect(writtenRows()).toHaveLength(1);
  });

  it("flag on: Approval 1 never unlocks parked Approval 2 (ai_improvement) and still refuses terms withdrawal", async () => {
    // Mutant: treat CONSENT_APPROVAL1_ENABLED as enabling ai_improvement, or permit terms withdrawal -> fails below.
    vi.stubEnv("CONSENT_APPROVAL1_ENABLED", "true");
    vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false");

    const regAi = await authApp.inject({
      method: "POST",
      url: "/v1/auth/register",
      payload: registerBody({
        consents: { termsPrivacy: true, textVersion: APPROVAL1_VERSION, locale: "en", aiImprovement: true },
      }),
    });
    expect(regAi.statusCode).toBe(400);
    expect(regAi.json().error).toBe("consent_purpose_not_offered");

    const putAi = await meApp.inject({
      method: "PUT",
      url: "/v1/me/consents/ai_improvement",
      headers: authHeader(meApp),
      payload: { granted: true, textVersion: APPROVAL1_VERSION, locale: "en" },
    });
    expect(putAi.statusCode).toBe(400);
    expect(putAi.json().error).toBe("consent_purpose_not_offered");

    const withdrawTerms = await meApp.inject({
      method: "PUT",
      url: "/v1/me/consents/terms_privacy",
      headers: authHeader(meApp),
      payload: { granted: false, textVersion: APPROVAL1_VERSION, locale: "en" },
    });
    expect(withdrawTerms.statusCode).toBe(400);
    expect(withdrawTerms.json().error).toBe("terms_withdrawal_is_account_deletion");
    expect(prismaMock.parentConsentEvent.create).not.toHaveBeenCalled();
  });
});
