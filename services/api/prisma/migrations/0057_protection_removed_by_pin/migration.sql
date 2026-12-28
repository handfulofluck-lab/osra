-- #1419: a PIN-authorised protection removal is not tampering. Record it so the setup-incomplete
-- alert stays quiet and the parent's device list stops calling the phone online.
ALTER TABLE "Device"
  ADD COLUMN "protectionRemovedAt" TIMESTAMPTZ(3),
  ADD COLUMN "protectionRemovedReason" TEXT;
