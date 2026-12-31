-- #2024: why a pause was announced, so that a failed payment that turns into an ended plan gets new words and a new
-- warning, and whether the second warning of an ended plan is the one that counts.
ALTER TABLE "service_pauses"
  ADD COLUMN "reason" TEXT,
  ADD COLUMN "reminded" BOOLEAN NOT NULL DEFAULT false,
  ADD CONSTRAINT "service_pauses_reason_check" CHECK ("reason" IN ('payment', 'store_paused', 'ended'));
