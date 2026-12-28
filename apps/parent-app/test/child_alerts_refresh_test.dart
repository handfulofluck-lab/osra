import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1214 (Ahmed, Parent 88, 26 Nov): the child's **Alerts** tab had no pull-to-refresh, so a parent
/// had no way to fetch a new alert in place — the only path while push is missing (#1173).
///
/// The fix added a `RefreshIndicator` to `_AlertsTab`, on both branches: the populated list and the
/// empty state a fresh child renders. The empty branch is the one a first-time parent sees, and it was
/// a bare `ListView` too, so both are pinned here.
///
/// Mutant: remove either `RefreshIndicator`/`onRefresh` and the matching test's read count stops growing.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpChildDetail(WidgetTester tester, FakeApiClient api) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alerts'));
    await tester.pumpAndSettle();
  }

  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('pulling down on the child Alerts tab refetches the feed', (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpChildDetail(tester, api);

    final before = api.calls('GET', '/v1/alerts').length;
    expect(before, greaterThanOrEqualTo(1));

    await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1200);
    await flushFakeHttp(tester);
    await tester.pumpAndSettle();

    expect(api.calls('GET', '/v1/alerts').length, greaterThan(before));
  });

  testWidgets('the empty Alerts tab can be pulled down too', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(alerts: const []),
      'GET /v1/alerts': (_) => {
            'items': <dynamic>[],
            'meta': {'total': 0, 'page': 1, 'limit': 20},
          },
    });
    await pumpChildDetail(tester, api);

    final before = api.calls('GET', '/v1/alerts').length;
    expect(before, greaterThanOrEqualTo(1));

    // The empty state still has to be scrollable for the gesture to exist at all.
    await tester.fling(find.byType(ListView).first, const Offset(0, 400), 1200);
    await flushFakeHttp(tester);
    await tester.pumpAndSettle();

    expect(api.calls('GET', '/v1/alerts').length, greaterThan(before));
  });

  Map<String, dynamic> alertRow({
    required String id,
    required String createdAt,
    String category = 'web_threat',
    String severity = 'warning',
    String? title,
    bool acknowledged = false,
    Map<String, dynamic>? metadata,
  }) =>
      {
        'id': id,
        'childId': 'child-1',
        'severity': severity,
        'category': category,
        'title': title ?? 'Alert $id',
        'body': 'Body for $id',
        'acknowledged': acknowledged,
        'createdAt': createdAt,
        'lastActivityAt': createdAt,
        if (metadata != null) 'metadata': metadata,
      };

  // #1801: Child -> Alerts cached an older page (e.g. 00:16) in non-autoDispose
  // `alertsProvider` and never re-fetched on reopen, hiding all newer post-midnight rows.
  // Mutant: removing the cached-page invalidation on `_AlertsTabState` mount keeps
  // `GET /v1/alerts` at 1 call and renders only the cached `00:16` snapshot.
  testWidgets(
    'reopening Child -> Alerts with a cached pre-midnight/00:16 page automatically fetches newer post-midnight rows (#1801)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final cachedMidnightPage = [
        alertRow(id: 'a-0016', createdAt: '2026-12-12T00:16:00Z', title: 'Blocked at 00:16'),
        alertRow(id: 'a-2340', createdAt: '2026-12-11T23:40:00Z', title: 'Blocked at 23:40'),
      ];
      final freshPage = [
        alertRow(id: 'a-2022', createdAt: '2026-12-12T20:22:00Z', title: 'Latest at 20:22'),
        for (var i = 14; i >= 1; i--)
          alertRow(
            id: 'a-mid-$i',
            createdAt: '2026-12-12T${i.toString().padLeft(2, '0')}:17:00Z',
            title: 'Post-midnight row $i',
          ),
        ...cachedMidnightPage,
      ];

      var serveFresh = false;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (req) {
          if (req.query['childId'] == 'child-1') {
            final items = serveFresh ? freshPage : cachedMidnightPage;
            return {
              'items': items,
              'meta': {'total': items.length, 'page': 1, 'limit': 50},
            };
          }
          return {
            'items': const <dynamic>[],
            'meta': {'total': 0, 'page': 1, 'limit': 50},
          };
        },
      });

      // Simulate an earlier visit at 00:16 that populated the non-autoDispose cache,
      // then navigating away before reopening the child's Alerts tab hours later.
      final container = ProviderContainer(
        overrides: [apiClientProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: localizedTestApp(
            const ChildDetailScreen(childId: 'child-1', initialTab: 4),
          ),
        ),
      );
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();
      expect(
        tester.widgetList<AlertTile>(find.byType(AlertTile)).map((t) => t.alert.id).toList(),
        ['a-0016', 'a-2340'],
      );
      expect(api.calls('GET', '/v1/alerts').length, 1);

      // Leave the child screen while keeping the app's ProviderContainer alive.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: localizedTestApp(const SizedBox.shrink()),
        ),
      );
      await tester.pumpAndSettle();

      // Hours later the server has 15 newer post-midnight rows through 20:22.
      serveFresh = true;

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: localizedTestApp(
            const ChildDetailScreen(childId: 'child-1', initialTab: 4),
          ),
        ),
      );
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(
        api.calls('GET', '/v1/alerts').length,
        greaterThanOrEqualTo(2),
        reason: 'reopening Child -> Alerts with a cached page must refetch without manual pull',
      );
      final visibleTiles = tester.widgetList<AlertTile>(find.byType(AlertTile)).toList();
      expect(visibleTiles, isNotEmpty);
      expect(
        visibleTiles.first.alert.id,
        'a-2022',
        reason: 'newest post-midnight row (20:22) must appear at the top instead of stale 00:16',
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is AlertTile && w.alert.id == 'a-2022',
        ),
        findsOneWidget,
      );
    },
  );

  // #1801: `_AlertsTab` sliced `items.take(10)` and pinned resolved requests whose
  // `acknowledged` stayed false, hiding newer rows beyond item 10.
  // Mutant: restoring `.take(10)` hides rows 11–14; restoring `!a.acknowledged` pins
  // the resolved `req-resolved` row ahead of `a-2022`.
  testWidgets(
    'Child -> Alerts renders more than 10 alerts and only pins pending parent requests (#1801)',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final pageItems = [
        // Resolved older access request (acknowledged still false, resolution recorded).
        alertRow(
          id: 'req-resolved',
          category: 'app_blocked',
          severity: 'info',
          title: 'Access requested',
          acknowledged: false,
          createdAt: '2026-12-11T22:00:00Z',
          metadata: {
            'requestType': 'access',
            'packageId': 'com.example.old',
            'appName': 'Old Game',
            'resolution': 'allowed',
          },
        ),
        // Truly pending access request (should pin first).
        alertRow(
          id: 'req-pending',
          category: 'app_blocked',
          severity: 'info',
          title: 'Access requested',
          acknowledged: false,
          createdAt: '2026-12-11T23:00:00Z',
          metadata: {
            'requestType': 'access',
            'packageId': 'com.example.pending',
            'appName': 'Pending App',
          },
        ),
        // 12 ordinary alerts spanning across midnight (total = 14 alerts on page 1).
        alertRow(id: 'a-2022', createdAt: '2026-12-12T20:22:00Z', title: 'Alert 20:22'),
        for (var i = 10; i >= 1; i--)
          alertRow(
            id: 'a-day-$i',
            createdAt: '2026-12-12T${i.toString().padLeft(2, '0')}:15:00Z',
            title: 'Alert day $i',
          ),
        alertRow(id: 'a-premidnight', createdAt: '2026-12-11T23:50:00Z', title: 'Alert 23:50'),
      ];

      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (req) => {
              'items': req.query['childId'] == 'child-1' ? pageItems : const <dynamic>[],
              'meta': {'total': pageItems.length, 'page': 1, 'limit': 50},
            },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(
            const ChildDetailScreen(childId: 'child-1', initialTab: 4),
          ),
        ),
      );
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      final topTiles = tester.widgetList<AlertTile>(find.byType(AlertTile)).toList();
      expect(topTiles.length, greaterThanOrEqualTo(3));
      expect(
        topTiles[0].alert.id,
        'req-pending',
        reason: 'only genuinely pending parent requests pin to the top',
      );
      expect(
        topTiles[1].alert.id,
        'a-2022',
        reason: 'resolved older request must not pin ahead of the 20:22 alert',
      );

      // Scroll down to verify rows beyond item 10 (the pre-midnight row and the
      // resolved request at index 13) are present and not sliced off by `.take(10)`.
      final listFinder = find.descendant(
        of: find.byType(ListView).first,
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byWidgetPredicate((w) => w is AlertTile && w.alert.id == 'a-premidnight'),
        300,
        scrollable: listFinder,
      );
      expect(
        find.byWidgetPredicate((w) => w is AlertTile && w.alert.id == 'a-premidnight'),
        findsOneWidget,
        reason: 'row 13 (pre-midnight) must not be truncated by `.take(10)`',
      );
      await tester.scrollUntilVisible(
        find.byWidgetPredicate((w) => w is AlertTile && w.alert.id == 'req-resolved'),
        300,
        scrollable: listFinder,
      );
      expect(
        find.byWidgetPredicate((w) => w is AlertTile && w.alert.id == 'req-resolved'),
        findsOneWidget,
        reason: 'row 14 (resolved older request) must remain reachable in chronological order',
      );
    },
  );
}
