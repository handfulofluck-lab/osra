import { createHash, randomUUID } from "node:crypto";
import { mkdir, rename, rm, writeFile } from "node:fs/promises";
import { join } from "node:path";
import type { PrismaClient } from "@prisma/client";
import { prisma } from "../db.js";
import { getRedis } from "../redis.js";
import { checkActiveConsent } from "../lib/consent.js";
import { currentConsents } from "../lib/parentConsent.js";
import {
  TRAINING_BATCH_MIN_VOTES_DEFAULT,
  TRAINING_CONSENT_PURPOSE,
  buildTrainingFeedbackRecord,
  evaluateTrainingEligibility,
  type TrainingFeedbackRecord,
  type TrainingFeedbackSampleRow,
} from "../lib/trainingFeedback.js";

/**
 * #1305 item 8 / ADR-0050: monthly real-user feedback training batch.
 *
 * Evaluates unexported `TrainingFeedbackSample` rows once per UTC calendar month:
 * - Re-verifies parent `ai_improvement` consent, active child `ConsentRecord`, and US under-13
 *   exclusion at export time (withdrawn parents are purged rather than exported).
 * - If fewer than `TRAINING_BATCH_MIN_VOTES` (default **2,000**) eligible new votes exist, records
 *   a `skipped_below_threshold` `TrainingBatchRun` row and leaves all eligible samples unexported so
 *   they carry forward into the next month.
 * - If at least 2,000 eligible new votes exist, writes a de-identified JSONL training batch artifact
 *   + SHA-256 manifest via the configured `BatchArtifactWriter`, records `TrainingBatchRun`
 *   (`status = "exported"`), and stamps `exportedBatchId` on those exact samples inside a single
 *   transaction.
 *
 * Scheduler is **default OFF** (`TRAINING_BATCH_ENABLED=true` required) and AWS Frankfurt deployment
 * (EventBridge/ECS scheduled task or S3 sync) is owned by Codex.
 */

const TICK_MS = 60 * 60_000;
const CLAIM_TTL_SECONDS = 32 * 24 * 3600;
const RUNNING_LEASE_MS = 30 * 60_000;
export const TRAINING_BATCH_SENSITIVITY = "sensitive_user_text_redacted" as const;

export function trainingBatchMinVotes(env: NodeJS.ProcessEnv = process.env): number {
  const raw = env.TRAINING_BATCH_MIN_VOTES;
  if (raw === undefined || raw.trim() === "") return TRAINING_BATCH_MIN_VOTES_DEFAULT;
  const parsed = Number(raw);
  const minFloor = env.NODE_ENV === "production" ? TRAINING_BATCH_MIN_VOTES_DEFAULT : 1;
  return Number.isInteger(parsed) && parsed >= minFloor ? parsed : TRAINING_BATCH_MIN_VOTES_DEFAULT;
}

export function trainingBatchDayOfMonthUtc(env: NodeJS.ProcessEnv = process.env): number {
  const parsed = Number(env.TRAINING_BATCH_DAY_OF_MONTH ?? 1);
  return Number.isInteger(parsed) && parsed >= 1 && parsed <= 28 ? parsed : 1;
}

export function trainingBatchHourUtc(env: NodeJS.ProcessEnv = process.env): number {
  const parsed = Number(env.TRAINING_BATCH_HOUR_UTC ?? 3);
  return Number.isInteger(parsed) && parsed >= 0 && parsed <= 23 ? parsed : 3;
}

export function trainingBatchEnabled(env: NodeJS.ProcessEnv = process.env): boolean {
  return env.TRAINING_BATCH_ENABLED === "true";
}

/** UTC `YYYY-MM` key for a given timestamp. */
export function monthKeyFor(date: Date): string {
  const y = date.getUTCFullYear();
  const m = String(date.getUTCMonth() + 1).padStart(2, "0");
  return `${y}-${m}`;
}

/** The UTC calendar month immediately preceding `now` (e.g. `2026-12-01` -> `"2026-11"`). */
export function previousUtcMonthKey(now: Date = new Date()): string {
  const firstOfCurrent = new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), 1));
  const lastOfPrevious = new Date(firstOfCurrent.getTime() - 86_400_000);
  return monthKeyFor(lastOfPrevious);
}

export interface BatchArtifactInput {
  runId: string;
  monthKey: string;
  jsonl: string;
  sha256: string;
  exportedCount: number;
  threshold: number;
  createdAt: Date;
}

