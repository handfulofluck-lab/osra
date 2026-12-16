### API — Parent reporting counts recorded usage across a child's devices (#1926)
- Home's durable fallback, the stored usage series/reports and Insights now use one per-device-and-date
  recorded-usage rule from ADR-0074: a device's own total counts when present, else its attributed
  app minutes (marked as an estimate where exposed); identified devices sum, and the unidentified
  bucket contributes its own total or, without one, only its excess when no bucket has a total.
- Insights takes the same recorded value for every date (trend point, window total and today's ring),
  with no window maximum over attributed app sums and no special case for today; the app list and
  category shares stay attributed time. Home keeps its existing cache handling; `summary` and
  wellbeing score inputs stay preserved and their indirect effect is tested separately.
- Tests: `services/api/test/recorded-usage-1926.test.ts` is table-driven from ADR-0074's legacy UTC
  and family-calendar verification tables, plus the midnight rollover, rounded-absence, seventh-date,
  stored-projection identity and event-reconciliation controls. No schema, ingest, enforcement or
  wire-contract change. Unverified precondition recorded per ADR decision 3: a retried event is
  assumed stored once; deduplication at ingest is outside this change.
- Local evidence: the new recorded-usage tables (78 tests) and pure marker tests (9 tests) pass; the full
  API suite passed (179 files, 2617 tests; 12 database-gated files skipped), and `tsc --noEmit` is clean.
  Hosted checks and independent verification are recorded on PR #1931; no release or device authorization.
