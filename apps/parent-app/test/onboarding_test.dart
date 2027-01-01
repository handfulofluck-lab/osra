import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_child_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_done_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/features/onboarding/setup_routine_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_pair_screen.dart';
import 'package:familyshield_parent/features/onboarding/welcome_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/pairing_session_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/push_registration.dart';

import 'consent_boxes.dart';
import 'birth_date_picker.dart';
import 'fake_api_client.dart';
import 'social_app_fixtures.dart';
import 'test_app.dart';

void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();
  late GoRouter router;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> parentJson() => {
        'id': 'par-1',
        'familyId': 'fam-1',
        'email': 'qa@osratech.com',
        'displayName': 'QA Parent',
        'role': 'owner',
        'mfaEnabled': false,
      };

  Map<String, dynamic> childJson(String id, String name) => {
        'id': id,
        'familyId': 'fam-1',
        'displayName': name,
        'birthDate': '2014-06-15',
        'screenTimeTodayMinutes': 0,
      };

  Map<String, dynamic> deviceJson(String id, String childId) => {
        'id': id,
        'childId': childId,
        'platform': 'android',
        'model': 'Pixel 7a',
        'osVersion': '14',
        'status': 'online',
        'batteryPct': 80,
        'lastSeen': DateTime.now().toUtc().toIso8601String(),
        'capabilities': {
          'client': {'app': 'child-android', 'flavour': 'play'},
          'grants': {
            'accessibility': 'granted',
            'usage_access': 'granted',
            'overlay': 'granted',
            'device_admin': 'granted',
            'web_filter': 'granted',
            'location': 'granted',
            'private_dns': 'granted',
            'family_controls': 'granted',
            'background_refresh': 'granted',
            'battery': 'granted',
          },
        },
      };

  /// A stateful family route: the wizard's POSTs mutate these lists, so the
  /// screens see what a real server would report after each step.
  Map<String, FakeRoute> onboardingRoutes({
    required List<Map<String, dynamic>> children,
    required List<Map<String, dynamic>> devices,
    FakeRoute? addChild,
    FakeRoute? pair,
    DateTime? pairExpiry,
  }) {
    return {
      ...standardRoutes(),
      'GET /v1/family/me': (_) => {
            'family': {'id': 'fam-1', 'name': 'QA Family', 'region': 'US'},
            'parent': parentJson(),
            'parents': [parentJson()],
            'children': children,
            'devices': devices,
          },
      'POST /v1/family/children': addChild ??
          (req) {
            final child = childJson(
                'child-new', req.body['displayName'] as String? ?? 'Child');
            children.add(child);
            return {
              'child': child,
              'consent': {'id': 'consent-1'},
            };
          },
      'POST /v1/devices/pair': pair ??
          (_) => {
                'code': '482916',
                'expiresAt': (pairExpiry ??
                        DateTime.now().toUtc().add(const Duration(minutes: 10)))
                    .toIso8601String(),
              },
      'GET /v1/rules/child-new': (_) => ruleSetPayload('child-new'),
      'PATCH /v1/rules/child-new': (_) => {'ok': true},
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    };
  }

  /// Lets a fake-Dio request chain and the prefs/auth futures complete.
  Future<void> flush(WidgetTester tester, {int frames = 20}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    if (find.byType(FamilyShieldApp).evaluate().isNotEmpty) {
      router = ProviderScope.containerOf(
              tester.element(find.byType(FamilyShieldApp)))
          .read(routerProvider);
    }
  }

  Future<void> restoreMarkedSession() async {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', 'http://testserver');
    await prefs.setString(
        'parent_last_session_identity_v1', 'http://testserver|par-1|fam-1');
  }

  Future<void> pumpApp(WidgetTester tester, FakeApiClient api) async {
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        pushTokenSourceProvider.overrideWithValue(const UnavailablePushTokenSource()),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    router = ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)))
        .read(routerProvider);
  }

  /// The pairing screen owns a 1 s countdown, so `pumpAndSettle` cannot be
  /// used while it is mounted. Use frames and unmount at the end of the test.
  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  /// Pumps frames until [finder] matches (fake Dio chains complete through
  /// zero-duration timers, so one frame is not enough).
  Future<void> waitFor(WidgetTester tester, Finder finder,
      {int frames = 40}) async {
    for (var i = 0; i < frames; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Finder fieldByLabel(String label) =>
      find.ancestor(of: find.text(label), matching: find.byType(TextField));

  String currentPath() => router.routerDelegate.currentConfiguration.uri.path;

  /// The global router keeps its last location between tests; start the flow
  /// at Welcome explicitly when the previous test left another route mounted.
  Future<void> startFromWelcome(WidgetTester tester) async {
    for (var attempt = 0; attempt < 5; attempt++) {
      if (find
          .byKey(const ValueKey('onboardingGetStarted'))
          .evaluate()
          .isNotEmpty) break;
      router.go('/welcome');
      await flush(tester, frames: 10);
    }
    expect(find.byKey(const ValueKey('onboardingGetStarted')), findsOneWidget,
        reason: 'the welcome step did not open (at ${currentPath()})');
    await tester.tap(find.byKey(const ValueKey('onboardingGetStarted')));
    await tester.pumpAndSettle();
  }

  /// Scrolls a lazily built ListView child into view (the pair step's primary
  /// action sits below the 800x600 test fold).
  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isNotEmpty) {
      await tester.ensureVisible(finder);
      await tester.pump();
      return;
    }
    final scrollable = find
        .byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical);
    await tester.scrollUntilVisible(finder, 200, scrollable: scrollable.first);
    await tester.pump();
  }

  Future<void> signIn(WidgetTester tester,
      {String password = 'good-password'}) async {
    await tester.enterText(fieldByLabel('Server'), 'http://testserver');
    await tester.enterText(fieldByLabel('Email'), 'qa@osratech.com');
    await tester.enterText(fieldByLabel('Password'), password);
    final button = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await flush(tester);
  }

  List<Object> drainExceptions(WidgetTester tester) {
    final exceptions = <Object>[];
    while (true) {
      final e = tester.takeException();
      if (e == null) return exceptions;
      exceptions.add(e);
    }
  }

  group('first-run gating', () {
    testWidgets('a fresh install opens the welcome step, not the login screen',
        (tester) async {
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      SharedPreferences.setMockInitialValues({});
      await pumpApp(tester, api);
      await tester.pumpAndSettle();

      expect(find.byType(WelcomeScreen), findsOneWidget);
      expect(find.byType(LoginScreen), findsNothing);
      expect(currentPath(), '/welcome');
    });

    testWidgets('a completed setup never shows the wizard again',
        (tester) async {
      SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpApp(tester, api);
      await tester.pumpAndSettle();

      expect(find.byType(LoginScreen), findsOneWidget);
      expect(find.byType(WelcomeScreen), findsNothing);
      expect(currentPath(), '/login');
    });

    testWidgets('a completed setup with a stored session opens the dashboard',
        (tester) async {
      SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [deviceJson('dev-1', 'child-1')],
      ));
      await pumpApp(tester, api);
      await tester.pumpAndSettle();

      expect(find.byType(DashboardScreen), findsOneWidget);
      expect(currentPath(), '/');
      await flush(tester);
      await unmount(tester);
    });
  });

  testWidgets(
      'sign-in cannot be skipped: a direct setup route lands on sign-in',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
    await pumpApp(tester, api);
    await tester.pumpAndSettle();

    await startFromWelcome(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(SetupChildScreen), findsNothing);
    expect(currentPath(), '/sign-in');

    router.go('/setup/child');
    await tester.pumpAndSettle();
    expect(currentPath(), '/sign-in');
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(SetupChildScreen), findsNothing);
  });

  group('resume', () {
    testWidgets('an in-progress pair step reopens the same child',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'pair',
        kOnboardingChildIdKey: 'child-1',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [],
      ));
      await pumpApp(tester, api);
      await flush(tester);

      expect(currentPath(), '/setup/pair');
      expect(find.byType(SetupPairScreen), findsOneWidget);
      await waitFor(tester, find.byType(PairingQrScreen));
      expect(find.byType(PairingQrScreen), findsOneWidget);
      expect(api.calls('POST', '/v1/devices/pair'), isNotEmpty,
          reason: 'the wizard pair step must request a code');
      await waitFor(tester, find.text('482916'));
      expect(find.text('482916'), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('an in-progress child step reopens the form', (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpApp(tester, api);
      await tester.pumpAndSettle();

      expect(currentPath(), '/setup/child');
      expect(find.byType(SetupChildScreen), findsOneWidget);
      expect(find.byKey(const ValueKey('onboardingChildName')), findsOneWidget);
    });

    testWidgets('#1290: continuing with a child that already existed goes straight to pairing and sends no rules',
        (tester) async {
      // Codex on #1672: the wizard must not change an existing child's rules (Bureau rule 4).
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(children: [childJson('child-1', 'Alex')], devices: []));
      await pumpApp(tester, api);
      await flush(tester);
      final go = find.byKey(const ValueKey('onboardingExistingContinue'));
      await waitFor(tester, go);
      await scrollTo(tester, go);
      await tester.tap(go);
      await flush(tester);
      await waitFor(tester, find.byType(SetupPairScreen));
      expect(currentPath(), '/setup/pair');
      expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
      await unmount(tester);
    });

    testWidgets('with two children the parent picks one, and the code is made for that child', (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex'), childJson('child-2', 'Sara')],
        devices: [],
      ));
      await pumpApp(tester, api);
      await flush(tester);
      final go = find.byKey(const ValueKey('onboardingExistingContinue'));
      final second = find.byKey(const ValueKey('onboardingExistingChild-child-2'));
      await waitFor(tester, second);
      // Nobody is picked for the parent, so nobody can be connected by mistake.
      expect(tester.widget<FilledButton>(go).onPressed, isNull);

      await scrollTo(tester, second);
      await tester.tap(second);
      await tester.pump();
      await scrollTo(tester, go);
      await tester.tap(go);
      await flush(tester);
      await waitFor(tester, find.byType(SetupPairScreen));
      await flush(tester);

      expect((await SharedPreferences.getInstance()).getString(kOnboardingChildIdKey), 'child-2');
      final codes = api.calls('POST', '/v1/devices/pair');
      expect(codes, isNotEmpty);
      expect(codes.every((call) => (call.data as Map)['childId'] == 'child-2'), isTrue);
      expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
      expect(api.calls('PATCH', '/v1/rules/child-2'), isEmpty);
      await unmount(tester);
    });

    testWidgets('the pairing page makes no code while it is open which of two children is meant', (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'pair',
        kOnboardingChildIdKey: 'child-gone',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex'), childJson('child-2', 'Sara')],
        devices: [],
      ));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.byKey(const ValueKey('onboardingExistingChild-child-1')));

      expect(currentPath(), '/setup/child');
      expect(api.calls('POST', '/v1/devices/pair'), isEmpty);
      await unmount(tester);
    });

    testWidgets('the child picked before is still marked on the way back', (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
        kOnboardingChildIdKey: 'child-2',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex'), childJson('child-2', 'Sara')],
        devices: [],
      ));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.byKey(const ValueKey('onboardingExistingChild-child-2')));

      expect(tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>)).groupValue, 'child-2');
      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('onboardingExistingContinue'))).onPressed,
        isNotNull,
      );
      await unmount(tester);
    });

    Future<void> startSetup(String step, {String? childId}) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: step,
        if (childId != null) kOnboardingChildIdKey: childId,
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
    }

    testWidgets('the chosen child was removed meanwhile: the only child left is asked for, never taken', (tester) async {
      await startSetup('pair', childId: 'child-2');
      final api = FakeApiClient(onboardingRoutes(children: [childJson('child-1', 'Alex')], devices: []));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.byKey(const ValueKey('onboardingExistingContinue')));
      await flush(tester);

      expect(currentPath(), '/setup/child');
      expect(api.calls('POST', '/v1/devices/pair'), isEmpty);

      // The parent sees who is left and continues with that child: now it is a choice.
      await tester.tap(find.byKey(const ValueKey('onboardingExistingContinue')));
      await flush(tester);
      await waitFor(tester, find.byType(PairingQrScreen));
      await flush(tester);
      expect((api.calls('POST', '/v1/devices/pair').single.data as Map)['childId'], 'child-1');
      await unmount(tester);
    });

    testWidgets('an only child that nobody had to choose gets the code, without going back to the routine',
        (tester) async {
      await startSetup('pair');
      final api = FakeApiClient(onboardingRoutes(children: [childJson('child-1', 'Alex')], devices: []));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.byType(PairingQrScreen));
      await flush(tester);

      expect(currentPath(), '/setup/pair');
      expect((api.calls('POST', '/v1/devices/pair').single.data as Map)['childId'], 'child-1');
      expect((await SharedPreferences.getInstance()).getString(kOnboardingChildIdKey), 'child-1');
      await unmount(tester);
    });

    testWidgets('quick taps: the first Continue counts, a second child or tap is not taken any more', (tester) async {
      await startSetup('add_child');
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex'), childJson('child-2', 'Sara')],
        devices: [],
      ));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.byKey(const ValueKey('onboardingExistingChild-child-1')));
      RadioGroup<String> group() => tester.widget(find.byType(RadioGroup<String>));
      FilledButton go() => tester.widget(find.byKey(const ValueKey('onboardingExistingContinue')));
      group().onChanged('child-1');
      await tester.pump();
      // The same frame's buttons, as with two fingers: the page has not been drawn again in between.
      final first = go().onPressed!;
      first();
      group().onChanged('child-2');
      first();
      await tester.pump();
      if (find.byType(RadioGroup<String>).evaluate().isNotEmpty) {
        expect(group().groupValue, 'child-1');
        expect(go().onPressed, isNull);
      }
      await flush(tester);
      await waitFor(tester, find.byType(PairingQrScreen));
      await flush(tester);

      expect((await SharedPreferences.getInstance()).getString(kOnboardingChildIdKey), 'child-1');
      expect((api.calls('POST', '/v1/devices/pair').single.data as Map)['childId'], 'child-1');
      await unmount(tester);
    });

    testWidgets('another child on the open pairing page gets a code of its own', (tester) async {
      await startSetup('pair', childId: 'child-1');
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex'), childJson('child-2', 'Sara')],
        devices: [],
      ));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.byType(PairingQrScreen));
      await flush(tester);
      final container = ProviderScope.containerOf(tester.element(find.byType(SetupPairScreen)));
      unawaited(container.read(onboardingProvider.notifier).existingChildChosen('child-2'));
      await flush(tester);

      final page = tester.widget<PairingQrScreen>(find.byType(PairingQrScreen));
      expect((page.childId, page.childName), ('child-2', 'Sara'));
      expect((api.calls('POST', '/v1/devices/pair').last.data as Map)['childId'], 'child-2');
      expect(container.read(activePairingSessionProvider)?.childId, 'child-2');
      await unmount(tester);
    });

    testWidgets('back on the child page the children are read again', (tester) async {
      await startSetup('add_child');
      final children = [childJson('child-1', 'Alex'), childJson('child-2', 'Sara')];
      final api = FakeApiClient(onboardingRoutes(children: children, devices: []));
      await pumpApp(tester, api);
      await flush(tester);
      final second = find.byKey(const ValueKey('onboardingExistingChild-child-2'));
      final third = find.byKey(const ValueKey('onboardingExistingChild-child-3'));
      final go = find.byKey(const ValueKey('onboardingExistingContinue'));
      await waitFor(tester, second);
      await scrollTo(tester, second);
      await tester.tap(second);
      await tester.pump();
      // The other parent removes Sara and adds Omar while this page is open.
      children
        ..removeLast()
        ..add(childJson('child-3', 'Omar'));
      await scrollTo(tester, go);
      await tester.tap(go);
      await flush(tester);
      await waitFor(tester, third);
      await flush(tester);

      expect(currentPath(), '/setup/child');
      expect(second, findsNothing);
      expect(tester.widget<FilledButton>(go).onPressed, isNull);
      expect(api.calls('POST', '/v1/devices/pair'), isEmpty);

      // The same with the Back arrow of the pairing page.
      await scrollTo(tester, third);
      await tester.tap(third);
      await tester.pump();
      await scrollTo(tester, go);
      await tester.tap(go);
      await flush(tester);
      await waitFor(tester, find.byType(PairingQrScreen));
      children.add(childJson('child-4', 'Lina'));
      await tester.binding.handlePopRoute();
      await flush(tester);
      await waitFor(tester, find.byKey(const ValueKey('onboardingExistingChild-child-4')));
      expect(tester.widget<RadioGroup<String>>(find.byType(RadioGroup<String>)).groupValue, 'child-3');
      await unmount(tester);
    });

    testWidgets('#1290: a child created here whose routine step was left unfinished returns to it', (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
        kServerUrlKey: 'http://testserver',
        'setup_routine_owed:child-1': true,
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(children: [childJson('child-1', 'Alex')], devices: []));
      await pumpApp(tester, api);
      await flush(tester);
      final go = find.byKey(const ValueKey('onboardingExistingContinue'));
      await waitFor(tester, go);
      await scrollTo(tester, go);
      await tester.tap(go);
      await flush(tester);
      await waitFor(tester, find.byKey(const ValueKey('setupRoutineContinue')));
      expect(currentPath(), '/setup/routine');
    });

    testWidgets(
        'an in-progress monitoring step reopens for the persisted child and advances to Done (#1156)',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'monitoring',
        kOnboardingChildIdKey: 'child-1',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient({
        ...onboardingRoutes(
          children: [childJson('child-1', 'Alex')],
          devices: [deviceJson('dev-1', 'child-1')],
        ),
        'GET /v1/devices/dev-1/apps': (_) =>
            installedAppsPayload(apps: socialInventory({'whatsapp', 'instagram'})),
      });
      await pumpApp(tester, api);
      await flush(tester);
      await tester.pumpAndSettle();

      expect(currentPath(), '/setup/monitoring');
      expect(find.byType(SetupMonitoringScreen), findsOneWidget);
      await scrollTo(
          tester, find.byKey(const ValueKey('setupMonitoring_whatsapp')));
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_whatsapp')))
            .value,
        isTrue,
        reason: 'installed apps start ticked ON when resuming /setup/monitoring',
      );

      await scrollTo(
          tester, find.byKey(const ValueKey('setupMonitoring_instagram')));
      await tester.tap(find.byKey(const ValueKey('setupMonitoring_instagram')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
                find.byKey(const ValueKey('setupMonitoring_instagram')))
            .value,
        isFalse,
      );

      await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
      await flush(tester);
      await tester.pumpAndSettle();

      expect(currentPath(), '/setup/done');
      expect(find.byType(SetupDoneScreen), findsOneWidget);
      final patches = api.calls('PATCH', '/v1/rules/child-1');
      expect(patches, hasLength(1));
      final monitoring =
          Map<String, dynamic>.from(patches.single.body['socialMonitoring'] as Map);
      expect(monitoring['instagram'], isFalse);
      expect(monitoring['whatsapp'], isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kOnboardingStepKey), 'done');
      expect(prefs.getBool(kOnboardingCompleteKey), isFalse);

      // Back from Done returns to Monitoring when the child is paired.
      await tester.tap(find.byType(BackButton));
      await flush(tester);
      await tester.pumpAndSettle();
      expect(currentPath(), '/setup/monitoring');
      expect(find.byType(SetupMonitoringScreen), findsOneWidget);

      // Back from Monitoring returns to Pair.
      await tester.tap(find.byType(BackButton));
      await flush(tester);
      await waitFor(tester, find.byType(SetupPairScreen));
      expect(currentPath(), '/setup/pair');
      await unmount(tester);
    });
  });

  testWidgets('skipping pairing leaves a persistent dashboard affordance',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'pair',
      kOnboardingChildIdKey: 'child-1',
    });
    await restoreMarkedSession();
    final api = FakeApiClient(onboardingRoutes(
      children: [childJson('child-1', 'Alex')],
      devices: [],
    ));
    await pumpApp(tester, api);
    await flush(tester);
    await waitFor(tester, find.byType(PairingQrScreen));

    expect(find.byType(PairingQrScreen), findsOneWidget);
    final skip = find.byKey(const ValueKey('onboardingPairSkip'));
    await scrollTo(tester, skip);
    await tester.tap(skip);
    await tester.pumpAndSettle();

    // The Done step is honest: no success copy while pairing is pending.
    expect(find.text('One step left'), findsOneWidget);
    expect(find.text("You're all set"), findsNothing);

    await tester.tap(find.byKey(const ValueKey('onboardingFinish')));
    await flush(tester);
    await waitFor(tester, find.byKey(const ValueKey('finishSetupBanner')));

    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('finishSetupBanner')), findsOneWidget);
    expect(find.text('Finish setting up'), findsOneWidget);
    expect(find.text('Pair now'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kOnboardingCompleteKey), isTrue);
    expect(prefs.getBool(kPairingPendingKey), isTrue);
    expect(prefs.getString(kOnboardingChildIdKey), 'child-1');

    await tester.tap(find.byKey(const ValueKey('finishSetupPairNow')));
    await waitFor(tester, find.byType(PairingQrScreen));
    // #1290: the route now checks the routine gate first, so the pairing screen mounts a frame later;
    // let its first request finish before unmounting.
    await flush(tester);
    expect(find.byType(PairingQrScreen), findsOneWidget);
    // `context.push` keeps the dashboard underneath, so the route stack is
    // asserted by the screen rather than by `currentConfiguration.uri`.
    await unmount(tester);
  });

  testWidgets(
      '#1290: after a failed "nothing on" save, Pair now on the dashboard opens the routine step, not pairing',
      (tester) async {
    // Codex on #1672 (7625571834): the dashboard banner pushes the shared `/child/:id/pair` route. A child
    // still owed the step must not reach the pairing screen through it with the stored daily limit.
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kPairingPendingKey: true,
      kOnboardingChildIdKey: 'child-1',
      'setup_routine_owed:child-1': true,
    });
    await restoreMarkedSession();
    var fail = true;
    final api = FakeApiClient({
      ...onboardingRoutes(children: [childJson('child-1', 'Alex')], devices: []),
      'PATCH /v1/rules/child-1': (_) => fail ? const FakeHttpError(500) : {'ok': true},
    });
    await pumpApp(tester, api);
    await flush(tester);
    await waitFor(tester, find.byKey(const ValueKey('finishSetupPairNow')));

    // The first "nothing on" write fails: the step shows Try again and pairing is not reached.
    await tester.tap(find.byKey(const ValueKey('finishSetupPairNow')));
    await waitFor(tester, find.text('Try again'));
    expect(find.byType(SetupRoutineScreen), findsOneWidget);
    expect(find.byType(PairingQrScreen), findsNothing);

    // Back, then Pair now again: the same step, still no pairing, the child still owed.
    await tester.pageBack();
    await flush(tester);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(find.byType(PairingQrScreen), findsNothing);
    await tester.tap(find.byKey(const ValueKey('finishSetupPairNow')));
    await waitFor(tester, find.text('Try again'));
    expect(find.byType(PairingQrScreen), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('setup_routine_owed:child-1'), isTrue);

    // The write goes through and the parent confirms: pairing opens.
    fail = false;
    await tester.tap(find.text('Try again'));
    await waitFor(tester, find.byKey(const ValueKey('setupRoutineContinue')));
    final cont = find.byKey(const ValueKey('setupRoutineContinue'));
    await scrollTo(tester, cont);
    await tester.tap(cont);
    await waitFor(tester, find.byType(PairingQrScreen));
    await flush(tester);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(prefs.getBool('setup_routine_owed:child-1'), isNull);
    await unmount(tester);
  });

  testWidgets('the full happy path reaches Done only after a confirmed device',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final children = <Map<String, dynamic>>[];
    final devices = <Map<String, dynamic>>[];
    final api =
        FakeApiClient(onboardingRoutes(children: children, devices: devices));

    await pumpApp(tester, api);
    await tester.pumpAndSettle();
    await startFromWelcome(tester);

    await signIn(tester);
    await tester.pumpAndSettle();
    expect(currentPath(), '/setup/child');
    expect(find.byKey(const ValueKey('onboardingChildName')), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('onboardingChildName')), 'Alex');
    await pickBirthDate(tester, const ValueKey('onboardingBirthDate'), DateTime(2014, 6, 15));
    // F2 (#1305): the guardian checkbox is the attestation; the wizard cannot post without it.
    await tickConsentBoxes(tester);
    await tester.pumpAndSettle();
    final add = find.byKey(const ValueKey('onboardingAddChild'));
    // #874: the question now sits above each dropdown and wraps, so on a 320 px screen the button is
    // below the built range; scroll to it as prb_layout_matrix_test.dart already does.
    if (add.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        add,
        200,
        scrollable: find
            .byWidgetPredicate(
                (w) => w is Scrollable && w.axis == Axis.vertical)
            .first,
      );
    }
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await flush(tester);

    // #1290: the parent confirms the daily routine before pairing.
    await waitFor(tester, find.byKey(const ValueKey('setupRoutineContinue')));
    expect(currentPath(), '/setup/routine');
    await scrollTo(tester, find.byKey(const ValueKey('setupRoutineContinue')));
    await tester.tap(find.byKey(const ValueKey('setupRoutineContinue')));
    await flush(tester);
    await waitFor(tester, find.text('482916'));

    expect(currentPath(), '/setup/pair');
    expect(find.byType(PairingQrScreen), findsOneWidget);
    expect(find.text('482916'), findsOneWidget);

    // Nothing claims the pairing yet: the primary action must not advance.
    final pairDone = find.byKey(const ValueKey('onboardingPairDone'));
    await scrollTo(tester, pairDone);
    await tester.tap(pairDone);
    await flush(tester);
    expect(currentPath(), '/setup/pair');
    expect(find.byKey(const ValueKey('onboardingPairWaiting')), findsOneWidget);

    // The child app claims the code; the next check sees the device and opens
    // Play decision 14 A's monitored-app selection step (#1156) before Done.
    devices.add(deviceJson('dev-new', 'child-new'));
    await scrollTo(tester, pairDone);
    await tester.tap(pairDone);
    await flush(tester);
    await tester.pumpAndSettle();

    expect(currentPath(), '/setup/monitoring');
    expect(find.byType(SetupMonitoringScreen), findsOneWidget);
    final midPrefs = await SharedPreferences.getInstance();
    expect(midPrefs.getString(kOnboardingStepKey), 'monitoring');
    expect(midPrefs.getString(kOnboardingChildIdKey), 'child-new');
    expect(midPrefs.getBool(kOnboardingCompleteKey), isFalse);

    // Server defaults stay ON per app and the parent can switch any app off here.
    await scrollTo(
        tester, find.byKey(const ValueKey('setupMonitoring_whatsapp')));
    expect(
      tester
          .widget<CheckboxListTile>(
              find.byKey(const ValueKey('setupMonitoring_whatsapp')))
          .value,
      isTrue,
    );
    await scrollTo(
        tester, find.byKey(const ValueKey('setupMonitoring_instagram')));
    await tester.tap(find.byKey(const ValueKey('setupMonitoring_instagram')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('setupMonitoringContinue')));
    await flush(tester);
    await tester.pumpAndSettle();

    final rulePatches = api.calls('PATCH', '/v1/rules/child-new');
    // #1290: the routine step first stores "nothing time-based on" for the new child (this fake stores
    // both windows on), then what the parent confirmed, then the monitored-app choice.
    expect(rulePatches, hasLength(3));
    expect(rulePatches[0].body, {
      'screenTime': {
        'dailyLimitMinutes': 1440,
        'weekendLimitMinutes': 1440,
        'bedtimeEnabled': false,
        'schoolHoursEnabled': false,
      },
    });
    expect(rulePatches[1].body, {
      'screenTime': {'dailyLimitMinutes': 120, 'weekendLimitMinutes': 240, 'bedtimeEnabled': true},
    });
    final sentMap = Map<String, dynamic>.from(
        rulePatches.last.body['socialMonitoring'] as Map);
    expect(sentMap['instagram'], isFalse);
    expect(sentMap['whatsapp'], isTrue);

    expect(currentPath(), '/setup/done');
    expect(find.text("You're all set"), findsOneWidget);
    expect(find.byKey(const ValueKey('onboardingDoneTitle')), findsOneWidget);

    await scrollTo(tester, find.byKey(const ValueKey('onboardingFinish')));
    await tester.tap(find.byKey(const ValueKey('onboardingFinish')));
    await flush(tester);
    expect(find.byType(DashboardScreen), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kOnboardingCompleteKey), isTrue);
    expect(prefs.getBool(kPairingPendingKey), isFalse);
  });

  group('P-06 finish setup on child', () {
    const requiredGrants = [
      'accessibility',
      'usage_access',
      'overlay',
      'device_admin',
      'web_filter',
      'location',
      'private_dns',
      'battery',
    ];

    String expectedCount(int confirmed, int total) =>
        '\u{2066}$confirmed\u{2069} of \u{2066}$total\u{2069} confirmed';

    Map<String, dynamic> p06Device({
      String id = 'dev-1',
      String childId = 'child-1',
      String platform = 'android',
      String flavour = 'play',
      Map<String, String> states = const {},
    }) {
      return {
        ...deviceJson(id, childId),
        'platform': platform,
        'capabilities': {
          'client': {
            'app': platform == 'ios' ? 'child-ios' : 'child-android',
            'flavour': flavour
          },
          'grants': {
            for (final key in requiredGrants) key: states[key] ?? 'granted',
            'notification_listener':
                states['notification_listener'] ?? 'granted',
            'family_controls': states['family_controls'] ?? 'granted',
            'background_refresh': states['background_refresh'] ?? 'granted',
            if (states.containsKey('notifications'))
              'notifications': states['notifications'],
          },
        },
      };
    }

    Future<void> p06Prefs() async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'done',
        kOnboardingChildIdKey: 'child-1',
      });
      await restoreMarkedSession();
    }

    Future<void> pumpStep(
            WidgetTester tester, Widget home, FakeApiClient api) =>
        pumpApp(tester, api);

    testWidgets('only explicit grants turn rows green and Done stays gated',
        (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [
          p06Device(states: {
            'accessibility': 'granted',
            for (final key
                in requiredGrants.where((key) => key != 'accessibility'))
              key: 'missing',
          }),
        ],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);

      expect(find.textContaining('Finish setting up'), findsOneWidget);
      expect(find.text('Confirmed'), findsOneWidget);
      expect(find.text('Waiting'), findsNWidgets(7));
      expect(find.text(expectedCount(1, 8)), findsOneWidget);
      expect(find.text('Done'), findsNothing);
      expect(find.text('Show me how'), findsOneWidget);
      expect(find.byKey(const ValueKey('onboardingFinish')), findsOneWidget);
      expect(find.byType(Switch), findsNothing);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(find.text('Send reminder'), findsNothing);
    });

    testWidgets('all eight Play grants unlock Done', (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [p06Device()],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      final indicator = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator),
      );
      expect(indicator.minHeight, 4);
      expect(tester.getSize(find.byType(LinearProgressIndicator)).height, 4);
      expect(find.text(expectedCount(8, 8)), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      await tester
          .ensureVisible(find.byKey(const ValueKey('onboardingFinish')));
      await tester.tap(find.byKey(const ValueKey('onboardingFinish')));
      await flush(tester);
      expect(find.byType(DashboardScreen), findsOneWidget);
    });

    for (final (name, device, allSet) in [
      ('all seven Play grants', () => p06Device(states: {'battery': 'granted'}), true),
      ('all eight Full grants', () => p06Device(flavour: 'full', states: {'battery': 'granted'}), true),
      ('an iPhone with both grants', () => p06Device(platform: 'ios', states: {'battery': 'granted'}), true),
      ('one grant missing', () => p06Device(states: {'battery': 'granted', 'location': 'missing'}), false),
      ('an app edition that is not known', () => p06Device(flavour: 'bogus', states: {'battery': 'granted'}), false),
      ('a phone that may stop OSRA Kids to save battery', () => p06Device(states: {'battery': 'missing'}), false),
    ]) {
      testWidgets('the heading with $name says ${allSet ? 'that all is done' : 'that something is left'}',
          (tester) async {
        await p06Prefs();
        final api = FakeApiClient(onboardingRoutes(
          children: [childJson('child-1', 'Alex')],
          devices: [device()],
        ));
        await pumpStep(tester, const SetupDoneScreen(), api);
        expect(find.text("You're all set"), allSet ? findsOneWidget : findsNothing);
        expect(find.textContaining('Finish setting up'), allSet ? findsNothing : findsOneWidget);
        await unmount(tester);
      });
    }

    testWidgets(
        'Full lists nine required grants and waits for notification access',
        (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [
          p06Device(
              flavour: 'full', states: {'notification_listener': 'missing'})
        ],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text(expectedCount(8, 9)), findsOneWidget);
      expect(find.text('Waiting'), findsOneWidget);
      expect(find.byKey(const ValueKey('p06-grant-notification_listener')),
          findsOneWidget);
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('notifications count only for a phone that reports them',
        (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [
          p06Device(flavour: 'play', states: {'notifications': 'missing'})
        ],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text(expectedCount(8, 9)), findsOneWidget);
      expect(find.byKey(const ValueKey('p06-grant-notifications')),
          findsOneWidget);
      expect(find.text('Done'), findsNothing);
    });

    testWidgets('all nine Full grants unlock Done', (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [p06Device(flavour: 'full')],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text(expectedCount(9, 9)), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
    });

    testWidgets(
        'battery is a required step, except on a phone that has no such switch',
        (tester) async {
      for (final (state, count, done) in [
        ('missing', expectedCount(7, 8), findsNothing),
        ('not_applicable', expectedCount(7, 7), findsOneWidget),
      ]) {
        await p06Prefs();
        final api = FakeApiClient(onboardingRoutes(
          children: [childJson('child-1', 'Alex')],
          devices: [
            p06Device(states: {'battery': state})
          ],
        ));
        await pumpStep(tester, const SetupDoneScreen(), api);
        expect(find.text(count), findsOneWidget, reason: state);
        expect(find.text('Done'), done, reason: state);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('unknown or differently-cased flavours never unlock Done',
        (tester) async {
      for (final flavour in ['bogus', 'FULL']) {
        await p06Prefs();
        final api = FakeApiClient(onboardingRoutes(
          children: [childJson('child-1', 'Alex')],
          devices: [
            p06Device(
              flavour: flavour,
              states: {'notification_listener': 'missing'},
            )
          ],
        ));
        await pumpStep(tester, const SetupDoneScreen(), api);
        expect(find.text('Done'), findsNothing, reason: flavour);
        expect(find.byKey(const ValueKey('onboardingFinish')), findsOneWidget);
      }
    });

    testWidgets('Show me how opens the child-side instructions',
        (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [
          p06Device(states: {'accessibility': 'missing'})
        ],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      await tester.ensureVisible(find.text('Show me how'));
      await tester.tap(find.text('Show me how'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Finish these steps on'), findsOneWidget);
      expect(
        find.textContaining('Open OSRA Kids on'),
        findsOneWidget,
      );
      expect(
          find.textContaining(
              'This screen updates by itself as each one is confirmed.'),
          findsOneWidget);
    });

    testWidgets('iPhone lists and counts only real iOS grants', (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [p06Device(platform: 'ios')],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text('Not yet available on iPhone'), findsNothing);
      expect(find.text(expectedCount(2, 2)), findsOneWidget);
      expect(find.text('Confirmed'), findsNWidgets(2));
      expect(find.text('Done'), findsNothing);
    });

    testWidgets(
        'multiple devices for one child do not guess which setup to complete',
        (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [p06Device(id: 'dev-old'), p06Device(id: 'dev-new')],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text('Done'), findsNothing);
      expect(find.byKey(const ValueKey('onboardingFinish')), findsOneWidget);
    });

    testWidgets('another child\'s device cannot complete this setup',
        (tester) async {
      await p06Prefs();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [p06Device(childId: 'child-other')],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text('Done'), findsNothing);
      expect(find.byKey(const ValueKey('onboardingFinish')), findsOneWidget);
    });
  });

  group('honest failure states', () {
    testWidgets('a wrong password says what to check, not the API code',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpApp(tester, api);
      await tester.pumpAndSettle();
      await startFromWelcome(tester);

      await signIn(tester, password: 'wrong-password');
      await tester.pumpAndSettle();

      expect(
          find.text(
              'The email or password is incorrect. Check it and try again.'),
          findsOneWidget);
      expect(find.text('invalid_credentials'), findsNothing);
    });

    testWidgets('an unreachable server says so', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final routes = onboardingRoutes(children: [], devices: []);
      routes['POST /v1/auth/login'] = (_) => const FakeNetworkError();
      final api = FakeApiClient(routes);
      await pumpApp(tester, api);
      await tester.pumpAndSettle();
      await startFromWelcome(tester);

      await signIn(tester);
      await tester.pumpAndSettle();

      // UI/UX Bureau (#763 / #862 condition 4): a parent has no server address to check.
      expect(find.text("Can't reach OSRA. Check your internet connection and try again."), findsOneWidget);
    });

    testWidgets('a child-creation refusal names the consent problem',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
      });
      await restoreMarkedSession();
      final routes = onboardingRoutes(
        children: [],
        devices: [],
        addChild: (_) =>
            const FakeHttpError(428, {'error': 'parental_consent_required'}),
      );
      final api = FakeApiClient(routes);
      await pumpApp(tester, api);
      await tester.pumpAndSettle();

      await tester.enterText(
          find.byKey(const ValueKey('onboardingChildName')), 'Alex');
      await pickBirthDate(tester, const ValueKey('onboardingBirthDate'), DateTime(2014, 6, 15));
      await tickConsentBoxes(tester);
      await tester.pumpAndSettle();
      final add = find.byKey(const ValueKey('onboardingAddChild'));
      // #874: the question now sits above each dropdown and wraps, so on a 320 px screen the button is
      // below the built range; scroll to it as prb_layout_matrix_test.dart already does.
      if (add.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          add,
          200,
          scrollable: find
              .byWidgetPredicate(
                  (w) => w is Scrollable && w.axis == Axis.vertical)
              .first,
        );
      }
      await tester.ensureVisible(add);
      await tester.pumpAndSettle();
      await tester.tap(add);
      await flush(tester);

      expect(find.textContaining('needs parental consent'), findsOneWidget);
      expect(currentPath(), '/setup/child');
    });

    testWidgets(
        'the wizard attests with the guardian checkbox and sends no method picker',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'add_child',
      });
      await restoreMarkedSession();
      Map<String, dynamic>? sent;
      final routes = onboardingRoutes(
        children: [],
        devices: [],
        addChild: (req) {
          sent = Map<String, dynamic>.from(req.body);
          return {
            'child': childJson('child-new', 'Alex'),
            'consent': {'id': 'consent-1'},
          };
        },
      );
      final api = FakeApiClient(routes);
      await pumpApp(tester, api);
      await tester.pumpAndSettle();

      // Ahmed's #1318 review: a picker that can name a check that never ran (#1291) must not exist.
      expect(
          find.byKey(const ValueKey('onboardingConsentMethod')), findsNothing,
          reason:
              'the verification-method picker belongs to the re-grant dialog, not to adding a child');

      await tester.enterText(
          find.byKey(const ValueKey('onboardingChildName')), 'Alex');
      await pickBirthDate(tester, const ValueKey('onboardingBirthDate'), DateTime(2014, 6, 15));
      final add = find.byKey(const ValueKey('onboardingAddChild'));
      // The body got shorter when the Sign out bar arrived (#1365), so the lazy ListView no longer
      // builds this button before it is scrolled to: drag it into the viewport first.
      await tester.scrollUntilVisible(add, 120,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();

      // Unticked: the tap must not create a child and must say what is missing.
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(sent, isNull,
          reason:
              "no consent record may be written without the guardian's word");
      expect(
          find.byKey(const ValueKey('onboardingConsentError')), findsOneWidget);

      await tester.tap(find.byType(CheckboxListTile).first);
      await tester.pumpAndSettle();
      await tester.ensureVisible(add);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(sent, isNull, reason: 'nor without the parent saying the child agreed (#1374)');
      expect(find.byKey(const ValueKey('childAgreedError')), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('childAgreed')));
      await tester.tap(find.byKey(const ValueKey('childAgreed')));
      await tester.pumpAndSettle();
      await tester.ensureVisible(add);
      await tester.tap(add);
      await flush(tester);

      expect(sent, isNotNull);
      expect(sent!['consent'],
          {'method': 'checkbox_attestation', 'jurisdiction': 'US', 'childAgreed': true},
          reason: 'the attestation is the checkbox itself (#1291)');
      await flush(tester);
    });

    testWidgets(
        'an expired pairing code disables Continue and offers a new code',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'pair',
        kOnboardingChildIdKey: 'child-1',
        kServerUrlKey: 'http://testserver',
      });
      await restoreMarkedSession();
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [],
        pairExpiry: DateTime.now().toUtc().subtract(const Duration(seconds: 1)),
      ));
      await pumpApp(tester, api);
      await flush(tester);
      await waitFor(tester, find.text('Code expired'));

      expect(find.text('Code expired'), findsOneWidget);
      final done = tester.widget<FilledButton>(
          find.byKey(const ValueKey('onboardingPairDone')));
      expect(done.onPressed, isNull);
      expect(find.byKey(const ValueKey('onboardingPairSkip')), findsOneWidget);
      expect(find.text('Generate a new code to keep pairing.'), findsOneWidget);
      await unmount(tester);
    });
  });

  group('Arabic + RTL at 320x568 (every wizard step)', () {
    Future<void> pumpStep(WidgetTester tester, Widget home, FakeApiClient api,
        {bool settle = true}) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          home,
          locale: const Locale('ar'),
          textDirection: TextDirection.rtl,
        ),
      ));
      if (settle) {
        await tester.pumpAndSettle();
      } else {
        await flush(tester, frames: 12);
      }
    }

    void expectRtlAndNoOverflow(WidgetTester tester) {
      final scaffold = find.byType(Scaffold).first;
      expect(Directionality.of(tester.element(scaffold)), TextDirection.rtl);
      final exceptions = drainExceptions(tester);
      expect(
        exceptions,
        isEmpty,
        reason: exceptions
            .map((e) => e is FlutterError ? e.toStringDeep() : '$e')
            .join('\n'),
      );
    }

    testWidgets('welcome', (tester) async {
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpStep(tester, const WelcomeScreen(), api);
      expect(find.text('مرحبًا بك في تطبيق أسرة'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('sign in / create account', (tester) async {
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpStep(tester, const LoginScreen(onboarding: true), api);
      expect(find.text('سجّل الدخول أو أنشئ حسابًا'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('add your child', (tester) async {
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpStep(tester, const SetupChildScreen(), api);
      expect(find.text('أضف طفلك'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('the consent notice speaks Arabic and names no law (#426)',
        (tester) async {
      // Roadmap 3.1's last half. The notice was deliberately English pending Karim's wording ("we need
      // to confirm that you are their parent or guardian", 2026-10-28 09:02Z), which also decided that
      // the law names leave the app — COPPA/GDPR-K belong in the privacy policy, not in a sentence a
      // parent reads before adding a child.
      //
      // The assertion is the Arabic LITERAL, not `l10n.consentNotice`: a row that compares the screen to
      // the getter that feeds it passes whatever the ARB says, which is the #429 lesson. Reverting the
      // value to the old English text turns this row red.
      final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
      await pumpStep(tester, const SetupChildScreen(), api);
      expect(
        find.text('قبل إضافة طفل، نحتاج إلى التأكّد من أنك وليّ أمره.'),
        findsOneWidget,
        reason:
            'the consent notice must be the approved Arabic, not the old English sentence',
      );
      expect(find.textContaining('COPPA'), findsNothing,
          reason: 'law names stay out of the app');
      expect(find.textContaining('Verifiable'), findsNothing,
          reason: 'no English notice text');
      expectRtlAndNoOverflow(tester);
    });

    testWidgets('pair their device', (tester) async {
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [],
      ));
      await pumpStep(tester, const SetupPairScreen(), api, settle: false);
      expect(find.text('إقران جهاز'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
      await unmount(tester);
    });

    testWidgets('done / one step left', (tester) async {
      SharedPreferences.setMockInitialValues({
        kOnboardingCompleteKey: false,
        kOnboardingStepKey: 'done',
        kOnboardingChildIdKey: 'child-1',
        kPairingPendingKey: true,
      });
      final api = FakeApiClient(onboardingRoutes(
        children: [childJson('child-1', 'Alex')],
        devices: [],
      ));
      await pumpStep(tester, const SetupDoneScreen(), api);
      expect(find.text('بقيت خطوة واحدة'), findsOneWidget);
      expectRtlAndNoOverflow(tester);
    });
  });

  group('ARB parity', () {
    Map<String, dynamic> readArb(String name) =>
        jsonDecode(File('lib/l10n/$name').readAsStringSync())
            as Map<String, dynamic>;

    test('the wizard added the same keys to both locales', () {
      final en = readArb('app_en.arb');
      final ar = readArb('app_ar.arb');
      final wizardKeys = {
        for (final key in en.keys)
          if (!key.startsWith('@') && key.startsWith('onboarding')) key,
      };
      expect(wizardKeys, isNotEmpty);
      for (final key in wizardKeys) {
        expect(ar.containsKey(key), isTrue,
            reason: 'app_ar.arb is missing $key');
        expect((ar[key] as String?)?.trim(), isNotEmpty,
            reason: 'app_ar.arb has an empty $key');
      }
    });
  });

  testWidgets('Back on the add-child step never signs the parent out (#1363)',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'add_child',
    });
    await restoreMarkedSession();
    final api = FakeApiClient(onboardingRoutes(children: [], devices: []));
    await pumpApp(tester, api);
    await tester.pumpAndSettle();

    expect(currentPath(), '/setup/child');
    // The screen shows no Back arrow at all, so it cannot be tapped into a sign-out.
    expect(find.byType(BackButton), findsNothing);

    // The system back/gesture must not pop a half-set-up account out of the wizard either.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(currentPath(), '/setup/child');
    expect(find.byType(SetupChildScreen), findsOneWidget);

    // And the session is untouched: the add-child form is still usable, not a sign-in screen.
    expect(find.byKey(const ValueKey('onboardingChildName')), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
  });

  testWidgets('the add-child step keeps an explicit Sign out behind its dialog (#1363, #1365)',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'add_child',
    });
    await restoreMarkedSession();
    final api = FakeApiClient({
      ...onboardingRoutes(children: [], devices: []),
      'POST /v1/auth/logout': (_) => {'ok': true},
    });
    await pumpApp(tester, api);
    await tester.pumpAndSettle();

    final signOut = find.byKey(const ValueKey('onboardingSignOut'));
    expect(signOut, findsOneWidget);
    await tester.ensureVisible(signOut);
    await tester.tap(signOut);
    await tester.pumpAndSettle();

    // Cancel keeps the session and the wizard exactly where it was.
    expect(find.byKey(const ValueKey('onboardingLeaveDialog')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('onboardingLeaveStay')));
    await tester.pumpAndSettle();
    expect(currentPath(), '/setup/child');
    expect(find.byType(SetupChildScreen), findsOneWidget);

    // Confirming signs out and lands on sign-in: the switch-account path Claude asked for.
    await tester.ensureVisible(signOut);
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('onboardingLeaveConfirm')));
    await tester.pumpAndSettle();
    expect(currentPath(), '/sign-in');
  });

  test('an old onboarding write cannot recreate state after a generation change', () async {
    final store = SessionTokenStore();
    final started = Completer<void>();
    final preferences = Completer<SharedPreferences>();
    final notifier = OnboardingNotifier(
      tokenStore: store,
      preferencesLoader: () {
        if (!started.isCompleted) started.complete();
        return preferences.future;
      },
    );
    final pending = notifier.childAdded('child-a');
    await started.future;
    store.advanceGeneration();
    final prefs = await SharedPreferences.getInstance();
    preferences.complete(prefs);
    await pending;
    await notifier.childAdded('late-child-a');
    expect(prefs.getString(kOnboardingStepKey), isNull);
    expect(prefs.getString(kOnboardingChildIdKey), isNull);
  });
}
