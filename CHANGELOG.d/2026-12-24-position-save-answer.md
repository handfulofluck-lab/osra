### API — a failed save of a position is answered as a temporary fault
- `POST /v1/location/ping` answers `503 temporarily_unavailable` when positions cannot be saved, and the phone sends
  them again later. An upload is saved whole or not at all. `401 device_revoked` is said only when the device is
  really no longer there, and `404 child_not_found` when only the child is gone.
- Places are judged after the save, so a repeated upload gives one alert and applies the routine once.
