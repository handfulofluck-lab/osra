### Parent app — AI-training opt-in at sign-up, and adding a child needs only the guardian checkbox (#1305 F1, F2)
- A second, unticked consent row on create-account: its words come from the server's `ai_improvement`
  purpose (never a string in the app), and it appears only when the build flag and the served purpose
  agree. Ticking it is the only thing that sends `aiImprovement`; the create button still depends on the
  terms box alone.
- Adding a child now attests with the guardian checkbox only: the request carries
  `method: checkbox_attestation` and the verification-method picker no longer renders on this screen. The
  re-grant dialog keeps the picker.
- Tests: consent trio 41/41, add-child 10/10, analyzer clean; one real defect (a nullable `plainText`) was
  caught by the tests and fixed in the same branch.
