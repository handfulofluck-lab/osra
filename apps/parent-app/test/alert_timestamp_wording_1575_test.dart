import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart'
    show AlertTile;
import 'package:familyshield_parent/features/content/search_safety_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1575 fail-first rendered tests:
/// Server creation timestamps (`SocialEvent.createdAt` / `Alert.createdAt`) represent when
/// OSRA recorded the event, never when a chat message was originally sent.
///
/// Mutants that break this suite:
/// - M1: Keep `l10n.alertDetailSent(when)` inside `formatAlertLocalTime` -> P-15 single,
///   P-15 grouped sub-rows, older detail layout, and search primary/additional rows fail RED.
/// - M2: Keep unconditional `l10n.alertDetailSent(...)` in `AlertsScreen._showDetail` ->
///   legacy modal tamper/social test fails RED.
/// - M3: Replace `alertDetailSent` on legitimate child requests (`time_request` /
///   `access_request`) -> negative-control request tests fail RED.
/// - M4: Omit the neutral recorded qualifier on `SocialScreen` rows -> Social row test fails RED.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final fixedNow = DateTime(2026, 12, 14, 0, 20); // 00:20 local (offline delay across midnight)
  final todayAt0015 = DateTime(2026, 12, 14, 0, 15);
  final yesterdayAt2350 = DateTime(2026, 12, 13, 23, 50);

  FakeApiClient makeFamilyApi(Map<String, FakeRoute> extra) => FakeApiClient({
        ...standardRoutes(
          familyMe: {
            ...familyMeTwoChildren(),
            'children': [
              {
                'id': 'child-1',
                'familyId': 'fam-1',
                'displayName': 'Alex',
                'birthDate': '2014-06-15',
              },
            ],
            'devices': [
              {
                'id': 'dev-1',
                'childId': 'child-1',
                'platform': 'android',
                'model': 'Galaxy S23',
                'status': 'online',
              },
            ],
          },
        ),
        ...extra,
      });

  Future<void> pumpAlertDetail(
    WidgetTester tester, {
    required Alert alert,
    required FakeApiClient api,
    bool p15Enabled = true,
    Locale locale = const Locale('en'),
  }) async {
    final router = GoRouter(
      initialLocation: '/alerts/${alert.id}',
      routes: [
        GoRoute(
          path: '/alerts/:id',
          builder: (_, __) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
            nowProvider: () => fixedNow,
          ),
        ),
        GoRoute(
          path: '/alerts',
          builder: (_, __) => const Scaffold(body: Text('ALL_ALERTS')),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p15AlertDetailEnabledProvider.overrideWithValue(p15Enabled),
        ],
        child: MaterialApp.router(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'P-15 single incoming & unknown-direction social alerts show Recorded by OSRA (never Sent) and keep direction separate',
    (tester) async {
      for (final direction in <String?>['inbound', null]) {
        final alert = Alert(
          id: 'alert-single-${direction ?? "unknown"}',
          childId: 'child-1',
          deviceId: 'dev-1',
          severity: 'high',
          category: 'social_concern',
          title: 'Concerning message',
          body: '',
          createdAt: todayAt0015,
          metadata: {
            'app': 'whatsapp',
            'contact': 'Jay',
            'concernTypes': ['cyberbullying'],
            'primarySocialEventId': 'ev-1',
            'latestSourceEventId': 'ev-1',
            if (direction != null) 'flaggedDirection': direction,
          },
        );
        final api = makeFamilyApi({
          'GET /v1/social/events': (_) => {
                'items': [
                  {
                    'id': 'ev-1',
                    'childId': 'child-1',
                    'app': 'whatsapp',
                    'contact': 'Jay',
                    'preview': 'Sample flagged line',
                    'createdAt': todayAt0015.toUtc().toIso8601String(),
                    if (direction != null) 'flaggedDirection': direction,
                  },
                ],
              },
        });

        await pumpAlertDetail(tester, alert: alert, api: api, p15Enabled: true);

        expect(find.textContaining('Recorded by OSRA'), findsOneWidget);
        expect(find.textContaining('Sent at'), findsNothing);
        expect(find.textContaining('Sent yesterday'), findsNothing);
        if (direction == 'inbound') {
          expect(find.textContaining('From '), findsOneWidget);
        } else {
          expect(find.textContaining('Chat with '), findsOneWidget);
        }
      }
    },
  );

  testWidgets(
    'P-15 grouped social sub-rows across midnight (inbound + unknown direction) show Recorded by OSRA, never Sent',
    (tester) async {
      final alert = Alert(
        id: 'alert-grouped-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'high',
        category: 'social_concern',
        title: 'Concerning messages',
        body: '',
        createdAt: todayAt0015,
        metadata: {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': ['hate_speech'],
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-2',
          'sourceEventIds': ['ev-1', 'ev-2'],
          'socialMessageCount': 2,
          'flaggedCount': 2,
          'latestAt': todayAt0015.toUtc().toIso8601String(),
        },
      );
      final api = makeFamilyApi({
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-2',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Line recorded after midnight',
                  'createdAt': todayAt0015.toUtc().toIso8601String(),
                  'flaggedDirection': 'inbound',
                },
                {
                  'id': 'ev-1',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Line recorded before midnight',
                  'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                },
              ],
            },
      });

      tester.view.physicalSize = const Size(480, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await pumpAlertDetail(tester, alert: alert, api: api, p15Enabled: true);

      // Mixed/unknown group direction stays neutral in header.
      expect(find.textContaining('Chat with '), findsOneWidget);

      // Grouped sub-messages start expanded on P-15 (#1430).
      final list = find.byKey(const ValueKey('p15GroupedSubMessagesList'));
      expect(list, findsOneWidget);
      expect(
        find.descendant(of: list, matching: find.textContaining('Recorded by OSRA yesterday at')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: list, matching: find.textContaining('Sent ')),
        findsNothing,
      );
      expect(
        find.descendant(of: list, matching: find.textContaining('Sender not confirmed')),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'Older AlertDetailScreen layout (p15 disabled) shows Recorded by OSRA for social alert across midnight',
    (tester) async {
      final alert = Alert(
        id: 'alert-legacy-social',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'high',
        category: 'social_concern',
        title: 'Concerning message',
        body: '',
        createdAt: yesterdayAt2350,
        metadata: {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': ['cyberbullying'],
          'primarySocialEventId': 'ev-1',
          'flaggedDirection': 'inbound',
        },
      );
      final api = makeFamilyApi({
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-1',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Sample line',
                  'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                  'flaggedDirection': 'inbound',
                },
              ],
            },
      });

      await pumpAlertDetail(tester, alert: alert, api: api, p15Enabled: false);

      final timeText =
          tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data!;
      expect(timeText, contains('Recorded by OSRA yesterday at'));
      expect(timeText, isNot(contains('Sent')));
    },
  );

  testWidgets(
    'SearchAlertWordsSection primary and additional items show Recorded by OSRA across midnight, never Sent',
    (tester) async {
      final alert = Alert(
        id: 'alert-search-1575',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'self_harm',
        title: 'Search query concern on google',
        body: 'A concerning search was conducted on google',
        createdAt: todayAt0015,
        metadata: {
          'engine': 'google',
          'bodyKey': 'alertBodySearchFlagged',
          'bodyParams': {'engine': 'google'},
          'concernTypes': ['self_harm'],
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-2',
          'sourceEventIds': ['ev-1', 'ev-2'],
          'flaggedCount': 2,
        },
      );
      final api = makeFamilyApi({
        'GET /v1/alerts/alert-search-1575/searches': (_) => {
              'alertId': 'alert-search-1575',
              'childId': 'child-1',
              'engine': 'google',
              'items': [
                {
                  'id': 'ev-2',
                  'engine': 'google',
                  'query': 'sample query after midnight',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': todayAt0015.toUtc().toIso8601String(),
                },
                {
                  'id': 'ev-1',
                  'engine': 'google',
                  'query': 'sample query before midnight',
                  'severity': 'warning',
                  'concernTypes': ['self_harm'],
                  'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                },
              ],
            },
      });

      await pumpAlertDetail(tester, alert: alert, api: api, p15Enabled: true);

      final card = find.byKey(const ValueKey('searchAlertWordsCard'));
      expect(card, findsOneWidget);
      expect(
        find.descendant(of: card, matching: find.textContaining('Recorded by OSRA at')),
        findsOneWidget,
      );
      final additionalRow = find.byKey(const ValueKey('searchAlertItem-ev-1'));
      expect(additionalRow, findsOneWidget);
      expect(
        find.descendant(of: additionalRow, matching: find.textContaining('Recorded by OSRA yesterday at')),
        findsOneWidget,
      );
      expect(
        find.textContaining('Sent '),
        findsNothing,
      );
    },
  );

  testWidgets(
    'A search says when it was made, also when it reached OSRA much later',
    (tester) async {
      final alert = Alert(
        id: 'alert-search-late',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'self_harm',
        title: 'Search query concern on google',
        body: 'A concerning search was conducted on google',
        createdAt: todayAt0015,
        metadata: {
          'engine': 'google',
          'bodyKey': 'alertBodySearchFlagged',
          'bodyParams': {'engine': 'google'},
          'concernTypes': ['self_harm'],
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-2',
          'sourceEventIds': ['ev-1', 'ev-2'],
          'flaggedCount': 2,
          'newestMessage': {'at': yesterdayAt2350.toUtc().toIso8601String(), 'kind': 'read'},
        },
      );
      final api = makeFamilyApi({
        'GET /v1/alerts/alert-search-late/searches': (_) => {
              'alertId': 'alert-search-late',
              'childId': 'child-1',
              'engine': 'google',
              'items': [
                {
                  'id': 'ev-2',
                  'engine': 'google',
                  'query': 'sample query after midnight',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': todayAt0015.toUtc().toIso8601String(),
                  'capturedAt': yesterdayAt2350.toUtc().toIso8601String(),
                },
                {
                  'id': 'ev-1',
                  'engine': 'google',
                  'query': 'sample query before midnight',
                  'severity': 'warning',
                  'concernTypes': ['self_harm'],
                  'createdAt': todayAt0015.toUtc().toIso8601String(),
                  'capturedAt': yesterdayAt2350
                      .subtract(const Duration(hours: 1))
                      .toUtc()
                      .toIso8601String(),
                },
              ],
            },
      });

      await pumpAlertDetail(tester, alert: alert, api: api, p15Enabled: true);

      // The head has the time of the newest search, and why it comes only now. Its card doesn't repeat it.
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data,
        'Searched yesterday at \u206623:50\u2069\nRecorded by OSRA at \u206600:15\u2069',
      );
      final card = find.byKey(const ValueKey('searchAlertWordsCard'));
      expect(find.descendant(of: card, matching: find.textContaining('Google')), findsOneWidget);
      expect(find.descendant(of: card, matching: find.textContaining('Searched')), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('searchAlertItem-ev-1')),
          matching: find.text(
              'Searched yesterday at \u206622:50\u2069\nRecorded by OSRA at \u206600:15\u2069'),
        ),
        findsOneWidget,
      );
    },
  );

  // The head says 23:50:00. Mutants: only older ones; a card always or never with its time; both times always.
  final head = yesterdayAt2350;
  for (final (label, searched, got, headLines, cardLines) in [
    ('one minute older', head.subtract(const Duration(minutes: 1)), head, 1, 0),
    ('more than a minute older', head.subtract(const Duration(minutes: 1, milliseconds: 1)), head, 1, 1),
    ('one minute newer', head.add(const Duration(minutes: 1)), head, 1, 0),
    ('more than a minute newer', head.add(const Duration(minutes: 1, milliseconds: 1)), head, 1, 1),
    ('ten minutes to the server', head, head.add(const Duration(minutes: 10)), 1, 0),
    ('more than ten minutes to the server', head, head.add(const Duration(minutes: 10, milliseconds: 1)), 2, 0),
    ('older, and late', head.subtract(const Duration(hours: 2)), head, 1, 2),
  ]) {
    testWidgets('the times of a search alert: $label', (tester) async {
      final alert = Alert(
        id: 'alert-search-times',
        childId: 'child-1',
        severity: 'critical',
        category: 'self_harm',
        title: 'Search query concern on google',
        body: '',
        createdAt: got,
        metadata: {
          'engine': 'google',
          'bodyKey': 'alertBodySearchFlagged',
          'bodyParams': {'engine': 'google'},
          'newestMessage': {'at': head.toUtc().toIso8601String(), 'kind': 'read'},
        },
      );
      final api = makeFamilyApi({
        'GET /v1/alerts/alert-search-times/searches': (_) => {
              'items': [
                {
                  'id': 'ev-1',
                  'engine': 'google',
                  'query': 'sample query',
                  'severity': 'critical',
                  'concernTypes': ['self_harm'],
                  'createdAt': got.toUtc().toIso8601String(),
                  'capturedAt': searched.toUtc().toIso8601String(),
                },
              ],
            },
      });
      await pumpAlertDetail(tester, alert: alert, api: api, p15Enabled: true);
      final shown = tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data!;
      expect(shown.split('\n'), [startsWith('Searched '), if (headLines == 2) startsWith('Recorded by OSRA ')]);
      final times = [
        for (final text in tester.widgetList<Text>(find.descendant(
            of: find.byKey(const ValueKey('searchAlertWordsCard')), matching: find.byType(Text))))
          if (RegExp('Searched |Recorded by').hasMatch(text.data ?? '')) ...text.data!.split('\n'),
      ];
      expect(times, [
        if (cardLines > 0) startsWith('Searched '),
        if (cardLines > 1) startsWith('Recorded by OSRA '),
      ]);
    });
  }

  testWidgets(
    'Negative controls: legitimate time_request and access_request alerts preserve Sent wording',
    (tester) async {
      final timeReq = Alert(
        id: 'alert-time-req',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'info',
        category: 'app_blocked',
        title: 'Extra screen time requested',
        body: '',
        createdAt: todayAt0015,
        metadata: {
          'requestType': 'time',
          'reason': 'daily_limit',
          'minutes': 30,
          'requestId': 'req-1',
        },
      );
      final accessReq = Alert(
        id: 'alert-access-req',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'info',
        category: 'app_blocked',
        title: 'Access requested',
        body: '',
        createdAt: todayAt0015,
        metadata: {
          'requestType': 'access',
          'packageId': 'com.example.game',
          'appName': 'Sample Game',
          'requestId': 'req-2',
        },
      );
      final api = makeFamilyApi({});

      for (final p15 in const [true, false]) {
        await pumpAlertDetail(tester, alert: timeReq, api: api, p15Enabled: p15);
        final timeReqLabel =
            tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data!;
        expect(timeReqLabel, startsWith('Sent '), reason: 'time_request p15=$p15');

        await pumpAlertDetail(tester, alert: accessReq, api: api, p15Enabled: p15);
        final accessReqLabel =
            tester.widget<Text>(find.byKey(const ValueKey('alertDetailTime'))).data!;
        expect(accessReqLabel, startsWith('Sent '), reason: 'access_request p15=$p15');
      }
    },
  );

  testWidgets(
    'AlertsScreen modal dialog uses Recorded by OSRA for non-request tamper alerts',
    (tester) async {
      await configureDateFormatting();
      final api = makeFamilyApi({
        'GET /v1/alerts': (_) => {
              'items': [
                {
                  'id': 'al-tamper',
                  'childId': 'child-1',
                  'severity': 'critical',
                  'category': 'tamper',
                  'title': 'Tamper alert',
                  'body': 'Sample tamper notice',
                  'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                  'acknowledged': false,
                  'metadata': {},
                },
              ],
            },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            AlertsScreen(nowProvider: () => fixedNow),
            locale: const Locale('en'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(AlertTile));
      await tester.pumpAndSettle();

      final modalTime =
          tester.widget<Text>(find.byKey(const ValueKey('alert-detail-time'))).data!;
      expect(modalTime, contains('Recorded by OSRA yesterday at'));
      expect(modalTime, isNot(contains('Sent')));
    },
  );

  testWidgets('The alert dialog, Social activity and the search list use the time of the search', (tester) async {
    await configureDateFormatting();
    final hoursAgo = DateTime.now().subtract(const Duration(hours: 30)).toUtc().toIso8601String();
    final api = makeFamilyApi({
      'GET /v1/alerts': (_) => {
            'items': [
              {
                'id': 'alert-search-dialog',
                'childId': 'child-1',
                'severity': 'critical',
                'category': 'self_harm',
                'title': 'Search query concern on google',
                'body': 'A concerning search was made on Google.',
                'createdAt': todayAt0015.toUtc().toIso8601String(),
                'acknowledged': false,
                'metadata': {
                  'engine': 'google',
                  'bodyKey': 'alertBodySearchFlagged',
                  'newestMessage': {'at': yesterdayAt2350.toUtc().toIso8601String(), 'kind': 'read'},
                },
              },
            ],
          },
      'GET /v1/social/events': (_) => {
            'items': [
              {
                'id': 'ev-search',
                'childId': 'child-1',
                'app': 'search:google',
                'contact': 'google',
                'severity': 'warning',
                'preview': 'sample search',
                'concernTypes': ['self_harm'],
                'createdAt': DateTime.now().toUtc().toIso8601String(),
                'capturedAt': hoursAgo,
              },
            ],
          },
      'GET /v1/content/searches': (_) => {
            'items': [
              {
                'id': 'ev-search',
                'engine': 'google',
                'query': 'sample search',
                'severity': 'warning',
                'concernTypes': ['self_harm'],
                'createdAt': DateTime.now().toUtc().toIso8601String(),
                'capturedAt': hoursAgo,
              },
            ],
          },
    });
    Future<void> show(Widget screen) async {
      await tester.pumpWidget(ProviderScope(
        key: UniqueKey(),
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(screen, locale: const Locale('en')),
      ));
      await tester.pumpAndSettle();
    }

    await show(AlertsScreen(nowProvider: () => fixedNow));
    await tester.tap(find.byType(AlertTile));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('alert-detail-time'))).data,
        'Searched yesterday at \u206623:50\u2069');

    final en = lookupAppLocalizations(const Locale('en'));
    await show(const SocialScreen(childId: 'child-1'));
    expect(find.text('Google · ${en.relativeDaysAgo(1)}'), findsOneWidget);
    await show(const SearchSafetyScreen(childId: 'child-1'));
    expect(find.text('Google · ${en.relativeDaysAgo(1)}'), findsOneWidget);
  });

  testWidgets(
    'SocialScreen concern row labels timestamp as Recorded by OSRA instead of bare time',
    (tester) async {
      final api = makeFamilyApi({
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-soc-1',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'severity': 'warning',
                  'preview': 'Sample social row',
                  'concernTypes': ['hate_speech'],
                  'createdAt': DateTime.now().subtract(const Duration(minutes: 5)).toUtc().toIso8601String(),
                },
              ],
            },
        'GET /v1/rules/child-1': (_) => {
              'childId': 'child-1',
              'socialMonitoring': {'whatsapp': true},
            },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p17SocialEnabledProvider.overrideWithValue(true),
          ],
          child: localizedTestApp(
            const SocialScreen(childId: 'child-1'),
            locale: const Locale('en'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Recorded by OSRA'), findsOneWidget);
      expect(find.textContaining('Sent '), findsNothing);
    },
  );

  testWidgets(
    'SocialScreen concern row with missing createdAt shows plain timeUnknown without Recorded by OSRA',
    (tester) async {
      final api = makeFamilyApi({
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-soc-null-time',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'severity': 'warning',
                  'preview': 'Sample social row without timestamp',
                  'concernTypes': ['hate_speech'],
                },
              ],
            },
        'GET /v1/rules/child-1': (_) => {
              'childId': 'child-1',
              'socialMonitoring': {'whatsapp': true},
            },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p17SocialEnabledProvider.overrideWithValue(true),
          ],
          child: localizedTestApp(
            const SocialScreen(childId: 'child-1'),
            locale: const Locale('en'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('time unknown'), findsOneWidget);
      expect(find.textContaining('Recorded by OSRA'), findsNothing);
    },
  );

  testWidgets(
    'All 7 locales distinguish alertDetailRecorded from alertDetailSent and render without overflow at 320px / 200%',
    (tester) async {
      await configureDateFormatting();
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });

      for (final code in const ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
        final locale = Locale(code);
        final l10n = lookupAppLocalizations(locale);
        final recordedToday = formatAlertLocalTime(
          todayAt0015,
          l10n: l10n,
          localeName: code,
          now: fixedNow,
        );
        final sentToday = formatAlertLocalTime(
          todayAt0015,
          l10n: l10n,
          localeName: code,
          now: fixedNow,
          sent: true,
        );
        expect(recordedToday, isNot(equals(sentToday)), reason: 'locale=$code');
        if (code == 'ar') {
          expect(recordedToday, startsWith('سجّله تطبيق أسرة '), reason: 'locale=ar');
          expect(recordedToday, isNot(contains('OSRA')), reason: 'locale=ar must use أسرة');
        } else {
          expect(recordedToday, contains('OSRA'), reason: 'locale=$code');
        }

        final alert = Alert(
          id: 'alert-narrow-$code',
          childId: 'child-1',
          deviceId: 'dev-1',
          severity: 'high',
          category: 'social_concern',
          title: 'Concerning message',
          body: '',
          createdAt: yesterdayAt2350,
          metadata: {
            'app': 'whatsapp',
            'contact': 'Jay',
            'concernTypes': ['cyberbullying'],
            'primarySocialEventId': 'ev-1',
          },
        );
        final api = makeFamilyApi({
          'GET /v1/social/events': (_) => {
                'items': [
                  {
                    'id': 'ev-1',
                    'childId': 'child-1',
                    'app': 'whatsapp',
                    'contact': 'Jay',
                    'preview': 'Sample line',
                    'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                  },
                ],
              },
        });
        await pumpAlertDetail(
          tester,
          alert: alert,
          api: api,
          p15Enabled: true,
          locale: locale,
        );
        expect(tester.takeException(), isNull, reason: 'overflow in locale=$code');
      }
    },
  );

  group('Bureau 320x568 @ 200% review frames (writes only with OSRA_FRAME_DIR)', () {
    for (final lang in const ['en', 'ar', 'ur']) {
      for (final dark in const [false, true]) {
        final mode = dark ? 'dark' : 'light';
        final locale = Locale(lang);
        final dir =
            (lang == 'ar' || lang == 'ur') ? TextDirection.rtl : TextDirection.ltr;

        testWidgets('frames $lang $mode 320x568 200%', (tester) async {
          await configureDateFormatting();
          tester.view.physicalSize = const Size(320, 568);
          tester.view.devicePixelRatio = 1.0;
          tester.platformDispatcher.textScaleFactorTestValue = 2.0;
          addTearDown(() {
            tester.view.reset();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });

          final theme = withFrameFonts(dark ? AppTheme.dark : AppTheme.light);

          Future<void> pumpRouterFrame(Alert alert, FakeApiClient api) async {
            final router = GoRouter(
              initialLocation: '/alerts/${alert.id}',
              routes: [
                GoRoute(
                  path: '/alerts/:id',
                  builder: (_, __) => AlertDetailScreen(
                    alertId: alert.id,
                    initialAlert: alert,
                    nowProvider: () => fixedNow,
                  ),
                ),
                GoRoute(
                  path: '/alerts',
                  builder: (_, __) => const Scaffold(body: Text('ALL_ALERTS')),
                ),
              ],
            );
            await tester.pumpWidget(
              RepaintBoundary(
                key: const ValueKey('frameRoot'),
                child: ProviderScope(
                  key: UniqueKey(),
                  overrides: [
                    apiClientProvider.overrideWithValue(api),
                    p15AlertDetailEnabledProvider.overrideWithValue(true),
                  ],
                  child: MaterialApp.router(
                    debugShowCheckedModeBanner: false,
                    locale: locale,
                    localizationsDelegates: AppLocalizations.localizationsDelegates,
                    supportedLocales: AppLocalizations.supportedLocales,
                    theme: theme,
                    routerConfig: router,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
          }

          // 01: P-15 single header
          final singleAlert = Alert(
            id: 'frame-single-$lang-$mode',
            childId: 'child-1',
            deviceId: 'dev-1',
            severity: 'high',
            category: 'social_concern',
            title: 'Concerning message',
            body: '',
            createdAt: yesterdayAt2350,
            metadata: {
              'app': 'whatsapp',
              'contact': 'Jay',
              'concernTypes': ['cyberbullying'],
              'primarySocialEventId': 'ev-1',
              'latestSourceEventId': 'ev-1',
              'flaggedDirection': 'inbound',
            },
          );
          await pumpRouterFrame(
            singleAlert,
            makeFamilyApi({
              'GET /v1/social/events': (_) => {
                    'items': [
                      {
                        'id': 'ev-1',
                        'childId': 'child-1',
                        'app': 'whatsapp',
                        'contact': 'Jay',
                        'preview': 'Sample flagged line',
                        'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                        'flaggedDirection': 'inbound',
                      },
                    ],
                  },
            }),
          );
          await maybeCaptureFrame(tester, '01-p15-single-$lang-$mode.png');
          expect(tester.takeException(), isNull);

          // 02: P-15 grouped sub-row (scroll directly to grouped sub-messages list)
          final groupedAlert = Alert(
            id: 'frame-grouped-$lang-$mode',
            childId: 'child-1',
            deviceId: 'dev-1',
            severity: 'high',
            category: 'social_concern',
            title: 'Concerning messages',
            body: '',
            createdAt: todayAt0015,
            metadata: {
              'app': 'whatsapp',
              'contact': 'Jay',
              'concernTypes': ['hate_speech'],
              'primarySocialEventId': 'ev-1',
              'latestSourceEventId': 'ev-2',
              'sourceEventIds': ['ev-1', 'ev-2'],
              'socialMessageCount': 2,
              'flaggedCount': 2,
              'latestAt': todayAt0015.toUtc().toIso8601String(),
            },
          );
          await pumpRouterFrame(
            groupedAlert,
            makeFamilyApi({
              'GET /v1/social/events': (_) => {
                    'items': [
                      {
                        'id': 'ev-2',
                        'childId': 'child-1',
                        'app': 'whatsapp',
                        'contact': 'Jay',
                        'preview': 'Newest flagged line',
                        'createdAt': todayAt0015.toUtc().toIso8601String(),
                        'flaggedDirection': 'inbound',
                      },
                      {
                        'id': 'ev-1',
                        'childId': 'child-1',
                        'app': 'whatsapp',
                        'contact': 'Jay',
                        'preview': 'Earlier flagged line',
                        'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                      },
                    ],
                  },
            }),
          );
          await tester.scrollUntilVisible(
            find.byKey(const ValueKey('p15GroupedSubMessagesList')),
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await maybeCaptureFrame(tester, '02-p15-grouped-subrow-$lang-$mode.png');
          expect(tester.takeException(), isNull);

          // 03: Social concern row
          final socialApi = makeFamilyApi({
            'GET /v1/social/events': (_) => {
                  'items': [
                    {
                      'id': 'ev-soc-frame',
                      'childId': 'child-1',
                      'app': 'whatsapp',
                      'contact': 'Jay',
                      'severity': 'warning',
                      'preview': 'Sample social row',
                      'concernTypes': ['hate_speech'],
                      'createdAt': DateTime.now()
                          .subtract(const Duration(minutes: 5))
                          .toUtc()
                          .toIso8601String(),
                    },
                  ],
                },
            'GET /v1/rules/child-1': (_) => {
                  'childId': 'child-1',
                  'socialMonitoring': {'whatsapp': true},
                },
          });
          await tester.pumpWidget(
            RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: ProviderScope(
                key: UniqueKey(),
                overrides: [
                  apiClientProvider.overrideWithValue(socialApi),
                  p17SocialEnabledProvider.overrideWithValue(true),
                ],
                child: localizedTestApp(
                  const SocialScreen(childId: 'child-1'),
                  locale: locale,
                  textDirection: dir,
                  theme: theme,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final socialRowText = find.textContaining('WhatsApp ·');
          await tester.scrollUntilVisible(
            socialRowText,
            180,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await maybeCaptureFrame(tester, '03-social-row-$lang-$mode.png');
          expect(tester.takeException(), isNull);

          // 04: Legacy modal dialog
          final modalApi = makeFamilyApi({
            'GET /v1/alerts': (_) => {
                  'items': [
                    {
                      'id': 'al-modal-frame',
                      'childId': 'child-1',
                      'severity': 'critical',
                      'category': 'tamper',
                      'title': 'Tamper alert',
                      'body': 'Sample tamper notice',
                      'createdAt': yesterdayAt2350.toUtc().toIso8601String(),
                      'acknowledged': false,
                      'metadata': {},
                    },
                  ],
                },
          });
          await tester.pumpWidget(
            RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: ProviderScope(
                key: UniqueKey(),
                overrides: [apiClientProvider.overrideWithValue(modalApi)],
                child: localizedTestApp(
                  AlertsScreen(nowProvider: () => fixedNow),
                  locale: locale,
                  textDirection: dir,
                  theme: theme,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.byType(AlertTile));
          await tester.pumpAndSettle();
          await maybeCaptureFrame(tester, '04-legacy-modal-$lang-$mode.png');
          expect(tester.takeException(), isNull);

          // 05: time_request showing Sent
          final timeReqAlert = Alert(
            id: 'frame-timereq-$lang-$mode',
            childId: 'child-1',
            deviceId: 'dev-1',
            severity: 'info',
            category: 'app_blocked',
            title: 'Extra screen time requested',
            body: '',
            createdAt: todayAt0015,
            metadata: {
              'requestType': 'time',
              'reason': 'daily_limit',
              'minutes': 30,
              'requestId': 'req-frame',
            },
          );
          await pumpRouterFrame(timeReqAlert, makeFamilyApi({}));
          await maybeCaptureFrame(tester, '05-time-request-sent-$lang-$mode.png');
          expect(tester.takeException(), isNull);
        });
      }
    }
  });
}
