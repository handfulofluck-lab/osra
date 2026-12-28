-- #2484 part 9: which code from a YouTuber a family used, and when. Only a code the team gave out (checked in
-- lib/creatorCode.ts). Null: none. Deleted with the family. Rollback: DROP COLUMN both.
ALTER TABLE "Family" ADD COLUMN "creator_code" VARCHAR(20), ADD COLUMN "creator_code_at" TIMESTAMPTZ(3);
ALTER TABLE "Family" ADD CONSTRAINT "Family_creator_code_check"
  CHECK (("creator_code" IS NULL) = ("creator_code_at" IS NULL) AND "creator_code" ~ '^[A-Z0-9]{3,20}$');
