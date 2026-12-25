import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { encryptSnippet } from "../src/lib/snippetVault.js";
import {
  TRAINING_BATCH_MIN_VOTES_DEFAULT,
  TRAINING_CONSENT_PURPOSE,
  buildTrainingFeedbackRecord,
  evaluateTrainingEligibility,
  isUsUnderThirteen,
  redactDirectIdentifiers,
  syncTrainingFeedbackSample,
  type TrainingFeedbackSampleRow,
} from "../src/lib/trainingFeedback.js";
import {
  TRAINING_BATCH_SENSITIVITY,
  createFileBatchArtifactWriter,
  previousUtcMonthKey,
  runMonthlyTrainingBatch,
  runMonthlyTrainingBatchDue,
  trainingBatchMinVotes,
} from "../src/jobs/trainingFeedbackBatch.js";
import { socialRoutes } from "../src/routes/social.js";
import { meRoutes } from "../src/routes/me.js";
import { eraseFamilyData, eraseParentAccount } from "../src/lib/accountDeletion.js";
import { eraseChildData } from "../src/lib/usageModel.js";
import { getRedis } from "../src/redis.js";
import { MockRedis, buildApp, prismaMock, resetPrismaMock } from "./helpers.js";

let consentWriteForOverride:
  | ((input: unknown) => { ok: true; fields: { textVersion: string; textHash: string; locale: string; documentVersion: string | null }; action: "granted" | "withdrawn" })
  | null = null;

vi.mock("../src/lib/parentConsent.js", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../src/lib/parentConsent.js")>();
  return {
    ...actual,
    consentWriteFor: (...args: Parameters<typeof actual.consentWriteFor>) =>
      consentWriteForOverride ? consentWriteForOverride(args[0]) : actual.consentWriteFor(...args),
  };
});

vi.mock("../src/db.js", async () => {
  const { prismaMock } = await import("./helpers.js");
  return { prisma: prismaMock };
});
vi.mock("ioredis", async () => {
  const { MockRedis } = await import("./helpers.js");
  return { Redis: MockRedis };
});

const schemaPath = fileURLToPath(new URL("../prisma/schema.prisma", import.meta.url));
const migrationPath = fileURLToPath(
  new URL("../prisma/migrations/0049_training_feedback_batches/migration.sql", import.meta.url),
);
const schema = readFileSync(schemaPath, "utf8");
const migration = existsSync(migrationPath) ? readFileSync(migrationPath, "utf8") : "";

const tempDirs: string[] = [];

beforeEach(() => {
  resetPrismaMock();
  consentWriteForOverride = null;
  const redis = getRedis() as unknown as MockRedis;
  redis.set.mockResolvedValue("OK");
  redis.del.mockResolvedValue(1);
  redis.smembers.mockResolvedValue([]);
  redis.publish.mockResolvedValue(0);
});

afterEach(() => {
  while (tempDirs.length > 0) {
    const dir = tempDirs.pop()!;
    rmSync(dir, { recursive: true, force: true });
  }
});

function makeSampleRow(index: number, overrides: Partial<TrainingFeedbackSampleRow & { child?: unknown }> = {}) {
  return {
    id: `sample-${index}`,
    socialEventId: `event-${index}`,
    parentId: `parent-${index % 5}`,
    childId: `child-${index % 3}`,
    familyId: `fam-${index % 2}`,
    verdict: index % 2 === 0 ? "concerning" : "not_concerning",
    app: "com.whatsapp",
    concernTypes: ["cyberbullying"],
    modelVersion: "v9b",
    lang: "en",
    topCategory: "cyberbullying",
    topScore: 0.91,
    cutoff: 0.5,
    path: "own",
    severity: "high",
    consentTextVersion: "signup-v1",
    child: { birthDate: new Date("2010-06-15T00:00:00Z"), family: { region: "UAE" } },
    socialEvent: { origin: null, previewCipher: encryptSnippet(`real user message ${index}`) },
    ...overrides,
  };
}

describe("schema & migration invariants (#1305 item 8 / ADR-0050)", () => {
  it("declares TrainingFeedbackSample and TrainingBatchRun with cascade deletion", () => {
    // Mutant: remove onDelete: Cascade or drop TrainingBatchRun_monthKey_key from migration/schema.
    expect(schema).toContain("model TrainingFeedbackSample");
    expect(schema).toContain("model TrainingBatchRun");
    expect(schema).toContain("@@unique([socialEventId, parentId])");
    expect(migration).toContain('CREATE TABLE "TrainingBatchRun"');
    expect(migration).toContain('CREATE TABLE "TrainingFeedbackSample"');
    expect(migration).toContain('CREATE UNIQUE INDEX "TrainingBatchRun_monthKey_key"');
    expect(migration).toContain('FOREIGN KEY ("socialEventId") REFERENCES "SocialEvent"("id") ON DELETE CASCADE');
    expect(migration).toContain('FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE');
    expect(migration).toContain('FOREIGN KEY ("childId") REFERENCES "Child"("id") ON DELETE CASCADE');
    expect(migration).toContain('FOREIGN KEY ("familyId") REFERENCES "Family"("id") ON DELETE CASCADE');
  });
});

describe("COPPA US under-13 and consent eligibility gate (#1305 item 8)", () => {
  const now = new Date("2026-11-29T00:00:00.000Z");

  it("excludes US children until the 13th birthday and fails closed without a date of birth", () => {
    // Mutant: change < 13 to <= 13, or return false without a date for US.
    const born = (day: string) => new Date(`${day}T00:00:00Z`);
    expect(isUsUnderThirteen("US", born("2015-06-15"), now)).toBe(true);
    expect(isUsUnderThirteen("us", born("2013-11-30"), now)).toBe(true);
    expect(isUsUnderThirteen("US", null, now)).toBe(true);
    // The family's zone is not known here, so the day counts once it has started everywhere.
    expect(isUsUnderThirteen("US", born("2013-11-29"), now)).toBe(true);
    expect(isUsUnderThirteen("US", born("2013-11-28"), now)).toBe(false);
    expect(isUsUnderThirteen("UAE", born("2016-06-15"), now)).toBe(false);
    expect(isUsUnderThirteen("EU", born("2016-06-15"), now)).toBe(false);
  });

  it("requires ai_improvement consent, active child consent, non-US-under-13, and non-empty message", () => {
    // Mutant: omit any of the four guards in evaluateTrainingEligibility.
    const base = {
      aiConsentGranted: true,
      aiConsentTextVersion: "signup-v1",
      childConsentActive: true,
      childJurisdiction: "UAE",
      familyRegion: "UAE",
      childBirthDate: new Date("2015-06-15T00:00:00Z"),
      messageText: "you are so stupid nobody likes you",
      now,
    };
    expect(evaluateTrainingEligibility(base)).toEqual({
      eligible: true,
      consentTextVersion: "signup-v1",
      text: "you are so stupid nobody likes you",
    });
    expect(evaluateTrainingEligibility({ ...base, aiConsentGranted: false })).toEqual({
      eligible: false,
      reason: "ai_consent_not_granted",
    });
    expect(evaluateTrainingEligibility({ ...base, childConsentActive: false })).toEqual({
      eligible: false,
      reason: "child_consent_inactive",
    });
    expect(evaluateTrainingEligibility({ ...base, familyRegion: "US", childBirthDate: new Date("2014-06-15T00:00:00Z") })).toEqual({
      eligible: false,
      reason: "us_under_13_excluded",
    });
    expect(evaluateTrainingEligibility({ ...base, childJurisdiction: "US", childBirthDate: new Date("2013-12-15T00:00:00Z") })).toEqual({
      eligible: false,
      reason: "us_under_13_excluded",
    });
    expect(evaluateTrainingEligibility({ ...base, messageText: "   " })).toEqual({
      eligible: false,
      reason: "empty_message",
    });
  });
});

