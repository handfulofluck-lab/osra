-- ADR-0096 (#1430): when the phone read the message, worked out from how long ago that was when it sent it. Null: the
-- phone did not say (every row from before, and every older app), then "createdAt" counts.
-- "writtenAt": the message's own time, as its app gave it. Null: not known, then the time of reading counts.
-- Rollback: DROP COLUMN "capturedAt", DROP COLUMN "writtenAt".
ALTER TABLE "SocialEvent" ADD COLUMN "capturedAt" TIMESTAMP(3), ADD COLUMN "writtenAt" TIMESTAMP(3);
