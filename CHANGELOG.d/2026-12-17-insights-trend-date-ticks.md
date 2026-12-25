### Parent app — Insights trend day labels no longer overlap or clip (#1969, fixes #650)

- The Insights trend chart now measures each localized tick label (`AppType.chartTick`, active text
  scaler, app-configured date formatting via `configureDateFormatting()`) against the real plot width
  before drawing the x-axis ticks. Ticks are keyed by index, never by label text, and no strings were
  added.
- **Tier 1:** `DateFormat.MMMd(locale)` full dates — three ticks when they fit, then the two endpoints,
  then the last tick alone.
- **Tier 2:** `DateFormat.Md(locale)` localized numeric month/day (Western digits under R9) with the
  same order and measurement; this tier always carries the month, so a 30-day window cannot repeat an
  endpoint label.
- **Tier 3:** `DateFormat.d(locale)` day numbers only when every selected label is different; any
  candidate set with a duplicate day number is skipped. A blank axis remains only if no tier fits.
  Labels are never shrunk, wrapped or clipped.
- On deterministic windows, main `e2b126fb70` rendered overlapping labels at 390 px / 100% AR and
  320 px / 200% EN/AR/FR, plus right-edge clipping at 320 px / 200% AR. This branch keeps three full
  ticks where they fit (390 px / 100% EN and FR, 320 px / 100% EN), the two full endpoints at
  390 px / 100% AR, the last full tick at 320 px / 200% EN/AR/FR, and the last numeric `Md` tick where
  no full date fits (Arabic 320 px / 200%, 23–29 Dec: `29‏/12`; Jan 28 – Feb 3: `3‏/2`). The 30-day
  leap-February window (12 Feb – 12 Mar 2028, Arabic 320/200%) renders a single unique full tick
  `12 مارس` with no duplicates.
- The accessible "Recorded time by day" list is unchanged: all seven (or 30 for the 30-day window)
  full date/value entries stay available in screen readers in both the 100% expanded control and the
  200% direct list.
