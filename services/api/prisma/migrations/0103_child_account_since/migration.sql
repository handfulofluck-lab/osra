-- Since when a Windows computer's report says what it says about the child's account, by the server's clock.
-- Null: the device does not say (every phone, a Mac, an older Windows build). Rollback: DROP COLUMN "childAccountSince".
ALTER TABLE "Device" ADD COLUMN "childAccountSince" TIMESTAMPTZ(3);
