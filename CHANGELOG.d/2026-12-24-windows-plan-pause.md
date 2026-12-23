### Added — the Windows agent stops and starts with the family's plan (#2024)
- While the service is paused nothing is blocked, logged or counted, and no alert is raised about the filter. SOS, the
  check-in and the parent PIN go on.
- A late "paused" answer is thrown away together with its empty rules.
