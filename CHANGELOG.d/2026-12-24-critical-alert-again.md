### API — a critical alert that no parent phone has fetched is pushed again (#2088)
- Again to Android parent phones after 3, 10, 30 and 60 minutes, until a parent phone has fetched the alert or a parent
  has marked it as seen. iPhones get no repeat, and an SOS keeps its own reminders. No database change.
- Switched off until it is tried on a real phone (`CRITICAL_REPEAT_ENABLED=1` turns it on).
