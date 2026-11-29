-- #1305 item 8 / ADR-0050: consented real-user parent feedback samples paired with their
-- encrypted message, plus the monthly training batch audit ledger.

CREATE TABLE "TrainingBatchRun" (
    "id" TEXT NOT NULL,
    "monthKey" TEXT NOT NULL,
    "status" TEXT NOT NULL,
    "threshold" INTEGER NOT NULL,
    "eligibleCount" INTEGER NOT NULL,
    "exportedCount" INTEGER NOT NULL DEFAULT 0,
    "artifactUri" TEXT,
    "artifactSha256" CHAR(64),
    "startedAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "completedAt" TIMESTAMPTZ(3),

    CONSTRAINT "TrainingBatchRun_pkey" PRIMARY KEY ("id")
);

CREATE UNIQUE INDEX "TrainingBatchRun_monthKey_key" ON "TrainingBatchRun"("monthKey");

CREATE TABLE "TrainingFeedbackSample" (
    "id" TEXT NOT NULL,
    "socialEventId" TEXT NOT NULL,
    "parentId" TEXT NOT NULL,
    "childId" TEXT NOT NULL,
    "familyId" TEXT NOT NULL,
    "verdict" TEXT NOT NULL,
    "messageCipher" TEXT NOT NULL,
    "app" TEXT NOT NULL,
    "concernTypes" TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[],
    "modelVersion" TEXT,
    "lang" TEXT,
    "topCategory" TEXT,
    "topScore" DOUBLE PRECISION,
    "cutoff" DOUBLE PRECISION,
    "path" TEXT,
    "severity" TEXT,
    "consentTextVersion" TEXT NOT NULL,
    "createdAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMPTZ(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "exportedBatchId" TEXT,

    CONSTRAINT "TrainingFeedbackSample_pkey" PRIMARY KEY ("id"),
    CONSTRAINT "TrainingFeedbackSample_socialEventId_fkey" FOREIGN KEY ("socialEventId") REFERENCES "SocialEvent"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "TrainingFeedbackSample_parentId_fkey" FOREIGN KEY ("parentId") REFERENCES "Parent"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "TrainingFeedbackSample_childId_fkey" FOREIGN KEY ("childId") REFERENCES "Child"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "TrainingFeedbackSample_familyId_fkey" FOREIGN KEY ("familyId") REFERENCES "Family"("id") ON DELETE CASCADE ON UPDATE CASCADE,
    CONSTRAINT "TrainingFeedbackSample_exportedBatchId_fkey" FOREIGN KEY ("exportedBatchId") REFERENCES "TrainingBatchRun"("id") ON DELETE SET NULL ON UPDATE CASCADE
);

CREATE UNIQUE INDEX "TrainingFeedbackSample_socialEventId_parentId_key" ON "TrainingFeedbackSample"("socialEventId", "parentId");
CREATE INDEX "TrainingFeedbackSample_exportedBatchId_createdAt_idx" ON "TrainingFeedbackSample"("exportedBatchId", "createdAt");
CREATE INDEX "TrainingFeedbackSample_parentId_idx" ON "TrainingFeedbackSample"("parentId");
CREATE INDEX "TrainingFeedbackSample_childId_idx" ON "TrainingFeedbackSample"("childId");
CREATE INDEX "TrainingFeedbackSample_familyId_idx" ON "TrainingFeedbackSample"("familyId");
