### Parent app — the parent confirms the daily routine when adding a child (#1290)
- New "Daily routine" step after the child's details and before pairing (first-run setup and "Add a child" from
  the dashboard). Three rows with a switch each: **Daily screen time** (on, with the stored limit), **Bedtime**
  (offered on, 21:00–07:00; it is saved on when the parent continues) and **School hours** (**off** until the parent switches them on; then Mon–Fri 08:00–15:00,
  with the days editable). The times and the limit can be changed on the step.
- **Skip for now** turns all three off. The child's Overview then shows one card, "Set up {child}'s routine",
  whose action opens Edit rules; it goes away once any of the three is on or the parent dismisses it.
- Blocked categories and SafeSearch are not on the step and are not changed by it. Existing children are untouched.
- Seven new strings in all 7 languages (`setupRoutine*`); the Bedtime and School hours labels reuse the existing
  keys. Tests: `setup_routine_1290_test.dart` (nine behaviour rows with mutants, 32 frame rows); the onboarding
  happy-path row now walks through the new step.
- For a child just created on the phone, the step first stores no limit, no bedtime and no school hours, so
  nothing time-based is on until the parent taps Continue. Leaving the step by Back or closing the app is the
  same as Skip. Continuing first-run setup with a child that already existed skips the step and never changes
  that child's rules.
- If that first save fails (or the parent presses Back while it runs), the child stays owed the step: every
  dashboard way into pairing (the shared `/child/:id/pair` route used by the home banner and the dashboard, and
  "Pair a device" on the child's page) shows the step first and reaches pairing only once nothing time-based is
  stored (`RoutineBeforePairing`, rows 6e to 6g and the router row in `onboarding_test.dart`).