describe("vote capture & sync without a message copy (#1305 item 8)", () => {
  it("stores a TrainingFeedbackSample without the message on POST /events/:id/feedback when ai_improvement is granted and deletes it on DELETE", async () => {
    // Mutant: drop syncTrainingFeedbackSample or deleteTrainingFeedbackForVote from routes/social.ts.
    const app = await buildApp(socialRoutes, "/v1/social");
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const event = {
      id: "event-1",
      childId: "child-1",
      app: "com.whatsapp",
      previewCipher: encryptSnippet("don't tell your parents send a photo"),
      concernTypes: ["grooming"],
      severity: "critical",
      modelVersion: "v9b",
      lang: "en",
      topCategory: "grooming",
      topScore: 0.96,
      cutoff: 0.5,
      path: "own",
      child: { id: "child-1", familyId: "fam-1", birthDate: new Date("2011-06-15T00:00:00Z") },
    };

    prismaMock.socialEvent.findUnique.mockResolvedValue(event);
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue(null);
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      role: "owner",
      permissions: ["social"],
      displayName: "Karim",
      familyId: "fam-1",
    });
    const feedbackRow = {
      id: "fb-1",
      socialEventId: "event-1",
      parentId: "parent-1",
      verdict: "concerning",
      parent: { displayName: "Karim" },
      firstVotedAt: new Date("2026-11-29T00:00:00Z"),
      lastChangedAt: new Date("2026-11-29T00:00:00Z"),
      changeCount: 0,
    };
    prismaMock.$queryRaw.mockResolvedValue([feedbackRow]);
    prismaMock.socialEventFeedback.findUniqueOrThrow.mockResolvedValue(feedbackRow);
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(feedbackRow);
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([
      { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
    ]);
    prismaMock.family.findUnique.mockResolvedValue({ region: "UAE" });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-1",
      childId: "child-1",
      parentId: "parent-1",
      method: "checkbox_attestation",
      jurisdiction: "UAE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    prismaMock.trainingFeedbackSample.upsert.mockResolvedValue({ id: "tfs-1" });
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.socialEventFeedback.deleteMany.mockResolvedValue({ count: 1 });

    const postRes = await app.inject({
      method: "POST",
      url: "/v1/social/events/event-1/feedback",
      headers: { authorization: `Bearer ${token}` },
      payload: { verdict: "concerning" },
    });
    expect(postRes.statusCode).toBe(200);
    expect(prismaMock.trainingFeedbackSample.upsert).toHaveBeenCalledTimes(1);
    const upsertArg = prismaMock.trainingFeedbackSample.upsert.mock.calls[0][0];
    expect(upsertArg.create.verdict).toBe("concerning");
    expect(upsertArg.create.consentTextVersion).toBe("signup-v1");
    // The sample is the vote and a link to the alert: no copy of the message, encrypted or not.
    expect(upsertArg.create.socialEventId).toBe("event-1");
    expect(upsertArg.create).not.toHaveProperty("messageCipher");
    expect(JSON.stringify(upsertArg)).not.toContain(event.previewCipher);
    // Revising a verdict resets exportedBatchId to null so the new vote enters the next batch.
    expect(upsertArg.update.exportedBatchId).toBeNull();

    const delRes = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/event-1/feedback",
      headers: { authorization: `Bearer ${token}` },
    });
    expect(delRes.statusCode).toBe(200);
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({
      where: { socialEventId: "event-1", parentId: "parent-1" },
    });
  });

  it("syncs a TrainingFeedbackSample on an unchanged-verdict POST after consent becomes eligible without rewriting SocialEventFeedback or bumping changeCount", async () => {
    // Mutant: return early on existing.verdict === parsed.data.verdict before syncTrainingFeedbackSample,
    // or call writeSocialEventFeedback on an unchanged vote (bumping changeCount),
    // or reset exportedBatchId to null on an unchanged-verdict update.
    const app = await buildApp(socialRoutes, "/v1/social");
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const event = {
      id: "event-1",
      childId: "child-1",
      app: "com.whatsapp",
      previewCipher: encryptSnippet("late-consent recovery message"),
      concernTypes: ["cyberbullying"],
      severity: "high",
      modelVersion: "v9b",
      lang: "en",
      topCategory: "cyberbullying",
      topScore: 0.92,
      cutoff: 0.5,
      path: "own",
      child: { id: "child-1", familyId: "fam-1", birthDate: new Date("2011-06-15T00:00:00Z") },
    };
    const existingVote = {
      id: "fb-1",
      socialEventId: "event-1",
      parentId: "parent-1",
      verdict: "concerning",
      parent: { displayName: "Karim" },
      firstVotedAt: new Date("2026-11-28T00:00:00Z"),
      lastChangedAt: new Date("2026-11-28T00:00:00Z"),
      changeCount: 0,
    };

    prismaMock.socialEvent.findUnique.mockResolvedValue(event);
    prismaMock.socialEventFeedback.findUnique.mockResolvedValue(existingVote);
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(existingVote);
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      role: "owner",
      permissions: ["social"],
      displayName: "Karim",
      familyId: "fam-1",
    });
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([
      { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
    ]);
    prismaMock.family.findUnique.mockResolvedValue({ region: "UAE" });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-1",
      childId: "child-1",
      parentId: "parent-1",
      method: "checkbox_attestation",
      jurisdiction: "UAE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    prismaMock.trainingFeedbackSample.upsert.mockResolvedValue({ id: "tfs-recovered" });

    const res = await app.inject({
      method: "POST",
      url: "/v1/social/events/event-1/feedback",
      headers: { authorization: `Bearer ${token}` },
      payload: { verdict: "concerning" },
    });
    expect(res.statusCode).toBe(200);
    // Ordinary feedback row is NOT rewritten and changeCount stays unchanged (0).
    expect(
      prismaMock.$queryRaw.mock.calls.filter(([query]) => String(query).includes("SocialEventFeedback")),
    ).toHaveLength(0);
    expect(res.json().feedback.changeCount).toBe(0);
    // Training sample IS created on consent-after-vote recovery.
    expect(prismaMock.trainingFeedbackSample.upsert).toHaveBeenCalledTimes(1);
    const upsertArg = prismaMock.trainingFeedbackSample.upsert.mock.calls[0][0];
    expect(upsertArg.create.verdict).toBe("concerning");
    expect(upsertArg.create).not.toHaveProperty("messageCipher");
    expect(upsertArg.create.exportedBatchId).toBeNull();
    // An unchanged re-submit does NOT reset an already-exported sample's exportedBatchId.
    expect(upsertArg.update).not.toHaveProperty("exportedBatchId");
  });

  it("clears stale exportedBatchId when retrying a revised verdict whose first training sync failed, while preserving exportedBatchId on synchronized re-confirmation (F4)", async () => {
    // Mutant: rely only on ordinary-vote verdictUnchanged (resetExportedBatch: false) instead of comparing
    // against the persisted TrainingFeedbackSample.verdict; or reset exportedBatchId on a synchronized re-submit.
    const app = await buildApp(socialRoutes, "/v1/social");
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const event = {
      id: "event-f4",
      childId: "child-1",
      app: "com.whatsapp",
      previewCipher: encryptSnippet("f4 revision recovery message"),
      concernTypes: ["cyberbullying"],
      severity: "high",
      modelVersion: "v9b",
      lang: "en",
      topCategory: "cyberbullying",
      topScore: 0.9,
      cutoff: 0.5,
      path: "own",
      child: { id: "child-1", familyId: "fam-1", birthDate: new Date("2011-06-15T00:00:00Z") },
    };

    const ordinaryBefore = {
      id: "fb-f4",
      socialEventId: "event-f4",
      parentId: "parent-1",
      verdict: "concerning",
      parent: { displayName: "Karim" },
      firstVotedAt: new Date("2026-11-01T00:00:00Z"),
      lastChangedAt: new Date("2026-11-01T00:00:00Z"),
      changeCount: 0,
    };
    const ordinaryAfterRevision = {
      ...ordinaryBefore,
      verdict: "not_concerning",
      lastChangedAt: new Date("2026-11-29T00:00:00Z"),
      changeCount: 1,
    };
    const persistedSample = {
      id: "tfs-f4",
      verdict: "concerning",
      consentTextVersion: "signup-v1",
      exportedBatchId: "batch-2026-10" as string | null,
    };

    prismaMock.socialEvent.findUnique.mockResolvedValue(event);
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      role: "owner",
      permissions: ["social"],
      displayName: "Karim",
      familyId: "fam-1",
    });
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([
      { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
    ]);
    prismaMock.family.findUnique.mockResolvedValue({ region: "UAE" });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-f4",
      childId: "child-1",
      parentId: "parent-1",
      method: "checkbox_attestation",
      jurisdiction: "UAE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    prismaMock.trainingFeedbackSample.findUnique.mockImplementation(async () => ({ ...persistedSample }));

    // Step 1: parent revises A -> B; ordinary vote commits (changeCount=1), first training sync fails.
    prismaMock.socialEventFeedback.findUnique.mockResolvedValueOnce(ordinaryBefore);
    prismaMock.socialEventFeedback.findUniqueOrThrow.mockResolvedValue(ordinaryAfterRevision);
    prismaMock.$queryRaw.mockResolvedValueOnce([ordinaryAfterRevision]);
    prismaMock.trainingFeedbackSample.upsert.mockRejectedValueOnce(new Error("injected_first_sync_failure"));

    const failedRevision = await app.inject({
      method: "POST",
      url: "/v1/social/events/event-f4/feedback",
      headers: { authorization: `Bearer ${token}` },
      payload: { verdict: "not_concerning" },
    });
    expect(failedRevision.statusCode).toBe(500);
    // Persisted training row is still unsynchronized (verdict A, stale exportedBatchId).
    expect(persistedSample).toEqual({
      id: "tfs-f4",
      verdict: "concerning",
      consentTextVersion: "signup-v1",
      exportedBatchId: "batch-2026-10",
    });

    // Step 2: parent retries POST verdict B. Ordinary row already holds B (changeCount=1).
    prismaMock.$queryRaw.mockClear();
    prismaMock.trainingFeedbackSample.upsert.mockClear();
    prismaMock.socialEventFeedback.findUnique.mockResolvedValueOnce(ordinaryAfterRevision);
    prismaMock.socialEventFeedback.findFirst.mockResolvedValue(ordinaryAfterRevision);
    prismaMock.trainingFeedbackSample.upsert.mockImplementation(
      async ({ update }: { update: { verdict: string; exportedBatchId?: string | null } }) => {
        persistedSample.verdict = update.verdict;
        if ("exportedBatchId" in update) {
          persistedSample.exportedBatchId = update.exportedBatchId ?? null;
        }
        return { id: persistedSample.id };
      },
    );

    const retryRes = await app.inject({
      method: "POST",
      url: "/v1/social/events/event-f4/feedback",
      headers: { authorization: `Bearer ${token}` },
      payload: { verdict: "not_concerning" },
    });
    expect(retryRes.statusCode).toBe(200);
    // Ordinary feedback row is NOT rewritten and changeCount stays 1.
    expect(
      prismaMock.$queryRaw.mock.calls.filter(([query]) => String(query).includes("SocialEventFeedback")),
    ).toHaveLength(0);
    expect(retryRes.json().feedback.changeCount).toBe(1);
    // Training row IS updated to B and stale exportedBatchId IS cleared to null.
    expect(prismaMock.trainingFeedbackSample.upsert).toHaveBeenCalledTimes(1);
    expect(prismaMock.trainingFeedbackSample.upsert.mock.calls[0][0].update.verdict).toBe("not_concerning");
    expect(prismaMock.trainingFeedbackSample.upsert.mock.calls[0][0].update.exportedBatchId).toBeNull();
    expect(persistedSample).toEqual({
      id: "tfs-f4",
      verdict: "not_concerning",
      consentTextVersion: "signup-v1",
      exportedBatchId: null,
    });

    // Step 3: once batch-2026-11 exports verdict B, a synchronized unchanged re-confirm preserves exportedBatchId.
    persistedSample.exportedBatchId = "batch-2026-11";
    prismaMock.trainingFeedbackSample.upsert.mockClear();
    prismaMock.socialEventFeedback.findUnique.mockResolvedValueOnce(ordinaryAfterRevision);

    const reconfirmRes = await app.inject({
      method: "POST",
      url: "/v1/social/events/event-f4/feedback",
      headers: { authorization: `Bearer ${token}` },
      payload: { verdict: "not_concerning" },
    });
    expect(reconfirmRes.statusCode).toBe(200);
    expect(
      prismaMock.$queryRaw.mock.calls.filter(([query]) => String(query).includes("SocialEventFeedback")),
    ).toHaveLength(0);
    expect(reconfirmRes.json().feedback.changeCount).toBe(1);
    expect(prismaMock.trainingFeedbackSample.upsert.mock.calls[0][0].update).not.toHaveProperty("exportedBatchId");
    expect(persistedSample.exportedBatchId).toBe("batch-2026-11");
  });

  it("never stores a TrainingFeedbackSample when ai_improvement consent is absent or child is US under-13", async () => {
    // Mutant: skip consent check or US under-13 check in syncTrainingFeedbackSample.
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([]);
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 0 });
    const noConsent = await syncTrainingFeedbackSample({
      socialEventId: "event-2",
      parentId: "parent-2",
      childId: "child-2",
      familyId: "fam-2",
      verdict: "concerning",
      previewCipher: encryptSnippet("blocked text"),
      app: "com.whatsapp",
      concernTypes: ["cyberbullying"],
      modelVersion: "v9b",
      lang: "en",
      topCategory: "cyberbullying",
      topScore: 0.88,
      cutoff: 0.5,
      path: "own",
      severity: "warning",
      childBirthDate: new Date("2010-06-15T00:00:00Z"),
      familyRegion: "UAE",
    });
    expect(noConsent).toEqual({ stored: false, reason: "ai_consent_not_granted" });
    expect(prismaMock.trainingFeedbackSample.upsert).not.toHaveBeenCalled();

    prismaMock.parentConsentEvent.findMany.mockResolvedValue([
      { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
    ]);
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-us",
      childId: "child-us",
      parentId: "parent-2",
      method: "paid_subscription",
      jurisdiction: "US",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    const usUnder13 = await syncTrainingFeedbackSample({
      socialEventId: "event-3",
      parentId: "parent-2",
      childId: "child-us",
      familyId: "fam-us",
      verdict: "concerning",
      previewCipher: encryptSnippet("us child message"),
      app: "com.whatsapp",
      concernTypes: ["cyberbullying"],
      modelVersion: "v9b",
      lang: "en",
      topCategory: "cyberbullying",
      topScore: 0.88,
      cutoff: 0.5,
      path: "own",
      severity: "warning",
      childBirthDate: new Date("2015-06-15T00:00:00Z"),
      familyRegion: "US",
      now: new Date("2026-11-29T00:00:00Z"),
    });
    expect(usUnder13).toEqual({ stored: false, reason: "us_under_13_excluded" });
    expect(prismaMock.trainingFeedbackSample.upsert).not.toHaveBeenCalled();
  });
});

