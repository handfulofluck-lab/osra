import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'rules_sections.dart';

/// #1221: Save on the rules editor is enabled only when the form differs from the saved rules, so a test
/// that needs a save (to see an error banner, a refetch, a PATCH body) must change something first, the
/// way a parent would. This moves the first limit slider on the Daily limit page to its other end.
Future<void> dirtyRulesDraft(WidgetTester tester) async {
  await openRule(tester, RulesSection.limits);
  final slider = tester.widget<Slider>(find.byType(Slider).first);
  final onChanged = slider.onChanged;
  if (onChanged == null) {
    throw StateError('the first limit slider is disabled; edit the draft another way in this test');
  }
  onChanged(slider.value > slider.min ? slider.min : slider.max);
  await tester.pumpAndSettle();
}
