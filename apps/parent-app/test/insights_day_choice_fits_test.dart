import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'day_choice.dart';
import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'insights_frame_payload.dart';

/// The choice of 7, 14 or 30 days is whole on the screen, without a push to the side, in every language.
void main() {
  setUpAll(loadFrameFonts);

  for (final locale in AppLocalizations.supportedLocales) {
    for (final (width, scale) in const [(390.0, 1.0), (320.0, 2.0)]) {
      testWidgets('$locale ${width.toInt()} x$scale', (tester) async {
        tester.view.physicalSize = Size(width, 4000);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(FakeApiClient({
              ...standardRoutes(),
              'GET /v1/reports/insights': (_) => frameInsightsPayload(),
            })),
          ],
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: withFrameFonts(AppTheme.light),
            home: const ReportsScreen(childId: 'child-1'),
          ),
        ));
        await tester.pumpAndSettle();
        final control = find.byKey(const ValueKey('insightsWindowControl'));
        final l10n = AppLocalizations.of(tester.element(control));
        for (final days in const [7, 14, 30]) {
          final label = find.descendant(of: control, matching: find.text(l10n.daysShort(days)));
          final rect = tester.getRect(label);
          expect(rect.left, greaterThanOrEqualTo(16), reason: '$days');
          expect(rect.right, lessThanOrEqualTo(width - 16), reason: '$days');
          await tester.tap(label);
          await tester.pumpAndSettle();
          expect(chosenDays(tester, control), {days});
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
