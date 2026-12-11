import 'dart:async';

import 'package:familyshield_parent/features/onboarding/setup_child_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_done_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_pair_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

/// #1169 regression tests (post-#1363 / #1365):
/// Pressing Android system Back (`handlePopRoute()`) from any onboarding route
/// navigates to the previous onboarding step (or stays inert on `/setup/child`
/// per #1363/#1365), and NEVER triggers `SystemNavigator.pop`.
///
/// Mutant: removing `PopScope(canPop: false, ...)` from any of `SetupPairScreen`,
/// `SetupMonitoringScreen`, or `SetupDoneScreen` causes `SystemNavigator.pop` to
/// be called (`systemPopCount > 0`) and fails the corresponding test below.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  int systemPopCount = 0;

  setUp(() {
    systemPopCount = 0;
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'add_child',
      kOnboardingChildIdKey: 'child-1',
      kPairingPendingKey: false,
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') {
        systemPopCount += 1;
      }
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  GoRouter buildTestRouter({required String initialLocation}) => GoRouter(
        initialLocation: initialLocation,
        routes: [
          GoRoute(
            path: '/setup/child',
            builder: (_, __) => const SetupChildScreen(),
          ),
          GoRoute(
            path: '/setup/pair',
            builder: (_, __) => const SetupPairScreen(),
          ),
          GoRoute(
            path: '/setup/monitoring',
            builder: (_, state) => SetupMonitoringScreen(
              childId: state.uri.queryParameters['childId'],
            ),
          ),
          GoRoute(
            path: '/setup/done',
            builder: (_, __) => const SetupDoneScreen(
              liveRefreshInterval: Duration.zero,
            ),
          ),
        ],
      );

  FakeApiClient onboardingApi() => FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/pair/start': (_) => {
              'code': '123456',
              'expiresAt': DateTime.now()
                  .toUtc()
                  .add(const Duration(minutes: 10))
                  .toIso8601String(),
            },
      });

  Future<void> pumpAt(
    WidgetTester tester,
    GoRouter router, {
    FakeApiClient? api,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api ?? onboardingApi()),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    '#1169: system Back from /setup/pair goes to /setup/child, then Back stays inert per #1363 (never SystemNavigator.pop)',
    (tester) async {
      final router = buildTestRouter(initialLocation: '/setup/pair');
      await pumpAt(tester, router);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(systemPopCount, 0);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/child');
      expect(find.byType(SetupChildScreen), findsOneWidget);

      // Second system Back on /setup/child: inert per #1363/#1365 (no exit, no sign-out dialog).
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(systemPopCount, 0);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/child');
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets(
    '#1169: system Back from /setup/monitoring goes to /setup/pair, never SystemNavigator.pop',
    (tester) async {
      final router = buildTestRouter(initialLocation: '/setup/monitoring?childId=child-1');
      await pumpAt(tester, router);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(systemPopCount, 0);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/pair');
      expect(find.byType(SetupPairScreen), findsOneWidget);
    },
  );

  testWidgets(
    '#1169: system Back from /setup/done (paired) goes to /setup/monitoring with childId, never SystemNavigator.pop',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'done',
        kOnboardingChildIdKey: 'child-1',
        kPairingPendingKey: false,
      });
      final router = buildTestRouter(initialLocation: '/setup/done');
      await pumpAt(tester, router);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(systemPopCount, 0);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/monitoring');
      expect(
        router.routerDelegate.currentConfiguration.uri.queryParameters['childId'],
        'child-1',
      );
      expect(find.byType(SetupMonitoringScreen), findsOneWidget);
    },
  );

  testWidgets(
    '#1169: system Back from /setup/done (pairingPending=true) goes to /setup/pair, never SystemNavigator.pop',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'done',
        kOnboardingChildIdKey: 'child-1',
        kPairingPendingKey: true,
      });
      final router = buildTestRouter(initialLocation: '/setup/done');
      await pumpAt(tester, router);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();

      expect(systemPopCount, 0);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/pair');
      expect(find.byType(SetupPairScreen), findsOneWidget);
    },
  );

  testWidgets(
    '#1169: system Back on /setup/monitoring is ignored while saving rules (never pops or leaves mid-PATCH)',
    (tester) async {
      final saveCompleter = Completer<Object?>();
      final api = FakeApiClient({
        ...standardRoutes(),
        'PATCH /v1/rules/child-1': (_) => FakeDeferred(saveCompleter.future),
      });
      final router = buildTestRouter(initialLocation: '/setup/monitoring?childId=child-1');
      await pumpAt(tester, router, api: api);

      await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
      await tester.pump();

      await tester.binding.handlePopRoute();
      await tester.pump();

      expect(systemPopCount, 0);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/monitoring');

      saveCompleter.complete({'ok': true});
      await tester.pumpAndSettle();

      expect(router.routerDelegate.currentConfiguration.uri.path, '/setup/done');
    },
  );
}
