import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/search_alert_words_section.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'fake_api_client.dart';

Alert _searchAlert({
  String id = 'alert-search-1',
  String engine = 'google',
  String category = 'self_harm',
  String severity = 'critical',
}) =>
    Alert(
      id: id,
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: severity,
      category: category,
      title: 'Search query concern on $engine',
      body: 'A concerning search was conducted on $engine',
      createdAt: DateTime.utc(2026, 12, 5, 18, 0),
      metadata: {
        'engine': engine,
        'bodyKey': 'alertBodySearchFlagged',
        'bodyParams': {'engine': engine},
        'concernTypes': ['self_harm'],
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-2',
        'sourceEventIds': ['ev-1', 'ev-2'],
        'flaggedCount': 2,
      },
    );

Future<void> _pumpSearchDetail(
  WidgetTester tester, {
  required FakeApiClient api,
  required Alert alert,
  Locale locale = const Locale('en'),
  bool dark = false,
  Size? size,
  double textScale = 1.0,
}) async {
  if (size != null) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }
  if (textScale != 1.0) {
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  final router = GoRouter(
    initialLocation: '/alerts/${alert.id}',
    routes: [
      GoRoute(
        path: '/alerts/:id',
        builder: (_, __) => AlertDetailScreen(
          alertId: alert.id,
          initialAlert: alert,
          nowProvider: () => DateTime.utc(2026, 12, 5, 18, 10),
        ),
      ),
      GoRoute(
        path: '/alerts',
        builder: (_, __) => const Scaffold(body: Text('ALL_ALERTS')),
      ),
      GoRoute(
        path: '/child/:id/searches',
        builder: (_, s) =>
            Scaffold(body: Text('SEARCH_HISTORY:${s.pathParameters['id']}')),
      ),
    ],
  );

  await tester.pumpWidget(
    ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp.router(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        routerConfig: router,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets(
    '#1517 EN: flagged-search alert shows decrypted words and throttled sibling searches in detail',
    (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-search-1/searches': (_) => {
              'alertId': 'alert-search-1',
              'childId': 'child-1',
              'engine': 'google',
              'items': [
                {
                  'id': 'ev-2',
                  'engine': 'google',
                  'query': 'how to hurt myself',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': '2026-12-05T18:02:00Z',
                },
                {
                  'id': 'ev-1',
                  'engine': 'google',
                  'query': 'ways to skip school and hide',
                  'severity': 'warning',
                  'concernTypes': ['cyberbullying'],
                  'createdAt': '2026-12-05T18:00:00Z',
                },
              ],
            },
      });

      await _pumpSearchDetail(tester, api: api, alert: _searchAlert());

      expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsOneWidget);
      expect(find.textContaining('how to hurt myself'), findsOneWidget);
      expect(find.byKey(const ValueKey('searchAlertMoreHeader')), findsOneWidget);
      expect(find.text('1 more search in this window'), findsOneWidget);
      expect(find.byKey(const ValueKey('searchAlertItem-ev-1')), findsOneWidget);
      expect(find.textContaining('ways to skip school and hide'), findsOneWidget);
      expect(find.byKey(const ValueKey('alertDetailBody')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '#1517 AR: flagged-search alert localizes body (no English leak) and shows Arabic search words',
    (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-search-1/searches': (_) => {
              'alertId': 'alert-search-1',
              'childId': 'child-1',
              'engine': 'google',
              'items': [
                {
                  'id': 'ev-ar-2',
                  'engine': 'google',
                  'query': 'كيف أؤذي نفسي',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': '2026-12-05T18:02:00Z',
                },
                {
                  'id': 'ev-ar-1',
                  'engine': 'google',
                  'query': 'طرق إيذاء النفس',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': '2026-12-05T18:00:00Z',
                },
              ],
            },
      });

      await _pumpSearchDetail(
        tester,
        api: api,
        alert: _searchAlert(),
        locale: const Locale('ar'),
      );

      expect(find.textContaining('A concerning search was conducted'), findsNothing);
      expect(find.textContaining('تم إجراء بحث مثير للقلق'), findsOneWidget);
      expect(find.textContaining('كيف أؤذي نفسي'), findsOneWidget);
      expect(find.textContaining('طرق إيذاء النفس'), findsOneWidget);
      expect(find.text('عملية بحث واحدة أخرى في هذه الفترة'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '#1517 guardian without social permission (403) sees calm permission card without Retry',
    (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-search-1/searches': (_) => const FakeHttpError(
              403,
              {'error': 'permission_required', 'permission': 'social'},
            ),
      });

      await _pumpSearchDetail(tester, api: api, alert: _searchAlert());

      expect(
        find.byKey(const ValueKey('searchAlertWordsNoPermission')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('searchAlertWordsRetry')), findsNothing);
      expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '#1517 transient error offers Retry and renders search words on recovery',
    (tester) async {
      var calls = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-search-1/searches': (_) {
          calls += 1;
          if (calls == 1) {
            return const FakeHttpError(503, {'error': 'unavailable'});
          }
          return {
            'alertId': 'alert-search-1',
            'childId': 'child-1',
            'engine': 'google',
            'items': [
              {
                'id': 'ev-ok',
                'engine': 'google',
                'query': 'recovered search text',
                'severity': 'critical',
                'concernTypes': ['self_harm'],
                'createdAt': '2026-12-05T18:02:00Z',
              },
            ],
          };
        },
      });

      await _pumpSearchDetail(tester, api: api, alert: _searchAlert());

      expect(find.byKey(const ValueKey('searchAlertWordsRetry')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('searchAlertWordsRetry')));
      await tester.pumpAndSettle();

      expect(find.textContaining('recovered search text'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '#1517 empty vault response renders calm unavailable note',
    (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-search-1/searches': (_) => {
              'alertId': 'alert-search-1',
              'childId': 'child-1',
              'engine': 'google',
              'items': const [],
            },
      });

      await _pumpSearchDetail(tester, api: api, alert: _searchAlert());

      expect(
        find.byKey(const ValueKey('searchAlertWordsUnavailable')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '#1517 non-search alert never calls GET /v1/alerts/:id/searches',
    (tester) async {
      var searchEndpointCalls = 0;
      final tamperAlert = Alert(
        id: 'alert-tamper-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'tamper',
        title: 'Location turned off',
        body: 'Location services were turned off.',
        createdAt: DateTime.utc(2026, 12, 5, 18, 0),
        metadata: const {'type': 'location_disabled'},
      );
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-tamper-1/searches': (_) {
          searchEndpointCalls += 1;
          return {'items': const []};
        },
      });

      await _pumpSearchDetail(tester, api: api, alert: tamperAlert);

      expect(searchEndpointCalls, 0);
      expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final dark in const [false, true]) {
      testWidgets(
        '#1517 320px/2.0x text scale renders cleanly (${locale.languageCode}, dark=$dark)',
        (tester) async {
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/alerts/alert-search-1/searches': (_) => {
                  'alertId': 'alert-search-1',
                  'childId': 'child-1',
                  'engine': 'google',
                  'items': [
                    {
                      'id': 'ev-2',
                      'engine': 'google',
                      'query': locale.languageCode == 'ar'
                          ? 'كيف أؤذي نفسي دون أن يعلم أحد'
                          : 'how to hurt myself without anyone knowing',
                      'severity': 'critical',
                      'concernTypes': ['self_harm'],
                      'createdAt': '2026-12-05T18:02:00Z',
                    },
                    {
                      'id': 'ev-1',
                      'engine': 'google',
                      'query': locale.languageCode == 'ar'
                          ? 'أشعر بالوحدة الشديدة'
                          : 'nobody cares about me anymore',
                      'severity': 'warning',
                      'concernTypes': ['self_harm'],
                      'createdAt': '2026-12-05T18:00:00Z',
                    },
                  ],
                },
          });

          await _pumpSearchDetail(
            tester,
            api: api,
            alert: _searchAlert(),
            locale: locale,
            dark: dark,
            size: const Size(320, 640),
            textScale: 2.0,
          );

          final scrollable = find.byType(Scrollable).first;
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('searchAlertWordsCard')),
            200,
            scrollable: scrollable,
          );
          expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsOneWidget);
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('searchAlertMoreHeader')),
            200,
            scrollable: scrollable,
          );
          expect(find.byKey(const ValueKey('searchAlertMoreHeader')), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    '#1564 mounted detail refetches search words when the same alert gains a newer grouped search',
    (tester) async {
      var serverItems = <Map<String, dynamic>>[
        {
          'id': 'ev-1',
          'engine': 'google',
          'query': 'ways to skip school and hide',
          'severity': 'warning',
          'concernTypes': ['cyberbullying'],
          'createdAt': '2026-12-05T18:00:00Z',
        },
      ];
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts/alert-search-1/searches': (_) => {
              'alertId': 'alert-search-1',
              'childId': 'child-1',
              'engine': 'google',
              'items': serverItems,
            },
      });
      final first = _searchAlert();
      final firstMeta = Map<String, dynamic>.from(first.metadata)
        ..['latestSourceEventId'] = 'ev-1'
        ..['sourceEventIds'] = ['ev-1']
        ..['flaggedCount'] = 1;
      final current = ValueNotifier<Alert>(Alert(
        id: first.id,
        childId: first.childId,
        deviceId: first.deviceId,
        severity: first.severity,
        category: first.category,
        title: first.title,
        body: first.body,
        createdAt: first.createdAt,
        metadata: firstMeta,
      ));
      addTearDown(current.dispose);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light,
            home: Scaffold(
              body: SingleChildScrollView(
                child: ValueListenableBuilder<Alert>(
                  valueListenable: current,
                  builder: (_, alert, __) => SearchAlertWordsSection(
                    alert: alert,
                    nowProvider: () => DateTime.utc(2026, 12, 5, 18, 10),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(api.calls('GET', '/v1/alerts/alert-search-1/searches'), hasLength(1));
      expect(find.textContaining('ways to skip school and hide'), findsOneWidget);
      expect(find.textContaining('how to hurt myself'), findsNothing);

      // The server groups a newer search under the same alert; the client receives the updated alert.
      serverItems = [
        {
          'id': 'ev-2',
          'engine': 'google',
          'query': 'how to hurt myself',
          'severity': 'critical',
          'concernTypes': ['self_harm'],
          'createdAt': '2026-12-05T18:02:00Z',
        },
        ...serverItems,
      ];
      current.value = _searchAlert();
      await tester.pumpAndSettle();

      expect(api.calls('GET', '/v1/alerts/alert-search-1/searches'), hasLength(2));
      expect(find.textContaining('how to hurt myself'), findsOneWidget);
      expect(find.text('1 more search in this window'), findsOneWidget);

      // A rebuild with the same revision reuses the cached result.
      current.value = _searchAlert();
      await tester.pumpAndSettle();
      expect(api.calls('GET', '/v1/alerts/alert-search-1/searches'), hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '#1564 detail opened from the feed with an older snapshot shows the newer grouped search from the fetched alert',
    (tester) async {
      final fetched = _searchAlert();
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (_) => {
              'items': [
                {
                  'id': fetched.id,
                  'childId': fetched.childId,
                  'deviceId': fetched.deviceId,
                  'severity': fetched.severity,
                  'category': fetched.category,
                  'title': fetched.title,
                  'body': fetched.body,
                  'metadata': fetched.metadata,
                  'createdAt': fetched.createdAt!.toIso8601String(),
                  'acknowledged': false,
                },
              ],
              'meta': {'total': 1, 'page': 1, 'limit': 20},
            },
        'GET /v1/alerts/alert-search-1/searches': (_) => {
              'alertId': 'alert-search-1',
              'childId': 'child-1',
              'engine': 'google',
              'items': [
                {
                  'id': 'ev-2',
                  'engine': 'google',
                  'query': 'how to hurt myself',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': '2026-12-05T18:02:00Z',
                },
                {
                  'id': 'ev-1',
                  'engine': 'google',
                  'query': 'ways to skip school and hide',
                  'severity': 'warning',
                  'concernTypes': ['cyberbullying'],
                  'createdAt': '2026-12-05T18:00:00Z',
                },
              ],
            },
      });
      // The feed handed over the snapshot from before the second search was grouped.
      final stale = Alert(
        id: fetched.id,
        childId: fetched.childId,
        deviceId: fetched.deviceId,
        severity: fetched.severity,
        category: fetched.category,
        title: fetched.title,
        body: fetched.body,
        createdAt: fetched.createdAt,
        metadata: Map<String, dynamic>.from(fetched.metadata)
          ..['latestSourceEventId'] = 'ev-1'
          ..['sourceEventIds'] = ['ev-1']
          ..['flaggedCount'] = 1,
      );

      await _pumpSearchDetail(tester, api: api, alert: stale);

      expect(api.calls('GET', '/v1/alerts/alert-search-1/searches'), isNotEmpty);
      // The section ends keyed to the fetched (newer) revision and shows it.
      expect(find.byKey(const ValueKey('searchAlertWordsCard')), findsOneWidget);
      expect(find.textContaining('how to hurt myself'), findsOneWidget);
      expect(find.text('1 more search in this window'), findsOneWidget);
      final section = tester.widget<SearchAlertWordsSection>(find.byType(SearchAlertWordsSection));
      expect(searchAlertRevision(section.alert), searchAlertRevision(fetched));
      expect(tester.takeException(), isNull);
    },
  );
}
