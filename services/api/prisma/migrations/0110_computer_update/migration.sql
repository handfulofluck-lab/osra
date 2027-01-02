-- #624: the update of OSRA Kids that a Windows computer has registered, until the version that runs afterwards confirms
-- it. One row per computer, removed with it. A new table; no existing table or row changes.
-- Rollback: DROP TABLE "ComputerUpdate";
CREATE TABLE "ComputerUpdate" (
    "deviceId" TEXT NOT NULL,
    "updateId" TEXT NOT NULL,
    "build" INTEGER NOT NULL,
    "startedAt" TIMESTAMPTZ(3) NOT NULL,
    "confirmedAt" TIMESTAMPTZ(3),
    "alertedAt" TIMESTAMPTZ(3),

    CONSTRAINT "ComputerUpdate_pkey" PRIMARY KEY ("deviceId")
);

ALTER TABLE "ComputerUpdate" ADD CONSTRAINT "ComputerUpdate_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;
