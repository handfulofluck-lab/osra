import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _frames(WidgetTester tester) async {
  // Fixed pumps: some pages under test keep timers alive, so `pumpAndSettle` may never return.
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Opens the calendar behind [field] and switches it to typing a date.
Future<void> openBirthDateTyping(WidgetTester tester, Key field) async {
  await tester.ensureVisible(find.byKey(field));
  await _frames(tester);
  await tester.tap(find.byKey(field));
  await _frames(tester);
  await tester.tap(find.descendant(of: find.byType(DatePickerDialog), matching: find.byIcon(Icons.edit_outlined)));
  await _frames(tester);
}

/// Types [date] in the open calendar the way the app's language writes it, and presses OK.
Future<void> typeBirthDate(WidgetTester tester, DateTime date) async {
  final dialog = find.byType(DatePickerDialog);
  final words = MaterialLocalizations.of(tester.element(dialog));
  await tester.enterText(find.descendant(of: dialog, matching: find.byType(TextField)), words.formatCompactDate(date));
  await tester.tap(find.descendant(of: dialog, matching: find.text(words.okButtonLabel)));
  await _frames(tester);
}

/// Chooses [date] in the birth date field [field], as a parent would.
Future<void> pickBirthDate(WidgetTester tester, Key field, DateTime date) async {
  await openBirthDateTyping(tester, field);
  await typeBirthDate(tester, date);
  expect(find.byType(DatePickerDialog), findsNothing, reason: 'the calendar accepts $date');
}
