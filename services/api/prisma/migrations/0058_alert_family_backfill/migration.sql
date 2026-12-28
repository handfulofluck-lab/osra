-- #1506: the parent alert list now filters on "Alert"."familyId" alone (index-backed) instead of
-- joining "Child". Re-run the 0053 backfill so no child-scoped row written before every producer
-- set familyId is hidden from its family. Idempotent; touches only rows still NULL.
UPDATE "Alert" a
SET "familyId" = c."familyId"
FROM "Child" c
WHERE a."childId" = c."id"
  AND a."familyId" IS NULL;
