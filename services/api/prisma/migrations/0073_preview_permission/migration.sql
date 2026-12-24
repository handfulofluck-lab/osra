-- ADR-0076 (#1981): how often each app's preview switch changed, and which flagged events came from a Play preview.
ALTER TABLE "RuleSet" ADD COLUMN "incomingPreviewRevisions" JSONB NOT NULL DEFAULT '{}';
ALTER TABLE "SocialEvent" ADD COLUMN "origin" TEXT;
-- Evidence that a phone with no stored edition runs OSRA Kids Full.
ALTER TABLE "Device" ADD COLUMN "legacyFullSeenAt" TIMESTAMPTZ(3);
