-- Issue #1172: Bedtime and School hours get an on/off switch. Existing children keep what they have (on);
-- a new child is created with both off (its school days stay Mon-Fri, which the daily limits read), so no
-- routine runs until a parent turns it on.

ALTER TABLE "RuleSet" ADD COLUMN "bedtimeEnabled" BOOLEAN NOT NULL DEFAULT true;
ALTER TABLE "RuleSet" ADD COLUMN "schoolHoursEnabled" BOOLEAN NOT NULL DEFAULT true;
