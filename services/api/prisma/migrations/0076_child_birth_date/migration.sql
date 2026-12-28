-- #1372: the full date of birth, so the under-13 and age-18 rules apply on the birthday itself.
-- NULL only on a child added before this column existed: the date is never guessed, and such a child stays closed
-- in production until a parent enters it. "birthYear" is still written, for the older apps that read it.
-- Rollback: ALTER TABLE "Child" DROP COLUMN "birthDate", DROP COLUMN "protectionEndConfirmedAt", DROP COLUMN "protectionEndConfirmedBy",
--             DROP COLUMN "protectionRestartedAt";
--           ALTER TABLE "ChildBirthYearChange" DROP COLUMN "fromDate", DROP COLUMN "toDate";
--           ALTER TABLE "ConsentRecord" DROP COLUMN "ageGroup";
-- AlterTable
ALTER TABLE "Child" ADD COLUMN "birthDate" DATE,
ADD COLUMN "protectionEndConfirmedAt" TIMESTAMPTZ(3),
ADD COLUMN "protectionEndConfirmedBy" TEXT,
ADD COLUMN "protectionRestartedAt" TIMESTAMPTZ(3);

-- AlterTable
ALTER TABLE "ChildBirthYearChange" ADD COLUMN "fromDate" DATE,
ADD COLUMN "toDate" DATE;

-- Legal pack Schedule 3.6: the age group on the day of consent. NULL on older records: it is never filled in later,
-- because the group on that day is not known.
-- AlterTable
ALTER TABLE "ConsentRecord" ADD COLUMN "ageGroup" TEXT;
