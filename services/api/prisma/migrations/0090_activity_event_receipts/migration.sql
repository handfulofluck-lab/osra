-- ADR-0068 (#1912): what the server decided about each event of the v2 activity upload, and the gap numbers a phone
-- reports. Two new tables, both removed with the device. No existing table or row changes.
CREATE TABLE "ActivityEventReceipt" (
    "deviceId" TEXT NOT NULL,
    "eventId" TEXT NOT NULL,
    "outcome" TEXT NOT NULL,
    "reason" TEXT,
    "storedTs" TIMESTAMPTZ(3),
    "createdAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "ActivityEventReceipt_pkey" PRIMARY KEY ("deviceId","eventId")
);

CREATE TABLE "ActivityGapCounter" (
    "deviceId" TEXT NOT NULL,
    "lastSeq" INTEGER NOT NULL DEFAULT 0,
    "lastDroppedUrl" INTEGER NOT NULL DEFAULT 0,
    "lastDroppedLock" INTEGER NOT NULL DEFAULT 0,
    "lastExpiredUrl" INTEGER NOT NULL DEFAULT 0,
    "lastExpiredLock" INTEGER NOT NULL DEFAULT 0,
    "droppedUrl" BIGINT NOT NULL DEFAULT 0,
    "droppedLock" BIGINT NOT NULL DEFAULT 0,
    "expiredUrl" BIGINT NOT NULL DEFAULT 0,
    "expiredLock" BIGINT NOT NULL DEFAULT 0,
    "updatedAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "ActivityGapCounter_pkey" PRIMARY KEY ("deviceId")
);

CREATE INDEX "ActivityEventReceipt_createdAt_idx" ON "ActivityEventReceipt"("createdAt");

ALTER TABLE "ActivityEventReceipt" ADD CONSTRAINT "ActivityEventReceipt_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "ActivityGapCounter" ADD CONSTRAINT "ActivityGapCounter_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;