export interface BatchArtifactWriter {
  write(input: BatchArtifactInput): Promise<{ uri: string }>;
  /** Delete an uncommitted staging artifact (and sibling manifest) if the DB transaction aborts. */
  cleanup?(uri: string): Promise<void>;
}

/**
 * Default local-directory artifact writer: writes `<outputDir>/<monthKey>/feedback-batch-<runId>.jsonl`
 * and a sibling `.manifest.json` atomically via temp file + rename.
 *
 * Publication contract (ADR-0050):
 * - In Frankfurt, one dedicated scheduled task (`scripts/run-training-batch.ts`) owns the monthly run
 *   (`TRAINING_BATCH_ENABLED` stays unset/off on API containers).
 * - Files written here are staging files until `runMonthlyTrainingBatch` commits `TrainingBatchRun`
 *   with `status = "exported"` and stamps all included samples. If the DB transaction fails or any
 *   sample/consent is revoked before commit, `cleanup(uri)` deletes both files immediately.
 * - Downstream training jobs must only consume batches recorded as `status = "exported"` in
 *   `TrainingBatchRun` and verified against `artifactSha256`.
 */
export function createFileBatchArtifactWriter(outputDir: string): BatchArtifactWriter {
  return {
    async write(input: BatchArtifactInput): Promise<{ uri: string }> {
      const monthDir = join(outputDir, input.monthKey);
      await mkdir(monthDir, { recursive: true });
      const baseName = `feedback-batch-${input.runId}`;
      const jsonlPath = join(monthDir, `${baseName}.jsonl`);
      const jsonlTmp = `${jsonlPath}.tmp`;
      const manifestPath = join(monthDir, `${baseName}.manifest.json`);
      const manifestTmp = `${manifestPath}.tmp`;

      await writeFile(jsonlTmp, input.jsonl, "utf8");
      await rename(jsonlTmp, jsonlPath);

      const manifest = {
        runId: input.runId,
        monthKey: input.monthKey,
        exportedCount: input.exportedCount,
        threshold: input.threshold,
        artifactSha256: input.sha256,
        createdAt: input.createdAt.toISOString(),
        provenanceKind: "real_user_feedback",
        sensitivity: TRAINING_BATCH_SENSITIVITY,
      };
      await writeFile(manifestTmp, `${JSON.stringify(manifest, null, 2)}\n`, "utf8");
      await rename(manifestTmp, manifestPath);

      return { uri: jsonlPath };
    },
    async cleanup(uri: string): Promise<void> {
      const manifestPath = uri.replace(/\.jsonl$/, ".manifest.json");
      await rm(uri, { force: true });
      if (manifestPath !== uri) {
        await rm(manifestPath, { force: true });
      }
    },
  };
}

export type TrainingBatchStatus =
  | "exported"
  | "skipped_below_threshold"
  | "already_exported"
  | "already_running";

export interface TrainingBatchResult {
  runId: string;
  monthKey: string;
  status: TrainingBatchStatus;
  threshold: number;
  eligibleCount: number;
  exportedCount: number;
  excludedCount: number;
  purgedWithdrawnParents: number;
  artifactUri: string | null;
  artifactSha256: string | null;
  dryRun: boolean;
}

export interface RunMonthlyTrainingBatchOptions {
  monthKey?: string;
  minVotes?: number;
  now?: Date;
  dryRun?: boolean;
  outputDir?: string;
  writer?: BatchArtifactWriter;
  env?: NodeJS.ProcessEnv;
  client?: PrismaClient;
}

type SampleWithChild = TrainingFeedbackSampleRow & {
  child?: { birthYear: number | null; family?: { region: string | null } | null } | null;
  socialEvent?: { origin: string | null } | null;
};

/**
 * Execute one monthly training batch evaluation.
 *
 * Counts-only logging invariant: never prints message text, parent/child/family ids, or contacts.
 */
