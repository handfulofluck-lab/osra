### Child Android — OSRA's own icon on every notification (#442)
- All ten notifications in OSRA Kids used stock Android icons. They now use `ic_stat_osra`, the OSRA mark in one
  colour, as ADR-0021 decision 4 asks. Both editions.
- `NotificationIconTest` fails if a notification uses another icon or none, or if the icon gets a second colour.
- How it looks in the status bar has not been checked on a phone.
