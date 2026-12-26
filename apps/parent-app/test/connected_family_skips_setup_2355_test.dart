import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/no_connection_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_way_home.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// osra#2355: a family whose child already has a connected phone was led through the first setup.
void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = AppLocalizationsEn();

  late Object? Function() familyAnswer;
  late List<String> visited;
  late FakeApiClient api;

  Map<String, dynamic> child(String id) => {
        'id': id,
        'familyId': 'fam-1',
        'displayName': 'Alex',
        'birthDate': '2014-06-15',
        'screenTimeTodayMinutes': 0,
      };

  Map<String, dynamic> phone({String childId = 'child-1', bool removed = false}) => {
        'id': 'dev-$childId',
        'childId': childId,
        'platform': 'android',
        'model': 'Pixel 7a',
        'osVersion': '14',
        'status': removed ? 'offline' : 'online',
        'batteryPct': 80,
        'lastSeen': DateTime.now().toUtc().toIso8601String(),
        'protectionRemovedAt': removed ? '2026-12-20T08:00:00.000Z' : null,
      };

  Map<String, dynamic> family({
    List<String> children = const ['child-1'],
    List<Map<String, dynamic>> phones = const [],
    Map<String, dynamic> parent = const {},
  }) {
    final me = {
      'id': 'par-1',
      'familyId': 'fam-1',
      'email': 'qa@osratech.com',
      'displayName': 'QA Parent',
      'role': 'owner',
      'mfaEnabled': false,
      ...parent,
    };
    return {
      'family': {'id': 'fam-1', 'name': 'QA Family', 'region': 'US'},
      'parent': me,
      'parents': [me],
      'children': [for (final id in children) child(id)],
      'devices': phones,
    };
  }

  /// The app as it was left on this phone: signed in, the setup not marked as finished, [step] stored.
  void stored({String? step, bool signedIn = true, String? childId}) {
    FlutterSecureStorage.setMockInitialValues(signedIn ? {'jwt': 'saved-token', 'refresh': 'saved-refresh'} : {});
    SharedPreferences.setMockInitialValues({
      kServerUrlKey: 'http://testserver',
      if (signedIn) kLastSessionIdentityPreferenceKey: 'http://testserver|par-1|fam-1',
      if (step != null) kOnboardingStepKey: step,
      if (childId != null) kOnboardingChildIdKey: childId,
    });
  }

  setUp(() {
    visited = [];
    familyAnswer = () => family(phones: [phone()]);
    api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => familyAnswer(),
      'POST /v1/devices/pair': (_) => {
            'code': '482916',
            'expiresAt': DateTime.now().toUtc().add(const Duration(minutes: 10)).toIso8601String(),
          },
      'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
    });
  });

  Future<void> settle(WidgetTester tester, {int frames = 20}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  ProviderContainer container(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
  String path(WidgetTester tester) =>
      container(tester).read(routerProvider).routerDelegate.currentConfiguration.uri.path;

  /// Opens the app and notes every page it goes to.
  Future<void> openApp(WidgetTester tester) async {
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        wsProvider.overrideWith((_) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    final router = container(tester).read(routerProvider);
    void note() => visited.add(router.routerDelegate.currentConfiguration.uri.path);
    note();
    router.routerDelegate.addListener(note);
    addTearDown(() => router.routerDelegate.removeListener(note));
    await settle(tester);
  }

  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> signIn(WidgetTester tester) async {
    final getStarted = find.byKey(const ValueKey('onboardingGetStarted'));
    if (getStarted.evaluate().isNotEmpty) {
      await tester.tap(getStarted);
      await settle(tester);
    }
    Finder field(String label) => find.ancestor(of: find.text(label), matching: find.byType(TextField));
    await tester.enterText(field('Email'), 'qa@osratech.com');
    await tester.enterText(field('Password'), 'good-password');
    final button = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(button);
    await settle(tester, frames: 5);
    await tester.tap(button);
    await settle(tester);
  }

  Future<void> expectHomeForGood(WidgetTester tester) async {
    expect(path(tester), '/');
    expect(find.byType(DashboardScreen), findsOneWidget);
    expect(visited.where((page) => page.startsWith('/setup')), isEmpty, reason: 'pages: $visited');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kOnboardingCompleteKey), isTrue);
    expect(prefs.getString(kOnboardingStepKey), 'done');
  }

  group('a start with a connected phone', () {
    for (final step in [null, 'welcome', 'sign_in', 'add_child', 'routine', 'pair']) {
      testWidgets('no answer first, stored step $step: neither Welcome nor sign-in, then home', (tester) async {
        stored(step: step, childId: step == 'pair' ? 'child-1' : null);
        familyAnswer = () => const FakeNetworkError();
        await openApp(tester);
        expect(find.byType(NoConnectionScreen), findsOneWidget);

        familyAnswer = () => family(phones: [phone()]);
        await tester.pump(NoConnectionScreen.offlinePause);
        await settle(tester);

        await expectHomeForGood(tester);
        expect(visited.toSet().intersection({'/welcome', '/sign-in', '/login'}), isEmpty, reason: 'pages: $visited');
        await closeApp(tester);
      });
    }

    testWidgets('a setup that ended with "later" goes home once a phone is there', (tester) async {
      stored(step: 'done', childId: 'child-1');
      await (await SharedPreferences.getInstance()).setBool(kPairingPendingKey, true);
      await openApp(tester);
      await expectHomeForGood(tester);
      await closeApp(tester);
    });

    testWidgets('a parent who closed the app right after pairing still chooses the monitored apps', (tester) async {
      stored(step: 'monitoring', childId: 'child-1');
      await openApp(tester);
      expect(path(tester), '/setup/monitoring');
      await closeApp(tester);
    });

    testWidgets('a refused sign-in still signs out', (tester) async {
      stored(step: 'pair', childId: 'child-1');
      familyAnswer = () => const FakeHttpError(401);
      await openApp(tester);
      expect(path(tester), '/sign-in');
      expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
      await closeApp(tester);
    });
  });

  group('a sign-in on a new phone', () {
    testWidgets('of the owner goes home', (tester) async {
      stored(signedIn: false);
      await openApp(tester);
      await signIn(tester);
      await expectHomeForGood(tester);
      await closeApp(tester);
    });

    testWidgets('of a second parent who may only look goes home', (tester) async {
      stored(signedIn: false);
      familyAnswer = () => family(
          phones: [phone()], parent: {'id': 'par-2', 'role': 'guardian', 'permissions': <String>[]});
      await openApp(tester);
      await signIn(tester);
      await expectHomeForGood(tester);
      await closeApp(tester);
    });

    testWidgets('of a second parent waits for the confirmed email, then goes home', (tester) async {
      stored(signedIn: false);
      // The server holds children and devices back until the address is confirmed (ADR-0051).
      familyAnswer = () =>
          family(children: [], parent: {'id': 'par-2', 'emailVerificationRequired': true, 'emailVerified': false});
      await openApp(tester);
      await signIn(tester);
      expect(path(tester), '/verify-email');

      familyAnswer = () => family(
          phones: [phone()], parent: {'id': 'par-2', 'emailVerificationRequired': true, 'emailVerified': true});
      unawaited(container(tester).read(authProvider.notifier).refreshVerification());
      await settle(tester);
      await expectHomeForGood(tester);
      await closeApp(tester);
    });

    testWidgets('with a child but no phone goes on with the setup', (tester) async {
      stored(signedIn: false);
      familyAnswer = () => family();
      await openApp(tester);
      await signIn(tester);
      expect(path(tester), '/setup/child');
      expect(find.text(en.onboardingExistingChildren), findsOneWidget);
      expect(find.byKey(const ValueKey('setupWayHome')), findsNothing);
      await closeApp(tester);
    });
  });

  testWidgets('another account does not take over the "which apps" step of the last one', (tester) async {
    stored(step: 'monitoring', childId: 'child-1', signedIn: false);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kLastSessionIdentityPreferenceKey, 'http://testserver|par-1|fam-1');
    familyAnswer = () => family(children: [], parent: {'id': 'par-9', 'familyId': 'fam-1'});
    await openApp(tester);
    expect(path(tester), '/sign-in');
    await signIn(tester);
    // An account that is new on a used phone opens on the home page, where it adds its child (osra#1913).
    expect(path(tester), '/');
    expect(find.text(en.noChildrenYet), findsOneWidget);
    expect(visited.where((page) => page.startsWith('/setup')), isEmpty, reason: 'pages: $visited');
    for (final key in [kOnboardingStepKey, kOnboardingChildIdKey, kOnboardingCompleteKey]) {
      expect(prefs.get(key), isNull, reason: key);
    }
    await closeApp(tester);
  });

  group('the setup stays', () {
    for (final (name, step, answer, page) in [
      ('without a child', 'add_child', () => family(children: []), '/setup/child'),
      ('with a child and no phone', 'pair', () => family(), '/setup/pair'),
      ('with a phone whose protection a parent took off', 'pair', () => family(phones: [phone(removed: true)]), '/setup/pair'),
      ('with a phone of a child that is gone', 'add_child', () => family(phones: [phone(childId: 'gone')]), '/setup/child'),
    ]) {
      testWidgets('for a family $name, also after a restart', (tester) async {
        stored(step: step, childId: step == 'pair' ? 'child-1' : null);
        familyAnswer = answer;
        await openApp(tester);
        expect(path(tester), page);
        await closeApp(tester);
        await openApp(tester);
        expect(path(tester), page);
        await closeApp(tester);
      });
    }

    testWidgets('until its last page when the first phone appears during it', (tester) async {
      stored(step: 'pair', childId: 'child-1');
      familyAnswer = () => family();
      await openApp(tester);
      expect(path(tester), '/setup/pair');

      familyAnswer = () => family(phones: [phone()]);
      container(tester).invalidate(familyProvider);
      await settle(tester);
      expect(path(tester), '/setup/pair', reason: 'the phone that appears does not end the setup');

      final onboarding = container(tester).read(onboardingProvider.notifier);
      unawaited(onboarding.pairingFinished(childId: 'child-1'));
      await settle(tester);
      expect(path(tester), '/setup/monitoring');
      unawaited(onboarding.monitoringFinished());
      await settle(tester);
      expect(path(tester), '/setup/done');
      await closeApp(tester);
    });
  });

  group('the way out', () {
    testWidgets('on the child page appears once the family has a phone', (tester) async {
      stored(step: 'add_child');
      familyAnswer = () => family();
      await openApp(tester);
      expect(find.byKey(const ValueKey('setupWayHome')), findsNothing);

      familyAnswer = () => family(phones: [phone()]);
      container(tester).invalidate(familyProvider);
      await settle(tester);
      expect(path(tester), '/setup/child');
      await tester.tap(find.descendant(of: find.byType(SetupWayHome), matching: find.text(en.onboardingGoToDashboard)));
      await settle(tester);
      expect(path(tester), '/');
      expect((await SharedPreferences.getInstance()).getBool(kOnboardingCompleteKey), isTrue);
      await closeApp(tester);
    });

    for (final connected in [true, false]) {
      testWidgets('"later" on the pairing page goes ${connected ? 'home' : 'to the last page without a phone'}',
          (tester) async {
        stored(step: 'add_child');
        familyAnswer = () => family();
        await openApp(tester);
        // The other parent connects the other child while this parent is in the setup.
        familyAnswer = () => family(
            children: ['child-1', 'child-2'], phones: [if (connected) phone(childId: 'child-2')]);
        unawaited(container(tester).read(onboardingProvider.notifier).existingChildChosen('child-1'));
        await settle(tester);
        expect(path(tester), '/setup/pair');
        final later = find.byWidgetPredicate((w) =>
            w.key == const ValueKey('p05SkipButton') || w.key == const ValueKey('onboardingPairSkip'));
        await tester.scrollUntilVisible(later, 200, scrollable: find.byType(Scrollable).first);
        await tester.tap(later);
        await settle(tester);
        expect(path(tester), connected ? '/' : '/setup/done');
        await closeApp(tester);
      });
    }
  });
}
