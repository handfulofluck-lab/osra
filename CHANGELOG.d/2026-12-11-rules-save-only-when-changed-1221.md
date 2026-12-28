### Parent app — Save on Edit rules is enabled only when something changed (#1221)
- **Save** is greyed out until the form differs from the rules last loaded or saved, and goes back to greyed out
  after a successful save ("Rules saved") or when an edit is put back. An unchanged form sends no request, so
  `rulesVersion` is not bumped and the phone gets no needless `rules_updated`.
- Leaving the screen with unsaved edits (system Back or the arrow) asks "Leave without saving?" with **Stay** and
  **Leave anyway**. No new strings: the prompt uses the app's existing leave wording, already in all seven languages.
- Tests: `apps/parent-app/test/rules_save_dirty_1221_test.dart` (six rows with their mutants). Older rows that
  pressed Save on an untouched form now make an edit first, or assert that nothing is sent.
