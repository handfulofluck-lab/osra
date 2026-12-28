### API — conditional internet group retry, monotonic internet commands and rollout capability (#969)
- Group pause/resume accepts an optional `retryOf: { requestId, generation }`. A malformed shape returns
  400; a well-formed but stale retry (id/generation, action, exact paired roster, receipt state or a
  strictly newer per-device internet command) returns 409 `{ "error": "retry_stale" }` with no operation,
  command or wakeup written. A checked retry returns `{ childId, paused, retryChecked: true, requestId,
  generation }`; fresh actions keep `{ childId, paused }`.
- Internet commands take the shared `Child` row lock in the group writer, the per-device writer, register,
  unpair/re-pair and retirement; group timestamps exceed the previous group and every target's latest
  internet command by 1 ms, and per-device timestamps exceed that device's latest by 1 ms.
- Receipts advertise `internetRequest.conditionalRetry: 1` only with
  `INTERNET_CONDITIONAL_RETRY_ADVERTISE=1` (default off; read per request). Enforcement is always on in
  this build. `INTERNET_CONDITIONAL_RETRY_REJECT_ALL=1` is the emergency switch: retry requests return
  409 stale without writes; fresh actions are unaffected. Both env names are classified in
  `scripts/check-production-taskdef.mjs` (`"0"`/`"1"`, absent = off).
- Tests: `services/api/test/child-internet-retry-969.test.ts` (27 unit rows) and
  `services/api/test/child-internet-retry-969-db.test.ts` (4 opt-in synthetic PostgreSQL lock/ordering
  rows). Local evidence: red-first 24 failed / 3 passed; green 27/27 unit, 185/185 across eight related
  suites, 4/4 database rows; `check-production-taskdef.mjs --selftest` 129 pass and `--source` all 116
  classified.
