-- #1108 / #894: reset the child's PIN from the parent app. Both columns are nullable with no default and no
-- backfill, so the previous API version keeps running against this schema.
--  * lastSecurityChangeAt: the 24-hour refusal after a password change/reset or a cleared second factor.
--  * supersededAt: a reset replaced by a newer one, recorded without rewriting its delivery status.
ALTER TABLE "Parent" ADD COLUMN "lastSecurityChangeAt" TIMESTAMPTZ(3);
ALTER TABLE "DeviceCommand" ADD COLUMN "supersededAt" TIMESTAMPTZ(3);
