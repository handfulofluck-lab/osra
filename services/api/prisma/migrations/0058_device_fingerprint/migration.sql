-- #1409: opaque per-install hardware fingerprint (salted SHA-256 of ANDROID_ID / vendor id)
-- so re-pairing the same physical phone to the same child retires its prior Device row without
-- disturbing a distinct sibling handset of the same model.
ALTER TABLE "Device" ADD COLUMN "deviceFingerprint" TEXT;
CREATE INDEX "Device_childId_deviceFingerprint_idx" ON "Device"("childId", "deviceFingerprint");
