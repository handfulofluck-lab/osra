### API — a position, its place alert and its arrival time are stored together (#1867)
- Position and geofence alert are stored together or not at all. When the alert cannot be stored, the positions are not
  stored either and the answer is `503`; the phone sends both again. Before, the positions stayed and the alert was lost,
  because a repeated position raises no alert.
- A position that comes more than once in the same upload is stored once, as one that was stored before already is.
- The server keeps when it first got each position (migration `0094_location_ping_received_at`; older rows keep "unknown").
- `GET /v1/location/:childId/latest` answers `Cache-Control: private, no-store`.
