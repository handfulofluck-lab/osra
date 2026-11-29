-- #1305 item 7 / ADR-0053: Encrypted before/after message context window on flagged SocialEvents.
-- Nullable so existing events and production (switch OFF) store nothing; inherits SocialEvent
-- retention (RETENTION_DAYS) and Child/Family cascade deletion automatically.
ALTER TABLE "SocialEvent" ADD COLUMN "contextCipher" TEXT;
