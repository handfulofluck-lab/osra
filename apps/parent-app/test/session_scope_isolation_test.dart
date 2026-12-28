import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/app_messenger.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/auth/verify_email_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/features/map/map_engine.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/notification_tap.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

Future<void> flush(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues(
        {kServerUrlKey: 'http://testserver'});
    notificationTapController.clear();
  });

  Map<String, dynamic> emptyFamilyB() => {
        'family': {
          'id': 'fam-b',
          'name': 'Family B',
          'region': 'US',
          'createdAt': '2026-12-14T00:00:00.000Z',
        },
        'parent': {
          'id': 'parent-b',
          'familyId': 'fam-b',
          'email': 'b@example.test',
          'displayName': 'Parent B',
          'role': 'owner',
          'mfaEnabled': false,
        },
        'children': <dynamic>[],
        'devices': <dynamic>[],
      };

  for (final delayed in [false, true]) {
    testWidgets(
        'account A family and location never reach account B (delayed: $delayed)',
        (tester) async {
      var account = 'a@example.test';
      final delayedFix = Completer<Object?>();
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/login': (request) {
          account = request.body['email'] as String;
          return {
            'token': 'token-$account',
            'refreshToken': 'refresh-$account'
          };
        },
        'GET /v1/family/me': (_) => account == 'a@example.test'
            ? familyMeTwoChildren()
            : emptyFamilyB(),
        'POST /v1/auth/logout': (_) => {'ok': true},
        'GET /v1/location/child-1/latest': (_) {
          final fix = {
            'latest': {
              'deviceId': 'dev-1',
              'lat': 25.2048,
              'lng': 55.2708,
              'accuracyM': 8,
              'timestamp': '2026-12-14T10:00:00.000Z',
            }
          };
          return delayed ? FakeDeferred(delayedFix.future) : fix;
        },
      });
      late ProviderContainer container;
      var cancellations = 0;
      await tester.pumpWidget(SessionScope(
        controller: SessionScopeController(tokenStore: api.sessionTokenStore),
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            cancellations++;
          }),
          wsProvider.overrideWith((ref) async => null),
          osmTestMapsProvider.overrideWithValue(true),
          geofencesProvider('child-1').overrideWith((ref) async => []),
          geofencesProvider('child-2').overrideWith((ref) async => []),
        ],
        child: localizedTestApp(
          Consumer(builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return ref.watch(authProvider).isAuthenticated
                ? const LocationP13Screen()
                : const SizedBox.shrink();
          }),
          theme: ThemeData(platform: TargetPlatform.iOS),
        ),
      ));
      await tester.pump();
      final loginA = container
          .read(authProvider.notifier)
          .login('a@example.test', 'good-password');
      await flush(tester);
      await loginA;
      await flush(tester);
      expect(find.byKey(const ValueKey('p13Chip-child-1')), findsOneWidget);
      expect(container.read(familyProvider).valueOrNull?.family.id, 'fam-1');
      if (!delayed) {
        expect(
            (await container.read(locationProvider('child-1').future))
                ?.deviceId,
            'dev-1');
        expect(find.byType(fm.FlutterMap), findsOneWidget);
      }

      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('onboarding_complete', true);
      await prefs.setString('onboarding_child_id', 'child-a');
      await prefs.setBool('setup_routine_owed:child-a', true);
      await prefs.setString('alerts_seen_state_v1', '{}');
      await prefs.setString('theme_mode', 'dark');
      notificationTapController.recordTap('account-a-alert');
      final logout = container.read(authProvider.notifier).logout();
      await flush(tester);
      await logout;
      await flush(tester);
      expect(notificationTapController.pendingDestination, isNull);
      expect(cancellations, 1);
      final loginB = container
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      await flush(tester);
      await loginB;
      if (delayed) {
        delayedFix.complete({
          'latest': {
            'deviceId': 'dev-1',
            'lat': 25.2048,
            'lng': 55.2708,
            'accuracyM': 8,
            'timestamp': '2026-12-14T10:00:00.000Z',
          }
        });
      }

      await tester.pump();
      expect(container.read(authProvider).parent?.id, 'parent-b');
      expect(find.byKey(const ValueKey('p13Chip-child-1')), findsNothing);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(container.read(familyProvider).valueOrNull?.family.id,
          isNot('fam-1'));
      await flush(tester);
      expect(find.byKey(const ValueKey('p13Chip-child-1')), findsNothing);
      expect(find.text('Alex'), findsNothing);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(container.read(familyProvider).valueOrNull?.family.id, 'fam-b');
      expect(container.read(familyProvider).valueOrNull?.children, isEmpty);
      expect(api.calls('GET', '/v1/family/me'), hasLength(5));
      expect(prefs.getBool('onboarding_complete'), isNull);
      expect(prefs.getString('onboarding_child_id'), isNull);
      expect(prefs.getBool('setup_routine_owed:child-a'), isNull);
      expect(prefs.getString('alerts_seen_state_v1'), isNull);
      expect(prefs.getString('theme_mode'), 'dark');

      final logoutB = container.read(authProvider.notifier).logout();
      await flush(tester);
      await logoutB;
      await flush(tester);
      final returnToA = container
          .read(authProvider.notifier)
          .login('a@example.test', 'good-password');
      await flush(tester);
      await returnToA;
      await flush(tester);
      expect(container.read(authProvider).parent?.id, 'par-1');
      expect(container.read(familyProvider).valueOrNull?.family.id, 'fam-1');
      expect(find.byKey(const ValueKey('p13Chip-child-1')), findsOneWidget);
      expect(api.calls('GET', '/v1/family/me'), hasLength(8));
      expect(prefs.getString('theme_mode'), 'dark');
    });
  }

  testWidgets(
      'server change clears account state and preserves device preferences',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
      'onboarding_complete': true,
      'onboarding_child_id': 'child-a',
      'setup_routine_owed:child-a': true,
      'theme_mode': 'dark',
    });
    final api = FakeApiClient(standardRoutes());
    var cancellations = 0;
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          cancellations++;
        }),
      ],
      child: const SizedBox.shrink(),
    ));
    await flush(tester);
    final container =
        ProviderScope.containerOf(tester.element(find.byType(SizedBox).first));
    notificationTapController.recordTap('account-a-alert');
    final changed = container
        .read(serverUrlProvider.notifier)
        .setServerUrl('http://other-server');
    await flush(tester);
    await changed;
    await flush(tester);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('onboarding_complete'), isNull);
    expect(prefs.getString('onboarding_child_id'), isNull);
    expect(prefs.getBool('setup_routine_owed:child-a'), isNull);
    expect(prefs.getString('theme_mode'), 'dark');
    expect(prefs.getString(kServerUrlKey), 'http://other-server');
    expect(notificationTapController.pendingDestination, isNull);
    expect(cancellations, 1);
  });

  testWidgets(
      'server change awaits cancellation and rolls back B when it fails',
      (tester) async {
    // Mutant: fire cancellation without awaiting it, omit tap/Undo cleanup, or
    // leave B persisted after rejection; the next root can expose A's alerts.
    const serverA = 'http://testserver';
    const serverB = 'http://server-b';
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: serverA,
      'parent_last_session_identity_v1': '$serverA|par-1|fam-1',
    });
    final api = FakeApiClient(standardRoutes());
    final sessionController =
        SessionScopeController(tokenStore: api.sessionTokenStore);
    await api.sessionTokenStore.writeSession(0, 'token-a', 'refresh-a');
    final cancellationStarted = Completer<void>();
    final finishCancellation = Completer<void>();
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          if (!cancellationStarted.isCompleted) cancellationStarted.complete();
          await finishCancellation.future;
        }),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    ProviderContainer currentContainer() =>
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
    final containerA = currentContainer();
    await notificationTapController.recordLocalTap(
      'v1:0:account-a-server-switch-alert',
      fetchAlerts: () async => [
        Alert.fromJson(alertJson(
          'account-a-server-switch-alert',
          'warning',
          'sos',
          'Account A alert',
          DateTime.utc(2026, 12, 15),
        )),
      ],
    );
    showUndoSnackBar(
      appMessengerKey.currentState!,
      message: 'Account A server undo',
      undoLabel: 'Undo',
      onUndo: () {},
    );
    await tester.pump();
    expect(find.text('Account A server undo'), findsOneWidget);

    final changed =
        containerA.read(serverUrlProvider.notifier).setServerUrl(serverB);
    for (var i = 0; i < 20 && !cancellationStarted.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await cancellationStarted.future;
    await tester.pumpAndSettle();
    expect(find.text('Account A server undo'), findsNothing,
        reason: 'Undo closes before the cancellation future settles');
    expect(notificationTapController.pendingDestination, isNull);
    expect(sessionController.generation, 0,
        reason: 'OS cancellation must finish before generation advancement');
    expect(identical(currentContainer(), containerA), isTrue);
    expect(containerA.read(serverUrlProvider), serverA);
    expect(api.raw.options.baseUrl, serverA);

    final failure = expectLater(changed, throwsStateError);
    finishCancellation.completeError(StateError('cancel failed'));
    await failure;
    await flush(tester);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kServerUrlKey), serverA);
    expect(containerA.read(serverUrlProvider), serverA);
    expect(api.raw.options.baseUrl, serverA);
    expect(sessionController.generation, 0);
    expect(identical(currentContainer(), containerA), isTrue);
    expect(find.text('Account A server undo'), findsNothing);
    expect(notificationTapController.pendingDestination, isNull);
    expect(await api.sessionTokenStore.readAccess(0), isNull,
        reason: 'the existing credential clear must still complete');
  });

  testWidgets(
      'process recreation between sign-out and B sign-in clears A state',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({
      'jwt': 'token-b',
      'refresh': 'refresh-b',
    });
    SharedPreferences.setMockInitialValues({
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
      'onboarding_complete': true,
      'onboarding_child_id': 'child-a',
      'setup_routine_owed:child-a': true,
      'theme_mode': 'dark',
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => emptyFamilyB(),
    });
    late ProviderContainer container;
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {}),
      ],
      child: Consumer(builder: (context, ref, _) {
        container = ProviderScope.containerOf(context);
        ref.watch(authProvider);
        return const SizedBox.shrink();
      }),
    ));
    await flush(tester);
    await flush(tester);

    final processState = container.read(authProvider);
    expect(processState.parent?.id, 'parent-b');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('onboarding_complete'), isNull);
    expect(prefs.getString('onboarding_child_id'), isNull);
    expect(prefs.getBool('setup_routine_owed:child-a'), isNull);
    expect(prefs.getString('theme_mode'), 'dark');
  });

  testWidgets(
      'the shipped router discards account A routes before account B renders',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
    });
    var account = 'a@example.test';
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/auth/login': (request) {
        account = request.body['email'] as String;
        return {'token': 'token-$account', 'refreshToken': 'refresh-$account'};
      },
      'GET /v1/family/me': (_) =>
          account == 'a@example.test' ? familyMeTwoChildren() : emptyFamilyB(),
      'POST /v1/auth/logout': (_) => {'ok': true},
    });
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {}),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    ProviderContainer currentContainer() =>
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
    var container = currentContainer();
    final loginA = container
        .read(authProvider.notifier)
        .login('a@example.test', 'good-password');
    await flush(tester);
    await loginA;
    await flush(tester);
    expect(find.byType(DashboardScreen), findsOneWidget);
    final routerA = GoRouter.of(tester.element(find.byType(DashboardScreen)));
    routerA.go('/child/child-1');
    await flush(tester);
    expect(find.byType(ChildDetailScreen), findsOneWidget);
    expect(
        routerA.routerDelegate.currentConfiguration.uri.path, '/child/child-1');

    container = currentContainer();
    final logout = container.read(authProvider.notifier).logout();
    await flush(tester);
    await logout;
    await flush(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    container = currentContainer();
    final loginB = container
        .read(authProvider.notifier)
        .login('b@example.test', 'good-password');
    await flush(tester);
    await loginB;
    await flush(tester);

    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(find.byType(ChildDetailScreen), findsNothing);
    final routerB = GoRouter.of(tester.element(find.byType(DashboardScreen)));
    expect(identical(routerA, routerB), isFalse);
    expect(routerB.routerDelegate.currentConfiguration.uri.path, '/');
    expect(find.text('Alex'), findsNothing);
  });

  // osra#1913: the way a parent meets this is a new registration on a phone that an older account used. The
  // answer to A's last alerts request can still be on its way while the new account signs up.
  for (final late in [false, true]) {
    testWidgets(
        'a newly registered account sees nothing of account A before any refresh (late answer: $late)',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: true,
        kServerUrlKey: 'http://testserver',
        'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
      });
      var account = 'a@example.test';
      var confirmed = false;
      Completer<Object?>? heldAlerts;
      final alertsOfA = {
        'items': defaultAlerts(),
        'total': 3,
        'page': 1,
        'limit': 20,
      };
      final fixOfA = {
        'latest': {
          'deviceId': 'dev-1',
          'lat': 25.2048,
          'lng': 55.2708,
          'accuracyM': 8,
          'timestamp': '2026-12-14T10:00:00.000Z',
        }
      };
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/login': (request) {
          account = request.body['email'] as String;
          return {'token': 'token-$account', 'refreshToken': 'refresh-$account'};
        },
        'POST /v1/auth/register': (_) => {'accepted': true},
        'POST /v1/auth/logout': (_) => {'ok': true},
        'GET /v1/family/me': (_) {
          if (account == 'a@example.test') return familyMeTwoChildren();
          final b = emptyFamilyB();
          return {
            ...b,
            'parent': {
              ...b['parent'] as Map<String, dynamic>,
              'emailVerificationRequired': true,
              'emailVerified': confirmed,
            },
            if (confirmed)
              'children': [
                {
                  'id': 'child-b',
                  'familyId': 'fam-b',
                  'displayName': 'Bella',
                  'birthDate': '2014-06-15',
                  'screenTimeTodayMinutes': 0,
                },
              ],
          };
        },
        'GET /v1/alerts': (_) {
          if (account != 'a@example.test') {
            return {'items': <dynamic>[], 'total': 0, 'page': 1, 'limit': 20};
          }
          final held = heldAlerts;
          return held == null ? alertsOfA : FakeDeferred(held.future);
        },
        'GET /v1/location/child-1/latest': (_) => fixOfA,
        'GET /v1/location/child-b/latest': (_) => {'latest': null},
        'GET /v1/rules/child-1': (_) {
          final rules = ruleSetPayload('child-1');
          (rules['screenTime'] as Map<String, dynamic>)['dailyLimitMinutes'] = 95;
          return rules;
        },
        'GET /v1/rules/child-b': (_) => ruleSetPayload('child-b'),
      });
      await tester.pumpWidget(SessionScope(
        controller: SessionScopeController(tokenStore: api.sessionTokenStore),
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {}),
          wsProvider.overrideWith((ref) async => null),
          osmTestMapsProvider.overrideWithValue(true),
        ],
        child: const FamilyShieldApp(),
      ));
      await flush(tester);
      ProviderContainer currentContainer() => ProviderScope.containerOf(
          tester.element(find.byType(FamilyShieldApp)));
      Future<void> open(String path) async {
        currentContainer().read(routerProvider).go(path);
        await flush(tester);
      }

      const markersOfA = [
        'Alex',
        'Sam',
        'QA Family',
        'SOS pressed',
        'Pixel 7a',
        '1 hour and 35 minutes', // the limit in A's rules
      ];
      Finder ofA() => find.byWidgetPredicate((widget) {
            final text = switch (widget) {
              Text() => widget.data ?? widget.textSpan?.toPlainText(),
              RichText() => widget.text.toPlainText(),
              _ => null,
            };
            return text != null && markersOfA.any(text.contains);
          });

      final loginA = currentContainer()
          .read(authProvider.notifier)
          .login('a@example.test', 'good-password');
      await flush(tester);
      await loginA;
      await flush(tester);
      // Account A opens every page first, so each one has something to leave behind.
      for (final path in [
        '/alerts',
        '/child/child-1',
        '/child/child-1/rules',
        '/map',
        '/',
      ]) {
        await open(path);
        expect(ofA(), findsWidgets, reason: 'account A on $path');
      }
      if (late) {
        heldAlerts = Completer<Object?>();
        currentContainer().invalidate(alertsProvider);
        await open('/alerts');
      }

      final logout = currentContainer().read(authProvider.notifier).logout();
      await flush(tester);
      await logout;
      await flush(tester);
      expect(find.byType(LoginScreen), findsOneWidget);
      expect(ofA(), findsNothing, reason: 'signed out');
      final requestsOfA = api.requests.length;

      final register = currentContainer().read(authProvider.notifier).register(
            email: 'b@example.test',
            password: 'good-password',
            displayName: 'Parent B',
            familyName: 'Family B',
            region: 'US',
            consentTextVersion: 'v1',
            consentLocale: 'en',
          );
      await flush(tester);
      await register;
      await flush(tester);
      expect(find.byType(VerifyEmailScreen), findsOneWidget);
      expect(find.textContaining('b@example.test'), findsOneWidget);
      expect(ofA(), findsNothing, reason: 'waiting for the e-mail');
      heldAlerts?.complete(alertsOfA);
      await flush(tester);

      confirmed = true;
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      // Every frame counts here: the first Home must not flash the old family.
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(ofA(), findsNothing, reason: 'frame $i after the confirmation');
      }
      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(find.text('Bella'), findsWidgets);
      expect(currentContainer().read(familyProvider).valueOrNull?.family.id,
          'fam-b');

      for (final path in [
        '/alerts',
        '/child/child-b',
        '/child/child-b/rules',
        '/map',
        '/',
      ]) {
        await open(path);
        expect(ofA(), findsNothing, reason: 'account B on $path');
      }
      // Nor does the new session ask the server about anything of A.
      final idsOfA = RegExp(r'(child-1|child-2|dev-1|dev-2)\b');
      expect(
          api.requests.skip(requestsOfA).map((r) => r.path).where(idsOfA.hasMatch),
          isEmpty);
    });
  }

  testWidgets(
      'cold 401 then different-account sign-in clears A notification state before replacing the root',
      (tester) async {
    // Mutant: advancing the generation from the !state.isAuthenticated branch
    // without clearing taps, closing Undo snackbars, and cancelling OS alerts.
    FlutterSecureStorage.setMockInitialValues({'jwt': 'stale-a-token'});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
    });
    var authenticated = false;
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/auth/login': (_) => {
            'token': 'token-b',
            'refreshToken': 'refresh-b',
          },
      'GET /v1/family/me': (_) =>
          authenticated ? emptyFamilyB() : FakeHttpError(401),
    });
    var cancellations = 0;
    final cancellationStarted = Completer<void>();
    final finishCancellation = Completer<void>();
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          cancellations++;
          if (!cancellationStarted.isCompleted) cancellationStarted.complete();
          await finishCancellation.future;
        }),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    ProviderContainer currentContainer() =>
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
    final containerA = currentContainer();
    final statesA = <AuthState>[];
    containerA.listen(authProvider, (_, next) => statesA.add(next));

    await notificationTapController.recordLocalTap(
      'v1:0:account-a-gen0-alert',
      fetchAlerts: () async => [
        Alert.fromJson(alertJson('account-a-gen0-alert', 'warning', 'sos',
            'Account A alert', DateTime.utc(2026, 12, 15))),
      ],
    );
    showUndoSnackBar(
      appMessengerKey.currentState!,
      message: 'Account A undo',
      undoLabel: 'Undo',
      onUndo: () {},
    );
    await tester.pump();
    expect(find.text('Account A undo'), findsOneWidget);

    authenticated = true;
    final loginB = containerA
        .read(authProvider.notifier)
        .login('b@example.test', 'good-password');
    for (var i = 0; i < 20 && !cancellationStarted.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await cancellationStarted.future;
    expect(cancellations, 1);
    expect(api.sessionTokenStore.generation, 0,
        reason: 'OS cancellation must finish before generation advancement');
    expect(identical(currentContainer(), containerA), isTrue);
    finishCancellation.complete();
    await loginB;
    await flush(tester);

    expect(cancellations, greaterThan(0));
    expect(notificationTapController.pendingDestination, isNull);
    expect(find.text('Account A undo'), findsNothing);
    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(currentContainer().read(authProvider).parent?.id, 'parent-b');
    expect(identical(currentContainer(), containerA), isFalse);
    expect(statesA.where((state) => state.parent?.id == 'parent-b'), isEmpty,
        reason: 'B must bootstrap in the replacement container, not A');
  });

  testWidgets(
      'authenticated A discovering B cleans up without publishing B inside A',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
    });
    var accountB = false;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) =>
          accountB ? emptyFamilyB() : familyMeTwoChildren(),
    });
    var cancellations = 0;
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          cancellations++;
        }),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    ProviderContainer currentContainer() =>
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
    final loginA = currentContainer()
        .read(authProvider.notifier)
        .login('a@example.test', 'good-password');
    await flush(tester);
    await loginA;
    await flush(tester);
    final containerA = currentContainer();
    final statesA = <AuthState>[];
    containerA.listen(authProvider, (_, next) => statesA.add(next));
    await notificationTapController.recordLocalTap(
      'v1:0:account-a-gen0-alert',
      fetchAlerts: () async => [
        Alert.fromJson(alertJson('account-a-gen0-alert', 'warning', 'sos',
            'Account A alert', DateTime.utc(2026, 12, 15))),
      ],
    );

    accountB = true;
    final bootstrapB = containerA.read(authProvider.notifier).bootstrap();
    await flush(tester);
    await bootstrapB;
    await flush(tester);

    expect(cancellations, greaterThan(0));
    expect(notificationTapController.pendingDestination, isNull);
    expect(currentContainer().read(authProvider).parent?.id, 'parent-b');
    expect(identical(currentContainer(), containerA), isFalse);
    expect(statesA.where((state) => state.parent?.id == 'parent-b'), isEmpty,
        reason: 'B must bootstrap in the replacement container, not A');
  });

  testWidgets(
      'cold 401 then same-account sign-in continues its queued local tap',
      (tester) async {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'stale-a-token'});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
    });
    var authenticated = false;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) =>
          authenticated ? familyMeTwoChildren() : FakeHttpError(401),
    });
    var cancellations = 0;
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          cancellations++;
        }),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    final containerA =
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
    await notificationTapController.recordLocalTap(
      'v1:0:account-a-gen0-alert',
      fetchAlerts: () async => [
        Alert.fromJson(alertJson('account-a-gen0-alert', 'warning', 'sos',
            'Account A alert', DateTime.utc(2026, 12, 15))),
      ],
    );

    authenticated = true;
    final loginA = containerA
        .read(authProvider.notifier)
        .login('a@example.test', 'good-password');
    await flush(tester);
    await loginA;
    await flush(tester);

    expect(cancellations, 0);
    expect(
        identical(
            ProviderScope.containerOf(
                tester.element(find.byType(FamilyShieldApp))),
            containerA),
        isTrue);
    expect(
        containerA
            .read(routerProvider)
            .routerDelegate
            .currentConfiguration
            .uri
            .path,
        '/alerts/account-a-gen0-alert');
  });

  testWidgets(
      'same-account bootstrap and token adoption retain the provider scope',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    late ProviderContainer container;
    var cancellations = 0;
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          cancellations++;
        }),
      ],
      child: Consumer(builder: (context, ref, _) {
        container = ProviderScope.containerOf(context);
        return const SizedBox.shrink();
      }),
    ));
    final login = container
        .read(authProvider.notifier)
        .login('a@example.test', 'good-password');
    await flush(tester);
    await login;
    final original = container;
    notificationTapController.recordTap('same-account-alert');
    final bootstrap = original.read(authProvider.notifier).bootstrap();
    await flush(tester);
    await bootstrap;
    final adoption = original
        .read(authProvider.notifier)
        .adoptSession('rotated-token', 'rotated-refresh');
    await flush(tester);
    await adoption;
    await tester.pump();
    expect(identical(original, container), isTrue);
    expect(container.read(authProvider).parent?.id, 'par-1');
    expect(notificationTapController.pendingDestination,
        '/alerts/same-account-alert');
    expect(cancellations, 0);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('onboarding_complete', true);
    await prefs.setString('onboarding_child_id', 'child-a');
    await prefs.setBool('setup_routine_owed:child-a', true);
    final logout = container.read(authProvider.notifier).logout();
    await flush(tester);
    await logout;
    await flush(tester);
    final sameAccountLogin = container
        .read(authProvider.notifier)
        .login('a@example.test', 'good-password');
    await flush(tester);
    await sameAccountLogin;
    await flush(tester);
    expect(container.read(authProvider).parent?.id, 'par-1');
    expect(prefs.getBool('onboarding_complete'), isTrue);
    expect(prefs.getString('onboarding_child_id'), 'child-a');
    expect(prefs.getBool('setup_routine_owed:child-a'), isTrue);
  });

  testWidgets(
      'two failed cancellations on successive fresh login attempts keep B unpublished, then third succeeds',
      (tester) async {
    // Mutant: recording parent_last_session_identity before cancelNotifications
    // makes attempt 2 skip the different-identity branch and authenticate B at generation 0.
    const server = 'http://testserver';
    const identityA = '$server|par-1|fam-1';
    const identityB = '$server|parent-b|fam-b';
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: server,
      'parent_last_session_identity_v1': identityA,
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/auth/login': (_) => {
            'token': 'token-b',
            'refreshToken': 'refresh-b',
          },
      'GET /v1/family/me': (_) => emptyFamilyB(),
      'POST /v1/auth/logout': (_) => {'ok': true},
    });
    final sessionController =
        SessionScopeController(tokenStore: api.sessionTokenStore);
    var cancellations = 0;
    var failCancellation = true;
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          cancellations++;
          if (failCancellation) throw StateError('cancel failed');
        }),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    ProviderContainer currentContainer() =>
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
    final containerA = currentContainer();
    final publishedB = <AuthState>[];
    containerA.listen(authProvider, (_, next) {
      if (next.parent?.id == 'parent-b') publishedB.add(next);
    });
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('parent_last_session_identity_v1'), identityA);

    for (final attempt in [1, 2]) {
      final login = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      await flush(tester);
      await login;
      await flush(tester);
      expect(cancellations, attempt, reason: 'attempt $attempt');
      expect(containerA.read(authProvider).isAuthenticated, isFalse,
          reason: 'attempt $attempt');
      expect(containerA.read(authProvider).parent, isNull,
          reason: 'attempt $attempt');
      expect(sessionController.generation, 0, reason: 'attempt $attempt');
      expect(identical(currentContainer(), containerA), isTrue,
          reason: 'attempt $attempt');
      expect(prefs.getString('parent_last_session_identity_v1'), identityA,
          reason: 'attempt $attempt');
      expect(publishedB, isEmpty, reason: 'attempt $attempt');
      expect(find.byType(DashboardScreen), findsNothing,
          reason: 'attempt $attempt');
    }

    failCancellation = false;
    final login3 = containerA
        .read(authProvider.notifier)
        .login('b@example.test', 'good-password');
    await flush(tester);
    await login3;
    await flush(tester);
    expect(cancellations, 3);
    expect(sessionController.generation, 1);
    expect(identical(currentContainer(), containerA), isFalse);
    final containerB = currentContainer();
    expect(containerB.read(authProvider).isAuthenticated, isTrue);
    expect(containerB.read(authProvider).parent?.id, 'parent-b');
    expect(prefs.getString('parent_last_session_identity_v1'), identityB);
    expect(await api.sessionTokenStore.readAccess(1), 'token-b');
  });

  testWidgets(
      'isolated server-change Undo controller closes before a suspended cancellation settles',
      (tester) async {
    // Mutant: removing closeUndoSnackBars() from ServerUrlNotifier.setServerUrl
    // leaves this controller open (closed reason null) while cancellation is suspended.
    const serverA = 'http://testserver';
    const serverB = 'http://server-b';
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      kServerUrlKey: serverA,
      'parent_last_session_identity_v1': '$serverA|par-1|fam-1',
    });
    final api = FakeApiClient(standardRoutes());
    final sessionController =
        SessionScopeController(tokenStore: api.sessionTokenStore);
    await api.sessionTokenStore.writeSession(0, 'token-a', 'refresh-a');
    final cancellationStarted = Completer<void>();
    final finishCancellation = Completer<void>();
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {
          if (!cancellationStarted.isCompleted) cancellationStarted.complete();
          await finishCancellation.future;
        }),
        wsProvider.overrideWith((ref) async => null),
      ],
      child: MaterialApp(
        scaffoldMessengerKey: appMessengerKey,
        home: const Scaffold(body: SizedBox.shrink()),
      ),
    ));
    await flush(tester);
    final container =
        ProviderScope.containerOf(tester.element(find.byType(Scaffold)));
    container.read(serverUrlProvider);
    await flush(tester);
    await notificationTapController.recordLocalTap(
      'v1:0:account-a-isolated-undo-alert',
      fetchAlerts: () async => [
        Alert.fromJson(alertJson(
          'account-a-isolated-undo-alert',
          'warning',
          'sos',
          'Account A alert',
          DateTime.utc(2026, 12, 15),
        )),
      ],
    );
    expect(notificationTapController.pendingDestination,
        '/alerts/account-a-isolated-undo-alert');
    final controller = showUndoSnackBar(
      appMessengerKey.currentState!,
      message: 'Account A isolated undo',
      undoLabel: 'Undo',
      onUndo: () {},
    );
    SnackBarClosedReason? closedReason;
    unawaited(controller.closed.then((reason) => closedReason = reason));
    await tester.pump();
    expect(find.text('Account A isolated undo'), findsOneWidget);

    final changed = container
        .read(serverUrlProvider.notifier)
        .setServerUrl(serverB);
    for (var i = 0; i < 20 && !cancellationStarted.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await cancellationStarted.future;
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Account A isolated undo'), findsNothing,
        reason: 'Undo closes before the cancellation future settles');
    expect(closedReason, SnackBarClosedReason.remove);
    expect(notificationTapController.pendingDestination, isNull);
    expect(sessionController.generation, 0,
        reason: 'OS cancellation must finish before generation advancement');
    expect(container.read(serverUrlProvider), serverA);
    expect(api.raw.options.baseUrl, serverA);
    expect(identical(
        ProviderScope.containerOf(tester.element(find.byType(Scaffold))),
        container), isTrue);

    final failure = expectLater(changed, throwsStateError);
    finishCancellation.completeError(StateError('cancel failed'));
    await failure;
    await flush(tester);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kServerUrlKey), serverA);
    expect(container.read(serverUrlProvider), serverA);
    expect(api.raw.options.baseUrl, serverA);
    expect(sessionController.generation, 0);
    expect(find.text('Account A isolated undo'), findsNothing);
    expect(notificationTapController.pendingDestination, isNull);
    expect(await api.sessionTokenStore.readAccess(0), isNull);
  });
}
