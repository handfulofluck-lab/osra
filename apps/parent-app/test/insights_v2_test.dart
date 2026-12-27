import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';
import 'package:familyshield_parent/widgets/error_retry_view.dart';

import 'fake_api_client.dart';
import 'insights_rows.dart';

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
    FakeRoute? activityOverride,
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
      if (activityOverride != null)
        'GET /v1/reports/activity': activityOverride,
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

  test(
      'formatInsightsDuration formats minutes, exact hours, and hours+minutes in EN and AR',
      () {
    final en = AppLocalizationsEn();
    final ar = AppLocalizationsAr();
    expect(formatInsightsDuration(en, 45), '45 min');
    expect(formatInsightsDuration(en, 60), '1 h');
    expect(formatInsightsDuration(en, 120), '2 h');
    expect(formatInsightsDuration(en, 165), '2 h 45 min');

    expect(formatInsightsDuration(ar, 45), '45 دقيقة');
    expect(formatInsightsDuration(ar, 60), 'ساعة واحدة');
    expect(formatInsightsDuration(ar, 120), 'ساعتان');
    expect(formatInsightsDuration(ar, 165), 'ساعتان و45 دقيقة');
    expect(
      ar.insightsRingOverLimit(formatInsightsDuration(ar, 165)),
      'تجاوز الحد: ساعتان و45 دقيقة',
    );
  });

  test(
      'usageCategoryColor comes from AppTokens and keeps social purple (not red)',
      () {
    expect(
        AppTokens.light.usageCategoryColor('video'), const Color(0xFF096A62));
    expect(
        AppTokens.light.usageCategoryColor('social'), const Color(0xFF7A3E8E));
    expect(AppTokens.light.usageCategoryColor('browsing'),
        const Color(0xFF3D5A2A));
    expect(AppTokens.light.usageCategoryColor('communication'),
        const Color(0xFF8A4B00));
    expect(
        AppTokens.dark.usageCategoryColor('social'), const Color(0xFFE6A8D0));
    expect(
        AppTokens.dark.usageCategoryColor('browsing'), const Color(0xFF86D4BE));
    expect(AppTokens.dark.usageCategoryColor('communication'),
        const Color(0xFFFFD9A0));
    expect(AppTokens.light.usageCategoryColor('social'),
        isNot(AppTokens.light.danger));
  });

  test('insightsTimelineRoute maps social, call, and sms rows to 1-tap routes',
      () {
    expect(
      insightsTimelineRoute(
        'child-1',
        const InsightsTimelineItem(
            id: 'soc-evt-42', kind: 'social', title: 'TikTok'),
      ),
      '/child/child-1/social?concernId=evt-42',
    );
    expect(
      insightsTimelineRoute(
        'child-1',
        const InsightsTimelineItem(id: 'call-1', kind: 'call', title: 'call'),
      ),
      '/child/child-1/social',
    );
    expect(
      insightsTimelineRoute(
        'child-1',
        const InsightsTimelineItem(id: 'sms-1', kind: 'sms', title: 'sms'),
      ),
      '/child/child-1/social',
    );
    expect(
      insightsTimelineRoute(
        'child-1',
        const InsightsTimelineItem(
            id: 'app-1', kind: 'app_usage', title: 'YouTube'),
      ),
      isNull,
    );
  });

  // Mutant: leaving call and text detail under Social makes the Insights
  // action absent, even while the Daily timeline and usage data are present.
  testWidgets('Insights opens calls and texts without visiting Social',
      (tester) async {
    final api = await pumpInsights(tester);
    await tester.scrollUntilVisible(
      find.byKey(insightsCallsRow),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    // The row says how many there are before it is opened.
    expect(
      find.descendant(
        of: find.byKey(insightsCallsRow),
        matching: find.text('2 calls, 3 SMS'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(insightsTimelineRow), findsOneWidget);
    expect(api.calls('GET', '/v1/social/events'), isEmpty);
    expect(api.calls('GET', '/v1/reports/activity'), isEmpty);

    await tapInsightsRow(tester, insightsCallsRow);

    final activityRequests = api.calls('GET', '/v1/reports/activity');
    expect(activityRequests.map((r) => r.query['type']),
        containsAll(['call', 'sms']));
    expect(
        activityRequests.every((r) => r.query['childId'] == 'child-1'), isTrue);
    expect(
        activityRequests
            .every((r) => DateTime.tryParse('${r.query['from']}') != null),
        isTrue);
    expect(api.calls('GET', '/v1/social/events'), isEmpty);

    final firstWindow =
        DateTime.parse(activityRequests.first.query['from'] as String);
    await tester.scrollUntilVisible(
      find.text('14d'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('14d'));
    await tester.pumpAndSettle();
    // The row the parent opened is still open for the new number of days.
    final changedWindow = DateTime.parse(
      api.calls('GET', '/v1/reports/activity').last.query['from'] as String,
    );
    expect(firstWindow.difference(changedWindow).inHours, closeTo(7 * 24, 1));
  });

  // Mutant: replacing the guarded detail request with an empty list hides
  // the permission refusal and leaves the parent thinking nothing happened.
  testWidgets('Calls and texts keeps the Social access refusal in Insights',
      (tester) async {
    await pumpInsights(
      tester,
      activityOverride: (_) => const FakeHttpError(
        403,
        {'error': 'permission_required', 'permission': 'social'},
      ),
    );
    await tapInsightsRow(tester, insightsCallsRow);

    expect(find.text('Your family owner can give you access to this.'),
        findsOneWidget);
    expect(find.text('No phone calls or texts yet'), findsNothing);
  });

  testWidgets(
      'renders limit rings, category donut, time/category sorting, trend line, and timeline',
      (tester) async {
    final api = await pumpInsights(tester);
    final scrollable = find.byType(Scrollable).first;

    // Daily + per-app limit rings (formatted via duration helper).
    expect(find.byKey(const ValueKey('dailyLimitRing')), findsOneWidget);
    expect(find.text('1 h 45 min recorded'), findsOneWidget);
    expect(find.text('Limit 2 h 15 min'), findsOneWidget);
    expect(find.textContaining('left'), findsNothing);
    expect(find.textContaining('Over by'), findsNothing);
    expect(find.text('+15 min bonus'), findsOneWidget);
    expect(find.byKey(const ValueKey('appLimitRing-com.roblox.client')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('appLimitRing-com.google.android.youtube')),
        findsOneWidget);

    // Category donut + filter chips, under their named row.
    expect(find.byKey(const ValueKey('insightsCategoryDonut')), findsNothing);
    await tapInsightsRow(tester, insightsAppsRow);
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
    expect(
        find.byKey(
            const ValueKey('insightsTimeRow-com.google.android.youtube')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('insightsTimeRow-com.roblox.client')),
        findsOneWidget);
    expect(
        find.byKey(const ValueKey('insightsTimeRow-org.khanacademy.android')),
        findsOneWidget);

    // Switch sort to By category: renders grouped category sections.
    await tester.tap(find.text('By category'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsCategoryGroup-video')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryGroup-games')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryGroup-learning')),
        findsOneWidget);

    // Filter to Games category via chip: only Games remains.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('categoryFilter-games')),
      -200,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('categoryFilter-games')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('insightsCategoryGroup-games')),
        findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryGroup-video')),
        findsNothing);

    // Trend line chart & chronological timeline.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsTrendLineChart')),
      -250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('insightsTrendLineChart')), findsOneWidget);

    await tapInsightsRow(tester, insightsTimelineRow);
    expect(find.byKey(const ValueKey('insightsTimelineSection')), findsOneWidget);
    expect(find.byKey(const ValueKey('timelineItem-t-1')), findsOneWidget);
    expect(
        find.text(ltrIsolateHost('blocked-site.example.co.uk')), findsWidgets);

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

  testWidgets(
      'iPhone platform uses Cupertino sliding segmented controls and richer styling',
      (tester) async {
    final api = await pumpInsights(tester, platform: TargetPlatform.iOS);

    // Mutant: render Material SegmentedButton on iOS too -> Cupertino control is missing.
    expect(
        find.byKey(const ValueKey('insightsWindowControlIos')), findsOneWidget);
    expect(find.byType(CupertinoSlidingSegmentedControl<int>), findsOneWidget);

    final scrollable = find.byType(Scrollable).first;
    await tapInsightsRow(tester, insightsAppsRow);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('insightsSortSelectorIos')),
      250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byType(CupertinoSlidingSegmentedControl<InsightsSortMode>),
        findsOneWidget);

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
    await tapInsightsRow(tester, insightsTimelineRow);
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

  testWidgets(
      'renders cleanly in Arabic RTL at 320 px / 200 % text scale in dark mode without overflow',
      (tester) async {
    final payload = cannedInsights();
    payload['limitRings'] = {
      'daily': {
        'usedMinutes': 285,
        'limitMinutes': 105,
        'bonusMinutes': 15,
        'effectiveLimitMinutes': 120,
      },
      'apps': (payload['limitRings'] as Map<String, dynamic>)['apps'],
    };
    await pumpInsights(
      tester,
      platform: TargetPlatform.iOS,
      locale: const Locale('ar'),
      brightness: Brightness.dark,
      width: 320,
      scale: 2.0,
      insightsOverride: payload,
    );

    // Today comes first, so it is on the screen as first drawn.
    final ringsCard = find.byKey(const ValueKey('insightsLimitRingsSection'));
    expect(ringsCard, findsOneWidget);
    expect(
      find.descendant(of: ringsCard, matching: find.text('اليوم')),
      findsOneWidget,
    );
    expect(find.text('المسجَّل: 4 ساعات و45 دقيقة'), findsOneWidget);
    expect(find.text('الحد: ساعتان'), findsOneWidget);
    expect(find.text('يشمل وقتًا إضافيًا: 15 دقيقة'), findsOneWidget);
    expect(
      find.descendant(of: ringsCard, matching: find.textContaining('·')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);

    // Every row opens at this size too, with the Bureau wording (#857) on its longest title.
    for (final row in const [
      insightsTimelineRow,
      insightsAppsRow,
      insightsWebRow,
      insightsCallsRow,
      insightsSocialRow,
    ]) {
      await tapInsightsRow(tester, row);
      expect(tester.takeException(), isNull, reason: '$row');
    }
    expect(find.text(AppLocalizationsAr().callsAndTexts), findsOneWidget);
  });

  testWidgets(
      'concerns link to the exact event and calls and texts expand in Insights',
      (tester) async {
    final now = DateTime.utc(2026, 11, 29, 10, 0);
    final payload = cannedInsights();
    payload['timeline'] = [
      {
        'id': 'soc-c-99',
        'ts': now.subtract(const Duration(minutes: 2)).toIso8601String(),
        'kind': 'social',
        'category': 'social',
        'title': 'Instagram',
        'minutes': null,
        'blocked': false,
        'severity': 'warning',
      },
      {
        'id': 'call-1',
        'ts': now.subtract(const Duration(minutes: 10)).toIso8601String(),
        'kind': 'call',
        'category': 'communication',
        'title': 'call',
        'minutes': 12,
        'blocked': false,
        'severity': null,
      },
      {
        'id': 'sms-1',
        'ts': now.subtract(const Duration(minutes: 15)).toIso8601String(),
        'kind': 'sms',
        'category': 'communication',
        'title': 'sms',
        'minutes': null,
        'blocked': false,
        'severity': null,
      },
    ];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/reports/insights': (_) => payload,
    });
    final pushed = <String>[];
    final router = GoRouter(
      initialLocation: '/child/child-1/reports',
      routes: [
        GoRoute(
          path: '/child/:id/reports',
          builder: (_, s) => ReportsScreen(childId: s.pathParameters['id']!),
        ),
        GoRoute(
          path: '/child/:id/social',
          builder: (_, s) {
            final uri = s.uri.toString();
            pushed.add(uri);
            return Scaffold(body: Text('SOCIAL:$uri'));
          },
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(insightsTimelineRow),
      200,
      scrollable: scrollable,
    );
    // The closed row says that the newest item is a message to check.
    expect(
      find.text('Latest: ${ltrIsolate('Instagram')} (Message to check)'),
      findsOneWidget,
    );
    await tapInsightsRow(tester, insightsTimelineRow);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('timelineTap-soc-c-99')),
      250,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.text('Message to check'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('timelineTap-soc-c-99')));
    await tester.pumpAndSettle();
    expect(pushed.last, '/child/child-1/social?concernId=c-99');

    router.pop();
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('timelineTap-call-1')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('timelineTap-call-1')));
    await tester.pumpAndSettle();
    // Tapping a call opens the row further down and brings it into view.
    expect(
      find.text('No phone calls or texts yet').hitTestable(),
      findsOneWidget,
    );
    expect(pushed, hasLength(1));

    await tapInsightsRow(tester, insightsCallsRow);
    expect(find.text('No phone calls or texts yet'), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('timelineTap-sms-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('timelineTap-sms-1')));
    await tester.pumpAndSettle();
    expect(find.text('No phone calls or texts yet'), findsOneWidget);
    expect(pushed, hasLength(1));
  });

  testWidgets(
      'surfaces ErrorRetryView on 500 rather than silently hiding server errors',
      (tester) async {
    await pumpInsights(tester, insightsOverride: const FakeHttpError(500));
    expect(find.byType(ErrorRetryView), findsOneWidget);
  });

  testWidgets(
      'empty insights keeps window switcher active without nested-scroll errors',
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
    expect(
        find.text('No activity recorded in the last 7 days'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'hides Web section when server omits topBlockedDomains (guardian without social)',
      (tester) async {
    final payload = cannedInsights();
    (payload['summary'] as Map<String, dynamic>).remove('topBlockedDomains');
    await pumpInsights(tester, insightsOverride: payload);
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(insightsSocialRow),
      300,
      scrollable: scrollable,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(insightsWebRow), findsNothing);
    expect(find.text('blocked-site.example.co.uk'), findsNothing);
    expect(
        find.byKey(const ValueKey('blockedDomain-blocked-site.example.co.uk')),
        findsNothing);
    expect(tester.takeException(), isNull);
  });
}