export async function runMonthlyTrainingBatch(
  options: RunMonthlyTrainingBatchOptions = {},
): Promise<TrainingBatchResult> {
  const env = options.env ?? process.env;
  const now = options.now ?? new Date();
  const monthKey = options.monthKey ?? previousUtcMonthKey(now);
  const threshold = options.minVotes ?? trainingBatchMinVotes(env);
  const dryRun = options.dryRun ?? false;
  const db = options.client ?? prisma;

  const existing = await db.trainingBatchRun.findUnique({ where: { monthKey } });
  if (existing?.status === "exported") {
    return {
      runId: existing.id,
      monthKey,
      status: "already_exported",
      threshold: existing.threshold,
      eligibleCount: existing.eligibleCount,
      exportedCount: existing.exportedCount,
      excludedCount: 0,
      purgedWithdrawnParents: 0,
      artifactUri: existing.artifactUri,
      artifactSha256: existing.artifactSha256,
      dryRun,
    };
  }

  const runId = existing?.id ?? randomUUID();

  // Serialize overlapping runs for the same month across scheduler and manual CLI invocations.
  if (
    existing?.status === "running" &&
    existing.startedAt instanceof Date &&
    now.getTime() - existing.startedAt.getTime() < RUNNING_LEASE_MS
  ) {
    return {
      runId: existing.id,
      monthKey,
      status: "already_running",
      threshold: existing.threshold,
      eligibleCount: existing.eligibleCount,
      exportedCount: existing.exportedCount,
      excludedCount: 0,
      purgedWithdrawnParents: 0,
      artifactUri: null,
      artifactSha256: null,
      dryRun,
    };
  }

  if (!dryRun) {
    if (!existing) {
      try {
        await db.trainingBatchRun.create?.({
          data: {
            id: runId,
            monthKey,
            status: "running",
            threshold,
            eligibleCount: 0,
            exportedCount: 0,
            artifactUri: null,
            artifactSha256: null,
            startedAt: now,
            completedAt: null,
          },
        });
      } catch (err) {
        if ((err as { code?: string })?.code === "P2002") {
          return {
            runId,
            monthKey,
            status: "already_running",
            threshold,
            eligibleCount: 0,
            exportedCount: 0,
            excludedCount: 0,
            purgedWithdrawnParents: 0,
            artifactUri: null,
            artifactSha256: null,
            dryRun,
          };
        }
        throw err;
      }
    } else {
      const claimed = await db.trainingBatchRun.updateMany?.({
        where: { id: existing.id, status: existing.status, startedAt: existing.startedAt },
        data: { status: "running", threshold, startedAt: now, completedAt: null },
      });
      if (claimed && typeof claimed.count === "number" && claimed.count === 0) {
        return {
          runId: existing.id,
          monthKey,
          status: "already_running",
          threshold: existing.threshold,
          eligibleCount: existing.eligibleCount,
          exportedCount: existing.exportedCount,
          excludedCount: 0,
          purgedWithdrawnParents: 0,
          artifactUri: null,
          artifactSha256: null,
          dryRun,
        };
      }
    }
  }

  let activeWriter: BatchArtifactWriter | null = null;
  let artifactUri: string | null = null;
  try {
    const pending = (await db.trainingFeedbackSample.findMany({
      where: { exportedBatchId: null },
      orderBy: { createdAt: "asc" },
      include: {
        child: {
          select: {
            birthYear: true,
            family: { select: { region: true } },
          },
        },
        socialEvent: { select: { origin: true } },
      },
    })) as SampleWithChild[];

    const parentConsentCache = new Map<string, { granted: boolean; textVersion: string | null }>();
    const childConsentCache = new Map<string, { active: boolean; jurisdiction: string | null }>();
    const withdrawnParents = new Set<string>();

    const eligibleRows: Array<{ sample: SampleWithChild; record: TrainingFeedbackRecord }> = [];
    let excludedCount = 0;

    for (const sample of pending) {
      let parentConsent = parentConsentCache.get(sample.parentId);
      if (!parentConsent) {
        const consents =
          db === prisma
            ? ((await currentConsents(sample.parentId)) ?? {})
            : await readConsentsFromClient(sample.parentId, db);
        const ai = consents[TRAINING_CONSENT_PURPOSE];
        parentConsent = { granted: ai?.granted === true, textVersion: ai?.textVersion ?? null };
        parentConsentCache.set(sample.parentId, parentConsent);
      }
      if (!parentConsent.granted) {
        withdrawnParents.add(sample.parentId);
        excludedCount += 1;
        continue;
      }

      const familyRegion = sample.child?.family?.region ?? null;
      let childConsent = childConsentCache.get(sample.childId);
      if (!childConsent) {
        const res = await checkActiveConsent(
          sample.childId,
          familyRegion ?? undefined,
          db as unknown as Pick<PrismaClient, "consentRecord">,
        );
        childConsent = {
          active: res.active,
          jurisdiction: res.jurisdiction ?? res.consent?.jurisdiction ?? null,
        };
        childConsentCache.set(sample.childId, childConsent);
      }

      const record = buildTrainingFeedbackRecord(sample, monthKey);
      const eligibility = evaluateTrainingEligibility({
        aiConsentGranted: parentConsent.granted,
        aiConsentTextVersion: parentConsent.textVersion ?? sample.consentTextVersion,
        childConsentActive: childConsent.active,
        childJurisdiction: childConsent.jurisdiction,
        familyRegion,
        childBirthYear: sample.child?.birthYear ?? null,
        messageText: record?.text ?? "",
        origin: sample.socialEvent?.origin,
        now,
      });

      if (!eligibility.eligible || !record) {
        excludedCount += 1;
        continue;
      }

      eligibleRows.push({ sample, record });
    }

    // Purge samples whose parent subsequently withdrew `ai_improvement` consent.
    if (!dryRun && withdrawnParents.size > 0) {
      await db.trainingFeedbackSample.deleteMany({
        where: { parentId: { in: [...withdrawnParents] } },
      });
    }

    if (eligibleRows.length < threshold) {
      if (!dryRun) {
        await db.trainingBatchRun.upsert({
          where: { monthKey },
          create: {
            id: runId,
            monthKey,
            status: "skipped_below_threshold",
            threshold,
            eligibleCount: eligibleRows.length,
            exportedCount: 0,
            artifactUri: null,
            artifactSha256: null,
            startedAt: now,
            completedAt: now,
          },
          update: {
            status: "skipped_below_threshold",
            threshold,
            eligibleCount: eligibleRows.length,
            exportedCount: 0,
            artifactUri: null,
            artifactSha256: null,
            completedAt: now,
          },
        });
      }
      return {
        runId,
        monthKey,
        status: "skipped_below_threshold",
        threshold,
        eligibleCount: eligibleRows.length,
        exportedCount: 0,
        excludedCount,
        purgedWithdrawnParents: withdrawnParents.size,
        artifactUri: null,
        artifactSha256: null,
        dryRun,
      };
    }

    const jsonl = `${eligibleRows.map((entry) => JSON.stringify(entry.record)).join("\n")}\n`;
    const artifactSha256 = createHash("sha256").update(jsonl, "utf8").digest("hex");

    if (!dryRun) {
      const outputDir = options.outputDir ?? env.TRAINING_BATCH_OUTPUT_DIR;
      activeWriter =
        options.writer ?? (outputDir ? createFileBatchArtifactWriter(outputDir) : null);
      if (!activeWriter) {
        throw new Error(
          "training_batch_writer_unconfigured: set TRAINING_BATCH_OUTPUT_DIR or provide a BatchArtifactWriter",
        );
      }
      const written = await activeWriter.write({
        runId,
        monthKey,
        jsonl,
        sha256: artifactSha256,
        exportedCount: eligibleRows.length,
        threshold,
        createdAt: now,
      });
      artifactUri = written.uri;

      const exportedIds = eligibleRows.map((entry) => entry.sample.id);
      const eligibleParentIds = [...new Set(eligibleRows.map((entry) => entry.sample.parentId))];
      await db.$transaction(async (tx) => {
        // Re-verify inside the commit transaction that no included parent withdrew `ai_improvement`
        // consent between snapshot evaluation and publication.
        for (const pid of eligibleParentIds) {
          const latest = await tx.parentConsentEvent.findFirst?.({
            where: { parentId: pid, purpose: TRAINING_CONSENT_PURPOSE },
            orderBy: { createdAt: "desc" },
            select: { action: true },
          });
          if (latest && latest.action !== "granted") {
            throw new Error("training_batch_consent_revoked_before_commit");
          }
        }

        const savedRun = await tx.trainingBatchRun.upsert({
          where: { monthKey },
          create: {
            id: runId,
            monthKey,
            status: "exported",
            threshold,
            eligibleCount: eligibleRows.length,
            exportedCount: eligibleRows.length,
            artifactUri,
            artifactSha256,
            startedAt: now,
            completedAt: now,
          },
          update: {
            status: "exported",
            threshold,
            eligibleCount: eligibleRows.length,
            exportedCount: eligibleRows.length,
            artifactUri,
            artifactSha256,
            completedAt: now,
          },
        });
        const stamped = await tx.trainingFeedbackSample.updateMany({
          where: { id: { in: exportedIds }, exportedBatchId: null },
          data: { exportedBatchId: savedRun?.id ?? runId },
        });
        // If any included sample was revoked/deleted or already stamped concurrently, abort and clean up.
        if (stamped && typeof stamped.count === "number" && stamped.count !== exportedIds.length) {
          throw new Error(
            `training_batch_samples_revoked_during_export: expected ${exportedIds.length}, stamped ${stamped.count}`,
          );
        }
      });
    }

    return {
      runId,
      monthKey,
      status: "exported",
      threshold,
      eligibleCount: eligibleRows.length,
      exportedCount: eligibleRows.length,
      excludedCount,
      purgedWithdrawnParents: withdrawnParents.size,
      artifactUri,
      artifactSha256,
      dryRun,
    };
  } catch (err) {
    if (!dryRun) {
      if (artifactUri) {
        await activeWriter?.cleanup?.(artifactUri).catch(() => {});
      }
      await db.trainingBatchRun.updateMany?.({
        where: { monthKey, status: "running" },
        data: { status: "failed", artifactUri: null, artifactSha256: null, completedAt: now },
      }).catch(() => {});
    }
    throw err;
  }
}

