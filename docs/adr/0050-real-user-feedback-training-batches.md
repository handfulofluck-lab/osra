# ADR-0050: Consented real-user feedback storage and monthly training batches

Status: accepted (Epic `#1305` item 8); storage and retention amended 24 Dec 2026, see the end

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
   - The row holds the vote and a link to the alert, never the message or a copy of it (amended 24 Dec 2026).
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
     `cleanup()`. A published set is deleted within 30 days after its run, in the bucket and in our records (amended
     24 Dec 2026); post-publication
     revocation or legal deletes are executed by Codex by deleting `TrainingBatchRun.artifactUri` and
     updating the audit ledger.
   - **Free-text privacy classification:** `buildTrainingFeedbackRecord` strips all structured identifiers
     and runs deterministic direct-identifier scrubbing (`redactDirectIdentifiers`: URLs → `[URL]`, emails
     → `[EMAIL]`, `@handles` → `[HANDLE]`, phone numbers → `[PHONE]`). Even after scrubbing, exported
     records remain classified as **sensitive personal data**
     (`manifest.sensitivity = "sensitive_user_text_redacted"`) because free text can still contain informal
     names, schools, or contextual clues. Exports stay strictly inside `eu-central-1` with KMS/SSE
     encryption, IAM least privilege, zero public access, and deletion within 30 days after the run.

## Consequences and costs

- Existing unconsented families and all ADR-0044 tests remain unaffected; no plaintext message text is
  ever logged or written to Redis.
- Because `TrainingFeedbackSample` cascades from `SocialEvent`, a vote that never reaches a batch is deleted
  with its alert (`RETENTION_DAYS`, default 90 days).
- Conservative year-only US age check (`year - birthYear <= 13`) excludes 13-year-old US children until
  the calendar year they turn 14; this deliberately errs on the side of COPPA compliance.

## Amendment 2026-12-24: training data is deleted as the signed legal text says (#1373)

The legal text signed on 24 Dec 2026 (Section 3.4, Schedule 5 and Schedule 11.7) sets two times: raw training intake
within 24 hours after preprocessing and quality checks, and pseudonymized training sets within 30 days after the
training or evaluation run. This ADR allowed up to 90 days for both.

**Raw messages: no copy is stored.** A vote may wait months for 2,000 others, so a copy of the message can't wait with it.
`TrainingFeedbackSample.messageCipher` is dropped (migration 0092). The monthly run reads the text from the alert
(`SocialEvent.previewCipher`), removes the identifiers and writes the set. The raw text exists only in that process's
memory. A vote whose alert has no text any more is left out. The alert itself keeps its own time (90 days); that is the
safety check's data, not training data.

**Training sets: 29 days, counted from the export.** The training run always comes after the export, so this is never later
than the signed text, and the spare day covers a lost one. A training run must start and end within those 29 days, or
use a new set. `jobs/trainingDataExpiry.ts` runs every half hour on every server, also while the export is off. It deletes

- the set's file and manifest in `TRAINING_BATCH_OUTPUT_DIR`,
- the vote rows of that set, even when the file can't be reached,
- the path in `TrainingBatchRun`; `artifactDeletedAt` records when. The month, the counts and the checksum stay as evidence.
- files left by a run that was killed before it saved its row.

A set outside this server's reach is never recorded as deleted (see the amendment of 25 Dec).

**Bucket.** `infra/terraform/ml-training` deletes everything under `input/` after at most 29 days, because S3 rounds up to the
next midnight UTC. Model files keep their own setting. That bucket still accepts nothing derived from a child's message
(ADR-0033 and its README); this rule doesn't change that.

**Cost.** After a set is deleted, a parent who sends the same vote again on an alert that still exists creates a new row,
which can enter a later set.

**Before any training intake opens:** see the amendment of 25 Dec.

## Amendment 2026-12-25: withdrawal, the bucket and the alarms (#1373)

**A record leaves an exported set when its vote row is gone.** Every way out already deletes that row: a withdrawn or
changed vote, a withdrawn consent, a deleted child, parent or family, and an alert past its 90 days. The clean-up also
deletes the exported rows of a child without a valid consent. It then compares each set with its rows, writes the
set again without the missing ones, and updates the checksum, the count and the manifest. A set without rows is deleted.
The 29 days are not restarted. A set can fall below 2,000 records this way; that number is a condition for the export only.

**When.** The clean-up runs every half hour, and at once when a parent withdraws the consent. If the API can't reach the
set, the task that holds it does the work on its next run.

**The bucket.** With `TRAINING_BATCH_BUCKET` set, a set is written straight to `input/feedback/` in that bucket, in Frankfurt
only, with no copy on a server. A delete covers all versions and is confirmed by listing them again. If anything is
left, the set isn't recorded as deleted and the run counts as failed. Files that belong to no stored set are deleted after
two hours. Production refuses the variable (`check-production-taskdef.mjs`): the bucket accepts nothing derived from a
child's message until a design and review of its own (ADR-0033), and the API's role has no access to it.

**Who cleans the bucket.** The task that exports also runs `node dist/scripts/run-training-cleanup.js`, at least every half
hour while a set exists. An API server that finds work it can't reach logs `training_data_expiry_waiting`, never `completed`.

**Alarms.** `infra/terraform/env/training_data_alarms.tf` mails on the first `training_data_expiry_failed`, and after an hour
without `training_data_expiry_completed`. So a set that waits for a task that doesn't run raises an alarm too.

**A training run** must take its set right before it starts, check it against `TrainingBatchRun.artifactSha256`, and delete
its own copy at the end. A withdrawal during a run can't reach that copy, and doesn't undo what a model has learned; the signed
text says so.

**Before any training intake opens:** the separate consent and its approval table, and the sample code reading that table
instead of `ai_improvement` (#1373); the bucket's design and review; the scheduled task and its permissions; and the alarms
applied on the server. Each needs its own go.
