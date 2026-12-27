import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The named rows on Insights that open in place.
const insightsTimelineRow = ValueKey('insightsSection-timeline');
const insightsAppsRow = ValueKey('insightsSection-apps');
const insightsWebRow = ValueKey('insightsSection-web');
const insightsSocialRow = ValueKey('insightsSection-social');
const insightsCallsRow = ValueKey('insightsCallsAndTexts');

/// Scrolls to a row the way a parent does and taps its name. Tapping an open row closes it.
Future<void> tapInsightsRow(WidgetTester tester, Key row) async {
  final finder = find.byKey(row);
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 200, scrollable: find.byType(Scrollable).first);
  }
  final name = find.descendant(of: finder, matching: find.byType(ListTile)).first;
  await tester.ensureVisible(name);
  await tester.pumpAndSettle();
  await tester.tap(name);
  await tester.pumpAndSettle();
}
