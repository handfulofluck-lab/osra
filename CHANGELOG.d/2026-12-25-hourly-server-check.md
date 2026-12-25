### Hosting — an hourly read-only check of both servers (#637)
- `infra/terraform/env/hourly_check.tf` and `functions/hourly_check.py`: once an hour one small function in the
  production account reads both servers: do they answer, did an update fail, does the database have room, is
  the month's cost above its budget. It mails when that changes and once a day, and can change nothing.
- What it cannot read counts as a problem. Two alarms watch the check itself: not run for three hours, or ended
  in an error.
- Off by default in both accounts (`hourly_check`, `hourly_check_reader`); nothing is created until each is set
  through its own reviewed plan.
