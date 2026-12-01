### Parent (Android/iOS) — tests for the child Alerts pull-to-refresh (#1214)
- No product code changes: the fix is already on `main` (`46970c0c`, `_AlertsTab` has a
  `RefreshIndicator` on both the populated list and the empty state).
- New `test/child_alerts_refresh_test.dart` flings down on both branches and asserts the
  `GET /v1/alerts` read count grows, so the gesture cannot regress unnoticed.
- Mutant: removing either `RefreshIndicator` — or its `AlwaysScrollableScrollPhysics` on the empty
  state — leaves the read count unchanged and fails the matching test.
