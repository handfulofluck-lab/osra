### Child + parent (Android) — Facebook becomes the 13th monitored app (#1358)
- `MonitoredApps` maps `com.facebook.katana` to `facebook`, so screen and notification captures reach
  the scanner instead of being dropped; `com.facebook.lite` stays out until Karim answers.
- New `MonitoredApps.APP_KEYS` with its thirteen keys, so the standing 13-app rule has something to
  count in tests.
- The parent catalog gains Facebook (with its package id) and its icon, so the monitoring toggle and
  the social feed can name it.
- Tests: Facebook maps, Lite does not, the set is thirteen, and the parent's pinned key list grows to
  thirteen.
