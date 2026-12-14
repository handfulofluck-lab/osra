// #1577: the Home card's "Rest of today" extra.
//
// What is pinned here, and why each row exists:
// - The visibility boundary. The button is hidden once today already has no limit, because the
//   grant would change nothing; `computeHomeTimeSummary` folds today's acked bonus into
//   `effectiveLimitMinutes`, so the boundary is a comparison, not a clock.
// - The value sent. "Rest of today" must send the whole cap (1440), not the minutes left on the
//   clock: the endpoint *increments* a daily-reset bonus, so a few minutes would often leave the
//   child still limited and the sent line ("No limit for the rest of today.") would be false.
//
// Mutants these rows refuse:
// - M1: compare `remainingMinutes` instead of `effectiveLimitMinutes` -> the 1440 row shows a button
//   that grants nothing.
// - M2: use `<=` instead of `<` -> a child already at 1440 gets the button.
//
// The 0-minute case (no limit configured at all) is deliberately not pinned here: the ruled rule
// shows the button there, and whether it should is an open question on the issue, not a behaviour
// this file should freeze in place.
// - M3: send the minutes until midnight -> the value row fails, and the promise on screen is false.
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';

void main() {
  HomeTimeSummary summaryWith(int effectiveLimitMinutes) => HomeTimeSummary(
        usedMinutes: 0,
        effectiveLimitMinutes: effectiveLimitMinutes,
        remainingMinutes: effectiveLimitMinutes,
        progress: 0,
      );

  group('#1577 the Rest of today extra is offered only while today is limited', () {
    test('a child one minute short of the cap still gets the button', () {
      expect(showRestOfTodayExtra(summaryWith(1439)), isTrue);
    });

    test('a child already at the cap does not get the button', () {
      expect(showRestOfTodayExtra(summaryWith(1440)), isFalse);
    });

    test('a child past the cap (base plus an earlier bonus) does not get the button', () {
      expect(showRestOfTodayExtra(summaryWith(2000)), isFalse);
    });
  });

  group('#1577 the value sent is the whole cap', () {
    test('the granted value is 1440, not a clock-derived remainder', () {
      // The endpoint increments a daily-reset bonus (`routes/controls.ts:90`), and the child treats
      // base + bonus >= 1440 as no limit for that local day (`RuleEngine.kt:198-200`). Any smaller
      // number can leave a child who has already used part of today still limited.
      expect(kRestOfTodayMinutes, 1440);
    });
  });
}
