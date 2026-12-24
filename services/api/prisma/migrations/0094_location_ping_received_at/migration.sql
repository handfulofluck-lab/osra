-- Historical rows have no server arrival observation. Preserve their original fix and NULL arrival.
ALTER TABLE "LocationPing" ADD COLUMN "receivedAt" TIMESTAMP(3);
CREATE INDEX "LocationPing_deviceId_timestamp_idx" ON "LocationPing"("deviceId", "timestamp");
