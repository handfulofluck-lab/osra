### Parent app: child settings and setup (#1899)

- **Parent app: setup keeps the monitoring choices already saved for a child** and pre-ticks installed apps only for a child nobody has chosen for yet (ADR-0066, #1899, replaces #1904). A save that another adult's change overtook reloads first. A refused save no longer blames the internet connection.
- **Parent app: saves, Retry and Undo on a child's pages are handled per child and per sign-in**, with one shared guard in place of a separate one on each page (#1899). Trusted contacts are saved with the rules version, like the other rules.
