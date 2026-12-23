### OSRA Kids (Android) — a date in a message preview becomes the word "[date]" (#1981, ADR-0076)
- New removal rule for message previews only: a clear date becomes `[date]`, so the check still knows that a day was named. The date itself never leaves the phone. Phone numbers, codes and anything that is not clearly a date are removed as before.
- Nothing uses the rule yet. Other checks keep their removal rule.
- The offline evaluation has a second set of 12 new messages with dates, and a run without its summary line now counts as failed.
