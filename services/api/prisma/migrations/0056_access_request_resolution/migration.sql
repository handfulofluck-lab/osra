CREATE TABLE "AccessRequestResolution" (
  "alertId" TEXT PRIMARY KEY REFERENCES "Alert" ("id") ON DELETE CASCADE ON UPDATE CASCADE,
  "action" TEXT NOT NULL,
  "actorName" TEXT NOT NULL,
  "actorParentId" TEXT NOT NULL,
  "resolvedAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "AccessRequestResolution_action"
    CHECK ("action" IN ('allowed', 'kept_blocked'))
);
