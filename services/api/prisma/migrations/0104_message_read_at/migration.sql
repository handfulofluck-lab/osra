-- ADR-0096 (#1430): when the phone read the message, worked out from how long ago that was when it sent it. Null: the
-- phone did not say (every row from before, and every older app), then "createdAt" counts.
-- Rollback: DROP COLUMN "capturedAt".
ALTER TABLE "SocialEvent" ADD COLUMN "capturedAt" TIMESTAMP(3);
