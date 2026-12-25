import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';

/// #771: the same six digits are accepted in every form the Bureaus allow — Western `0–9`,
/// Arabic-Indic `٠–٩` (U+0660–U+0669) and Extended Arabic-Indic `۰–۹` (U+06F0–U+06F9) — before any
/// check, parse or request. Display stays Western; only what is typed is folded.
///
/// Mutants: dropping `normalizeDigits` from `parseTime` makes every Arabic-typed time fall back, so
/// a Saudi parent's bedtime silently resets to the fallback instead of being saved.
void main() {
  const fallback = TimeOfDay(hour: 21, minute: 0);

  group('parseTime accepts every digit family', () {
    test('Western digits parse as before', () {
      expect(parseTime('22:30', fallback), const TimeOfDay(hour: 22, minute: 30));
    });

    test('Arabic-Indic digits ٢٢:٣٠ mean 22:30', () {
      expect(parseTime('٢٢:٣٠', fallback), const TimeOfDay(hour: 22, minute: 30));
    });

    test('Extended Arabic-Indic digits ۲۲:۳۰ mean 22:30', () {
      expect(parseTime('۲۲:۳۰', fallback), const TimeOfDay(hour: 22, minute: 30));
    });

    test('a mixed entry is accepted, because a keyboard can mix them', () {
      expect(parseTime('٢2:۳0', fallback), const TimeOfDay(hour: 22, minute: 30));
    });

    test('out-of-range values still clamp, and garbage still falls back', () {
      expect(parseTime('٣٠:٩٩', fallback), const TimeOfDay(hour: 23, minute: 59));
      expect(parseTime('abc', fallback), fallback);
      expect(parseTime('', fallback), fallback);
    });
  });
}
