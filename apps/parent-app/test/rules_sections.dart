import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens one rule from the Edit rules list the way a parent does: scroll to its row, tap its name.
/// Does nothing when a rule is already open (a second `pumpWidget` keeps the editor's state).
Future<void> openRule(WidgetTester tester, RulesSection section) async {
  final list = find.byType(RulesOverviewList);
  if (list.evaluate().isEmpty) return;
  final row = find.byKey(ValueKey('rulesRow-${section.name}'));
  await tester.scrollUntilVisible(
    row,
    100,
    scrollable: find.descendant(of: list, matching: find.byType(Scrollable)).first,
  );
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  // The leading edge of the row: the trailing edge may hold a switch.
  await tester.tap(find.descendant(of: row, matching: find.byType(Text)).first);
  await tester.pumpAndSettle();
  expect(list, findsNothing, reason: 'tapping ${section.name} opens it');
}

/// Back from an open rule to the list. The draft is kept, so this never asks.
Future<void> backToRules(WidgetTester tester) async {
  // By type, not `pageBack()`: that finds the arrow by its English tooltip.
  await tester.tap(find.byType(BackButton));
  await tester.pumpAndSettle();
  expect(find.byType(RulesOverviewList), findsOneWidget);
}
