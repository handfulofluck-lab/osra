ALTER TABLE "Child" ADD COLUMN "usageLocalStartDay" DATE;
ALTER TABLE "ActivityEvent" ADD COLUMN "usageLocalDay" DATE;

CREATE TABLE "AppUsageLocalDaily" (
    "childId" TEXT NOT NULL,
    "deviceId" TEXT NOT NULL DEFAULT '',
    "day" DATE NOT NULL,
    "app" TEXT NOT NULL,
    "telemetryMinutes" INTEGER NOT NULL DEFAULT 0,
    "activityMinutes" INTEGER NOT NULL DEFAULT 0,
    CONSTRAINT "AppUsageLocalDaily_pkey" PRIMARY KEY ("childId", "deviceId", "day", "app"),
    CONSTRAINT "AppUsageLocalDaily_childId_fkey" FOREIGN KEY ("childId") REFERENCES "Child"("id") ON DELETE CASCADE ON UPDATE CASCADE
);

CREATE INDEX "AppUsageLocalDaily_childId_day_idx" ON "AppUsageLocalDaily"("childId", "day");
CREATE INDEX "AppUsageLocalDaily_day_idx" ON "AppUsageLocalDaily"("day");
