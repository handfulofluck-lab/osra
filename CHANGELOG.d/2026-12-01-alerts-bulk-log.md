### Parent app — opt-in bulk-state log for the alert dismiss diagnosis (#1349)
- New `kAlertsBulkLog`, a compile-time flag (`--dart-define=ALERTS_BULK_LOG=true`, default false),
  printing the read and dismissed `{id: attemptCount}` maps after each bulk action.
- Off in every build unless the define is passed; ids and numbers only — never a title, body, contact
  or child name.
- The line is formatted once, in the pure `bulkLogLine`, and taken from the snapshot that is about to
  be persisted **before** the write is awaited, so two overlapping actions keep their own counts and a
  notifier disposed mid-write cannot throw while logging (Codex on #1354). One line per action, no
  second line after disposal.
- Tests: the default build prints nothing; an opted-in notifier prints one line with the action, both
  counts and the payload, and never a title or body; disposing during the write neither throws nor
  logs again.
- Exists so a non-debuggable release build can answer the A6 "17 rows stayed" report from logcat.
