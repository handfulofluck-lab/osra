import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app.dart' show appRoutes;
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/push/notification_history.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'fake_api_client.dart';

Map<String, dynamic> _familyJson() => {
      'family': {'id': 'fam-1', 'name': 'Al-Mansoor'},
      'children': [
        {
          'id': 'child-1',
          'displayName': 'Layla',
          'devices': [],
        },
        {
          'id': 'child-2',
          'displayName': 'Omar',
          'devices': [],
        },
      ],
    };

Map<String, dynamic> _sampleAlert({
  required String id,
  String childId = 'child-1',
  String severity = 'info',
  String category = 'web_threat',
  String title = 'Blocked site attempted',
  String body = '',
  Map<String, dynamic> metadata = const {},
  String createdAt = '2026-11-27T08:00:00Z',
  String? updatedAt,
  bool acknowledged = false,
  int attemptCount = 1,
}) =>
    {
      'id': id,
      'childId': childId,
      'severity': severity,
      'category': category,
      'title': title,
      'body': body,
      'metadata': metadata,
      'createdAt': createdAt,
      if (updatedAt != null) 'updatedAt': updatedAt,
      'acknowledged': acknowledged,
      'attemptCount': attemptCount,
    };

Widget _p14RouterHarness({
  required FakeApiClient api,
  required bool p14Enabled,
  String initialLocation = '/alerts',
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
}) {
  final router = GoRouter(initialLocation: initialLocation, routes: appRoutes);
  return ProviderScope(
    key: UniqueKey(),
    overrides: [
      apiClientProvider.overrideWithValue(api),
      p14AlertsEnabledProvider.overrideWithValue(p14Enabled),
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      locale: locale,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      routerConfig: router,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // Mutant: counting plain `info` blocked-site alerts (or omitting `info`-severity requests) fails.
  test('"Needs you" holds unacked Urgent, Check soon, and Requests only (G9)', () {
    final alerts = [
      Alert.fromJson(_sampleAlert(id: 'u1', severity: 'critical', category: 'sos')),
      Alert.fromJson(_sampleAlert(id: 'w1', severity: 'warning', category: 'tamper')),
      Alert.fromJson(_sampleAlert(
        id: 'req1',
        severity: 'info',
        category: 'app_blocked',
        metadata: {'requestType': 'access', 'appName': 'Roblox'},
      )),
      // Plain info blocked attempt stays out of "Needs you".
      Alert.fromJson(_sampleAlert(id: 'i1', severity: 'info', category: 'web_threat')),
      // Acknowledged critical alert stays out of "Needs you".
      Alert.fromJson(_sampleAlert(
        id: 'u-ack',
        severity: 'critical',
        category: 'sos',
        acknowledged: true,
      )),
    ];

    final split = splitP14Alerts(alerts, AlertsBulkState.empty);
    expect(split.needsYou.map((a) => a.id), unorderedEquals(['u1', 'w1', 'req1']));
    expect(split.rest.map((a) => a.id), unorderedEquals(['i1', 'u-ack']));
    expect(p14LevelForSeverity('critical'), P14AlertLevel.urgent);
    expect(p14LevelForSeverity('warning'), P14AlertLevel.checkSoon);
    expect(p14LevelForSeverity('info'), P14AlertLevel.info);
  });

  // Mutant: sorting by `createdAt` instead of `effectiveTimestamp` (`latestAt`)
  // leaves the older-created grouped row below the newer-created row.
  test('sortP14Alerts orders grouped rows by latestAt descending (#1139/#1222)', () {
    final olderCreatedButUpdated = Alert.fromJson(_sampleAlert(
      id: 'grouped',
      createdAt: '2026-11-27T07:00:00Z',
      attemptCount: 3,
      metadata: {'latestAt': '2026-11-27T09:30:00Z'},
    ));
    final newerCreated = Alert.fromJson(_sampleAlert(
      id: 'single',
      createdAt: '2026-11-27T08:15:00Z',
    ));

    final sorted = sortP14Alerts([newerCreated, olderCreatedButUpdated]);
    expect(sorted.map((a) => a.id).toList(), ['grouped', 'single']);
  });

  // Mutant: checking `socialLatestAt` (which falls back to `createdAt`) before `lastActivityAt`
  // leaves `effectiveTimestamp` at Nov 25 and sorts `grouped-by-activity` below `newer-single` (#1349).
  test('sortP14Alerts lets server lastActivityAt win without legacy metadata and preserves legacy fallback (#1349)', () {
    final olderCreatedNewerActivity = Alert.fromJson({
      ..._sampleAlert(
        id: 'grouped-by-activity',
        createdAt: '2026-11-25T08:00:00Z',
        attemptCount: 4,
        metadata: const {},
      ),
      'lastActivityAt': '2026-12-02T12:00:00Z',
    });
    final newerCreated = Alert.fromJson(_sampleAlert(
      id: 'newer-single',
      createdAt: '2026-12-01T09:00:00Z',
    ));
    final legacyOnly = Alert.fromJson(_sampleAlert(
      id: 'legacy-meta',
      createdAt: '2026-11-20T08:00:00Z',
      metadata: const {'latestAt': '2026-12-01T15:00:00Z'},
    ));

    expect(
      olderCreatedNewerActivity.effectiveTimestamp,
      DateTime.utc(2026, 12, 2, 12, 0),
    );
    expect(
      legacyOnly.effectiveTimestamp,
      DateTime.utc(2026, 12, 1, 15, 0),
    );
    final sorted = sortP14Alerts([newerCreated, legacyOnly, olderCreatedNewerActivity]);
    expect(
      sorted.map((a) => a.id).toList(),
      ['grouped-by-activity', 'legacy-meta', 'newer-single'],
    );
  });

  // Mutant: rendering AlertsP14Screen when OSRA_UX_P14 is false (or leaving
  // Dismissible in P-14) fails the flag-off/flag-on assertions.
  testWidgets('OSRA_UX_P14 off renders legacy AlertsScreen; on renders AlertsP14Screen with no swipe-dismiss', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              _sampleAlert(id: 'a1', severity: 'warning', category: 'tamper'),
            ],
            'total': 1,
            'page': 1,
            'limit': 20,
          },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: false));
    await tester.pumpAndSettle();
    expect(find.byType(AlertsScreen), findsOneWidget);
    expect(find.byType(AlertsP14Screen), findsNothing);
    expect(find.byType(Dismissible), findsOneWidget);

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();
    expect(find.byType(AlertsP14Screen), findsOneWidget);
    expect(find.byType(Dismissible), findsNothing);
  });

  // osra#2088. Mutant: remember only the first page of the list as seen.
  for (final p14 in [false, true]) {
    testWidgets('alerts loaded further down the list are remembered as seen (P-14: $p14)', (tester) async {
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = null);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family': (_) => _familyJson(),
        'GET /v1/alerts': (o) {
          final page = o.query['page'] ?? 1;
          return {
            'items': [
              if (page == 1) _sampleAlert(id: 'first', severity: 'warning', category: 'tamper'),
              if (page == 2) _sampleAlert(id: 'further-down', severity: 'warning', category: 'tamper'),
            ],
            'total': 2,
            'page': page,
            'limit': 20,
          };
        },
      });
      await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: p14));
      await tester.pumpAndSettle();
      final more = find.text(lookupAppLocalizations(const Locale('en')).loadMore);
      await tester.ensureVisible(more);
      await tester.tap(more);
      await tester.pumpAndSettle();
      final shown = await NotificationHistory(generation: 0).read({'first', 'further-down'});
      expect(shown, {'first', 'further-down'});
    });
  }

  // Mutant: leaving requests out of the list (or ignoring child chips) fails.
  testWidgets('P-14 shows alerts and requests in one list, filters by child chip (A25), and shows grouped count + latest time', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              _sampleAlert(
                id: 'a-urgent',
                childId: 'child-1',
                severity: 'critical',
                category: 'sos',
                createdAt: '2026-11-27T09:10:00Z',
              ),
              _sampleAlert(
                id: 'a-grouped',
                childId: 'child-2',
                severity: 'info',
                category: 'web_threat',
                attemptCount: 3,
                createdAt: '2026-11-27T07:00:00Z',
                metadata: {'latestAt': '2026-11-27T09:20:00Z'},
              ),
              _sampleAlert(
                id: 'r-access',
                childId: 'child-1',
                severity: 'info',
                category: 'app_blocked',
                createdAt: '2026-11-27T09:05:00Z',
                metadata: {
                  'requestType': 'access',
                  'packageId': 'com.roblox.client',
                  'appName': 'Roblox',
                },
              ),
            ],
            'total': 3,
            'page': 1,
            'limit': 20,
          },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();

    // One list: the urgent alert, the access request and the grouped info alert.
    expect(find.byKey(const ValueKey('p14-row-a-urgent')), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-row-a-grouped')), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-row-r-access')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('p14-needs-you-count'))).data, '2');
    expect(find.text('Urgent'), findsOneWidget);
    expect(find.textContaining('3 times'), findsOneWidget);

    // Filter to Layla (child-1): Omar's grouped alert disappears.
    await tester.tap(find.byKey(const ValueKey('p14-child-child-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p14-row-a-urgent')), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-row-a-grouped')), findsNothing);

    // Layla's access request stays; Omar has nothing waiting.
    expect(find.byKey(const ValueKey('p14-row-r-access')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('p14-child-child-2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p14-row-r-access')), findsNothing);
    expect(find.byKey(const ValueKey('p14-row-a-grouped')), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-nothing-needs-you')), findsOneWidget);
  });

  // Mutant: calling POST /v1/alerts/:id/ack on tap (or not pushing
  // AlertDetailScreen) fails the opening-does-not-review assertion.
  testWidgets('Tapping a P-14 alert opens AlertDetailScreen (P-15) without calling /ack', (tester) async {
    var ackCalls = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              _sampleAlert(
                id: 'a-open',
                severity: 'warning',
                category: 'tamper',
                createdAt: '2026-11-27T09:00:00Z',
              ),
            ],
            'total': 1,
            'page': 1,
            'limit': 20,
          },
      'GET /v1/alerts/a-open': (_) => _sampleAlert(
            id: 'a-open',
            severity: 'warning',
            category: 'tamper',
            createdAt: '2026-11-27T09:00:00Z',
          ),
      'POST /v1/alerts/a-open/ack': (_) {
        ackCalls++;
        return {'ok': true};
      },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('p14-row-a-open')));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDetailScreen), findsOneWidget);
    expect(ackCalls, 0);
  });

  // Mutant: removing RefreshIndicator from AlertsP14Screen leaves the second
  // alert invisible after fling-down.
  testWidgets('Pull-to-refresh on AlertsP14Screen reloads alerts (#1214)', (tester) async {
    var afterPull = false;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (req) {
        if (req.query['ack'] == 'false') {
          return {'items': [], 'total': 0, 'page': 1, 'limit': 50};
        }
        if (!afterPull) {
          return {
            'items': [_sampleAlert(id: 'a1', severity: 'warning', category: 'tamper')],
            'total': 1,
            'page': 1,
            'limit': 20,
          };
        }
        return {
          'items': [
            _sampleAlert(id: 'a2', severity: 'critical', category: 'sos', createdAt: '2026-11-27T09:40:00Z'),
            _sampleAlert(id: 'a1', severity: 'warning', category: 'tamper', createdAt: '2026-11-27T08:00:00Z'),
          ],
          'total': 2,
          'page': 1,
          'limit': 20,
        };
      },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p14-row-a2')), findsNothing);

    afterPull = true;
    await tester.fling(
      find.byKey(const ValueKey('p14-alerts-list')),
      const Offset(0, 320),
      1000,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('p14-row-a2')), findsOneWidget);
  });

  // Mutant: removing RefreshIndicator from ChildDetailScreen._AlertsTab leaves
  // the new alert invisible after swipe-down (#1214).
  testWidgets('Pull-to-refresh on ChildDetailScreen Alerts tab re-fetches alerts (#1214)', (tester) async {
    var childAlertCalls = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (req) {
        if (req.query['childId'] == 'child-1') {
          childAlertCalls++;
          if (childAlertCalls == 1) {
            return {'items': [], 'total': 0, 'page': 1, 'limit': 20};
          }
          return {
            'items': [
              _sampleAlert(
                id: 'child-new',
                childId: 'child-1',
                severity: 'critical',
                category: 'sos',
                createdAt: '2026-11-27T09:42:00Z',
              ),
            ],
            'total': 1,
            'page': 1,
            'limit': 20,
          };
        }
        return {'items': [], 'total': 0, 'page': 1, 'limit': 20};
      },
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ChildDetailScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to the Alerts tab on ChildDetailScreen.
    await tester.tap(find.text('Alerts').last);
    await tester.pumpAndSettle();
    expect(find.text('No recent alerts'), findsOneWidget);

    await tester.fling(find.byType(ListView).first, const Offset(0, 320), 1000);
    await tester.pumpAndSettle();
    expect(find.text('SOS pressed'), findsOneWidget);
  });

  // Mutant: showing raw exception strings or crashing on 403/500 fails these
  // error and permission state checks.
  testWidgets('P-14 renders localized error, 403 permission, and empty states', (tester) async {
    // 1) Error / offline state
    final errApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (req) {
        if (req.query['ack'] == 'false') {
          return {'items': [], 'total': 0, 'page': 1, 'limit': 50};
        }
        throw DioException(
          requestOptions: RequestOptions(path: '/v1/alerts'),
          type: DioExceptionType.connectionError,
        );
      },
    });
    await tester.pumpWidget(_p14RouterHarness(api: errApi, p14Enabled: true));
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('DioException'), findsNothing);

    // 2) 403 permission refused state
    final permApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (req) {
        if (req.query['ack'] == 'false') {
          return {'items': [], 'total': 0, 'page': 1, 'limit': 50};
        }
        throw DioException(
          requestOptions: RequestOptions(path: '/v1/alerts'),
          response: Response(
            requestOptions: RequestOptions(path: '/v1/alerts'),
            statusCode: 403,
            data: {'error': 'permission_required', 'permission': 'alerts'},
          ),
          type: DioExceptionType.badResponse,
        );
      },
    });
    await tester.pumpWidget(_p14RouterHarness(api: permApi, p14Enabled: true));
    await tester.pumpAndSettle();
    expect(find.textContaining('DioException'), findsNothing);

    // 3) Empty state
    final emptyApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {'items': [], 'total': 0, 'page': 1, 'limit': 20},
    });
    await tester.pumpWidget(_p14RouterHarness(api: emptyApi, p14Enabled: true));
    await tester.pumpAndSettle();
    expect(find.text('No alerts yet'), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-nothing-needs-you')), findsNothing);
  });

  // Mutant: any fixed-width Row in the heading or an alert row overflows at
  // 320x568 @ 2.0x in EN or AR.
  testWidgets('P-14 has zero layout overflows at 320x568 @ 2.0x in EN and AR', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              _sampleAlert(
                id: 'a-urgent',
                childId: 'child-1',
                severity: 'critical',
                category: 'sos',
                createdAt: '2026-11-27T09:10:00Z',
              ),
              _sampleAlert(
                id: 'a-grouped',
                childId: 'child-2',
                severity: 'info',
                category: 'web_threat',
                attemptCount: 4,
                createdAt: '2026-11-27T07:00:00Z',
                metadata: {'latestAt': '2026-11-27T09:20:00Z'},
              ),
            ],
            'total': 2,
            'page': 1,
            'limit': 20,
          },
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
        tester.view.physicalSize = const Size(640, 1136);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          _p14RouterHarness(
            api: api,
            p14Enabled: true,
            locale: locale,
            themeMode: mode,
            textScale: 2.0,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    }
  });

  // Mutant: removing `normalizeDigits(...)` from `AlertTile`'s `DateFormat.MMMd().add_Hm()`
  // in `child_detail_screen.dart` renders Arabic-Indic digits (`\u0660-\u0669`) in the
  // Requests card subtitle and fails this test.
  testWidgets('P-14 Requests subtitle in Arabic uses Western digits only (no Arabic-Indic digits)', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              _sampleAlert(
                id: 'r-ar-digits',
                childId: 'child-1',
                severity: 'info',
                category: 'app_blocked',
                createdAt: '2026-11-27T09:25:00Z',
                metadata: {
                  'requestType': 'access',
                  'packageId': 'com.roblox.client',
                  'appName': 'Roblox',
                },
              ),
            ],
            'total': 1,
            'page': 1,
            'limit': 20,
          },
    });

    await tester.pumpWidget(
      _p14RouterHarness(
        api: api,
        p14Enabled: true,
        initialLocation: '/alerts?segment=requests',
        locale: const Locale('ar'),
      ),
    );
    await tester.pumpAndSettle();

    final allTexts = tester
        .widgetList<Text>(find.byType(Text))
        .map((w) => w.data ?? '')
        .join('\n');
    expect(RegExp(r'[\u0660-\u0669]').hasMatch(allTexts), isFalse,
        reason: 'Found Arabic-Indic digits in P-14 Requests Arabic view:\n$allTexts');
    expect(RegExp(r'\d{2}:\d{2}').hasMatch(allTexts), isTrue);
    // Mutant: using `ltrIsolate` (`\u2066`) instead of `firstStrongIsolate` (`\u2068`)
    // flips Arabic day/month order visually ("نوفمبر 13:25 27") and fails this check.
    expect(allTexts.contains('\u206827 نوفمبر'), isTrue,
        reason: 'Expected FSI-isolated "27 نوفمبر" in Arabic subtitle:\n$allTexts');
    expect(allTexts.contains('\u206627 نوفمبر'), isFalse);
  });

  // Mutant: passing only `alert.id` without `extra: alert` (or dropping group
  // metadata) leaves `AlertDetailScreen.initialAlert` without the grouped
  // `socialMessageCount` / `attemptCount` fields needed by P-15 (#1215).
  testWidgets('Tapping a grouped alert row opens AlertDetailScreen (P-15) with full group alert metadata and 0 /ack calls', (tester) async {
    var ackCalls = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              _sampleAlert(
                id: 'a-group-social',
                childId: 'child-1',
                severity: 'warning',
                category: 'cyberbullying',
                attemptCount: 3,
                createdAt: '2026-11-27T08:00:00Z',
                metadata: {
                  'app': 'whatsapp',
                  'flaggedCount': 3,
                  'contactCount': 2,
                  'latestAt': '2026-11-27T09:20:00Z',
                },
              ),
            ],
            'total': 1,
            'page': 1,
            'limit': 20,
          },
      'GET /v1/alerts/a-group-social': (_) => _sampleAlert(
            id: 'a-group-social',
            childId: 'child-1',
            severity: 'warning',
            category: 'cyberbullying',
            attemptCount: 3,
            createdAt: '2026-11-27T08:00:00Z',
            metadata: {
              'app': 'whatsapp',
              'flaggedCount': 3,
              'contactCount': 2,
              'latestAt': '2026-11-27T09:20:00Z',
            },
          ),
      'POST /v1/alerts/a-group-social/ack': (_) {
        ackCalls++;
        return {'ok': true};
      },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('p14-row-a-group-social')));
    await tester.pumpAndSettle();

    final detail = tester.widget<AlertDetailScreen>(find.byType(AlertDetailScreen));
    expect(detail.alertId, 'a-group-social');
    expect(detail.initialAlert?.socialMessageCount, 3);
    expect(detail.initialAlert?.socialContactCount, 2);
    expect(detail.initialAlert?.metadata['app'], 'whatsapp');
    expect(ackCalls, 0);
  });

  // Mutant: reverting `dayOrder.sort` to plain `b.compareTo(a)` sorts 'Unknown'
  // above dated ISO keys ('U' > '2') and fails the Y-position assertion.
  testWidgets('Unknown day bucket sorts below dated days (#1253 review)', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (_) => {
            'items': [
              {
                'id': 'a-no-ts',
                'childId': 'child-1',
                'severity': 'info',
                'category': 'web_threat',
                'title': 'Blocked site attempted',
                'body': '',
                'metadata': {},
                'acknowledged': false,
                'attemptCount': 1,
              },
              _sampleAlert(
                id: 'a-dated',
                childId: 'child-1',
                severity: 'critical',
                category: 'sos',
                createdAt: '2026-11-27T09:10:00Z',
              ),
            ],
            'total': 2,
            'page': 1,
            'limit': 20,
          },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();

    final datedY = tester.getTopLeft(find.byKey(const ValueKey('p14-row-a-dated'))).dy;
    final unknownY = tester.getTopLeft(find.byKey(const ValueKey('p14-row-a-no-ts'))).dy;
    expect(datedY, lessThan(unknownY));
  });

  // Mutant: reverting `formatP14DayHeader` to `formatDayHeader` prints the full
  // year on today/yesterday/same-year dates; using `ltrIsolate` (`\u2066`) instead
  // of `firstStrongIsolate` (`\u2068`) fails the Arabic FSI assertion.
  testWidgets('U92 day headers show Today, Yesterday, same-year without year, prior-year with year, and Arabic FSI Western digits', (tester) async {
    late AppLocalizations enL10n;
    late AppLocalizations arL10n;

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(builder: (ctx) {
          enL10n = AppLocalizations.of(ctx);
          return const SizedBox.shrink();
        }),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(builder: (ctx) {
          arL10n = AppLocalizations.of(ctx);
          return const SizedBox.shrink();
        }),
      ),
    );

    final now = DateTime(2026, 11, 27, 13, 0);

    // EN
    expect(formatP14DayHeader(DateTime(2026, 11, 27), l10n: enL10n, localeName: 'en', now: now), 'Today');
    expect(formatP14DayHeader(DateTime(2026, 11, 26), l10n: enL10n, localeName: 'en', now: now), 'Yesterday');
    final enSameYear = formatP14DayHeader(DateTime(2026, 11, 25), l10n: enL10n, localeName: 'en', now: now);
    expect(enSameYear, contains('Nov 25'));
    expect(enSameYear, isNot(contains('2026')));
    final enPriorYear = formatP14DayHeader(DateTime(2025, 11, 25), l10n: enL10n, localeName: 'en', now: now);
    expect(enPriorYear, contains('2025'));

    // AR
    expect(formatP14DayHeader(DateTime(2026, 11, 27), l10n: arL10n, localeName: 'ar', now: now), 'اليوم');
    expect(formatP14DayHeader(DateTime(2026, 11, 26), l10n: arL10n, localeName: 'ar', now: now), 'أمس');
    final arSameYear = formatP14DayHeader(DateTime(2026, 11, 25), l10n: arL10n, localeName: 'ar', now: now);
    expect(arSameYear.startsWith('\u2068'), isTrue);
    expect(arSameYear.startsWith('\u2066'), isFalse);
    expect(RegExp(r'[\u0660-\u0669]').hasMatch(arSameYear), isFalse);
    expect(arSameYear, contains('25'));
    expect(arSameYear, isNot(contains('2026')));
    final arPriorYear = formatP14DayHeader(DateTime(2025, 11, 25), l10n: arL10n, localeName: 'ar', now: now);
    expect(arPriorYear.startsWith('\u2068'), isTrue);
    expect(arPriorYear, contains('2025'));
    expect(RegExp(r'[\u0660-\u0669]').hasMatch(arPriorYear), isFalse);
  });

  testWidgets(
      '#1136 opening and returning from P-14 detail keeps seen and reviewed separate',
      (tester) async {
    var ackCalls = 0;
    var listReads = 0;
    Map<String, dynamic>? lastListAlert;
    Map<String, dynamic> alertJson() => _sampleAlert(
          id: 'a-review',
          childId: 'child-1',
          severity: 'warning',
          category: 'social_concern',
          title: 'Synthetic social alert',
          attemptCount: 2,
          metadata: {
            'app': 'whatsapp',
            'flaggedCount': 2,
            'latestSourceEventId': 'evt-1',
          },
        );
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => _familyJson(),
      'GET /v1/alerts': (req) {
        if (req.query['ack'] == 'false') {
          return {
            'items': [alertJson()],
            'total': 1,
            'page': 1,
            'limit': 50,
          };
        }
        listReads++;
        lastListAlert = alertJson();
        return {
          'items': [alertJson()],
          'total': 1,
          'page': 1,
          'limit': 20,
        };
      },
      'GET /v1/alerts/a-review': (_) => alertJson(),
      'POST /v1/alerts/a-review/ack': (_) {
        ackCalls++;
        return {'ok': true};
      },
      'GET /v1/social/events': (_) => {
            'items': [
              {
                'id': 'evt-1',
                'childId': 'child-1',
                'app': 'whatsapp',
                'contact': 'Synthetic Contact',
                'severity': 'warning',
                'concernTypes': ['cyberbullying'],
                'preview': 'Synthetic preview',
                'createdAt': '2026-11-27T08:00:00Z',
              },
            ],
          },
    });

    await tester.pumpWidget(_p14RouterHarness(api: api, p14Enabled: true));
    await tester.pumpAndSettle();
    final container =
        ProviderScope.containerOf(tester.element(find.byType(AlertsP14Screen)));

    // Seen state from opening the feed; reviewed state is still unreviewed.
    expect(container.read(alertsSeenProvider).seenVersions['a-review'], 2,
        reason: 'opening the feed marks the current alert version seen');
    expect(
        container.read(alertsSeenProvider).openedSocialCounts.containsKey('a-review'),
        isFalse,
        reason: 'detail has not been opened yet');
    expect(find.byKey(const ValueKey('p14-row-a-review')), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-unread-dot-a-review')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('p14-row-a-review')));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDetailScreen), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDetailScreen), findsNothing);
    expect(container.read(alertsSeenProvider).openedSocialCounts['a-review'], 2,
        reason: 'opening detail records the seen/opened version only');
    expect(ackCalls, 0, reason: 'opening detail must not call POST /ack');
    expect(find.byKey(const ValueKey('p14-row-a-review')), findsOneWidget,
        reason: 'returning from detail keeps the same single row');
    expect(find.byKey(const ValueKey('p14-unread-dot-a-review')), findsOneWidget,
        reason: 'returning from detail must not clear the unreviewed dot');
    expect(tester.takeException(), isNull);

    // Refresh the same alert with acknowledged=false from the server.
    // Count non-ack=false list reads (the ack=false badge query is excluded).
    final listReadsBeforeRefresh = listReads;
    await tester.fling(
      find.byKey(const ValueKey('p14-alerts-list')),
      const Offset(0, 320),
      1000,
    );
    await tester.pumpAndSettle();
    expect(listReads, listReadsBeforeRefresh + 1,
        reason: 'pull refresh must add exactly one /v1/alerts list read');
    expect(lastListAlert?['id'], 'a-review');
    expect(lastListAlert?['attemptCount'], 2);
    expect(lastListAlert?['acknowledged'], isFalse);
    expect(ackCalls, 0, reason: 'refresh must not acknowledge the alert');
    expect(container.read(alertsSeenProvider).openedSocialCounts['a-review'], 2,
        reason: 'refresh must preserve seen/opened state');
    expect(find.byKey(const ValueKey('p14-row-a-review')), findsOneWidget,
        reason: 'refresh acknowledged=false keeps one row for the same ID');
    expect(find.byKey(const ValueKey('p14-unread-dot-a-review')), findsOneWidget,
        reason: 'refresh acknowledged=false keeps the alert unreviewed');
    expect(tester.takeException(), isNull);
  });
}
