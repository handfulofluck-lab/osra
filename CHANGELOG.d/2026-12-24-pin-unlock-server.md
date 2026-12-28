### API — a child phone opened with the parent PIN
- `POST /v1/devices/:id/pin-unlock`: the phone reports that a parent opened it with the PIN, also later when it was
  offline. A Lock, Pause or paused internet from before that moment no longer comes back; a newer one still arrives.
- Every parent gets a push for each unlock with the PIN. Each report counts once (#2024).
