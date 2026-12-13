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

-- #1729 / Claude ruling 7667329465: persist the single immutable UTC cutover instant on Child.
-- Staging-only backfill: no production child has `usageLocalStartDay` set yet; rows without
-- `usageLocalStartDay` remain NULL until first established under the per-child cutover lock.
ALTER TABLE "Child" ADD COLUMN "usageCutoverAt" TIMESTAMPTZ(3);

UPDATE "Child" c
SET "usageCutoverAt" = c."usageLocalStartDay"::timestamp AT TIME ZONE COALESCE(
    CASE
        WHEN f."timezone" IS NOT NULL AND EXISTS (
            SELECT 1 FROM pg_timezone_names WHERE name = f."timezone"
        ) THEN f."timezone"
        ELSE 'UTC'
    END,
    'UTC'
)
FROM "Family" f
WHERE c."familyId" = f."id"
  AND c."usageLocalStartDay" IS NOT NULL
  AND c."usageCutoverAt" IS NULL;