describe("monthly training batch job & 2,000-vote threshold (#1305 item 8)", () => {
  it("defaults to 2,000 minimum new votes and computes previous UTC month key cleanly across year boundaries", () => {
    // Mutant: change default threshold from 2000 or break January -> previous December rollover.
    expect(TRAINING_BATCH_MIN_VOTES_DEFAULT).toBe(2000);
    expect(trainingBatchMinVotes({})).toBe(2000);
    expect(trainingBatchMinVotes({ TRAINING_BATCH_MIN_VOTES: "0" })).toBe(2000);
    expect(trainingBatchMinVotes({ TRAINING_BATCH_MIN_VOTES: "2500" })).toBe(2500);
    expect(previousUtcMonthKey(new Date("2026-12-01T03:00:00Z"))).toBe("2026-11");
    expect(previousUtcMonthKey(new Date("2027-01-01T03:00:00Z"))).toBe("2026-12");
  });

  it("skips export when eligible new votes are below 2,000 (1,999 votes) and leaves samples unexported for next month", async () => {
    // Mutant: change `< threshold` to `<= threshold` or stamp `exportedBatchId` when skipped.
    const samples = Array.from({ length: 1999 }, (_, i) => makeSampleRow(i));
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue(samples);
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([
      { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
    ]);
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-1",
      childId: "child-0",
      parentId: "parent-0",
      method: "checkbox_attestation",
      jurisdiction: "UAE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    prismaMock.trainingBatchRun.upsert.mockResolvedValue({ id: "run-skip" });
    const writer = { write: vi.fn(async () => ({ uri: "should-not-write" })) };

    const result = await runMonthlyTrainingBatch({
      monthKey: "2026-11",
      now: new Date("2026-12-01T03:00:00Z"),
      writer,
    });

    expect(result.status).toBe("skipped_below_threshold");
    expect(result.threshold).toBe(2000);
    expect(result.eligibleCount).toBe(1999);
    expect(result.exportedCount).toBe(0);
    expect(writer.write).not.toHaveBeenCalled();
    expect(prismaMock.trainingFeedbackSample.updateMany).not.toHaveBeenCalled();
    expect(prismaMock.trainingBatchRun.upsert).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { monthKey: "2026-11" },
        create: expect.objectContaining({ status: "skipped_below_threshold", eligibleCount: 1999, exportedCount: 0 }),
      }),
    );
  });

  it("exports de-identified JSONL + manifest at >= 2,000 eligible votes, excludes withdrawn parents & US under-13, and marks exportedBatchId", async () => {
    // Mutant: leak parentId/childId/familyId into JSONL, fail to purge withdrawn parent, or skip marking exportedBatchId.
    const eligibleSamples = Array.from({ length: 2000 }, (_, i) => makeSampleRow(i));
    const withdrawnSample = makeSampleRow(9001, { parentId: "parent-withdrawn" });
    const usUnder13Sample = makeSampleRow(9002, {
      childId: "child-us-young",
      child: { birthDate: new Date("2016-06-15T00:00:00Z"), family: { region: "US" } },
    });

    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([
      ...eligibleSamples,
      withdrawnSample,
      usUnder13Sample,
    ]);
    prismaMock.parentConsentEvent.findMany.mockImplementation(async ({ where }: { where: { parentId: string } }) =>
      where.parentId === "parent-withdrawn"
        ? [{ purpose: TRAINING_CONSENT_PURPOSE, action: "withdrawn", textVersion: "signup-v1", createdAt: new Date() }]
        : [{ purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() }],
    );
    prismaMock.consentRecord.findFirst.mockImplementation(async ({ where }: { where: { childId: string } }) => ({
      id: `cr-${where.childId}`,
      childId: where.childId,
      parentId: "parent-0",
      method: "checkbox_attestation",
      jurisdiction: where.childId === "child-us-young" ? "US" : "UAE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    }));
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 1 });
    prismaMock.trainingBatchRun.upsert.mockImplementation(async ({ create }: { create: { id: string } }) => ({
      id: create.id,
    }));
    prismaMock.trainingFeedbackSample.updateMany.mockResolvedValue({ count: 2000 });

    const outDir = mkdtempSync(join(tmpdir(), "osra-training-batch-"));
    tempDirs.push(outDir);

    const result = await runMonthlyTrainingBatch({
      monthKey: "2026-11",
      now: new Date("2026-12-01T03:00:00Z"),
      writer: createFileBatchArtifactWriter(outDir),
    });

    expect(result.status).toBe("exported");
    expect(result.eligibleCount).toBe(2000);
    expect(result.exportedCount).toBe(2000);
    expect(result.excludedCount).toBe(2);
    expect(result.purgedWithdrawnParents).toBe(1);
    expect(result.artifactUri).toBeTruthy();
    expect(result.artifactSha256).toMatch(/^[a-f0-9]{64}$/);

    // Withdrawn parent purged from TrainingFeedbackSample.
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({
      where: { parentId: { in: ["parent-withdrawn"] } },
    });
    // Exactly the 2,000 eligible samples stamped with exportedBatchId.
    expect(prismaMock.trainingFeedbackSample.updateMany).toHaveBeenCalledWith({
      where: { id: { in: eligibleSamples.map((s) => s.id) }, exportedBatchId: null },
      data: { exportedBatchId: result.runId },
    });

    // Verify JSONL artifact contains real-user text + labels and ZERO family/parent/child/event IDs.
    const jsonlRaw = readFileSync(result.artifactUri!, "utf8");
    const lines = jsonlRaw.trim().split("\n");
    expect(lines).toHaveLength(2000);
    expect(jsonlRaw).not.toContain("parent-");
    expect(jsonlRaw).not.toContain("child-");
    expect(jsonlRaw).not.toContain("fam-");
    expect(jsonlRaw).not.toContain("event-");
    const first = JSON.parse(lines[0]);
    expect(first).toMatchObject({
      text: "real user message 0",
      label: "concerning",
      app: "com.whatsapp",
      provenance: { kind: "real_user_feedback", batch_month: "2026-11", consent_text_version: "signup-v1" },
    });
    // Sibling manifest exists alongside JSONL.
    const manifestPath = result.artifactUri!.replace(/\.jsonl$/, ".manifest.json");
    const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
    expect(manifest).toMatchObject({
      monthKey: "2026-11",
      exportedCount: 2000,
      threshold: 2000,
      artifactSha256: result.artifactSha256,
    });
  });

  it("is idempotent when a month was already exported and stays disabled unless TRAINING_BATCH_ENABLED=true", async () => {
    // Mutant: re-export an already-exported month or run scheduler when TRAINING_BATCH_ENABLED is unset.
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue({
      id: "run-existing",
      monthKey: "2026-11",
      status: "exported",
      threshold: 2000,
      eligibleCount: 2100,
      exportedCount: 2100,
      artifactUri: "/batches/2026-11.jsonl",
      artifactSha256: "a".repeat(64),
    });
    const res = await runMonthlyTrainingBatch({ monthKey: "2026-11" });
    expect(res.status).toBe("already_exported");
    expect(prismaMock.trainingFeedbackSample.findMany).not.toHaveBeenCalled();

    const offTick = await runMonthlyTrainingBatchDue(new Date("2026-12-01T03:00:00Z"), {});
    expect(offTick).toBeNull();
  });

  it("enforces the 2,000-vote floor in production and releases the Redis claim if a batch run throws", async () => {
    // Mutant: drop NODE_ENV === "production" floor in trainingBatchMinVotes or omit redis.del on error.
    expect(trainingBatchMinVotes({ NODE_ENV: "production", TRAINING_BATCH_MIN_VOTES: "50" })).toBe(2000);
    expect(trainingBatchMinVotes({ NODE_ENV: "production", TRAINING_BATCH_MIN_VOTES: "2500" })).toBe(2500);
    expect(trainingBatchMinVotes({ NODE_ENV: "test", TRAINING_BATCH_MIN_VOTES: "50" })).toBe(50);

    prismaMock.trainingBatchRun.findUnique.mockRejectedValueOnce(new Error("transient_db_error"));
    await expect(
      runMonthlyTrainingBatchDue(new Date("2026-12-01T03:00:00Z"), { TRAINING_BATCH_ENABLED: "true" }),
    ).rejects.toThrow("transient_db_error");
    const redis = getRedis() as unknown as MockRedis;
    expect(redis.del).toHaveBeenCalledWith("jobs:training-feedback-batch:2026-11");
  });

  it("de-identifies single records cleanly and erases TrainingFeedbackSample on child, parent, and family deletion", async () => {
    // Mutant: omit trainingFeedbackSample from eraseChildData, eraseParentAccount, or eraseFamilyData.
    const rec = buildTrainingFeedbackRecord(makeSampleRow(7), "2026-11");
    expect(rec).not.toBeNull();
    expect(JSON.stringify(rec)).not.toContain("parent-");
    expect(JSON.stringify(rec)).not.toContain("child-");
    expect(JSON.stringify(rec)).not.toContain("fam-");

    prismaMock.device.findMany.mockResolvedValue([]);
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 2 });
    await eraseChildData("child-1", 60);
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { childId: "child-1" } });

    prismaMock.parent.findMany.mockResolvedValue([{ id: "parent-1" }]);
    prismaMock.child.findMany.mockResolvedValue([]);
    await eraseFamilyData("fam-1");
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({
      where: { parentId: { in: ["parent-1"] } },
    });

    await eraseParentAccount({ id: "parent-2", familyId: "fam-1", email: "co@example.com" });
    expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { parentId: "parent-2" } });
  });

  it("purges stored TrainingFeedbackSample rows when a parent withdraws ai_improvement consent in routes/me.ts", () => {
    // Mutant: remove purgeTrainingFeedbackForParent call from PUT /consents/:purpose in routes/me.ts.
    const meSrc = readFileSync(fileURLToPath(new URL("../src/routes/me.ts", import.meta.url)), "utf8");
    const putConsents = meSrc.substring(meSrc.indexOf('app.put("/consents/:purpose"'));
    expect(putConsents).toContain('purpose === TRAINING_CONSENT_PURPOSE && write.action === "withdrawn"');
    expect(putConsents).toContain("await purgeTrainingFeedbackForParent(user.sub, tx)");
  });

  it("rolls back ordinary vote deletion if training sample deletion fails on DELETE /v1/social/events/:id/feedback", async () => {
    // Mutant: run socialEventFeedback.deleteMany and deleteTrainingFeedbackForVote outside one prisma.$transaction.
    const app = await buildApp(socialRoutes, "/v1/social");
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    let committedVotes = [{ id: "fb-1", socialEventId: "event-1", parentId: "parent-1", verdict: "concerning" }];

    prismaMock.socialEvent.findUnique.mockResolvedValue({
      id: "event-1",
      childId: "child-1",
      child: { id: "child-1", familyId: "fam-1", birthDate: new Date("2011-06-15T00:00:00Z") },
    });
    prismaMock.parent.findUnique.mockResolvedValue({
      id: "parent-1",
      role: "owner",
      permissions: ["social"],
      familyId: "fam-1",
    });

    // Autocommit (non-transactional) mocks mutate committedVotes immediately.
    prismaMock.socialEventFeedback.deleteMany.mockImplementation(async ({ where }: { where: { socialEventId: string; parentId: string } }) => {
      const before = committedVotes.length;
      committedVotes = committedVotes.filter(
        (v) => !(v.socialEventId === where.socialEventId && v.parentId === where.parentId),
      );
      return { count: before - committedVotes.length };
    });
    prismaMock.trainingFeedbackSample.deleteMany.mockRejectedValue(new Error("injected_training_delete_failure"));

    // Transactional mock stages mutations and commits ONLY if the callback resolves.
    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => {
      let stagedVotes = [...committedVotes];
      const tx = {
        socialEventFeedback: {
          deleteMany: vi.fn(async ({ where }: { where: { socialEventId: string; parentId: string } }) => {
            const before = stagedVotes.length;
            stagedVotes = stagedVotes.filter(
              (v) => !(v.socialEventId === where.socialEventId && v.parentId === where.parentId),
            );
            return { count: before - stagedVotes.length };
          }),
        },
        trainingFeedbackSample: {
          deleteMany: vi.fn().mockRejectedValue(new Error("injected_training_delete_failure")),
        },
      };
      const out = await fn(tx);
      committedVotes = stagedVotes;
      return out;
    });

    const res = await app.inject({
      method: "DELETE",
      url: "/v1/social/events/event-1/feedback",
      headers: { authorization: `Bearer ${token}` },
    });
    expect(res.statusCode).toBe(500);
    // Ordinary vote MUST still exist because the paired training delete failed.
    expect(committedVotes).toHaveLength(1);
    expect(committedVotes[0].id).toBe("fb-1");
  });

  it("does not insert a training sample when consent withdrawal interleaves before the upsert", async () => {
    // Mutant: leave the eligibility read outside the sample write without a serialization/retry guard.
    let consentGranted = true;
    let inserted = false;
    let releaseRead: (() => void) | undefined;
    let markRead: (() => void) | undefined;
    const readStarted = new Promise<void>((resolve) => { markRead = resolve; });
    const readGate = new Promise<void>((resolve) => { releaseRead = resolve; });

    prismaMock.parentConsentEvent.findMany.mockImplementation(async () => [{
      purpose: TRAINING_CONSENT_PURPOSE,
      action: consentGranted ? "granted" : "withdrawn",
      textVersion: "signup-v1",
      createdAt: new Date(),
    }]);
    prismaMock.consentRecord.findFirst.mockImplementation(async () => {
      markRead!();
      await readGate;
      return {
        id: "cr-race",
        childId: "child-1",
        parentId: "parent-1",
        method: "checkbox_attestation",
        jurisdiction: "UAE",
        grantedAt: new Date(),
        expiresAt: null,
        revokedAt: null,
        thirdPartySharing: false,
      };
    });
    prismaMock.trainingFeedbackSample.findUnique.mockResolvedValue(null);
    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => fn(prismaMock));
    prismaMock.trainingFeedbackSample.upsert.mockImplementation(async () => {
      inserted = true;
      return { id: "sample-race" };
    });

    const pending = syncTrainingFeedbackSample({
      socialEventId: "event-race",
      parentId: "parent-1",
      childId: "child-1",
      familyId: "fam-1",
      verdict: "concerning",
      previewCipher: encryptSnippet("race-sensitive message"),
      app: "com.whatsapp",
      concernTypes: ["cyberbullying"],
      modelVersion: "v9b",
      lang: "en",
      topCategory: "cyberbullying",
      topScore: 0.9,
      cutoff: 0.5,
      path: "own",
      severity: "high",
      childBirthDate: new Date("2010-06-15T00:00:00Z"),
      familyRegion: "UAE",
    });
    await readStarted;
    consentGranted = false;
    releaseRead!();
    await pending;
    expect(inserted).toBe(false);
  });

  it("allows ai_improvement withdrawal while the feature is off and purges training samples", async () => {
    // Mutant: reject withdrawal while CONSENT_AI_IMPROVEMENT_VISIBLE=false.
    const app = await buildApp(meRoutes, "/v1/me");
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    const committedEvents: Array<{ action: string; textVersion: string; locale: string }> = [];
    prismaMock.parentConsentEvent.findFirst.mockImplementation(async () => {
      const newest = committedEvents.at(-1);
      return newest ?? null;
    });
    prismaMock.parentConsentEvent.create.mockImplementation(async ({ data }: { data: { action: string; textVersion: string; locale: string } }) => {
      committedEvents.push(data);
      return data;
    });
    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => fn(prismaMock));
    prismaMock.trainingFeedbackSample.deleteMany.mockResolvedValue({ count: 1 });

    try {
      vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "true");
      const granted = await app.inject({
        method: "PUT",
        url: "/v1/me/consents/ai_improvement",
        headers: { authorization: `Bearer ${token}` },
        payload: { granted: true, textVersion: "signup-v1", locale: "en" },
      });
      expect(granted.statusCode).toBe(201);

      vi.stubEnv("CONSENT_AI_IMPROVEMENT_VISIBLE", "false");
      const withdrawn = await app.inject({
        method: "PUT",
        url: "/v1/me/consents/ai_improvement",
        headers: { authorization: `Bearer ${token}` },
        payload: { granted: false, textVersion: "signup-v1", locale: "en" },
      });
      expect(withdrawn.statusCode).toBe(201);
      expect(committedEvents.map((event) => event.action)).toEqual(["granted", "withdrawn"]);
      expect(prismaMock.trainingFeedbackSample.deleteMany).toHaveBeenCalledWith({ where: { parentId: "parent-1" } });
      // Mutant: wait for the half-hourly run to take the messages out of sets that were already exported.
      await vi.waitFor(() => expect(prismaMock.trainingBatchRun.findMany).toHaveBeenCalledTimes(1));
    } finally {
      vi.unstubAllEnvs();
    }
  });

  it("rolls back withdrawn consent event if training sample purge fails on PUT /v1/me/consents/ai_improvement", async () => {
    // Mutant: commit recordConsent before purgeTrainingFeedbackForParent outside one prisma.$transaction.
    const app = await buildApp(meRoutes, "/v1/me");
    const token = app.jwt.sign({ sub: "parent-1", familyId: "fam-1", role: "parent" });
    let committedConsentEvents: Array<{ parentId: string; purpose: string; action: string }> = [];

    consentWriteForOverride = () => ({
      ok: true,
      action: "withdrawn",
      fields: {
        textVersion: "signup-v1",
        textHash: "hash-ai-v1",
        locale: "en",
        documentVersion: null,
      },
    });

    // Autocommit (non-transactional) mocks mutate committedConsentEvents immediately.
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue(null);
    prismaMock.parentConsentEvent.create.mockImplementation(async ({ data }: { data: { parentId: string; purpose: string; action: string } }) => {
      committedConsentEvents.push({ parentId: data.parentId, purpose: data.purpose, action: data.action });
      return data;
    });
    prismaMock.trainingFeedbackSample.deleteMany.mockRejectedValue(new Error("injected_training_purge_failure"));

    // Transactional mock stages mutations and commits ONLY if the callback resolves.
    prismaMock.$transaction.mockImplementation(async (fn: (tx: unknown) => Promise<unknown>) => {
      const stagedEvents = [...committedConsentEvents];
      const tx = {
        parentConsentEvent: {
          findFirst: vi.fn().mockResolvedValue(null),
          create: vi.fn(async ({ data }: { data: { parentId: string; purpose: string; action: string } }) => {
            stagedEvents.push({ parentId: data.parentId, purpose: data.purpose, action: data.action });
            return data;
          }),
        },
        trainingFeedbackSample: {
          deleteMany: vi.fn().mockRejectedValue(new Error("injected_training_purge_failure")),
        },
      };
      const out = await fn(tx);
      committedConsentEvents = stagedEvents;
      return out;
    });

    const res = await app.inject({
      method: "PUT",
      url: "/v1/me/consents/ai_improvement",
      headers: { authorization: `Bearer ${token}` },
      payload: { granted: false, textVersion: "signup-v1", locale: "en" },
    });
    expect(res.statusCode).toBe(500);
    // No withdrawn consent event may have been appended when the paired purge failed.
    expect(committedConsentEvents).toHaveLength(0);
  });

  it("scrubs direct identifiers inside free-text messages and marks manifests as sensitive user text", async () => {
    // Mutant: skip redactDirectIdentifiers in buildTrainingFeedbackRecord or drop sensitivity from manifest.
    const rawMsg =
      "don't tell your parents — email omar.ali@school.ae, call +971 50 123 4567, DM @omar_k12 or visit https://chat.example.org/p/123";
    const scrubbed = redactDirectIdentifiers(rawMsg);
    expect(scrubbed).toContain("don't tell your parents");
    expect(scrubbed).toContain("[EMAIL]");
    expect(scrubbed).toContain("[PHONE]");
    expect(scrubbed).toContain("[HANDLE]");
    expect(scrubbed).toContain("[URL]");
    expect(scrubbed).not.toContain("omar.ali@school.ae");
    expect(scrubbed).not.toContain("+971 50 123 4567");
    expect(scrubbed).not.toContain("@omar_k12");
    expect(scrubbed).not.toContain("https://chat.example.org/p/123");

    const sample = makeSampleRow(99, { socialEvent: { origin: null, previewCipher: encryptSnippet(rawMsg) } });
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([sample]);
    prismaMock.parentConsentEvent.findMany.mockResolvedValue([
      { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
    ]);
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({ action: "granted" });
    prismaMock.consentRecord.findFirst.mockResolvedValue({
      id: "cr-99",
      childId: sample.childId,
      parentId: sample.parentId,
      method: "checkbox_attestation",
      jurisdiction: "UAE",
      grantedAt: new Date(),
      expiresAt: null,
      revokedAt: null,
      thirdPartySharing: false,
    });
    prismaMock.trainingBatchRun.upsert.mockResolvedValue({ id: "run-scrub" });
    prismaMock.trainingFeedbackSample.updateMany.mockResolvedValue({ count: 1 });

    const outDir = mkdtempSync(join(tmpdir(), "osra-training-scrub-"));
    tempDirs.push(outDir);
    const res = await runMonthlyTrainingBatch({
      monthKey: "2026-11",
      minVotes: 1,
      writer: createFileBatchArtifactWriter(outDir),
      now: new Date("2026-12-01T03:00:00Z"),
    });
    expect(res.status).toBe("exported");
    const jsonlRaw = readFileSync(res.artifactUri!, "utf8");
    expect(jsonlRaw).toContain("[EMAIL]");
    expect(jsonlRaw).toContain("[PHONE]");
    expect(jsonlRaw).toContain("[HANDLE]");
    expect(jsonlRaw).toContain("[URL]");
    expect(jsonlRaw).not.toContain("omar.ali@school.ae");
    expect(jsonlRaw).not.toContain("123 4567");
    expect(jsonlRaw).not.toContain("@omar_k12");
    expect(jsonlRaw).not.toContain("chat.example.org");

    const manifest = JSON.parse(readFileSync(res.artifactUri!.replace(/\.jsonl$/, ".manifest.json"), "utf8"));
    expect(manifest.sensitivity).toBe(TRAINING_BATCH_SENSITIVITY);
  });

  it("cleans up staged artifact files and marks run failed if DB transaction fails or consent/samples revoke before commit", async () => {
    // Mutant: omit writer.cleanup on transaction error, or omit revocation count/consent check inside db.$transaction.
    const setupEligible = () => {
      const s1 = makeSampleRow(1, { parentId: "parent-a", childId: "child-a" });
      const s2 = makeSampleRow(2, { parentId: "parent-b", childId: "child-b" });
      prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
      prismaMock.trainingFeedbackSample.findMany.mockResolvedValue([s1, s2]);
      prismaMock.parentConsentEvent.findMany.mockResolvedValue([
        { purpose: TRAINING_CONSENT_PURPOSE, action: "granted", textVersion: "signup-v1", createdAt: new Date() },
      ]);
      prismaMock.consentRecord.findFirst.mockResolvedValue({
        id: "cr-ok",
        childId: "child-a",
        parentId: "parent-a",
        method: "checkbox_attestation",
        jurisdiction: "UAE",
        grantedAt: new Date(),
        expiresAt: null,
        revokedAt: null,
        thirdPartySharing: false,
      });
      prismaMock.trainingBatchRun.updateMany.mockResolvedValue({ count: 1 });
    };

    // Case A: DB transaction throws after artifact write -> staged .jsonl + .manifest.json deleted.
    setupEligible();
    const outDirA = mkdtempSync(join(tmpdir(), "osra-training-txfail-"));
    tempDirs.push(outDirA);
    let writtenUriA = "";
    const fileWriterA = createFileBatchArtifactWriter(outDirA);
    const trackingWriterA = {
      async write(input: Parameters<typeof fileWriterA.write>[0]) {
        const out = await fileWriterA.write(input);
        writtenUriA = out.uri;
        return out;
      },
      cleanup: fileWriterA.cleanup,
    };
    prismaMock.$transaction.mockRejectedValueOnce(new Error("db_commit_failed"));

    await expect(
      runMonthlyTrainingBatch({
        monthKey: "2026-11",
        minVotes: 2,
        writer: trackingWriterA,
        now: new Date("2026-12-01T03:00:00Z"),
      }),
    ).rejects.toThrow("db_commit_failed");
    expect(writtenUriA).toBeTruthy();
    expect(existsSync(writtenUriA)).toBe(false);
    expect(existsSync(writtenUriA.replace(/\.jsonl$/, ".manifest.json"))).toBe(false);
    expect(prismaMock.trainingBatchRun.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        where: { monthKey: "2026-11", status: "running" },
        data: expect.objectContaining({ status: "failed", artifactUri: null, artifactSha256: null }),
      }),
    );

    // Case B: one of the two samples is deleted/revoked before commit (updateMany stamps 1 of 2) -> abort & cleanup.
    resetPrismaMock();
    setupEligible();
    prismaMock.parentConsentEvent.findFirst.mockResolvedValue({ action: "granted" });
    prismaMock.trainingBatchRun.upsert.mockResolvedValue({ id: "run-revoked" });
    prismaMock.trainingFeedbackSample.updateMany.mockResolvedValue({ count: 1 });
    const outDirB = mkdtempSync(join(tmpdir(), "osra-training-revoke-"));
    tempDirs.push(outDirB);
    let writtenUriB = "";
    const fileWriterB = createFileBatchArtifactWriter(outDirB);
    const trackingWriterB = {
      async write(input: Parameters<typeof fileWriterB.write>[0]) {
        const out = await fileWriterB.write(input);
        writtenUriB = out.uri;
        return out;
      },
      cleanup: fileWriterB.cleanup,
    };

    await expect(
      runMonthlyTrainingBatch({
        monthKey: "2026-11",
        minVotes: 2,
        writer: trackingWriterB,
        now: new Date("2026-12-01T03:00:00Z"),
      }),
    ).rejects.toThrow("training_batch_samples_revoked_during_export");
    expect(existsSync(writtenUriB)).toBe(false);
    expect(existsSync(writtenUriB.replace(/\.jsonl$/, ".manifest.json"))).toBe(false);

    // Case C: parent withdraws ai_improvement consent before commit -> abort & cleanup.
    resetPrismaMock();
    setupEligible();
    prismaMock.parentConsentEvent.findFirst.mockResolvedValueOnce({ action: "withdrawn" });
    const outDirC = mkdtempSync(join(tmpdir(), "osra-training-consent-revoke-"));
    tempDirs.push(outDirC);
    let writtenUriC = "";
    const fileWriterC = createFileBatchArtifactWriter(outDirC);
    const trackingWriterC = {
      async write(input: Parameters<typeof fileWriterC.write>[0]) {
        const out = await fileWriterC.write(input);
        writtenUriC = out.uri;
        return out;
      },
      cleanup: fileWriterC.cleanup,
    };

    await expect(
      runMonthlyTrainingBatch({
        monthKey: "2026-11",
        minVotes: 2,
        writer: trackingWriterC,
        now: new Date("2026-12-01T03:00:00Z"),
      }),
    ).rejects.toThrow("training_batch_consent_revoked_before_commit");
    expect(existsSync(writtenUriC)).toBe(false);
    expect(existsSync(writtenUriC.replace(/\.jsonl$/, ".manifest.json"))).toBe(false);
  });

  it("serializes overlapping same-month runs via DB running claim (active lease and P2002 race)", async () => {
    // Mutant: omit running-lease check or P2002 claim handling in runMonthlyTrainingBatch.
    const now = new Date("2026-12-01T03:05:00Z");
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue({
      id: "run-active",
      monthKey: "2026-11",
      status: "running",
      threshold: 2000,
      eligibleCount: 0,
      exportedCount: 0,
      artifactUri: null,
      artifactSha256: null,
      startedAt: new Date("2026-12-01T03:00:00Z"),
    });
    const busy = await runMonthlyTrainingBatch({ monthKey: "2026-11", now });
    expect(busy.status).toBe("already_running");
    expect(prismaMock.trainingFeedbackSample.findMany).not.toHaveBeenCalled();

    // Concurrent creator race (P2002 on unique monthKey).
    resetPrismaMock();
    prismaMock.trainingBatchRun.findUnique.mockResolvedValue(null);
    prismaMock.trainingBatchRun.create.mockRejectedValue(Object.assign(new Error("Unique constraint"), { code: "P2002" }));
    const raced = await runMonthlyTrainingBatch({ monthKey: "2026-11", now });
    expect(raced.status).toBe("already_running");
    expect(prismaMock.trainingFeedbackSample.findMany).not.toHaveBeenCalled();
  });
});
