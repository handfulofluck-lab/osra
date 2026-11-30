### Child app (Android) — a location fix at least every four hours, with no parent action (#1357)
- New `LocationCadencePolicy` (pure, fake-clock tested): a fix is due when none was ever uploaded or
  the newest is four hours old.
- New `LocationFallbackWorker`: a four-hour periodic, network-constrained job that asks for one
  balanced-power fix (60 s budget), posts a single ping and records the upload. It does nothing when
  the newest upload is inside the window, and stops entirely on consent withdrawal.
- `LocationService` records each successful upload, so a running service keeps the fallback quiet
  rather than letting it fire on a stale timestamp.
- The parent map already marks a fix stale after 30 minutes, which satisfies "never shown as live
  older than four hours"; no parent-side change.
