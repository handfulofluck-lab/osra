### Changed
- **Old votes lose five values too (#2301).** "Concerning / Not concerning" votes stored before #1375 still held the
  language, score, cutoff, path and severity of the message. Migration 0101 clears them. The vote, its category, model
  version and times stay.
