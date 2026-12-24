import 'package:flutter_test/flutter_test.dart';
import 'package:familyshield_parent/features/rules/screen_time_today.dart';

/// #1552 (Karim, 5 Dec): the screen-time screen must say which limit applies today, and it must be
/// right for a family whose weekend is not Fri/Sat.
///
/// Faults caught: choosing by a hard-coded Fri/Sat weekend, an empty/absent schoolDays falling
/// through to the daily limit silently, and a day-range label that prints "Mon–Thu, Sun" instead of
/// the one run a Gulf family's weekend actually is.
String short(int weekday) => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][weekday - 1];

void main() {
  group('active limit today', () {
    test('a school day uses the daily limit', () {
      // Wednesday 10 Dec 2025.
      expect(activeLimitKindFor(DateTime(2025, 12, 10, 9), [1, 2, 3, 4, 5]), ScreenTimeLimitKind.daily);
    });

    test('a weekend day uses the weekend limit', () {
      // Saturday 13 Dec 2025.
      expect(activeLimitKindFor(DateTime(2025, 12, 13, 9), [1, 2, 3, 4, 5]), ScreenTimeLimitKind.weekend);
    });

    test('a family whose weekend is Sun/Thu, not Fri/Sat, is decided by its own schoolDays', () {
      // Gulf-style weekend Sunday and Friday: Monday is a school day here, Saturday is not a weekend.
      const gulf = [1, 2, 3, 4, 6]; // Mon–Thu + Sat school days; Fri and Sun are the weekend
      expect(activeLimitKindFor(DateTime(2025, 12, 12, 9), gulf), ScreenTimeLimitKind.weekend); // Friday
      expect(activeLimitKindFor(DateTime(2025, 12, 7, 9), gulf), ScreenTimeLimitKind.weekend); // Sunday
      expect(activeLimitKindFor(DateTime(2025, 12, 8, 9), gulf), ScreenTimeLimitKind.daily); // Monday
    });

    test('otherLimitDays is the complement of schoolDays', () {
      expect(otherLimitDays([1, 2, 3, 4, 5]), [6, 7]);
      expect(otherLimitDays(const []), [1, 2, 3, 4, 5, 6, 7]);
    });
  });

  group('day range label', () {
    test('a normal school week reads as one run', () {
      expect(dayRangeLabel([1, 2, 3, 4, 5], short), 'Mon–Fri');
    });

    test('a Sunday-to-Thursday weekend wraps into one run, not Mon–Thu plus Sun', () {
      // 7 (Sunday) + 1..4 must print Sun–Thu, the shape Karim asked for.
      expect(dayRangeLabel([7, 1, 2, 3, 4], short), 'Sun–Thu');
    });

    test('separate runs are joined with a comma and a single day stays bare', () {
      expect(dayRangeLabel([6, 7], short), 'Sat–Sun');
      expect(dayRangeLabel([3], short), 'Wed');
      expect(dayRangeLabel(const [], short), '');
    });
  });
}
