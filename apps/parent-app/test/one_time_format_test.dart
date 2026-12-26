import 'package:familyshield_parent/features/reports/insights_sections.dart';
import 'package:familyshield_parent/features/rules/app_picker.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/time_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// UI/UX Bureau, 24 Dec 2026 (#2168): what the pages show in one way. Times follow the phone (#1613).
void main() {
  Future<BuildContext> pump(WidgetTester tester, Locale locale, Widget child,
      {double textScale = 1, bool use24 = false}) async {
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = use24;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.light,
      home: Scaffold(body: child),
    ));
    await tester.pumpAndSettle();
    return tester.element(find.byType(Scaffold));
  }

  // Without the invisible direction marks and with a plain space.
  String plain(String label) => label.replaceAll(RegExp('[\u2066-\u2069]'), '').replaceAll('\u00A0', ' ');

  for (final use24 in [false, true]) {
    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('$locale: an alert shows its time in the same clock as a rule, 24-hour phone: $use24', (tester) async {
        final context = await pump(tester, locale, const SizedBox(), use24: use24);
        final alert = plain(phoneClockLabel(context, DateTime(2026, 12, 24, 21, 5)));
        final rule = displayTimeOnPhoneClock(context, const TimeOfDay(hour: 21, minute: 5));
        expect(alert, plain(rule));
        expect(rule, isNot(contains(' ')), reason: 'AM or PM would stand alone on the next line');
        if (use24) expect(alert, matches(r'^21[:.]05$'));
        if (!use24 && locale.languageCode == 'en') expect(alert, '9:05 PM');
        if (!use24 && locale.languageCode == 'ar') expect(alert, '9:05 م');
      });
    }
  }

  testWidgets('a rising chart line is not turned around in Arabic', (tester) async {
    await pump(tester, const Locale('ar'), const InsightsSectionRow(icon: Icons.show_chart, title: 'x'));
    expect(tester.widget<Icon>(find.byIcon(Icons.show_chart)).textDirection, TextDirection.ltr);
  });

  testWidgets('the letter of an app without an icon fits its badge at 200 % text', (tester) async {
    await pump(
      tester,
      const Locale('en'),
      const Center(child: AppIconBadge(app: InstalledApp(packageId: 'a.b', label: 'Roblox'), size: 36)),
      textScale: 2,
    );
    expect(tester.getSize(find.text('R')).height, lessThanOrEqualTo(36));
  });
}
