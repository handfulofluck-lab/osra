-- ADR-0076 (#1981): the two switches for incoming message previews. Both start off for every existing and new
-- family. A missing value also reads as off, so no backfill is needed.

ALTER TABLE "Family"
  ADD COLUMN "incomingPreviewsEnabled" BOOLEAN NOT NULL DEFAULT false,
  ADD COLUMN "incomingPreviewsVersion" INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN "incomingPreviewsChangedAt" TIMESTAMPTZ(3),
  ADD COLUMN "incomingPreviewsChangedBy" TEXT;

ALTER TABLE "RuleSet" ADD COLUMN "incomingPreviews" JSONB NOT NULL DEFAULT '{}';
