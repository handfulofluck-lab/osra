# #801: a bedtime that overlaps school hours says so in plain words

**User-visible:** saving a bedtime that overlaps the child's school hours used to show the API's own sentence — a window comparison plus "set allowOverlap: true" — which reads as a machine fault and offers a parent a flag they cannot set. The rules screen now says **"This overlaps with School hours on Mon, Tue, Wed. Change one of them."** (Arabic: «يتداخل هذا الوقت مع «الساعات المدرسية» (الاثنين والثلاثاء والأربعاء). غيّر أحد الوقتين.»), naming only the days the two windows actually share.

**Why:** the API already refuses the write with a typed body — `400 { error: "schedule_overlap", windows: { bedtime, schoolHours: { start, end, days } } }` (#642) — but nothing in the parent read it, so the screen fell through to the body's raw text.

**Fix:** `saveErrorText` now maps that typed refusal to the Bureau's sentence (#604 `6855810357`) before the generic "couldn't save" line. The day list follows the Arabic ruling exactly: names joined with a space then «و» attached and nothing after it, no commas and no ranges, and seven shared days read as «كل الأيام»; English joins the app's own short weekday labels with commas. No new wording was authored — both strings are the Bureau's, and the weekday labels already exist in `l10n.dart`.

**Tests:** `rules_save_error_u43_test.dart` gains five widget tests on the real rules screen — two-day and five-day examples in English and Arabic, plus the seven-day phrase — each asserting the plain message appears and that the body's own words (`allowOverlap`, `schedule_overlap`, "overlaps school hours") never reach the screen. That is the "message, never the raw server text or a hidden override" contract #801 asks for.

**Not verified here:** no handset run. #801 also asks for a daytime bedtime re-run on the iPhone; this change is copy-and-mapping only and does not alter what the phone enforces, but the row stays open until that run happens.
- Arabic Bureau shortened the Arabic sentence on 6 Dec («يتداخل مع المدرسة: {days}. غيّر أحدهما.») so the banner fits better at 320 px with 200% text.