/** Scheduler tick: runs once per UTC month on the configured day/hour when `TRAINING_BATCH_ENABLED=true`. */
export async function runMonthlyTrainingBatchDue(
  now: Date = new Date(),
  env: NodeJS.ProcessEnv = process.env,
  writer?: BatchArtifactWriter,
): Promise<TrainingBatchResult | null> {
  if (!trainingBatchEnabled(env)) return null;
  if (now.getUTCDate() !== trainingBatchDayOfMonthUtc(env)) return null;
  if (now.getUTCHours() !== trainingBatchHourUtc(env)) return null;
  const monthKey = previousUtcMonthKey(now);
  const claimKey = `jobs:training-feedback-batch:${monthKey}`;
  const claim = await getRedis()
    .set(claimKey, now.toISOString(), "EX", CLAIM_TTL_SECONDS, "NX")
    .catch(() => null);
  if (claim !== "OK") return null;
  try {
    const result = await runMonthlyTrainingBatch({ monthKey, now, env, writer });
    console.log(
      `[training-batch] ${result.monthKey}: status=${result.status} eligible=${result.eligibleCount} exported=${result.exportedCount} threshold=${result.threshold} excluded=${result.excludedCount}`,
    );
    return result;
  } catch (err) {
    await getRedis().del(claimKey).catch(() => {});
    throw err;
  }
}

