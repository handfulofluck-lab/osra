-- #1577 follow-up: a parent could approve a 15- or 30-minute extra-time request but not a 1-hour one.
-- #1577 added 60 to `timeDecisionSchema` (src/lib/timeRequests.ts) and to the apps, but the CHECK from
-- 0048 still allowed only 15 and 30, so the grant's insert failed, the transaction rolled back and the
-- route answered 500. The allowed set here must stay equal to the minutes in `timeDecisionSchema`
-- (pinned by test/time-request-resolution-60.test.ts). The decline arm is unchanged.
-- Safe on existing rows: every stored grant is 15 or 30, which the wider set still allows.
ALTER TABLE "TimeRequestResolution" DROP CONSTRAINT IF EXISTS "TimeRequestResolution_decision";
ALTER TABLE "TimeRequestResolution" ADD CONSTRAINT "TimeRequestResolution_decision"
  CHECK (("action" = 'grant' AND "minutes" IS NOT NULL AND "minutes" IN (15, 30, 60))
      OR ("action" = 'decline' AND "minutes" IS NULL));
