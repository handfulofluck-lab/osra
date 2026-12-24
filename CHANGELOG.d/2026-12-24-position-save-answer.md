### API — a failed save of a position is answered as a temporary fault
- `POST /v1/location/ping` answers `503 temporarily_unavailable` when a position cannot be saved, and the phone sends
  it again later. `401 device_revoked` is said only when the device is really no longer there, and
  `404 child_not_found` when only the child is gone.
