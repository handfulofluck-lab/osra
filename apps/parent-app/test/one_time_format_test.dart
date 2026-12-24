import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/reports/insights_sections.dart';
import 'package:familyshield_parent/features/rules/app_picker.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/time_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// UI/UX Bureau, 24 Dec 2026 (#2168): what the whole app shows in one way.
void main() {
  Future<BuildContext> pump(WidgetTester tester, Locale locale, Widget child, {double textScale = 1}) async {
    // A phone that is set to a 12-hour clock.
    tester.platformDispatcher.alwaysUse24HourFormatTestValue = false;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: AppTheme.light,
      builder: osraAppBuilder,
      home: Scaffold(body: child),
    ));
    await tester.pumpAndSettle();
    return tester.element(find.byType(Scaffold));
  }

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('$locale: a time is 24-hour on the page and in its dialog, also on a 12-hour phone', (tester) async {
      final context = await pump(tester, locale, const SizedBox());
      // Indonesian writes a time with a dot.
      final mark = locale.languageCode == 'id' ? '.' : ':';
      expect(displayTimeOnPhoneClock(context, const TimeOfDay(hour: 21, minute: 5)), '21${mark}05');
      expect(displayTimeOnPhoneClock(context, const TimeOfDay(hour: 7, minute: 0)), '07${mark}00');
      expect(usesMeridiem(context), isFalse);
    });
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
