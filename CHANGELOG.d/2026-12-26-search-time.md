### API — a search that waited on the phone keeps its own time
- A phone may send `capturedAgoMs` with a search: how long ago it read it. The search keeps that time (`capturedAt`), and
  `GET /v1/content/searches`, `GET /v1/alerts/:id/searches` and the alert (`newestMessage`) return it. Without the field
  nothing changes. No phone sends it yet (ADR-0094).
