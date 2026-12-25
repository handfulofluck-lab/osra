-- #1981: after a restart a phone reads the messages that still lie in its notifications again. `replayKey` is a
-- keyed digest of one flagged message with its own time, so the same message is stored and counted once.
-- `alertSettledAt` says that its alert was dealt with; without it a repeat still raises the alert.
-- Both stay null for every message whose phone sends no message time, so nothing changes for those.
ALTER TABLE "SocialEvent" ADD COLUMN "replayKey" TEXT, ADD COLUMN "alertSettledAt" TIMESTAMP(3);
CREATE UNIQUE INDEX "SocialEvent_replayKey_key" ON "SocialEvent"("replayKey");
