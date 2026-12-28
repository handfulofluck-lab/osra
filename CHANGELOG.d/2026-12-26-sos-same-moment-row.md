### API — a test for one SOS that arrives twice in the same moment (#1507)
- Two requests with the same key, on a real Postgres, both past the search for an earlier alert: one alert, one push,
  one e-mail, and both requests are answered with that alert. Two presses in the same moment stay two of each.
- Only a test. The product already does this.
