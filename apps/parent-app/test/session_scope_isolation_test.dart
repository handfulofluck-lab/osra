import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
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
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            cancellations++;
          }),
          wsProvider.overrideWith((ref) async => null),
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
      expect(api.calls('GET', '/v1/family/me'), hasLength(4));
    });
  }

  testWidgets(
      'the shipped router discards account A routes before account B renders',
      (tester) async {
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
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
      overrides: [
        apiClientProvider.overrideWithValue(api),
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

  testWidgets(
      'same-account bootstrap and token adoption retain the provider scope',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    late ProviderContainer container;
    var cancellations = 0;
    await tester.pumpWidget(SessionScope(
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
  });
}
