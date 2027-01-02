-- #1477: the parent's agreement for a US child under 13 has a table of its own, which the triggers of 0107 don't watch.
-- Without this a backup would bring a withdrawn agreement back (`src/lib/restoreReplay.ts`). Only ids are noted.
-- Rollback: DROP TRIGGER "restore_us_consent_withdrawn" ON "us_child_consents";
CREATE TRIGGER "restore_us_consent_withdrawn" AFTER UPDATE OF "withdrawn_at" ON "us_child_consents"
  FOR EACH ROW WHEN (OLD."withdrawn_at" IS NULL AND NEW."withdrawn_at" IS NOT NULL)
  EXECUTE FUNCTION "osra_note_act"('us_consent_withdrawn', 'child_id', 'id');
