-- ADR-0088 (#1139): which flagged lines a parent had on the screen, and which summaries were therefore not sent to that
-- parent. Two new tables. No existing table or row changes.
CREATE TABLE "SocialLineSeen" (
    "parentId" TEXT NOT NULL,
    "socialEventId" TEXT NOT NULL,
    "createdAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "SocialLineSeen_pkey" PRIMARY KEY ("parentId","socialEventId")
);

CREATE TABLE "AlertSummarySkip" (
    "parentId" TEXT NOT NULL,
    "alertId" TEXT NOT NULL,
    "deliveryId" TEXT NOT NULL,

    CONSTRAINT "AlertSummarySkip_pkey" PRIMARY KEY ("parentId","alertId","deliveryId")
);

CREATE INDEX "SocialLineSeen_socialEventId_idx" ON "SocialLineSeen"("socialEventId");

CREATE INDEX "SocialLineSeen_createdAt_idx" ON "SocialLineSeen"("createdAt");

CREATE INDEX "AlertSummarySkip_alertId_idx" ON "AlertSummarySkip"("alertId");

ALTER TABLE "SocialLineSeen" ADD CONSTRAINT "SocialLineSeen_parentId_fkey" FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "SocialLineSeen" ADD CONSTRAINT "SocialLineSeen_socialEventId_fkey" FOREIGN KEY ("socialEventId") REFERENCES "SocialEvent"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "AlertSummarySkip" ADD CONSTRAINT "AlertSummarySkip_parentId_fkey" FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE;

ALTER TABLE "AlertSummarySkip" ADD CONSTRAINT "AlertSummarySkip_alertId_fkey" FOREIGN KEY ("alertId") REFERENCES "Alert"("id") ON DELETE CASCADE ON UPDATE CASCADE;
