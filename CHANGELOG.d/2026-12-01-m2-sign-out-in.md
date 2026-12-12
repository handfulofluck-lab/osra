### Parent app — sign out and sign in again, covered end to end (M2, #1305)
- Test-only change: drives the shipped app through Settings → Sign out → the sign-in screen → sign in
  again → dashboard, with the stored session cleared in between.
- Pins that a single-device sign-out revokes only that device's refresh token and never calls
  "sign out of all devices"; the other device's session is server-side and untouched by this path.
- The back-button half of M2 shipped in #1365 (Back is inert; Sign out is its own confirmed action).
