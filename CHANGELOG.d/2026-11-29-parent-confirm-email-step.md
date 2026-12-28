### Parent app — confirm-email step after sign-up (#1305 item 12, #1319 Task 5)
- Sign-up follows the non-enumerating `202` answer: the app signs in with the same password, and a parent whose account
  requires email verification lands on a **Confirm your email** step (check again, send a new link, sign out) before the
  family screens, because the server withholds child data and pairing until the link is opened. An address that signs in
  without a token shows "check your inbox" instead of an error.
- The address is shown in a left-to-right isolate inside Arabic text. 8 new strings (EN, AR drafts pending the Bureaus).
