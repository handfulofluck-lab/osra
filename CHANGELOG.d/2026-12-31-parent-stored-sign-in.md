### Parent app — one place decides how the sign-in is kept on the phone (#633)
- On an iPhone the stored sign-in stays on that phone, also when a backup is restored on another one, and it can be
  read while the phone is locked, once it was unlocked after a restart.
- The sign-in, the two-step reset and the alerts in the background use the same storage object. A test finds a new
  place that makes its own.
- Signing out also removes what an earlier build stored. After the update a test phone may ask for the sign-in once.
