-- #442: a consent record belongs to its child and goes with the child ("ConsentRecord_childId_fkey" stays). The link to
-- the parent who gave it goes, so a family can be deleted when one of its parents gave consent in an earlier family.
-- No row changes. The API before this change runs on it unchanged.
-- Rollback, when every "parentId" still has its "Parent" row: ALTER TABLE "ConsentRecord" ADD CONSTRAINT
-- "ConsentRecord_parentId_fkey" FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE NO ACTION ON UPDATE CASCADE.
ALTER TABLE "ConsentRecord" DROP CONSTRAINT "ConsentRecord_parentId_fkey";
