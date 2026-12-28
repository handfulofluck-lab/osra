### Server — the request log names the route, not the address, where the address carries a one-time value
- It now writes `/v1/devices/pair/:code/claim` and `/v1/family/invites/:id/accept` as they stand here.
- A test fails when a new route has a changing part in its path that nobody has judged.
