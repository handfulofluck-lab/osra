### API — each position is stored once (#1867)
- A phone that sends a position again, because it did not get the answer, no longer creates a second row, a second
  geofence alert or a second refresh on the parent's phone. The server also keeps when it first got each position
  (migration `0094_location_ping_received_at`; older rows keep "unknown").
- Position and geofence alert are stored together or not at all.
- When the alert cannot be stored, the positions are not stored either and the answer is `503`; the phone sends both
  again.
- `GET /v1/location/:childId/latest` answers `Cache-Control: private, no-store`.
