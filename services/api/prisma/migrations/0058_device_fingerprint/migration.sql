-- #1409: domain-separated SHA-256 hash of ANDROID_ID (a stable per-device identifier, stripped
-- from API responses and logs) so re-pairing the same physical phone to the same child retires its
-- prior Device row without disturbing a distinct sibling handset of the same model.
ALTER TABLE "Device" ADD COLUMN "deviceFingerprint" TEXT;
CREATE INDEX "Device_childId_deviceFingerprint_idx" ON "Device"("childId", "deviceFingerprint");
