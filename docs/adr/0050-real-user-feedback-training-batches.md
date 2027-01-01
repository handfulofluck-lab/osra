# ADR-0050: Consented real-user feedback storage and monthly training batches

Status: accepted (Epic `#1305` item 8)

## Context

ADR-0044 introduced parent voting on flagged `SocialEvent` rows (`SocialEventFeedback`) with counts-only
aggregation and deliberately did not store message text on the vote row. Epic `#1305` (Karim's 29 Nov 2026
Monday build decisions) requires storing consented parent votes paired with their message as real-user
feedback for model improvement, and exporting a monthly training batch that skips any month with fewer
than 2,000 eligible new votes.

This must coexist with ADR-0044 (unconsented parents keep counts-only votes with no message copy),
ADR-0059 / `#1305` F1 (`ai_improvement` opt-in consent and zero training on US under-13 data), and
ADR-0013 / `#442` (explicit, countable erasure on vote withdrawal, consent withdrawal, child deletion,
parent deletion, family deletion, and vault retention).

## Decision

1. **Separate consented training table (`TrainingFeedbackSample`), leaving `SocialEventFeedback` unchanged.**
   - Migration `0049_training_feedback_batches` adds `TrainingFeedbackSample` (one current row per
     `(socialEventId, parentId)`) and `TrainingBatchRun` (one audit row per UTC `monthKey`).
   - Message text is stored encrypted at rest via `encryptSnippet(...)` (`messageCipher`), never in
     plaintext in Postgres, Redis, or logs.
   - `SocialEventFeedback` remains untouched for all ADR-0044 views and counts-only aggregation.
2. **Strict consent and COPPA eligibility gate at both write time and export time.**
   - `evaluateTrainingEligibility` requires all four conditions:
     1. Voting parent currently holds `ai_improvement` consent (`currentConsents(parentId)`).
     2. Child currently holds an active `ConsentRecord`.
     3. Child is NOT US under-13: because OSRA stores `Child.birthYear` without month/day, US families
        use the conservative bound `now.getUTCFullYear() - birthYear <= 13` (and missing/invalid
        `birthYear` fails closed for US).
     4. Decrypted message preview is non-empty.
   - On `POST /v1/social/events/:id/feedback`, eligible votes upsert `TrainingFeedbackSample` (changing a
     verdict resets `exportedBatchId = null` so the corrected label enters the next batch); ineligible
     votes never store a sample and delete any stale sample for that `(socialEventId, parentId)`.
3. **Complete erasure and withdrawal guarantees.**
   - `DELETE /v1/social/events/:id/feedback` deletes the corresponding `TrainingFeedbackSample`.
   - `PUT /v1/me/consents/ai_improvement` with `granted: false` purges all `TrainingFeedbackSample` rows
     for that parent immediately.
   - `TrainingFeedbackSample` cascades from `SocialEvent`, `Parent`, `Child`, and `Family`, and is named
     explicitly in `CHILD_SCOPED_DELETE_ORDER`, `FAMILY_SCOPED_DELETES`, and `PARENT_SCOPED_DELETES` so
     `test/account-deletion.test.ts` proves full coverage.
4. **Monthly training batch (`jobs/trainingFeedbackBatch.ts` + `scripts/run-training-batch.ts`).**
   - Default threshold is **2,000** eligible unexported votes (`TRAINING_BATCH_MIN_VOTES`, default `2000`).
   - If fewer than 2,000 eligible unexported votes exist, the run records `TrainingBatchRun` with
     `status = "skipped_below_threshold"` and leaves `exportedBatchId = null` so votes carry forward to
     the next month.
   - At `>= 2,000` eligible votes, the job writes a de-identified JSONL batch (`id` = truncated SHA-256 of
     sample id, `text`, `label`, flag-time metadata, `provenance.kind = "real_user_feedback"`, zero
     family/parent/child/event/contact/name identifiers) plus a sibling `.manifest.json` with SHA-256,
     records `TrainingBatchRun` (`status = "exported"`), and stamps `exportedBatchId` inside a single
     database transaction.
   - Any parent whose `ai_improvement` consent was withdrawn before batch time is excluded and purged.
   - The in-process monthly scheduler is **default OFF** (`TRAINING_BATCH_ENABLED=true` required); AWS
     Frankfurt scheduled deployment (`scripts/run-training-batch.ts` + Frankfurt bucket upload) is owned
     by Codex.
   - Since 1 January 2027 `scripts/check-production-taskdef.mjs` refuses `TRAINING_BATCH_ENABLED=true` for the live
     server: the value must be `false` or left out. Switching the export on means changing that check in a reviewed
     change of its own.
