import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/children/add_child_p04_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #1134: standalone P-05 completion (assigned by Codex on #1134, 16 Dec).
///
/// Mutant checks:
/// - Standalone `PairingQrScreen` with P-05 enabled and no callbacks: the paired
///   connected card has no `p05ContinueButton` on main (`17551f07cd`), so the
///   direct, Home, Add child and child-details tests fail before the fix.
/// - Dropping the family refresh or returning to the wrong route fails the path
///   and `GET /v1/family/me` read-count assertions.
/// - Showing the connected card / Continue on pending, approved-only, denied or
///   stale responses fails the negative-state tests.
void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> flush(WidgetTester tester, {int frames = 12}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }

  void useTallSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Map<String, FakeRoute> pairRoutes({
    String code = '482913',
    required DateTime expiresAt,
    required String Function() statusOf,
    Map<String, dynamic>? familyMe,
    List<String>? approvedClaims,
    List<String>? deniedClaims,
  }) =>
      {
        ...standardRoutes(familyMe: familyMe),
        'POST /v1/devices/pair': (_) => {
              'code': code,
              'expiresAt': expiresAt.toUtc().toIso8601String(),
            },
        'GET /v1/devices/pair/$code/claim': (_) => {
              'claimId': 'claim-1',
              'status': statusOf(),
              'deviceName': 'Kimi Test Phone',
            },
        'POST /v1/devices/pair/claims/claim-1/approve': (_) {
          approvedClaims?.add('claim-1');
          return {'ok': true};
        },
        'POST /v1/devices/pair/claims/claim-1/deny': (_) {
          deniedClaims?.add('claim-1');
          return {'ok': true};
        },
      };

  Future<GoRouter> pumpRouterApp(
    WidgetTester tester,
    FakeApiClient api, {
    String initialLocation = '/child/child-1/pair',
  }) async {
    useTallSurface(tester);
    final router = GoRouter(initialLocation: initialLocation, routes: appRoutes);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await flush(tester);
    return router;
  }

  String pathOf(GoRouter router) =>
      router.routerDelegate.currentConfiguration.uri.path;

  String locationOf(GoRouter router) =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;

  Future<void> drivePendingApprovedPaired(
    WidgetTester tester,
    void Function(String) setStage,
  ) async {
    expect(find.byType(PairP05Screen), findsOneWidget);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsOneWidget);

    // First poll: pending claim.
    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);

    // Confirm -> approved, not yet connected.
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);

    // Phone fetches its token -> paired -> connected card with Continue.
    setStage('paired');
    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
  }

  testWidgets('#1134 direct /child/:id/pair (no prior page): Continue opens the paired child and refreshes family',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    var stage = 'pending';
    final api = FakeApiClient(pairRoutes(
      expiresAt: now.add(const Duration(minutes: 10)),
      statusOf: () => stage,
    ));
    final router = await pumpRouterApp(tester, api);
    expect(pathOf(router), '/child/child-1/pair');

    await drivePendingApprovedPaired(tester, (s) => stage = s);

    final readsBefore = api.calls('GET', '/v1/family/me').length;
    await tester.ensureVisible(find.byKey(const ValueKey('p05ContinueButton')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    await flush(tester, frames: 20);

    expect(pathOf(router), '/child/child-1');
    expect(find.byType(ChildDetailScreen), findsOneWidget);
    expect(api.calls('GET', '/v1/family/me').length, greaterThan(readsBefore));
    await unmount(tester);
  });

  testWidgets('#1134 Home entry: Continue returns to the refreshed dashboard',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    var stage = 'pending';
    final api = FakeApiClient(pairRoutes(
      expiresAt: now.add(const Duration(minutes: 10)),
      statusOf: () => stage,
    ));
    SharedPreferences.setMockInitialValues({'server_url': 'http://testserver'});
    final router = await pumpRouterApp(tester, api, initialLocation: '/');
    expect(find.byType(DashboardScreen), findsOneWidget);
    await flush(tester, frames: 20);

    router.push('/child/child-1/pair');
    for (var i = 0; i < 40; i++) {
      if (find.byKey(const ValueKey('p05QrCodeCard')).evaluate().isNotEmpty) break;
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(PairP05Screen), findsOneWidget);
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsOneWidget);
    expect(locationOf(router), '/child/child-1/pair');

    await drivePendingApprovedPaired(tester, (s) => stage = s);

    final readsBefore = api.calls('GET', '/v1/family/me').length;
    await tester.ensureVisible(find.byKey(const ValueKey('p05ContinueButton')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    await flush(tester, frames: 20);

    expect(locationOf(router), '/');
    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(api.calls('GET', '/v1/family/me').length, greaterThan(readsBefore));
    await unmount(tester);
  });

  testWidgets('#1134 Add child entry: Continue returns to the refreshed family view',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    var stage = 'pending';
    final api = FakeApiClient(pairRoutes(
      expiresAt: now.add(const Duration(minutes: 10)),
      statusOf: () => stage,
    ));
    useTallSurface(tester);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
      ],
      child: localizedTestApp(const _FamilyLauncher()),
    ));
    await flush(tester);
    expect(find.byKey(const ValueKey('launcherFamily')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('launcherOpenAddChild')));
    await flush(tester);
    await drivePendingApprovedPaired(tester, (s) => stage = s);

    final readsBefore = api.calls('GET', '/v1/family/me').length;
    await tester.ensureVisible(find.byKey(const ValueKey('p05ContinueButton')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    await flush(tester, frames: 20);

    expect(find.byKey(const ValueKey('launcherFamily')), findsOneWidget);
    expect(find.byType(PairP05Screen), findsNothing);
    expect(api.calls('GET', '/v1/family/me').length, greaterThan(readsBefore));
    await unmount(tester);
  });

  testWidgets('#1134 child details entry: Continue returns to child details and refreshes family',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    var stage = 'pending';
    final api = FakeApiClient(pairRoutes(
      expiresAt: now.add(const Duration(minutes: 10)),
      statusOf: () => stage,
    ));
    useTallSurface(tester);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
      ],
      child: localizedTestApp(const ChildDetailScreen(childId: 'child-1')),
    ));
    await flush(tester, frames: 20);

    final pairButton = find.byIcon(Icons.phonelink_setup);
    expect(pairButton, findsOneWidget);
    await tester.ensureVisible(pairButton);
    await tester.pump();
    await tester.tap(pairButton);
    await flush(tester, frames: 20);

    await drivePendingApprovedPaired(tester, (s) => stage = s);

    final readsBefore = api.calls('GET', '/v1/family/me').length;
    await tester.ensureVisible(find.byKey(const ValueKey('p05ContinueButton')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    await flush(tester, frames: 20);

    expect(find.byType(ChildDetailScreen), findsOneWidget);
    expect(find.byType(PairP05Screen), findsNothing);
    expect(api.calls('GET', '/v1/family/me').length, greaterThan(readsBefore));
    await unmount(tester);
  });

  testWidgets('#1134 standalone route: pending and approved-only never show connected card or Continue',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    var stage = 'pending';
    final api = FakeApiClient(pairRoutes(
      expiresAt: now.add(const Duration(minutes: 10)),
      statusOf: () => stage,
    ));
    final router = await pumpRouterApp(tester, api);

    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);
    expect(pathOf(router), '/child/child-1/pair');

    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05ConfirmLinkButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05ConfirmLinkButton')));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);

    // Stay approved through further polls: still not connected, still no Continue.
    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ApprovedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);
    expect(pathOf(router), '/child/child-1/pair');
    await unmount(tester);
  });

  testWidgets('#1134 standalone route: denied never shows connected card or Continue',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    final denied = <String>[];
    final api = FakeApiClient({
      ...pairRoutes(
        expiresAt: now.add(const Duration(minutes: 10)),
        statusOf: () => 'pending',
        deniedClaims: denied,
      ),
    });
    final router = await pumpRouterApp(tester, api);

    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05DeclineButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05DeclineButton')));
    await flush(tester);

    expect(denied, ['claim-1']);
    expect(find.byKey(const ValueKey('p05DeniedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);
    expect(pathOf(router), '/child/child-1/pair');
    await unmount(tester);
  });

  testWidgets('#1134 standalone route: stale paired response from a replaced code never shows success',
      (tester) async {
    final now = DateTime(2026, 12, 16, 16, 15);
    final oldPoll = Completer<void>();
    var pairMints = 0;
    var oldPolls = 0;
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/devices/pair': (_) {
        pairMints += 1;
        return {
          'code': pairMints == 1 ? '482913' : '482914',
          'expiresAt': now.add(const Duration(minutes: 10)).toUtc().toIso8601String(),
        };
      },
      'GET /v1/devices/pair/482913/claim': (_) {
        oldPolls += 1;
        return FakeDeferred(oldPoll.future.then(
          (_) => const {
            'claimId': 'claim-old',
            'status': 'paired',
            'deviceName': 'Stale Phone',
          },
        ));
      },
      'GET /v1/devices/pair/482914/claim': (_) => const {
            'claimId': 'claim-new',
            'status': 'pending',
            'deviceName': 'Current Phone',
          },
    });
    final router = await pumpRouterApp(tester, api);

    // First poll for the old code is in flight.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(oldPolls, 1);

    // Parent asks for a new code before the old response lands.
    await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p05NewCodeButton')), 200);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('p05NewCodeButton')));
    await flush(tester);
    expect(find.textContaining('482 · 914'), findsOneWidget);

    // The stale old-code `paired` answer lands after replacement.
    oldPoll.complete();
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);
    expect(pathOf(router), '/child/child-1/pair');

    // The new code's own claim is pending and never shows success early.
    await tester.pump(const Duration(seconds: 2));
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsNothing);
    expect(find.textContaining('Stale Phone'), findsNothing);
    await unmount(tester);
  });
}

class _FamilyLauncher extends ConsumerWidget {
  const _FamilyLauncher();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final family = ref.watch(familyProvider);
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'children:${family.valueOrNull?.children.length ?? -1}',
              key: const ValueKey('launcherFamily'),
            ),
            TextButton(
              key: const ValueKey('launcherOpenAddChild'),
              onPressed: () => Navigator.of(context).push(
                addChildRoutineThenPairingRoute('child-1'),
              ),
              child: const Text('Open add child'),
            ),
          ],
        ),
      ),
    );
  }
}
