import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/rules/app_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pump(WidgetTester tester, String packageId, String label) => tester.pumpWidget(MaterialApp(
        home: AppIconBadge(app: InstalledApp(packageId: packageId, label: label)),
      ));

  for (final packageId in ['com.twitter.android', 'com.x.android']) {
    testWidgets('the tile of the app X shows X, whatever name the phone reports ($packageId)', (tester) async {
      for (final name in ['Twitter', 'X', '']) {
        await pump(tester, packageId, name);
        expect(find.text('X'), findsOneWidget, reason: 'reported as "$name"');
      }
    });
  }

  testWidgets('every other app keeps the first letter of its name', (tester) async {
    await pump(tester, 'org.telegram.messenger', 'Telegram');
    expect(find.text('T'), findsOneWidget);
  });
}
