import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';
import 'package:familyshield_parent/widgets/error_retry_view.dart';

import 'fake_api_client.dart';

/// Insights v2 (#1305 item 14): per-category views sortable by time or category,
/// category donut, daily trend line, chronological timeline, daily + per-app
/// limit rings, iPhone Cupertino richness, and 320 px / 200 % Arabic RTL safety.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> cannedInsights({int days = 7, int timelineCount = 3}) {
    final now = DateTime.utc(2026, 11, 29, 10, 0);
    final trend = [
      for (var i = 0; i < days; i++)
        {
          'day': now
              .subtract(Duration(days: days - 1 - i))
              .toIso8601String()
              .substring(0, 10),
          'minutes': 30 + (i % 5) * 20,
          'limitMinutes': 120,
        },
    ];
    final timeline = [
      {
        'id': 't-1',
        'ts': now.subtract(const Duration(minutes: 5)).toIso8601String(),
        'kind': 'blocked_web',
        'category': 'browsing',
        'title': 'blocked-site.example.co.uk',
        'minutes': null,
        'blocked': true,
        'severity': null,
      },
      {
        'id': 't-2',
        'ts': now.subtract(const Duration(minutes: 20)).toIso8601String(),
        'kind': 'app_usage',
        'category': 'video',
        'title': 'YouTube',
        'minutes': 45,
        'blocked': false,
        'severity': null,
      },
      {
        'id': 't-3',
        'ts': now.subtract(const Duration(minutes: 40)).toIso8601String(),
        'kind': 'lock_period',
        'category': 'other',
        'title': 'bedtime',
        'minutes': 60,
        'blocked': false,
        'severity': null,
      },
      for (var i = 4; i <= timelineCount; i++)
        {
          'id': 't-$i',
          'ts': now.subtract(Duration(minutes: i * 15)).toIso8601String(),
          'kind': 'app_usage',
          'category': 'learning',
          'title': 'Khan Academy',
          'minutes': 15,
          'blocked': false,
          'severity': null,
        },
    ];
    return {
      'childId': 'child-1',
      'days': days,
      'totalAppMinutes': 210,
      'avgDailyMinutes': 30,
      'categories': [
        {
          'category': 'video',
          'minutes': 100,
          'sharePct': 48,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.google.android.youtube',
              'name': 'YouTube',
              'category': 'video',
              'minutes': 100,
              'todayMinutes': 50,
              'dailyLimitMinutes': 60,
            },
          ],
        },
        {
          'category': 'games',
          'minutes': 70,
          'sharePct': 33,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.roblox.client',
              'name': 'Roblox',
              'category': 'games',
              'minutes': 70,
              'todayMinutes': 35,
              'dailyLimitMinutes': 30,
            },
          ],
        },
        {
          'category': 'learning',
          'minutes': 40,
          'sharePct': 19,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'org.khanacademy.android',
              'name': 'Khan Academy',
              'category': 'learning',
              'minutes': 40,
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
          'minutes': 100,
          'todayMinutes': 50,
          'dailyLimitMinutes': 60,
        },
        {
          'packageId': 'com.roblox.client',
          'name': 'Roblox',
          'category': 'games',
          'minutes': 70,
          'todayMinutes': 35,
          'dailyLimitMinutes': 30,
        },
        {
          'packageId': 'org.khanacademy.android',
          'name': 'Khan Academy',
          'category': 'learning',
          'minutes': 40,
          'todayMinutes': 20,
          'dailyLimitMinutes': null,
        },
      ],
      'trend': trend,
      'limitRings': {
        'daily': {
          'usedMinutes': 105,
          'limitMinutes': 120,
          'bonusMinutes': 15,
          'effectiveLimitMinutes': 135,
        },
        'apps': [
          {
            'packageId': 'com.roblox.client',
            'name': 'Roblox',
            'category': 'games',
            'usedMinutes': 35,
            'limitMinutes': 30,
          },
          {
            'packageId': 'com.google.android.youtube',
            'name': 'YouTube',
            'category': 'video',
            'usedMinutes': 50,
            'limitMinutes': 60,
          },
        ],
      },
      'timeline': timeline,
      'summary': {
        'totalAppMinutes': 210,
        'urlVisits': 5,
        'topBlockedDomains': [
          {'domain': 'blocked-site.example.co.uk', 'count': 2},
        ],
        'socialConcerns': 1,
        'calls': 2,
        'sms': 3,
      },
    };
  }

  Future<FakeApiClient> pumpInsights(
    WidgetTester tester, {
    TargetPlatform platform = TargetPlatform.android,
    Locale locale = const Locale('en'),
    Brightness brightness = Brightness.light,
    double width = 412,
    double scale = 1.0,
    int timelineCount = 3,
    Object? insightsOverride,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/reports/insights': (req) {
        if (insightsOverride != null) return insightsOverride;
        final d = req.query['days'] as int? ?? 7;
        return cannedInsights(days: d, timelineCount: timelineCount);
      },
    });
    final baseTheme =
        brightness == Brightness.dark ? AppTheme.dark : AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 900),
            textScaler: TextScaler.linear(scale),
          ),
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: baseTheme.copyWith(platform: platform),
            home: const ReportsScreen(childId: 'child-1'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  test('limitRingColor maps thresholds to ok, warn, and danger tokens', () {
    expect(limitRingColor(AppTokens.light, 50, 100), AppTokens.light.ok);
    expect(limitRingColor(AppTokens.light, 80, 100), AppTokens.light.warn);
    expect(limitRingColor(AppTokens.light, 100, 100), AppTokens.light.danger);
    expect(limitRingColor(AppTokens.light, 120, 100), AppTokens.light.danger);
    expect(limitRingColor(AppTokens.light, 20, 0), AppTokens.light.primary);
  });

  testWidgets('renders limit rings, category donut, time/category sorting, trend line, and timeline',
      (tester) async {
    final api = await pumpInsights(tester);
    final scrollable = find.byType(Scrollable).first;

    // Daily + per-app limit rings.
    expect(find.byKey(const ValueKey('dailyLimitRing')), findsOneWidget);
    expect(find.text('105 / 135 min'), findsOneWidget);
    expect(find.text('+15 min bonus'), findsOneWidget);
    expect(find.byKey(const ValueKey('appLimitRing-com.roblox.client')), findsOneWidget);
    expect(find.byKey(const ValueKey('appLimitRing-com.google.android.youtube')), findsOneWidget);

    // Category donut + filter chips.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsCategoryDonut')),
      200,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsCategoryDonut')), findsOneWidget);
    expect(find.byKey(const ValueKey('categoryFilter-games')), findsOneWidget);

    // Default sort is By time: all 3 apps appear as flat rows.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsAppsSection')),
      200,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsTimeRow-com.google.android.youtube')), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsTimeRow-com.roblox.client')), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsTimeRow-org.khanacademy.android')), findsOneWidget);

    // Switch sort to By category: renders grouped category sections.
    await tester.tap(find.text('By category'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsCategoryGroup-video')), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryGroup-games')), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryGroup-learning')), findsOneWidget);

    // Filter to Games category via chip: only Games remains.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('categoryFilter-games')),
      -200,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('categoryFilter-games')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsCategoryGroup-games')), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryGroup-video')), findsNothing);

    // Trend line chart & chronological timeline.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsTrendLineChart')),
      250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsTrendLineChart')), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsTimelineSection')),
      250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timelineItem-t-1')), findsOneWidget);
    expect(find.text(ltrIsolateHost('blocked-site.example.co.uk')), findsWidgets);

    // Window switcher refetches 14d and 30d.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsWindowControl')),
      -400,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('14d'));
    await tester.pumpAndSettle();
    expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 14);
  });

  testWidgets('iPhone platform uses Cupertino sliding segmented controls and richer styling',
      (tester) async {
    final api = await pumpInsights(tester, platform: TargetPlatform.iOS);

    // Mutant: render Material SegmentedButton on iOS too -> Cupertino control is missing.
    expect(find.byKey(const ValueKey('insightsWindowControlIos')), findsOneWidget);
    expect(find.byType(CupertinoSlidingSegmentedControl<int>), findsOneWidget);

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsSortSelectorIos')),
      250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoSlidingSegmentedControl<InsightsSortMode>), findsOneWidget);

    // Tap 30d in Cupertino control and verify refetch.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsWindowControlIos')),
      -300,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('30d'));
    await tester.pumpAndSettle();
    expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 30);
    expect(tester.takeException(), isNull);
  });

  testWidgets('timeline expands cleanly beyond 8 entries', (tester) async {
    await pumpInsights(tester, timelineCount: 12);
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsTimelineToggle')),
      300,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('timelineItem-t-12')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('insightsTimelineToggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timelineItem-t-12')), findsOneWidget);
  });

  testWidgets('renders cleanly in Arabic RTL at 320 px / 200 % text scale in dark mode without overflow',
      (tester) async {
    await pumpInsights(
      tester,
      platform: TargetPlatform.iOS,
      locale: const Locale('ar'),
      brightness: Brightness.dark,
      width: 320,
      scale: 2.0,
    );

    expect(find.text('حدود اليوم'), findsOneWidget);
    expect(find.textContaining('·'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('surfaces ErrorRetryView on 500 rather than silently hiding server errors',
      (tester) async {
    await pumpInsights(tester, insightsOverride: const FakeHttpError(500));
    expect(find.byType(ErrorRetryView), findsOneWidget);
  });

  testWidgets('empty insights keeps window switcher active without nested-scroll errors',
      (tester) async {
    await pumpInsights(
      tester,
      insightsOverride: {
        'childId': 'child-1',
        'days': 7,
        'totalAppMinutes': 0,
        'avgDailyMinutes': 0,
        'categories': const <Map<String, dynamic>>[],
        'apps': const <Map<String, dynamic>>[],
        'trend': const <Map<String, dynamic>>[],
        'limitRings': {
          'daily': {
            'usedMinutes': 0,
            'limitMinutes': 120,
            'bonusMinutes': 0,
            'effectiveLimitMinutes': 120,
          },
          'apps': const <Map<String, dynamic>>[],
        },
        'timeline': const <Map<String, dynamic>>[],
        'summary': {'totalAppMinutes': 0},
      },
    );
    expect(find.byKey(const ValueKey('insightsWindowControl')), findsOneWidget);
    expect(find.text('No activity recorded in the last 7 days'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides Web section when server omits topBlockedDomains (guardian without social)',
      (tester) async {
    final payload = cannedInsights();
    (payload['summary'] as Map<String, dynamic>).remove('topBlockedDomains');
    await pumpInsights(tester, insightsOverride: payload);
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsTimelineSection')),
      300,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('blocked-site.example.co.uk'), findsNothing);
    expect(find.byKey(const ValueKey('blockedDomain-blocked-site.example.co.uk')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
