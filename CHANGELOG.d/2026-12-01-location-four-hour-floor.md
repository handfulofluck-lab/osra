### Child app (Android) — a location fix at least every four hours, with no parent action (#1357)
- New `LocationCadencePolicy` (pure, fake-clock tested): a fix is due when none was ever uploaded or
  the newest is four hours old; `delayUntilDue` gives the wait left **measured from that fix** and is
  clamped to one window in both directions, so a backwards wall clock cannot stall it.
- New `LocationFallbackWorker`: network-constrained one-time work, re-armed after every settled run at
  `lastFix + 4 h` — not on a fixed four-hour period, which could wake at 3 h 59 m, skip and not try
  again until eight hours (Codex, #1361). The successor is chained with `APPEND_OR_REPLACE`, never
  `REPLACE` from inside the same work (self-cancellation). Paused consent, an unpaired device and a
  given-up run cool down a full window instead of re-arming at zero (Hydrogen, #1361).
- The fix request mirrors `LocationService`'s fence: `SecurityException` on revoked permission is "no
  fix", the cancellation token is released on coroutine cancellation, and attempts are capped so a
  permanently unavailable fix settles into the four-hour cadence rather than retrying forever.
- `LocationService` records each successful upload, so a running service keeps the fallback quiet
  rather than letting it fire on a stale timestamp.
- The parent map already marks a fix stale after 30 minutes, which satisfies "never shown as live
  older than four hours"; no parent-side change.
- Honest limit: Android treats WorkManager timing as best-effort — Doze, app-standby and OEM battery
  policy can defer a run. The four-hour figure is the target the schedule aims at and recomputes from,
  not a hard timer the OS guarantees under a killed service; that wording is Claude's call on #1361.
