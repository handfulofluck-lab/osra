### Fixed
- Parent app: tapping the push for a brand-new alert while the app was already open showed "Alert unavailable". The detail lookup trusted the cached first page of alerts and its stale total. It now asks the server for page 1 again before deciding (#1298, seen again on Ahmed's 1499 uninstall test).
