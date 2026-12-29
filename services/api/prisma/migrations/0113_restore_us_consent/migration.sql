-- #1477: a parent who withdraws before the payment came has no `ConsentRecord` yet, so nothing noted it. Without this a
-- backup would bring the agreement back, and the next payment would complete it (`src/lib/restoreReplay.ts`).
-- Rollback: DROP TRIGGER "restore_us_consent_withdrawn" ON "us_child_consents";
CREATE TRIGGER "restore_us_consent_withdrawn" AFTER UPDATE OF "withdrawn_at" ON "us_child_consents"
  FOR EACH ROW WHEN (OLD."withdrawn_at" IS NULL AND NEW."withdrawn_at" IS NOT NULL)
  EXECUTE FUNCTION "osra_note_act"('us_consent_withdrawn', 'child_id');
