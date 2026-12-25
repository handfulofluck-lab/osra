import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/core/limit_duration.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';

/// Regression for #1950: French CLDR maps both 0 and 1 to `one`, so without an
/// explicit `=0{0 minute}` (`zero:`) branch in `app_fr.arb` (`durationMinutes`),
/// `formatLimitDuration(fr, 0)` and clamped negative inputs returned `"1 minute"`.
///
/// Mutant that breaks this suite: removing `=0{0 minute}` from `durationMinutes`
/// in `app_fr.arb` and regenerating causes the first two checks (`-1` and `0`)
/// to return `"1 minute"` and fail again, while positive inputs stay green.
void main() {
  final fr = lookupAppLocalizations(const Locale('fr'));

  test('French: clamped negative input (-1) displays "0 minute" (#1950)', () {
    expect(formatLimitDuration(fr, -1), '0 minute');
  });

  test('French: zero input (0) displays "0 minute" (#1950)', () {
    expect(formatLimitDuration(fr, 0), '0 minute');
  });

  test('French: positive inputs (1, 2, 60, 61, 370) stay unchanged (#1950)', () {
    expect(formatLimitDuration(fr, 1), '1 minute');
    expect(formatLimitDuration(fr, 2), '2 minutes');
    expect(formatLimitDuration(fr, 60), '1 heure');
    expect(formatLimitDuration(fr, 61), '1 heure et 1 minute');
    expect(formatLimitDuration(fr, 370), '6 heures et 10 minutes');
  });
}
