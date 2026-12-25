### Added — the Windows agent stops and starts with the family's plan (#2024)
- While the service is paused nothing is blocked, logged or counted, and no alert is raised about the filter. SOS, the
  check-in and the parent PIN go on.
- A late "paused" answer is thrown away together with its empty rules.
- HTTPS inspection is off for every new connection during the pause and comes back only where it was on. Searches are
  not logged, and a lock or an internet pause that waited since before the pause is dropped.
- An old "running" answer no longer lets an old "paused" answer switch protection off, and no second of a pause counts
  towards the child's time.
