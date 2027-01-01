-- #1373, ADR-0050 amendment of 24 Dec 2026: the signed legal text (24 Dec 2026, Section 3.4 and Schedule 11.7).
-- A vote no longer carries a copy of the message, so no raw training text waits in the database.
-- A training set is deleted within 30 days; `artifactDeletedAt` records when.
-- The dropped column held no rows on any server (0 samples on staging, 24 Dec 2026; no production server yet).
-- Rollback: ALTER TABLE "TrainingFeedbackSample" ADD COLUMN "messageCipher" TEXT NOT NULL DEFAULT '';
--           ALTER TABLE "TrainingBatchRun" DROP COLUMN "artifactDeletedAt";
ALTER TABLE "TrainingFeedbackSample" DROP COLUMN "messageCipher";
ALTER TABLE "TrainingBatchRun" ADD COLUMN "artifactDeletedAt" TIMESTAMPTZ(3);
