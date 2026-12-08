-- #1371 (WP1 / M1 Approval 1): additive proof columns on `parent_consent_events`.
-- All columns are nullable so existing `signup-v1` rows and any rollback stay intact.
ALTER TABLE "parent_consent_events"
  ADD COLUMN IF NOT EXISTS "event_type" TEXT,
  ADD COLUMN IF NOT EXISTS "document_hashes" JSONB,
  ADD COLUMN IF NOT EXISTS "exact_wording" TEXT,
  ADD COLUMN IF NOT EXISTS "auth_event" TEXT,
  ADD COLUMN IF NOT EXISTS "authority_confirmed" BOOLEAN,
  ADD COLUMN IF NOT EXISTS "region" TEXT;
