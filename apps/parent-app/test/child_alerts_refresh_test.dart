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
}
