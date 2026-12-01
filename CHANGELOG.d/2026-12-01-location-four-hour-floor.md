### Child app (Android) — a location fix at least every four hours, with no parent action (#1357)
- New `LocationCadencePolicy` (pure, fake-clock tested): a fix is due when none was ever uploaded or
  the newest is four hours old, and `delayUntilDue` gives the wait left measured **from that fix**.
- New `LocationFallbackWorker`: network-constrained one-time work that is re-armed after every settled
  run at `lastFix + 4 h` — not on a fixed four-hour period, which could wake at 3 h 59 m, skip the
  upload and not try again until eight hours (#1361, Codex). It asks for one balanced-power fix
  (60 s budget), posts a single ping and records the upload; it does nothing when the newest upload is
  inside the window, and stops entirely on consent withdrawal.
- `LocationService` records each successful upload, so a running service keeps the fallback quiet
  rather than letting it fire on a stale timestamp.
- The parent map already marks a fix stale after 30 minutes, which satisfies "never shown as live
  older than four hours"; no parent-side change.
- Honest limit: Android treats WorkManager timing as best-effort — Doze, app-standby and OEM battery
  policy can defer a run. The four-hour figure is a target the schedule aims at and the policy
  recomputes from, not a hard timer the OS guarantees under a killed service; that wording is
  Claude's call on #1361.
