### Parent app — the Apps-tab rule snackbar stays with the Apps tab (#1220)
- A rule change on the Apps tab ("Game allowed" + Undo, "Game blocked", "Game limited to …") now speaks
  through the Apps tab's own `ScaffoldMessenger` and surface. Switching tabs or opening the Web filter
  editor takes the snackbar off screen with the tab, instead of re-hosting it on the pushed screen.
- The snackbar states a fixed four-second duration rather than relying on the messenger's default.
- No new or changed user-facing strings; Undo keeps the exact previous rule.
