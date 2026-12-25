-- #2248: a phone that was opened with the parent PIN, for the time the parent chose there. One row per device: its
-- newest opening, removed with the device. A new table; no existing table or row changes. Rollback: DROP TABLE "PinOpening".
CREATE TABLE "PinOpening" (
    "deviceId" TEXT NOT NULL,
    "reportId" TEXT NOT NULL,
    "openedAt" TIMESTAMPTZ(3) NOT NULL,
    "openUntil" TIMESTAMPTZ(3),
    "ended" TEXT[] NOT NULL,
    "wokenAt" TIMESTAMPTZ(3),
    "lockedAgainAt" TIMESTAMPTZ(3),
    "closedAt" TIMESTAMPTZ(3),

    CONSTRAINT "PinOpening_pkey" PRIMARY KEY ("deviceId")
);

CREATE INDEX "PinOpening_openUntil_idx" ON "PinOpening"("openUntil");

ALTER TABLE "PinOpening" ADD CONSTRAINT "PinOpening_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;
