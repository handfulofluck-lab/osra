### CI: the store signing key belongs to one job on main (#741)
- Both Android build jobs sign with the debug key. A new job, `sign-store-bundle`, signs the Google Play bundle on
  `main` with the key from the `store-signing` environment, which accepts only `main`.
- No bundle comes out when the key is missing or wrong, or when the bundle carries any other signer.
- A build on `main` stops when its Firebase config or the Parent app's server address is missing.
