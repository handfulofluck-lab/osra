### OSRA Kids (Android) — a message preview keeps a near date and hides any other (#1981, ADR-0076)
- New removal rule for message previews only: a clear date from a month back to two years ahead stays, so a parent sees the day of a meeting. Any other clear date, such as a birth date, becomes `[date]` and never leaves the phone. Phone numbers, codes and anything that is not clearly a date are removed as before.
- Nothing uses the rule yet. Other checks keep their removal rule.
- The offline evaluation has a second set of 12 new messages with dates, and a run without its summary line now counts as failed.
