-- #1349: track latest activity timestamp on Alert so GET /v1/alerts orders grouped alerts by
-- latest activity (with id tie-breaker) before pagination instead of by initial createdAt.
ALTER TABLE "Alert" ADD COLUMN "lastActivityAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP;

UPDATE "Alert"
SET "lastActivityAt" = COALESCE(
  CASE
    WHEN ("metadata"->>'latestAt') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}'
      THEN ("metadata"->>'latestAt')::timestamptz AT TIME ZONE 'UTC'
    ELSE NULL
  END,
  CASE
    WHEN ("metadata"->>'lastAt') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}'
      THEN ("metadata"->>'lastAt')::timestamptz AT TIME ZONE 'UTC'
    ELSE NULL
  END,
  "createdAt"
);

CREATE INDEX "Alert_childId_lastActivityAt_id_idx" ON "Alert"("childId", "lastActivityAt", "id");
CREATE INDEX "Alert_familyId_lastActivityAt_id_idx" ON "Alert"("familyId", "lastActivityAt", "id");
