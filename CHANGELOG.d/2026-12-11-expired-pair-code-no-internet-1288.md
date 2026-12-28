### Parent app — an expired pairing code no longer says "check your internet connection" (#1288)
- On the pairing screen (P-05), a code that has expired, or that the server answers 404/410 for, now shows only
  **Code expired** and **New code**. The red card with a Retry that could not run is gone, the dead code's QR is
  no longer scannable, and polling for it stops.
- While the code is live, only a real transport failure says "Can't reach OSRA. Check your internet connection";
  any other failed check reads "Something went wrong. Try again." No new strings: both lines already exist in all
  seven languages.
- Tests: `apps/parent-app/test/pair_p05_expired_1288_test.dart` (four cases, each with its mutant).
