import 'package:familyshield_parent/widgets/layout_helpers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

/// At large text the first Urdu letter of a line reached past the right edge of the dialog. The check for cut
/// text measures lines, not letters, so it cannot see that.
void main() {
  Future<(double, double)> room(WidgetTester tester, String language, double scale) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(MaterialApp(
      locale: Locale(language),
      supportedLocales: const [Locale('en'), Locale('ar'), Locale('ur')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      home: const Scaffold(body: SizedBox(width: 280, child: FittingDialogTitle('کریں'))),
    ));
    final all = tester.getRect(find.byType(FittingDialogTitle));
    final text = tester.getRect(find.text('کریں'));
    return (all.right - text.right, text.top - all.top);
  }

  // Mutant: drop the padding, or put it at the end of the line.
  testWidgets('an Urdu title at large text has room at its start and above', (tester) async {
    final (start, above) = await room(tester, 'ur', 2);
    expect(start, greaterThanOrEqualTo(12));
    expect(above, greaterThanOrEqualTo(8));
  });

  // Mutant: give every title the room, and it no longer stands in line with the text below it.
  for (final (language, scale) in [('ur', 1.0), ('ar', 2.0)]) {
    testWidgets('a title in $language at $scale stays in line with the text below it', (tester) async {
      expect(await room(tester, language, scale), (0.0, 0.0));
    });
  }
}
