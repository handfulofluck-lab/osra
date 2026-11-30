### Parent app — opt-in bulk-state log for the alert dismiss diagnosis (#1349)
- New `kAlertsBulkLog`, a compile-time flag (`--dart-define=ALERTS_BULK_LOG=true`, default false),
  printing the read and dismissed `{id: attemptCount}` maps after each bulk action.
- Off in every build unless the define is passed; ids and numbers only — never a title, body, contact
  or child name.
- Exists so a non-debuggable release build can answer the A6 "17 rows stayed" report from logcat.
