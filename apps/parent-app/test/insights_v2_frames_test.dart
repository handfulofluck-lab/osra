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

  Map<String, dynamic> frameInsightsPayload() {
    final now = DateTime.utc(2026, 11, 29, 10, 0);
    return {
      'childId': 'child-1',
      'days': 7,
      'totalAppMinutes': 555,
      'avgDailyMinutes': 79,
      'categories': [
        {
          'category': 'video',
          'minutes': 195,
          'sharePct': 35,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.google.android.youtube',
              'name': 'YouTube',
              'category': 'video',
              'minutes': 195,
              'todayMinutes': 95,
              'dailyLimitMinutes': 60,
            },
          ],
        },
        {
          'category': 'games',
          'minutes': 135,
          'sharePct': 24,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.roblox.client',
              'name': 'Roblox',
              'category': 'games',
              'minutes': 135,
              'todayMinutes': 45,
              'dailyLimitMinutes': 45,
            },
          ],
        },
        {
          'category': 'social',
          'minutes': 90,
          'sharePct': 16,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.instagram.android',
              'name': 'Instagram',
              'category': 'social',
              'minutes': 90,
              'todayMinutes': 65,
              'dailyLimitMinutes': 60,
            },
          ],
        },
        {
          'category': 'learning',
          'minutes': 60,
          'sharePct': 11,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'org.khanacademy.android',
              'name': 'Khan Academy',
              'category': 'learning',
              'minutes': 60,
              'todayMinutes': 30,
              'dailyLimitMinutes': null,
            },
          ],
        },
        {
          'category': 'browsing',
          'minutes': 45,
          'sharePct': 8,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.android.chrome',
              'name': 'Chrome',
              'category': 'browsing',
              'minutes': 45,
              'todayMinutes': 30,
              'dailyLimitMinutes': null,
            },
          ],
        },
        {
          'category': 'communication',
          'minutes': 30,
          'sharePct': 6,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.whatsapp',
              'name': 'WhatsApp',
              'category': 'communication',
              'minutes': 30,
              'todayMinutes': 20,
              'dailyLimitMinutes': null,
            },
          ],
        },
      ],
      'apps': [
        {
          'packageId': 'com.google.android.youtube',
          'name': 'YouTube',
          'category': 'video',
          'minutes': 195,
          'todayMinutes': 95,
          'dailyLimitMinutes': 60,
        },
        {
          'packageId': 'com.roblox.client',
          'name': 'Roblox',
          'category': 'games',
          'minutes': 135,
          'todayMinutes': 45,
          'dailyLimitMinutes': 45,
        },
        {
          'packageId': 'com.instagram.android',
          'name': 'Instagram',
          'category': 'social',
          'minutes': 90,
          'todayMinutes': 65,
          'dailyLimitMinutes': 60,
        },
        {
          'packageId': 'org.khanacademy.android',
          'name': 'Khan Academy',
          'category': 'learning',
          'minutes': 60,
          'todayMinutes': 30,
          'dailyLimitMinutes': null,
        },
      ],
      'trend': [
        {'day': '2026-11-23', 'minutes': 65, 'limitMinutes': 120},
        {'day': '2026-11-24', 'minutes': 90, 'limitMinutes': 120},
        {'day': '2026-11-25', 'minutes': 75, 'limitMinutes': 120},
        {'day': '2026-11-26', 'minutes': 135, 'limitMinutes': 120},
        {'day': '2026-11-27', 'minutes': 110, 'limitMinutes': 180},
        {'day': '2026-11-28', 'minutes': 150, 'limitMinutes': 180},
        {'day': '2026-11-29', 'minutes': 285, 'limitMinutes': 120},
      ],
      // Today's daily ring is 285 min recorded against a 120 min effective limit
      // (105 + 15 bonus); #1058 shows recorded and limit without left/over-by.
      'limitRings': {
        'daily': {
          'usedMinutes': 285,
          'limitMinutes': 105,
          'bonusMinutes': 15,
          'effectiveLimitMinutes': 120,
        },
        'apps': [
          {
            'packageId': 'com.google.android.youtube',
            'name': 'YouTube',
            'category': 'video',
            'usedMinutes': 95,
            'limitMinutes': 60,
          },
          {
            'packageId': 'com.instagram.android',
            'name': 'Instagram',
            'category': 'social',
            'usedMinutes': 65,
            'limitMinutes': 60,
          },
        ],
      },
      'timeline': [
        {
          'id': 'soc-c-1',
          'ts': now.subtract(const Duration(minutes: 6)).toIso8601String(),
          'kind': 'social',
          'category': 'social',
          'title': 'Instagram',
          'minutes': null,
          'blocked': false,
          'severity': 'warning',
        },
        {
          'id': 'call-1',
          'ts': now.subtract(const Duration(minutes: 18)).toIso8601String(),
          'kind': 'call',
          'category': 'communication',
          'title': 'call',
          'minutes': 14,
          'blocked': false,
          'severity': null,
        },
        {
          'id': 'web-1',
          'ts': now.subtract(const Duration(minutes: 32)).toIso8601String(),
          'kind': 'blocked_web',
          'category': 'browsing',
          'title': 'blocked-site.example.com',
          'minutes': null,
          'blocked': true,
          'severity': null,
        },
        {
          'id': 'app-1',
          'ts': now.subtract(const Duration(minutes: 55)).toIso8601String(),
          'kind': 'app_usage',
          'category': 'video',
          'title': 'YouTube',
          'minutes': 95,
          'blocked': false,
          'severity': null,
        },
      ],
      'summary': {
        'totalAppMinutes': 555,
        'urlVisits': 14,
        'topBlockedDomains': [
          {'domain': 'blocked-site.example.com', 'count': 3},
        ],
        'socialConcerns': 1,
        'calls': 2,
        'sms': 4,
      },
    };
  }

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
