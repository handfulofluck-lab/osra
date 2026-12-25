import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/alerts/alert_acknowledge_button.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1824: Child -> Alerts pagination beyond the first 50 rows.
///
/// Mutants:
/// - Omit the `Load more` row when `page.total > items.length` -> fails 51-row boundary test.
/// - Show `Load more` unconditionally when `page.total == 50` -> fails 50-row boundary test.
/// - Drop `childId` from page-2 `query` or leak another child's alert -> fails isolation test.
/// - Overflow or clip the footer button at 320x568 @ 2.0x in EN/AR -> fails layout test.
Future<void> _loadFontsWithArabicFallback() async {
  await loadFrameFonts();
  final sdk = Platform.environment['FLUTTER_ROOT'] ?? '';
  final sdkArabic = File(
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  );
  if (sdkArabic.existsSync()) return;
  for (final candidate in const [
    r'C:\Windows\Fonts\tahoma.ttf',
    r'C:\Windows\Fonts\arial.ttf',
    '/usr/share/fonts/truetype/noto/NotoNaskhArabic-Regular.ttf',
    '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
  ]) {
    final file = File(candidate);
    if (file.existsSync()) {
      final loader = FontLoader('NotoNaskhArabic');
      loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
      await loader.load();
      return;
    }
  }
}

Finder _tileById(String id) =>
    find.byWidgetPredicate((w) => w is AlertTile && w.alert.id == id);

