import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Ticks both boxes a parent has to tick before consent is sent: they are the parent or guardian, and the child agreed.
Future<void> tickConsentBoxes(WidgetTester tester) async {
  for (final box in [find.byType(CheckboxListTile).first, find.byKey(const ValueKey('childAgreed'))]) {
    await tester.ensureVisible(box);
    await tester.pump();
    await tester.tap(box);
    await tester.pump();
  }
}
