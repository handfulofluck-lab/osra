### Child Android + Parent app — a re-paired phone sends its app list again (#1650), and Social no longer reads "not installed" while it waits
- A re-pair makes a new device record on the server with no app list, but the phone kept the fingerprint of its last
  upload and skipped the next one for up to 24 hours. On the Flip4 (re-paired 11 Dec, 00:29 UAE) the parent's Social
  section listed all 14 monitored apps as not on the phone. Pairing and unpairing now forget that fingerprint, so the
  first telemetry tick after pairing (within 15 minutes) uploads the list.
- Until a phone has sent any list, the Social section keeps every monitored app in its main list with "No apps
  reported yet" and the check-in hint, instead of putting them all under "not on the child's phone".