Finder _alertsListScrollable() => find.descendant(
      of: find.byType(ListView).first,
      matching: find.byType(Scrollable),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFontsWithArabicFallback);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> alertRow(
    int index, {
    String childId = 'child-1',
    String? title,
  }) {
    final ts = DateTime.utc(2026, 12, 13, 12, 0)
        .subtract(Duration(minutes: index))
        .toIso8601String();
    return {
      'id': 'a-$childId-$index',
      'childId': childId,
      'severity': 'info',
      'category': 'web_threat',
      'title': title ?? 'Blocked site #$index',
      'body': 'Alert detail $index',
      'acknowledged': false,
      'createdAt': ts,
      'lastActivityAt': ts,
    };
  }

  Future<void> openAlertsTab(
    WidgetTester tester,
    FakeApiClient api, {
    String childId = 'child-1',
    Locale locale = const Locale('en'),
    Size size = const Size(800, 1600),
    double textScale = 1.0,
    bool withFrameRoot = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    if (textScale != 1.0) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
    }
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });

    final screen = ChildDetailScreen(childId: childId, initialTab: 4);
    final app = withFrameRoot
        ? RepaintBoundary(
            key: const ValueKey('frameRoot'),
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: locale,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: withFrameFonts(AppTheme.light),
              themeMode: ThemeMode.light,
              home: screen,
            ),
          )
        : localizedTestApp(screen, locale: locale);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: app,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('50-row complete page shows no Load more button (#1824)', (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (_) => {
            'items': page1,
            'total': 50,
            'page': 1,
            'limit': 50,
          },
    });

    await openAlertsTab(tester, api);
    await tester.scrollUntilVisible(
      _tileById('a-child-1-50'),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    expect(_tileById('a-child-1-50'), findsOneWidget);
    expect(find.byKey(const ValueKey('child-alerts-load-more')), findsNothing);
    expect(find.text('Load more'), findsNothing);
  });

  testWidgets('51-row boundary shows Load more, fetches page 2 with childId, and hides button once complete (#1824)', (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final page2 = [alertRow(51)];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (req) {
        final page = int.tryParse('${req.query['page'] ?? 1}') ?? 1;
        return {
          'items': page == 1 ? page1 : page2,
          'total': 51,
          'page': page,
          'limit': 50,
        };
      },
    });

    await openAlertsTab(tester, api);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('child-alerts-load-more')), findsOneWidget);
    expect(find.text('Load more'), findsOneWidget);
    expect(_tileById('a-child-1-51'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();

    final alertCalls = api.calls('GET', '/v1/alerts');
    expect(alertCalls.length, 2);
    expect(alertCalls[1].query['page'], 2);
    expect(alertCalls[1].query['limit'], 50);
    expect(alertCalls[1].query['childId'], 'child-1');

    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    expect(_tileById('a-child-1-51'), findsOneWidget);
    expect(find.byKey(const ValueKey('child-alerts-load-more')), findsNothing);
  });

  testWidgets('child isolation: preserves childId on page 2, drops foreign rows, and resets when childId changes (#1824)', (tester) async {
    final child1Page1 = [for (var i = 1; i <= 50; i++) alertRow(i, childId: 'child-1')];
    final child1Page2 = [
      alertRow(51, childId: 'child-1', title: 'Child-1 older alert #51'),
      // Synthetic foreign-child leak that client-side guard must drop.
      alertRow(99, childId: 'child-2', title: 'Foreign Child-2 alert #99'),
    ];
    final child2Page1 = [alertRow(1, childId: 'child-2', title: 'Child-2 alert #1')];

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => {
            'family': {'id': 'fam-1', 'name': 'Sample Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
              {'id': 'child-2', 'displayName': 'Sam', 'devices': []},
            ],
          },
      'GET /v1/alerts': (req) {
        final cid = '${req.query['childId'] ?? ''}';
        final page = int.tryParse('${req.query['page'] ?? 1}') ?? 1;
        if (cid == 'child-2') {
          return {'items': child2Page1, 'total': 1, 'page': 1, 'limit': 50};
        }
        return {
          'items': page == 1 ? child1Page1 : child1Page2,
          'total': 51,
          'page': page,
          'limit': 50,
        };
      },
    });

    await openAlertsTab(tester, api, childId: 'child-1');
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    expect(_tileById('a-child-1-51'), findsOneWidget);
    expect(_tileById('a-child-2-99'), findsNothing);

    // Switch to child-2 in the same ProviderScope: older child-1 rows must not leak.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const ChildDetailScreen(childId: 'child-2', initialTab: 4)),
      ),
    );
    await tester.pumpAndSettle();

    expect(_tileById('a-child-2-1'), findsOneWidget);
    expect(_tileById('a-child-1-51'), findsNothing);
    expect(find.byKey(const ValueKey('child-alerts-load-more')), findsNothing);
  });

  testWidgets('page-2 error keeps page 1 intact and retry succeeds (#1824)', (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final page2 = [alertRow(51, title: 'Recovered alert #51')];
    var page2Attempts = 0;

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (req) {
        final page = int.tryParse('${req.query['page'] ?? 1}') ?? 1;
        if (page == 2) {
          page2Attempts++;
          if (page2Attempts == 1) {
            throw DioException(
              requestOptions: RequestOptions(path: '/v1/alerts'),
              type: DioExceptionType.connectionTimeout,
            );
          }
          return {'items': page2, 'total': 51, 'page': 2, 'limit': 50};
        }
        return {'items': page1, 'total': 51, 'page': 1, 'limit': 50};
      },
    });

    await openAlertsTab(tester, api);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();

    // Page 1 remains visible and Load more can be retried.
    expect(_tileById('a-child-1-50'), findsOneWidget);
    expect(find.byKey(const ValueKey('child-alerts-load-more')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      500,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    expect(_tileById('a-child-1-51'), findsOneWidget);
    expect(find.byKey(const ValueKey('child-alerts-load-more')), findsNothing);
  });

  testWidgets('acknowledging a page-2 row persists across offscreen disposal and rebuild (Codex #1826)', (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final page2 = [alertRow(51)];
    final ackedIds = <String>[];
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (req) {
        final page = int.tryParse('${req.query['page'] ?? 1}') ?? 1;
        return {
          'items': page == 1 ? page1 : page2,
          'total': 51,
          'page': page,
          'limit': 50,
        };
      },
      'POST /v1/alerts/a-child-1-51/ack': (_) {
        ackedIds.add('a-child-1-51');
        return {'ok': true};
      },
    });

    await openAlertsTab(tester, api, size: const Size(800, 600));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    final row51Before = tester.widget<AlertTile>(_tileById('a-child-1-51'));
    expect(row51Before.alert.acknowledged, isFalse);
    await tester.runAsync(() async => await row51Before.onAck!.call());
    await tester.pumpAndSettle();
    expect(ackedIds, ['a-child-1-51']);

    // Scroll back to row 1 so row 51 is disposed offscreen.
    await tester.scrollUntilVisible(
      _tileById('a-child-1-1'),
      -600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    expect(_tileById('a-child-1-51'), findsNothing);

    // Scroll back down to row 51: rebuilt tile must stay acknowledged (no enabled Mark as reviewed).
    // Mutant: leaving _olderItems un-reconciled rebuilds row 51 with acknowledged=false.
    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    final row51After = tester.widget<AlertTile>(_tileById('a-child-1-51'));
    expect(row51After.alert.acknowledged, isTrue);
    expect(
      find.descendant(
        of: _tileById('a-child-1-51'),
        matching: find.text('Reviewed'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: _tileById('a-child-1-51'),
        matching: find.text('Mark as reviewed'),
      ),
      findsNothing,
    );
  });

  testWidgets('page-2 acknowledgment preserves Undo and failed-ack rollback (Codex #1826)', (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final page2 = [alertRow(51)];
    var ackCalls = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (req) {
        final page = int.tryParse('${req.query['page'] ?? 1}') ?? 1;
        return {
          'items': page == 1 ? page1 : page2,
          'total': 51,
          'page': page,
          'limit': 50,
        };
      },
      'POST /v1/alerts/a-child-1-51/ack': (_) {
        ackCalls += 1;
        throw DioException(
          requestOptions: RequestOptions(path: '/v1/alerts/a-child-1-51/ack'),
          response: Response(
            requestOptions: RequestOptions(path: '/v1/alerts/a-child-1-51/ack'),
            statusCode: 500,
          ),
          type: DioExceptionType.badResponse,
        );
      },
    });

    await openAlertsTab(tester, api, size: const Size(800, 600));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    // 1. Tap Mark as reviewed then tap Undo before kAckUndoWindow elapses -> zero server POSTs.
    final ackBtn = find.descendant(
      of: _tileById('a-child-1-51'),
      matching: find.byType(AlertAcknowledgeButton),
    );
    await tester.tap(ackBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(ackCalls, 0);
    expect(tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged, isFalse);

    // 2. Tap Mark as reviewed and let Undo window expire -> server returns 500 -> stays unacknowledged.
    await tester.tap(ackBtn);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(kAckUndoWindow + const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(ackCalls, 1);
    expect(tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged, isFalse);
    expect(
      find.descendant(
        of: _tileById('a-child-1-51'),
        matching: find.text('Mark as reviewed'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
      'acknowledging a page-2 row inside AlertDetailScreen reconciles even when reload is held during pop (#1824)',
      (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final page2 = [alertRow(51)];
    var ackedOnServer = false;
    var holdPostAckReload = false;
    final reloadGate = Completer<void>();

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => {
            'family': {'id': 'fam-1', 'name': 'Sample Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
            ],
          },
      'GET /v1/alerts': (req) {
        final page = (req.query['page'] as num?)?.toInt() ?? 1;
        Map<String, dynamic> payload() => {
              'items': page == 1
                  ? page1
                  : [
                      {
                        ...page2.first,
                        'acknowledged': ackedOnServer,
                      },
                    ],
              'total': 51,
              'page': page,
              'limit': 50,
            };
        if (holdPostAckReload && req.query['childId'] == null) {
          return FakeDeferred(reloadGate.future.then((_) => payload()));
        }
        return payload();
      },
      'POST /v1/alerts/a-child-1-51/ack': (_) {
        ackedOnServer = true;
        holdPostAckReload = true;
        return {'ok': true};
      },
    });

    await openAlertsTab(tester, api, size: const Size(800, 600));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    // Open AlertDetailScreen for row 51.
    await tester.tap(
      find
          .descendant(
            of: _tileById('a-child-1-51'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('alertDetailMarkReviewed')), findsOneWidget);

    // Acknowledge inside AlertDetailScreen and let Undo expire -> POST /ack succeeds,
    // while the follow-up alertByIdProvider reload stays held.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('alertDetailMarkReviewed')),
      300,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('alertDetailMarkReviewed')));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(kAckUndoWindow + const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 400));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(ackedOnServer, isTrue);

    // Return to Child Alerts BEFORE the held reload resolves.
    await tester.pageBack();
    await tester.pumpAndSettle();

    // Even while the reload is still held, row 51 is already marked acknowledged.
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isTrue,
    );

    // Release the held reload now that we are back on Child Alerts.
    reloadGate.complete();
    await tester.pumpAndSettle();

    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isTrue,
    );
    expect(
      find.descendant(
        of: _tileById('a-child-1-51'),
        matching: find.text('Mark as reviewed'),
      ),
      findsNothing,
    );

    // Scroll offscreen until disposed and back -> still acknowledged.
    await tester.scrollUntilVisible(
      _tileById('a-child-1-1'),
      -600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    expect(_tileById('a-child-1-51'), findsNothing);

    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isTrue,
    );
  });

  testWidgets(
      'returning from AlertDetailScreen while an external alertByIdProvider reload is held reconciles row 51 once it completes (#1824)',
      (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final page2 = [alertRow(51)];
    final externalLookupGate = Completer<void>();

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => {
            'family': {'id': 'fam-1', 'name': 'Sample Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
            ],
          },
      'GET /v1/alerts': (req) {
        final page = (req.query['page'] as num?)?.toInt() ?? 1;
        final isUnfilteredLookup = req.query['childId'] == null;
        if (isUnfilteredLookup && page == 2) {
          return FakeDeferred(
            externalLookupGate.future.then(
              (_) => {
                'items': [
                  {...page2.first, 'acknowledged': true},
                ],
                'total': 51,
                'page': 2,
                'limit': 50,
              },
            ),
          );
        }
        return {
          'items': page == 1 ? page1 : page2,
          'total': 51,
          'page': page,
          'limit': 50,
        };
      },
    });

    await openAlertsTab(tester, api, size: const Size(800, 600));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    // Open AlertDetailScreen (triggers alertByIdProvider('a-child-1-51') which pauses on page 2).
    await tester.tap(
      find
          .descendant(
            of: _tileById('a-child-1-51'),
            matching: find.byType(InkWell),
          )
          .first,
    );
    await tester.pumpAndSettle();

    // Return to Child Alerts BEFORE alertByIdProvider resolves.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isFalse,
    );

    // Release the held alertByIdProvider reload with acknowledged: true.
    externalLookupGate.complete();
    await tester.pumpAndSettle();

    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isTrue,
    );
    expect(
      find.descendant(
        of: _tileById('a-child-1-51'),
        matching: find.text('Mark as reviewed'),
      ),
      findsNothing,
    );
  });

  testWidgets('an older row takes the newer version, and only a review of that version closes it (#1908)',
      (tester) async {
    final first = [for (var i = 1; i <= 50; i++) alertRow(i)];
    final second = [for (var i = 51; i <= 100; i++) alertRow(i)];
    final grown = {
      ...alertRow(100),
      'attemptCount': 2,
      'lastActivityAt': DateTime.utc(2026, 12, 13, 10, 20, 30).toIso8601String(),
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (req) {
        final page = (req.query['page'] as num?)?.toInt() ?? 1;
        // New alerts arrived in between, so page 3 starts with a row that was the end of page 2.
        return {
          'items': switch (page) { 1 => first, 2 => second, _ => [grown, alertRow(101)] },
          'total': 101,
          'page': page,
          'limit': 50,
        };
      },
    });
    await openAlertsTab(tester, api);
    for (var i = 0; i < 2; i++) {
      final more = find.byKey(const ValueKey('child-alerts-load-more'));
      await tester.scrollUntilVisible(more, 600, maxScrolls: 100, scrollable: _alertsListScrollable());
      await tester.pumpAndSettle();
      await tester.tap(more);
      await tester.pumpAndSettle();
    }
    await tester.scrollUntilVisible(_tileById('a-child-1-100'), 600,
        maxScrolls: 100, scrollable: _alertsListScrollable());
    await tester.pumpAndSettle();
    AlertTile tile() => tester.widget<AlertTile>(_tileById('a-child-1-100'));
    // Mutant: keeping the first copy of a row shows the old count.
    expect(tile().alert.attemptCount, 2);

    final scope = ProviderScope.containerOf(tester.element(_tileById('a-child-1-100')), listen: false);
    void reviewed(int count, int seq) => scope.read(lastAcknowledgedAlertProvider.notifier).state =
        (alertId: 'a-child-1-100', attemptCount: count, seq: seq);
    // A review of the first version was still on its way. Mutant: matching by id alone closes the second.
    reviewed(1, 1);
    await tester.pumpAndSettle();
    expect(tile().alert.acknowledged, isFalse);
    reviewed(2, 2);
    await tester.pumpAndSettle();
    expect(tile().alert.acknowledged, isTrue);
  });

  testWidgets(
      'reopened page-2 alert with same ID, newer activity, and acknowledged=false is reviewable again after refresh (#1824)',
      (tester) async {
    final page1 = [for (var i = 1; i <= 50; i++) alertRow(i)];
    var reopened = false;
    var ackCalls = 0;

    Map<String, dynamic> row51Payload() {
      if (!reopened) {
        return {
          ...alertRow(51),
          'category': 'screen_time_exceeded',
          'title': 'Screen time limit reached',
          'body': 'Attempt 1 on device',
          'acknowledged': ackCalls > 0,
        };
      }
      // 30s newer than row 51 (11:09:00) while still older than row 50 (11:10:00),
      // so the reopened row stays on page 2 with fresher activity and new copy.
      final newerTs = DateTime.utc(2026, 12, 13, 11, 9, 30).toIso8601String();
      return {
        ...alertRow(51),
        'category': 'screen_time_exceeded',
        'title': 'Screen time limit reached (2nd notice)',
        'body': 'Attempt 2 — newer aggregate activity',
        'acknowledged': false,
        'lastActivityAt': newerTs,
      };
    }

    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family': (_) => {
            'family': {'id': 'fam-1', 'name': 'Sample Family'},
            'children': [
              {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
            ],
          },
      'GET /v1/alerts': (req) {
        final page = (req.query['page'] as num?)?.toInt() ?? 1;
        return {
          'items': page == 1 ? page1 : [row51Payload()],
          'total': 51,
          'page': page,
          'limit': 50,
        };
      },
      'POST /v1/alerts/a-child-1-51/ack': (_) {
        ackCalls += 1;
        return {'ok': true};
      },
    });

    await openAlertsTab(tester, api, size: const Size(800, 600));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    // 1. Acknowledge row 51 on page 2.
    final ackBtn = find.descendant(
      of: _tileById('a-child-1-51'),
      matching: find.byType(AlertAcknowledgeButton),
    );
    await tester.tap(ackBtn);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(kAckUndoWindow + const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(ackCalls, 1);
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isTrue,
    );

    // 2. Server reopens the SAME alert ID with newer aggregate activity and acknowledged: false.
    reopened = true;

    // 3. Scroll to top, pull to refresh Child Alerts, then load page 2 again.
    await tester.scrollUntilVisible(
      _tileById('a-child-1-1'),
      -600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.fling(_tileById('a-child-1-1'), const Offset(0, 400), 1000);
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('child-alerts-load-more')),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('child-alerts-load-more')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      _tileById('a-child-1-51'),
      600,
      maxScrolls: 100,
      scrollable: _alertsListScrollable(),
    );
    await tester.pumpAndSettle();

    // 4. Fresh row rendered AND is reviewable again (Mark as reviewed enabled, acknowledged == false).
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.body,
      'Attempt 2 — newer aggregate activity',
    );
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.title,
      'Screen time limit reached (2nd notice)',
    );
    expect(
      tester.widget<AlertTile>(_tileById('a-child-1-51')).alert.acknowledged,
      isFalse,
    );
    expect(
      find.descendant(
        of: _tileById('a-child-1-51'),
        matching: find.text('Mark as reviewed'),
      ),
      findsOneWidget,
    );
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    final lang = locale.languageCode;
    testWidgets('320px / 200% text in $lang renders Load more with no overflow and >=48dp target (#1824)', (tester) async {
      // Short list (3 rows on page 1) with total: 51 exercises the exact
      // `items.length < total` footer in 320x568 @ 2.0x text scale.
      final page1 = [for (var i = 1; i <= 3; i++) alertRow(i)];
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family': (_) => {
              'family': {'id': 'fam-1', 'name': 'Sample Family'},
              'children': [
                {'id': 'child-1', 'displayName': 'Alex', 'devices': []},
              ],
            },
        'GET /v1/alerts': (_) => {
              'items': page1,
              'total': 51,
              'page': 1,
              'limit': 50,
            },
      });

      await openAlertsTab(
        tester,
        api,
        locale: locale,
        size: const Size(320, 568),
        textScale: 2.0,
        withFrameRoot: true,
      );

      final btnFinder = find.byKey(const ValueKey('child-alerts-load-more'));
      await tester.scrollUntilVisible(
        btnFinder,
        200,
        scrollable: _alertsListScrollable(),
      );
      await tester.pumpAndSettle();

      final l10n = lookupAppLocalizations(locale);
      expect(btnFinder, findsOneWidget);
      expect(find.text(l10n.loadMore), findsOneWidget);
      expect(tester.getSize(btnFinder).height, greaterThanOrEqualTo(48.0));

      await maybeCaptureFrame(tester, '1824-child-alerts-load-more-$lang-320-200.png');
      expect(tester.takeException(), isNull);
    });
  }
}