5. **Frankfurt deployment, publication, cleanup, and free-text privacy contract.**
   - **Single run owner and serialization:** In Frankfurt (`eu-central-1`), **one dedicated scheduled ECS
     task** running `scripts/run-training-batch.ts` owns the monthly export, with `TRAINING_BATCH_ENABLED`
     left unset/off on the API service containers (`osra-production-api`). As defense in depth against
     overlapping manual + scheduled invocations, `runMonthlyTrainingBatch` acquires a DB-level
     `TrainingBatchRun.status = "running"` claim (30-minute lease, unique on `monthKey`) before evaluating
     or writing any artifact; concurrent callers return `status = "already_running"`.
   - **Publication lifecycle and cleanup:** Artifacts are written to local staging first, then committed
     inside a single `db.$transaction` that re-verifies every included parent still holds `ai_improvement`
     consent and asserts `updateMany` stamped all `exportedIds.length` rows. If the DB transaction fails or
     any included sample or consent was revoked before commit, the transaction rolls back,
     `BatchArtifactWriter.cleanup` immediately deletes both `.jsonl` and `.manifest.json`, and
     `TrainingBatchRun` is marked `status = "failed"`. Only after `runMonthlyTrainingBatch` returns
     `status = "exported"` may Codex's Frankfurt task upload the staged artifact to the restricted
     Frankfurt training bucket. Downstream training jobs MUST read only batches recorded in
     `TrainingBatchRun` with `status = "exported"` and verified against `artifactSha256`.
   - **Retention and deletion owner:** Uncommitted/failed local staging files are deleted immediately by
     `cleanup()`. Published Frankfurt training-bucket objects expire via S3 lifecycle rule at `<= 90 days`
     (matching vault `RETENTION_DAYS`, configured by Codex in Frankfurt Terraform); post-publication
     revocation or legal deletes are executed by Codex by deleting `TrainingBatchRun.artifactUri` and
     updating the audit ledger.
   - **Free-text privacy classification:** `buildTrainingFeedbackRecord` strips all structured identifiers
     and runs deterministic direct-identifier scrubbing (`redactDirectIdentifiers`: URLs → `[URL]`, emails
     → `[EMAIL]`, `@handles` → `[HANDLE]`, phone numbers → `[PHONE]`). Even after scrubbing, exported
     records remain classified as **sensitive personal data**
     (`manifest.sensitivity = "sensitive_user_text_redacted"`) because free text can still contain informal
     names, schools, or contextual clues. Exports stay strictly inside `eu-central-1` with KMS/SSE
     encryption, IAM least privilege, zero public access, and `<= 90`-day retention.

## Consequences and costs

- Existing unconsented families and all ADR-0044 tests remain unaffected; no plaintext message text is
  ever logged or written to Redis.
- Because `TrainingFeedbackSample` cascades from `SocialEvent`, samples also expire with raw vault
  retention (`RETENTION_DAYS`, default 90 days) unless exported earlier — preventing orphaned child text
  from outliving the vault retention window.
- Conservative year-only US age check (`year - birthYear <= 13`) excludes 13-year-old US children until
  the calendar year they turn 14; this deliberately errs on the side of COPPA compliance.
