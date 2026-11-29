# ADR-0050: Consented real-user feedback storage and monthly training batches

Status: accepted (Epic `#1305` item 8)

## Context

ADR-0044 introduced parent voting on flagged `SocialEvent` rows (`SocialEventFeedback`) with counts-only
aggregation and deliberately did not store message text on the vote row. Epic `#1305` (Karim's 29 Nov 2026
Monday build decisions) requires storing consented parent votes paired with their message as real-user
feedback for model improvement, and exporting a monthly training batch that skips any month with fewer
than 2,000 eligible new votes.

This must coexist with ADR-0044 (unconsented parents keep counts-only votes with no message copy),
ADR-0043 / `#1305` F1 (`ai_improvement` opt-in consent and zero training on US under-13 data), and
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

## Consequences and costs

- Existing unconsented families and all ADR-0044 tests remain unaffected; no plaintext message text is
  ever logged or written to Redis.
- Because `TrainingFeedbackSample` cascades from `SocialEvent`, samples also expire with raw vault
  retention (`RETENTION_DAYS`, default 90 days) unless exported earlier — preventing orphaned child text
  from outliving the vault retention window.
- Conservative year-only US age check (`year - birthYear <= 13`) excludes 13-year-old US children until
  the calendar year they turn 14; this deliberately errs on the side of COPPA compliance.
