-- #1372: when a US child under 13, just added, is deleted because the parent's consent never came.
-- NULL for every other child, for every child stored before this column, and once consent is no longer awaited.
-- Rollback: DROP TRIGGER "restore_consent_wait_ended" ON "Child"; DROP INDEX "Child_consentDueAt_idx"; ALTER TABLE "Child" DROP COLUMN "consentDueAt";
-- AlterTable
ALTER TABLE "Child" ADD COLUMN "consentDueAt" TIMESTAMPTZ(3);

-- CreateIndex
CREATE INDEX "Child_consentDueAt_idx" ON "Child"("consentDueAt");

-- For the record of 0107: a backup from before the consent brings the old date back, and the child would be deleted for it.
CREATE TRIGGER "restore_consent_wait_ended" AFTER UPDATE OF "consentDueAt" ON "Child"
  FOR EACH ROW WHEN (OLD."consentDueAt" IS NOT NULL AND NEW."consentDueAt" IS NULL)
  EXECUTE FUNCTION "osra_note_act"('consent_wait_ended', 'id');
