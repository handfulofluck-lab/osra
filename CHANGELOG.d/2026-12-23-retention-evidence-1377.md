### API and infrastructure — the nightly deletion job retries a failed day and raises an alarm (#1377)
- `services/api/src/jobs/usageRollup.ts`: a run that failed used to keep its 36-hour claim, so that day was
  never repeated and only a console line said so. It now gives the claim back and the next hourly tick repeats it.
- `applyRetention` tries every category even when one fails, and deletion runs even when the usage rollup fails.
- Each run writes one JSON line, `retention_run_completed` or `retention_run_failed`, with counts, category
  names and short error codes. `infra/terraform/env/retention_alarms.tf` alarms on a failed run and on 27 hours
  without a completed one (where alarms are enabled).
- Production Terraform refuses any database backup period other than the published 14 days (7 or more passed before).
- No retention period changes. `services/api/test/retention-evidence.test.ts` pins the published periods and checks
  that push messages and digest emails carry no message text, sender or alert wording.
