-- #2400: the family that is deleted after seven days, when its owner has no other way to prove who they are.
-- One row for each family. A new request takes the place of one that has ended.
-- "membersChangedAt": when a parent or a paired device last left the family. Before this migration nobody wrote that down,
-- so for every family it starts now, never "long ago".
-- Rollback: DROP TABLE "FamilyDeletionRequest"; ALTER TABLE "Family" DROP COLUMN "membersChangedAt".
CREATE TABLE "FamilyDeletionRequest" (
    "id" TEXT NOT NULL,
    "familyId" TEXT NOT NULL,
    "parentId" TEXT NOT NULL,
    "state" TEXT NOT NULL DEFAULT 'waiting',
    "days" INTEGER NOT NULL DEFAULT 7,
    "ownerOnly" BOOLEAN NOT NULL DEFAULT false,
    "withoutAuthenticator" BOOLEAN NOT NULL DEFAULT false,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "deleteAt" TIMESTAMP(3) NOT NULL,
    "remindedAt" TIMESTAMP(3),
    "claimedAt" TIMESTAMP(3),
    "outcomeAt" TIMESTAMP(3),
    CONSTRAINT "FamilyDeletionRequest_pkey" PRIMARY KEY ("id")
);
CREATE UNIQUE INDEX "FamilyDeletionRequest_familyId_key" ON "FamilyDeletionRequest"("familyId");
CREATE INDEX "FamilyDeletionRequest_parentId_idx" ON "FamilyDeletionRequest"("parentId");
CREATE INDEX "FamilyDeletionRequest_state_deleteAt_idx" ON "FamilyDeletionRequest"("state", "deleteAt");
ALTER TABLE "FamilyDeletionRequest" ADD CONSTRAINT "FamilyDeletionRequest_parentId_fkey" FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE;
ALTER TABLE "Family" ADD COLUMN "membersChangedAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP;
