-- ADR-0096 section 8 (#2549): which phone's notification told a message, and which line of an open chat has used that.
-- Both null for every row from before and for every message that didn't come from a notification.
-- The mark goes with the phone's row (unpairing) and with the message. No words and no name are added.
-- Rollback: DROP COLUMN "noticeDeviceId", DROP COLUMN "noticeUsedById" (the index and the key go with the column).
ALTER TABLE "SocialEvent" ADD COLUMN "noticeDeviceId" TEXT, ADD COLUMN "noticeUsedById" TEXT;
CREATE INDEX "SocialEvent_noticeDeviceId_idx" ON "SocialEvent"("noticeDeviceId");
ALTER TABLE "SocialEvent" ADD CONSTRAINT "SocialEvent_noticeDeviceId_fkey"
  FOREIGN KEY ("noticeDeviceId") REFERENCES "Device"("id") ON DELETE SET NULL ON UPDATE CASCADE;
