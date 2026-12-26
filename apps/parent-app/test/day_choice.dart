import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The chosen number of days of [control]: a `SegmentedButton`, or chips where the three don't fit in a row.
Set<int> chosenDays(WidgetTester tester, Finder control) {
  final widget = tester.widget(control);
  if (widget is SegmentedButton<int>) return widget.selected;
  final chips = tester.widgetList<ChoiceChip>(find.descendant(of: control, matching: find.byType(ChoiceChip))).toList();
  expect(chips, hasLength(3));
  return {
    for (final (i, days) in const [7, 14, 30].indexed)
      if (chips[i].selected) days,
  };
}
