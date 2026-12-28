-- #1133: the time zone that a computer follows, and each parent's answer when the computer's own zone was changed. One
-- row per computer, removed with it. New tables; no existing table or row changes.
-- Rollback: DROP TABLE "ComputerZoneAnswer"; DROP TABLE "ComputerZone".
CREATE TABLE "ComputerZone" (
    "deviceId" TEXT NOT NULL,
    "currentZone" TEXT NOT NULL,
    "followedZone" TEXT NOT NULL,
    "chosenZone" TEXT,
    "previousZone" TEXT,
    "keptAgainst" TEXT[] NOT NULL,
    "alertedZone" TEXT,
    "alertedAt" TIMESTAMPTZ(3),

    CONSTRAINT "ComputerZone_pkey" PRIMARY KEY ("deviceId")
);

ALTER TABLE "ComputerZone" ADD CONSTRAINT "ComputerZone_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;

CREATE TABLE "ComputerZoneAnswer" (
    "id" TEXT NOT NULL,
    "deviceId" TEXT NOT NULL,
    "askedZone" TEXT NOT NULL,
    "answer" TEXT NOT NULL,
    "followsZone" TEXT NOT NULL,
    "actorName" TEXT NOT NULL,
    "actorParentId" TEXT NOT NULL,
    "answeredAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "ComputerZoneAnswer_pkey" PRIMARY KEY ("id")
);

CREATE INDEX "ComputerZoneAnswer_deviceId_answeredAt_idx" ON "ComputerZoneAnswer"("deviceId", "answeredAt");

ALTER TABLE "ComputerZoneAnswer" ADD CONSTRAINT "ComputerZoneAnswer_deviceId_fkey" FOREIGN KEY ("deviceId") REFERENCES "Device"("id") ON DELETE CASCADE ON UPDATE CASCADE;
