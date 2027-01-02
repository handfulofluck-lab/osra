-- #1373: a parent who turned AI model learning off has a ledger of its own, which the triggers of 0107 don't watch. Without
-- this a backup would bring the yes back (`src/lib/restoreReplay.ts`). Only ids, the state and which public notice it was are
-- noted.
-- Rollback: DROP TRIGGER "restore_ai_learning_off" ON "approval2_consent_events";
CREATE TRIGGER "restore_ai_learning_off" AFTER INSERT ON "approval2_consent_events"
  FOR EACH ROW WHEN (NEW."state" <> 'consented')
  EXECUTE FUNCTION "osra_note_act"('ai_learning_off', 'parent_id', 'id', 'child_id', 'consent_id', 'state', 'notice_version', 'notice_hash');
