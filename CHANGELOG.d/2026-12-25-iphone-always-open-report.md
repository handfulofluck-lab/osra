### Server — an iPhone can report how many apps a parent keeps always open (#1627)
- The iPhone's report takes a count of at most 20 apps, never names. The time of the last change is the server's own.
  A report without it keeps what was stored. `GET /v1/devices` shows both to the parent.
