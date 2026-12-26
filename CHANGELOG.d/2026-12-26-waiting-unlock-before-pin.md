### Fixed
- **A phone that was opened with the parent PIN while an Unlock from the Parent app was still waiting** (issue #2248) now
  reads as open during the chosen time, and as locked again when the phone reports it. Before, Home went on showing it as
  locked, and nothing said that the Lock had come back.
