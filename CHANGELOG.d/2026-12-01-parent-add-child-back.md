### Parent (Android/iOS) — the add-child Back button no longer signs the parent out (#1363)
- On the add-child step the AppBar back arrow used to call a sign-out behind a confirmation dialog, so
  a half-set-up parent was one tap from losing the session. It does nothing now, and the system back
  gesture is inert on that step too (`PopScope`).
- The router guard (`apps/parent-app/lib/app.dart:269-271`) still keeps a half-set-up account off the
  dashboard; no copy was added or changed, and no Arabic text is touched.
- Test: `Back on the add-child step never signs the parent out (#1363)` — the whole onboarding file runs
  30/30 on this head.
