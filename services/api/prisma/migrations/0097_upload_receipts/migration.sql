-- ADR-0089 (#1603): what the server answered for a message or search a phone sent with its own ID, so the same upload
-- sent again after a lost reply is stored and counted once. One new table, no text in it, removed with the device.
CREATE TABLE "UploadReceipt" (
    "deviceId" TEXT NOT NULL,
    "route" TEXT NOT NULL,
    "eventId" TEXT NOT NULL,
    "fingerprint" TEXT NOT NULL,
    "claimToken" TEXT NOT NULL,
    "claimedAt" TIMESTAMPTZ(3) NOT NULL,
    "flagged" BOOLEAN,
    "socialEventId" TEXT,
    "createdAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "UploadReceipt_pkey" PRIMARY KEY ("deviceId","route","eventId")
);

CREATE INDEX "UploadReceipt_createdAt_idx" ON "UploadReceipt"("createdAt");

ALTER TABLE "UploadReceipt" ADD CONSTRAINT "UploadReceipt_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;
