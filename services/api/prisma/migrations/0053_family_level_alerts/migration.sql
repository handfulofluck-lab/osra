-- #1129: family-level alerts (such as `child_deleted` co-parent notices) outlive a deleted child row.
ALTER TABLE "Alert" ADD COLUMN "familyId" TEXT;
UPDATE "Alert" a SET "familyId" = c."familyId" FROM "Child" c WHERE a."childId" = c."id" AND a."familyId" IS NULL;
ALTER TABLE "Alert" ALTER COLUMN "childId" DROP NOT NULL;
ALTER TABLE "Alert" ADD CONSTRAINT "Alert_familyId_fkey" FOREIGN KEY ("familyId") REFERENCES "Family"("id") ON DELETE CASCADE ON UPDATE CASCADE;
CREATE INDEX "Alert_familyId_createdAt_idx" ON "Alert"("familyId", "createdAt");
