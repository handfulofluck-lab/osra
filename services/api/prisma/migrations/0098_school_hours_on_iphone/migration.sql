-- Issue #1627: school hours start to work on an iPhone. The parent says yes to it first, so every child starts with no.

ALTER TABLE "RuleSet" ADD COLUMN "schoolHoursOnIphone" BOOLEAN NOT NULL DEFAULT false;
