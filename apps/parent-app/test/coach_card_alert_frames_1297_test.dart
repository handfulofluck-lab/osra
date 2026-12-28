import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/coach/coach_card_section.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1297 (UI/UX Bureau): the alert detail carries a coaching card only for a real concern.
/// Each row asserts the rule on the full screen and, with `OSRA_FRAME_DIR` set, writes the frame the
/// Bureau reviews: blocked site (no card) and self-harm (card), EN and AR, light and dark, 390 and 320/200%.
///
/// Mutant: `coachCardFor` back in `_GeneralAlertDetailBody` puts the generic card on the blocked-site rows.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Alert frameAlert({required bool concern}) => Alert(
        id: 'a-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: concern ? 'critical' : 'info',
        category: concern ? 'self_harm' : 'web_threat',
        title: concern ? 'Self-harm concern' : 'Blocked site attempted',
        body: concern ? 'A message may show a risk of self-harm.' : 'Your child tried to open a blocked site.',
        metadata: concern ? const {} : const {'domain': 'example-casino.com'},
        createdAt: DateTime.utc(2026, 12, 11, 8),
        acknowledged: false,
      );

  for (final concern in [false, true]) {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      for (final dark in [false, true]) {
        for (final narrow in [false, true]) {
          final name =
              '${concern ? 'self-harm-card' : 'blocked-site-no-card'}-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('#1297 alert detail $name', (tester) async {
            tester.view.physicalSize = narrow ? const Size(320, 1400) : const Size(390, 844);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });

            final alert = frameAlert(concern: concern);
            final api = FakeApiClient(standardRoutes(
              familyMe: familyMeTwoChildren(),
              alerts: [
                {
                  'id': alert.id,
                  'childId': alert.childId,
                  'deviceId': alert.deviceId,
                  'severity': alert.severity,
                  'category': alert.category,
                  'title': alert.title,
                  'body': alert.body,
                  'metadata': alert.metadata,
                  'createdAt': alert.createdAt!.toIso8601String(),
                  'acknowledged': alert.acknowledged,
                },
              ],
            ));
            await tester.pumpWidget(
              ProviderScope(
                overrides: [apiClientProvider.overrideWithValue(api)],
                child: localizedTestApp(
                  RepaintBoundary(
                    key: const ValueKey('frameRoot'),
                    child: AlertDetailScreen(
                      alertId: alert.id,
                      initialAlert: alert,
                      nowProvider: () => DateTime(2026, 12, 11, 12, 5),
                    ),
                  ),
                  locale: locale,
                  textDirection: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
                  theme: withFrameFonts(AppTheme.light),
                  darkTheme: withFrameFonts(AppTheme.dark),
                  themeMode: dark ? ThemeMode.dark : ThemeMode.light,
                ),
              ),
            );
            for (var i = 0; i < 12; i++) {
              await tester.pump(const Duration(milliseconds: 50));
            }

            expect(find.byKey(const ValueKey('alertDetailGeneralScroll')), findsOneWidget);
            expect(find.byType(CoachCardSection, skipOffstage: false), concern ? findsOneWidget : findsNothing);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '1297-$name.png');
          });
        }
      }
    }
  }
}
