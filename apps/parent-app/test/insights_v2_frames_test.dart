import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'insights_frame_payload.dart';
import 'test_app.dart';

/// Captures the P-Insights review frames requested by UI/UX Bureau (#1315):
/// EN and AR, light and dark, at 390 px (100% text) and 320 px (200% text),
/// with a 2 h limit and with the limit lifted for the rest of today (#1960).
///
/// Run with `OSRA_FRAME_DIR=/mnt/project-files/uiux/frames/insights-v2` to write PNGs.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpFrame(
    WidgetTester tester, {
    required Locale locale,
    required bool dark,
    required bool narrow,
    bool liftedToday = false,
  }) async {
    tester.view.physicalSize =
        narrow ? const Size(320, 2600) : const Size(390, 1900);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/reports/insights': (_) {
        final payload = frameInsightsPayload();
        if (liftedToday) {
          (payload['limitRings'] as Map<String, dynamic>)['daily'] = {
            'usedMinutes': 285,
            'limitMinutes': 120,
            'bonusMinutes': 1440,
            'effectiveLimitMinutes': 1440,
          };
          ((payload['trend'] as List).last as Map)['limitMinutes'] = 1440;
        }
        return payload;
      },
    });
    final light = withFrameFonts(AppTheme.light);
    final darkTheme = withFrameFonts(AppTheme.dark);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          const RepaintBoundary(
            key: ValueKey('frameRoot'),
            child: ReportsScreen(childId: 'child-1'),
          ),
          locale: locale,
          textDirection: locale.languageCode == 'ar'
              ? TextDirection.rtl
              : TextDirection.ltr,
          theme: light,
          darkTheme: darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
    if (locale.languageCode == 'ar') {
      expect(find.text('المسجَّل: 4 ساعات و45 دقيقة'), findsOneWidget);
      expect(find.text(liftedToday ? 'بلا حد اليوم' : 'الحد: ساعتان'),
          findsOneWidget);
    } else {
      expect(find.text('4 h 45 min recorded'), findsOneWidget);
      expect(find.text(liftedToday ? 'No limit today' : 'Limit 2 h'),
          findsOneWidget);
    }
    expect(tester.takeException(), isNull);

    final sizeLabel = narrow ? '320-200' : '390';
    await maybeCaptureFrame(
      tester,
      'p-insights-${liftedToday ? 'restoftoday-' : ''}${locale.languageCode}-${dark ? 'dark' : 'light'}-$sizeLabel.png',
    );
  }

  for (final locale in [const Locale('en'), const Locale('ar')]) {
    for (final dark in [false, true]) {
      for (final narrow in [false, true]) {
        for (final liftedToday in [false, true]) {
          testWidgets(
            'p-insights ${locale.languageCode} ${dark ? 'dark' : 'light'} ${narrow ? '320 200%' : '390'}${liftedToday ? ' no limit today' : ''}',
            (tester) => pumpFrame(
              tester,
              locale: locale,
              dark: dark,
              narrow: narrow,
              liftedToday: liftedToday,
            ),
          );
        }
      }
    }
  }
}
