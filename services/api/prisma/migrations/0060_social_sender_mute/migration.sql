-- #1531 (ruling 5 Dec): "Not concerning" mutes a business sender for that child and suppresses a
-- personal sender's repeat alerts for the same normalised template for seven days.

ALTER TABLE "SocialEvent" ADD COLUMN "templateHash" TEXT NOT NULL DEFAULT '';

CREATE TABLE "SocialSenderMute" (
  "id" TEXT NOT NULL,
  "familyId" TEXT NOT NULL,
  "childId" TEXT NOT NULL,
  "senderKey" TEXT NOT NULL,
  "kind" TEXT NOT NULL,
  "app" TEXT NOT NULL,
  "templateHash" TEXT NOT NULL DEFAULT '',
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "expiresAt" TIMESTAMP(3),
  CONSTRAINT "SocialSenderMute_pkey" PRIMARY KEY ("id")
);

CREATE UNIQUE INDEX "SocialSenderMute_childId_senderKey_app_templateHash_key"
  ON "SocialSenderMute"("childId", "senderKey", "app", "templateHash");
CREATE INDEX "SocialSenderMute_childId_senderKey_idx" ON "SocialSenderMute"("childId", "senderKey");
CREATE INDEX "SocialSenderMute_familyId_idx" ON "SocialSenderMute"("familyId");
