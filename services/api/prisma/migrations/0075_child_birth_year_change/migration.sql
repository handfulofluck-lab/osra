-- #1372: who corrected a child's birth year, from what, to what and when.
-- Rollback: DROP TABLE "ChildBirthYearChange";
-- CreateTable
CREATE TABLE "ChildBirthYearChange" (
    "id" TEXT NOT NULL,
    "familyId" TEXT NOT NULL,
    "childId" TEXT NOT NULL,
    "parentId" TEXT NOT NULL,
    "fromYear" INTEGER NOT NULL,
    "toYear" INTEGER NOT NULL,
    "createdAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "ChildBirthYearChange_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "ChildBirthYearChange_childId_createdAt_idx" ON "ChildBirthYearChange"("childId", "createdAt");

-- AddForeignKey
ALTER TABLE "ChildBirthYearChange" ADD CONSTRAINT "ChildBirthYearChange_childId_fkey" FOREIGN KEY ("childId") REFERENCES "Child"("id") ON DELETE RESTRICT ON UPDATE CASCADE;
