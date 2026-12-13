CREATE TABLE "UsageTelemetryWindow" (
    "deviceId" TEXT NOT NULL,
    "windowId" TEXT NOT NULL,
    "childId" TEXT NOT NULL,
    "childLocalDate" DATE NOT NULL,
    "startedAt" TIMESTAMPTZ(3) NOT NULL,
    "endedAt" TIMESTAMPTZ(3) NOT NULL,
    "createdAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT "UsageTelemetryWindow_pkey" PRIMARY KEY ("deviceId", "windowId"),
    CONSTRAINT "UsageTelemetryWindow_childId_fkey" FOREIGN KEY ("childId") REFERENCES "Child"("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "UsageTelemetryWindow_deviceId_startedAt_endedAt_idx" ON "UsageTelemetryWindow"("deviceId", "startedAt", "endedAt");
CREATE INDEX "UsageTelemetryWindow_childId_idx" ON "UsageTelemetryWindow"("childId");
CREATE INDEX "UsageTelemetryWindow_createdAt_idx" ON "UsageTelemetryWindow"("createdAt");
