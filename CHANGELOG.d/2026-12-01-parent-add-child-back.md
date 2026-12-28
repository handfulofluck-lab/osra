### Parent (Android/iOS) — the add-child Back button no longer signs the parent out, and the Family tab reads "Parents" (#1363)
- On the add-child step the AppBar back arrow used to call a sign-out behind a confirmation dialog, so
  a half-set-up parent was one tap from losing the session. It does nothing now, and the system back
  gesture is inert on that step too (`PopScope`).
- Switching accounts moved to an explicit **Sign out** button at the bottom of that step, outside the
  scroll body so the P-04 form and the legacy form both show it. It uses the existing `Sign out` string
  and the existing confirm dialog; no new copy.
- The home tab that lists the family's other parents and guardians is labelled **Parents** in English
  and with the Arabic Language Bureau's term in Arabic; the key (`homeTabFamily`) is unchanged.
- The router guard (`apps/parent-app/lib/app.dart:269-271`) still keeps a half-set-up account off the
  dashboard.
- Tests: `Back on the add-child step never signs the parent out (#1363)`, `the add-child step keeps an
  explicit Sign out behind its dialog (#1363, #1365)`, and a 320 px RTL check that the longer Arabic
  tab label still fits its tab. Onboarding file 31/31, layout matrix 171/171.
