### Parent app — Insights trend day labels no longer overlap or clip (#1969, fixes #650)

- The Insights trend chart now measures each localized date label (`DateFormat.MMMd(context.localeName)`,
  `AppType.chartTick`, active text scaler) against the real plot width before drawing the x-axis ticks.
  It keeps all three ticks when they fit, falls back to the first and last tick, then to the last tick
  alone. Labels are never shrunk, wrapped or clipped.
- On the deterministic 7-day windows, main `e2b126fb70` rendered overlapping labels at 390 px / 100% AR
  and 320 px / 200% EN/AR/FR, plus right-edge clipping at 320 px / 200% AR. The new selection keeps all
  three ticks where they fit (390 px / 100% EN and FR, 320 px / 100% EN) and removes collisions and
  clipping at 320 px / 200%.
- The accessible "Recorded time by day" list is unchanged: all seven date/value entries stay available
  in screen readers in both the 100% expanded control and the 200% direct list.
- Known limitation for draft review: when the last tick itself is wider than the plot (Arabic 320 px /
  200%, window ending 2026-12-29: `٢٩ ديسمبر` measures 180 px against a 141.6 px plot), the chart renders
  no x-axis ticks rather than clipping or shrinking; a compact localized fallback is pending Claude /
  UI/UX review.