let timer: NodeJS.Timeout | null = null;

export function startTrainingFeedbackBatchScheduler(env: NodeJS.ProcessEnv = process.env): void {
  if (env.JOBS_ENABLED === "0" || env.NODE_ENV === "test") return;
  if (!trainingBatchEnabled(env)) return;
  if (timer) return;
  const tick = () =>
    runMonthlyTrainingBatchDue(new Date(), env).catch((err) =>
      console.error("[training-batch] tick failed", err instanceof Error ? err.message : String(err)),
    );
  timer = setInterval(tick, TICK_MS);
  timer.unref();
  console.log(
    `[training-batch] scheduler started (day=${trainingBatchDayOfMonthUtc(env)} hour=${trainingBatchHourUtc(env)}:00 UTC, minVotes=${trainingBatchMinVotes(env)})`,
  );
}

export function stopTrainingFeedbackBatchScheduler(): void {
  if (timer) clearInterval(timer);
  timer = null;
}

async function readConsentsFromClient(
  parentId: string,
  client: PrismaClient,
): Promise<Record<string, { granted: boolean; at: Date; textVersion: string }>> {
  const rows =
    (await client.parentConsentEvent.findMany({
      where: { parentId },
      orderBy: { createdAt: "desc" },
      select: { purpose: true, action: true, textVersion: true, createdAt: true },
    })) ?? [];
  const out: Record<string, { granted: boolean; at: Date; textVersion: string }> = {};
  for (const row of rows) {
    if (out[row.purpose]) continue;
    out[row.purpose] = { granted: row.action === "granted", at: row.createdAt, textVersion: row.textVersion };
  }
  return out;
}
