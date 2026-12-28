### API — a rough position no longer raises a wrong place alert
- A position that is too rough to say whether the child is inside a saved place is skipped for that place. Before, one
  position from a cell tower could raise "Left School" and the next exact one "Entered School", both wrong. A phone that
  shares only its approximate location raises no arrival any more; the Parent app says so in a line of its own (#1867).
- After 60 minutes or more with only rough positions, the alert says "Only a rough location for 7 h before this."
