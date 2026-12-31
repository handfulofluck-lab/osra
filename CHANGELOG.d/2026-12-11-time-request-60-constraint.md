### API — a parent can approve a 1-hour extra-time request (#1577 follow-up)
- Approving a child's 60-minute request failed while 15 and 30 minutes worked. #1577 made 60 a valid choice in
  the route and the apps, but the database rule on `TimeRequestResolution` (migration 0048) still allowed only
  15 and 30, so the approval was rolled back and the parent saw "could not add time".
- New migration `0064_time_request_resolution_60` replaces that rule with 15, 30 or 60 minutes for a grant; a
  decline still carries no minutes. No data is changed; existing rows stay valid.
- Tests: `time-request-resolution-60-db.test.ts` runs on real Postgres (shows the refusal before 0064, then the
  real route approving 60 minutes and storing the resolution, the bonus and the `bonus_time` command; 45 is
  still refused). `time-request-resolution-60.test.ts` pins the rule's allowed minutes to exactly what
  `timeDecisionSchema` accepts, so the two cannot drift apart again.
