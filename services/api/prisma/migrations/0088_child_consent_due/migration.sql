-- #1372: when a US child under 13, just added, is deleted because the parent's consent never came.
-- NULL for every other child, for every child stored before this column, and once consent is no longer awaited.
-- Rollback: DROP INDEX "Child_consentDueAt_idx"; ALTER TABLE "Child" DROP COLUMN "consentDueAt";
-- AlterTable
ALTER TABLE "Child" ADD COLUMN "consentDueAt" TIMESTAMPTZ(3);

-- CreateIndex
CREATE INDEX "Child_consentDueAt_idx" ON "Child"("consentDueAt");
