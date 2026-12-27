### Added — the server can pause a family's protection when a payment failed, switched off (#2024)
- A pause needs the store's own word, and the store is asked again at that moment. No answer, a late renewal or another
  valid plan means protection stays on.
- Every parent gets an e-mail and a push at least 48 hours before, with the reason, the day and the time. Without them nothing pauses.
- A payment starts protection again at once. If unusually many families would pause within a day, the job stops itself.
- No device acts on it yet. `PLAN_PAUSE_ENABLED` stays off, and the production check refuses it.
- Plan numbers stay in order after a restore: one command, with a dry run and a count, before the server answers again.
