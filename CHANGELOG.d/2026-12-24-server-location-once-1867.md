### API — a position, its place alert and its arrival time are stored together (#1867)
- A position and its geofence alert are stored in one step. After a temporary fault of the alert neither is stored, the
  answer is `503` and the phone sends both again. Before, the positions stayed and the alert was lost, because a repeated
  position raises no alert. An alert that is refused for any other reason is given up and logged; the positions, the
  other alerts and the routine go on, so one alert can't stop a phone's positions.
- A position that comes more than once in the same upload is stored once, as one that was stored before already is.
- The server keeps when it first got each position (migration `0094_location_ping_received_at`; older rows keep "unknown").
- `GET /v1/location/:childId/latest` answers `Cache-Control: private, no-store`.
