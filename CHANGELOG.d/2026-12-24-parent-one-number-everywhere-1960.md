### Parent app — the same recorded time and limit on Home, Screen time and Insights (#1960, #1977)
- The Screen time page now follows the Home card's rules for a figure that can't be shown as true: recorded time from a day that has passed, or missing, reads "Today's recorded time isn't available yet." instead of "left today", and rules or extra time that failed to load hide the limit.
- A limit lifted for the rest of today reads "No limit today" on all three pages. The Screen time page used to say "No daily limit is set", although the stored limit applies again tomorrow.
- The percent on an app's limit ring in Insights no longer rounds up into the next colour: 239 of 300 minutes shows 79 %, and 299 of 300 shows 99 %.
- Insights no longer draws a full grey ring once today's limit is reached or passed; the recorded time and the limit stay as text. With enlarged text, the percent is left out of an app's small ring, where it touched the edge.
- `apps/parent-app/test/one_number_everywhere_1960_test.dart` gives the same family to all three pages, in English and Arabic.
