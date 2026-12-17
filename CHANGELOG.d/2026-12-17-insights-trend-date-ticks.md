### Parent app — Insights trend day labels no longer overlap or clip (#1969, fixes #650)

- The Insights trend chart now measures each localized tick label (`AppType.chartTick`, active text
  scaler, app-configured date formatting) against the real plot width before drawing the x-axis ticks.
  Tier 1 keeps all three `DateFormat.MMMd(locale)` labels when they fit, falls back to the first and
  last tick, then to the last tick alone. Tier 2 uses day-of-month numbers from `DateFormat.d(locale)`
  (Western digits under `configureDateFormatting()`, e.g. `23, 26, 29` in Arabic) with the same
  measurement and 8 px gap when no full date label fits even alone. A blank axis is left only if even
  the day numbers cannot fit. Labels are never shrunk, wrapped or clipped, and no strings were added.
- On deterministic 7-day windows, main `e2b126fb70` rendered overlapping labels at 390 px / 100% AR and
  320 px / 200% EN/AR/FR, plus right-edge clipping at 320 px / 200% AR. The branch keeps three ticks
  where they fit (390 px / 100% EN and FR, 320 px / 100% EN), two endpoints at 390 px / 100% AR,
  the last full tick at 320 px / 200% EN/AR/FR, and day-number ticks when no full label fits (Arabic
  320 px / 200%, 23–29 Dec: `23`, `26`, `29`; Jan 28 – Feb 3: `28`, `31`, `3`).
- The accessible "Recorded time by day" list is unchanged: all seven full date/value entries stay
  available in screen readers in both the 100% expanded control and the 200% direct list.
