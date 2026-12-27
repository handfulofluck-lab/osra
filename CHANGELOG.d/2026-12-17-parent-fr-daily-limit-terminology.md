### Parent app — French daily-limit terminology alignment (#1148)
- Aligned five Parent French daily/weekend limit keys in `apps/parent-app/lib/l10n/app_fr.arb` (and regenerated `app_localizations_fr.dart` with zero drift in other locales) from `journalier`/`journalière` to canonical `quotidien`/`quotidienne` (`GLOSSARY-fr.md`):
  - `insightsDailyBudgetLabel`: `Budget quotidien`
  - `insightsNoDailyLimit`: `Pas de limite quotidienne`
  - `insightsTrendLimitLine`: `Limite quotidienne`
  - `dailyLimitDuration`: `Limite quotidienne de {duration}`
  - `weekendLimitDuration`: `Limite week-end de {duration}`
- Updated `apps/parent-app/lib/l10n/GLOSSARY-fr.md` line 37 to reflect the aligned keys and added focused widget and wrap regression coverage in `apps/parent-app/test/french_daily_limits_1148_test.dart`.
- Dropping the colon in `dailyLimitDuration` and `weekendLimitDuration` keeps the longest unbreakable token (`quotidienne`, `149.2 px` at `200%`) inside the `160 px` `AppPicker` disabled-reason subtitle box without leading-colon or mid-word breaks (documented 5-line wrap at `320 px / 200%`, with checkbox and confirm controls unclipped). `#1148`, `#1612`, and the separate zero-value French duration formatter follow-up (`#1950`) remain open.
