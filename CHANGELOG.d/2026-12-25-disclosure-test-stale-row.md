### Tests — the Android disclosure test looks a redrawn row up again (#2217)
- `accessibilityOpensOnlyAfterAgree` and the "Finish setup" rows failed by chance when the screen was drawn again
  between finding a row and tapping it. The row is looked up again then, three times at most. No check changed, and no
  app code.
