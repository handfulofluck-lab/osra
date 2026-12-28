import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/children/birth_date_field.dart';

Future<void> _frames(WidgetTester tester) async {
  // Fixed pumps: some pages under test keep timers alive, so `pumpAndSettle` may never return.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _dialog = find.byType(BirthDateDialog);
Finder _inDialog(Finder what) => find.descendant(of: _dialog, matching: what);

/// Opens the calendar behind [field] and turns it to the month of [date].
Future<void> openBirthMonth(WidgetTester tester, Key field, DateTime date) async {
  await tester.ensureVisible(find.byKey(field));
  await _frames(tester);
  await tester.tap(find.byKey(field));
  await _frames(tester);
  final words = MaterialLocalizations.of(tester.element(_dialog));
  // With a date already chosen the calendar opens on its days; the header goes back to the years.
  if (_inDialog(find.byType(YearPicker)).evaluate().isEmpty) {
    await tester.tap(_inDialog(find.byIcon(Icons.arrow_drop_down)));
    await _frames(tester);
  }
  final year = _inDialog(find.descendant(of: find.byType(YearPicker), matching: find.text(words.formatYear(date))));
  await tester.dragUntilVisible(year, _inDialog(find.byType(YearPicker)), const Offset(0, 60), maxIteration: 20);
  await tester.ensureVisible(year);
  await _frames(tester);
  await tester.tap(year);
  await _frames(tester);
  int shownMonth() => [for (var m = 1; m <= 12; m++) m]
      .firstWhere((m) => _inDialog(find.text(words.formatMonthYear(DateTime(date.year, m)))).evaluate().isNotEmpty);
  while (shownMonth() != date.month) {
    final next = shownMonth() < date.month;
    await tester.tap(_inDialog(find.byTooltip(next ? words.nextMonthTooltip : words.previousMonthTooltip)));
    await _frames(tester);
  }
}

/// Chooses [date] in the birth date field [field], as a parent would: the year, the month, the day, OK.
Future<void> pickBirthDate(WidgetTester tester, Key field, DateTime date) async {
  await openBirthMonth(tester, field, date);
  final words = MaterialLocalizations.of(tester.element(_dialog));
  await tester.tap(_inDialog(find.text(words.formatDecimal(date.day))));
  await _frames(tester);
  await tester.tap(_inDialog(find.text(words.okButtonLabel)));
  await _frames(tester);
  expect(_dialog, findsNothing, reason: 'the calendar accepts $date');
}
