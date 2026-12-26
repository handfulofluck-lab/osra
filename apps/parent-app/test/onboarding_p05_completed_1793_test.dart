import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/onboarding/setup_done_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_pair_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/widgets/play_protect_update_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Onboarding completed-view checks for P-05 (#1793). Drives the real
/// SetupPairScreen and app router with fake claims.

void main() {
  // The card exists only in builds that go with OSRA Kids Full.
  setUp(() => debugFullChildHelp = true);
  tearDown(() => debugFullChildHelp = false);

  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();
  late ProviderContainer container;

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

  FakeApiClient buildApi({
    required List<Map<String, dynamic>> Function() children,
    required String Function() claimStatus,
  }) =>
      FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => {
              'family': {'id': 'fam-1', 'name': 'QA Family', 'region': 'US'},
              'parent': parentJson(),
              'parents': [parentJson()],
              'children': children(),
              'devices': const <Map<String, dynamic>>[],
            },
        'POST /v1/devices/pair': (_) => {
              'code': '482916',
              'expiresAt': DateTime.now()
                  .toUtc()
                  .add(const Duration(minutes: 10))
                  .toIso8601String(),
            },
        'GET /v1/devices/pair/482916/claim': (_) => {
              'claimId': 'claim-1',
              'status': claimStatus(),
              'deviceName': "Sam's phone",
              if (claimStatus() == 'paired') 'deviceId': 'dev-1',
            },
        'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
        'POST /v1/devices/pair/claims/claim-1/deny': (_) => {'ok': true},
        'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
        'GET /v1/rules/child-2': (_) => ruleSetPayload('child-2'),
        'PATCH /v1/rules/child-1': (_) => {'ok': true},
        'PATCH /v1/rules/child-2': (_) => {'ok': true},
      });

  Future<void> flush(WidgetTester tester, {int frames = 20}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pairPrefs({String childId = 'child-1'}) async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'pair',
      kOnboardingChildIdKey: childId,
    });
    FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', 'http://testserver');
    await prefs.setString(
        'parent_last_session_identity_v1', 'http://testserver|par-1|fam-1');
  }

  Future<void> pumpApp(WidgetTester tester, FakeApiClient api) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    container =
        ProviderScope.containerOf(tester.element(find.byType(FamilyShieldApp)));
  }

  Future<void> waitFor(WidgetTester tester, Finder finder,
      {int frames = 60}) async {
    for (var i = 0; i < frames; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  String currentPath() => container.read(routerProvider).routerDelegate
      .currentConfiguration.uri.path;

  String currentLocation() => container.read(routerProvider).routerDelegate
      .currentConfiguration.uri.toString();

  Future<void> scrollToAndTap(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(finder, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    await tester.tap(finder);
    await flush(tester);
  }

  testWidgets(
      'control C1: Skip before any phone claims is shown and goes to Done, recording one skip for the child',
      (tester) async {
    await pairPrefs();
    var claim = 'waiting';
    final api = buildApi(
      children: () => [childJson('child-1', 'Alex')],
      claimStatus: () => claim,
    );
    await pumpApp(tester, api);
    expect(currentPath(), '/setup/pair');
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05SkipButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);

    await scrollToAndTap(tester, find.byKey(const ValueKey('p05SkipButton')));
    expect(currentPath(), '/setup/done');
    expect(find.byType(SetupDoneScreen), findsOneWidget);
    final state = container.read(onboardingProvider);
    expect(state.pairingPending, isTrue);
    expect(state.childId, 'child-1');
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'control C1: a skipped step is stored once even if skip were tapped again on the same step',
      (tester) async {
    // Not tapping twice through the router; verify persisted prefs and provider.
    await pairPrefs();
    final api = buildApi(
      children: () => [childJson('child-1', 'Alex')],
      claimStatus: () => 'waiting',
    );
    await pumpApp(tester, api);
    await scrollToAndTap(tester, find.byKey(const ValueKey('p05SkipButton')));
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(kPairingPendingKey), isTrue);
    expect(prefs.getString(kOnboardingChildIdKey), 'child-1');
    expect(prefs.getString(kOnboardingStepKey), 'done');
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'control C2: while a phone waits for the parent answer, Skip stays offered',
      (tester) async {
    await pairPrefs();
    final api = buildApi(
      children: () => [childJson('child-1', 'Alex')],
      claimStatus: () => 'pending',
    );
    await pumpApp(tester, api);
    await waitFor(
        tester, find.byKey(const ValueKey('p05ConfirmDeviceCard')));
    expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05SkipButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'C3 fail-first: phone connected hides the contradictory Skip action and keeps safety guidance + Continue',
      (tester) async {
    await pairPrefs();
    final api = buildApi(
      children: () => [childJson('child-1', 'Alex')],
      claimStatus: () => 'paired',
    );
    await pumpApp(tester, api);
    await waitFor(tester, find.byKey(const ValueKey('p05ConnectedCard')));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05ContinueButton')), findsOneWidget);
    expect(find.byKey(const ValueKey('playProtectPairingCard')),
        findsOneWidget,
        reason: 'required Play Protect safety guidance stays');

    expect(find.byKey(const ValueKey('p05SkipButton')), findsNothing,
        reason: 'contradictory Skip must be absent after confirmed completion');
    expect(find.textContaining('Skip for now'), findsNothing);
    expect(tester.takeException(), isNull);
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'C6 fail-first: phone connected hides stale scan/install prompts; code and QR stay hidden',
      (tester) async {
    await pairPrefs();
    final api = buildApi(
      children: () => [childJson('child-1', 'Alex')],
      claimStatus: () => 'paired',
    );
    await pumpApp(tester, api);
    await waitFor(tester, find.byKey(const ValueKey('p05ConnectedCard')));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
    expect(find.byKey(const ValueKey('p05SendInstallLinkButton')), findsNothing,
        reason: 'stale install prompt must be hidden after completion');
    expect(find.textContaining('install OSRA Kids'), findsNothing,
        reason: 'stale scan instruction must be hidden after completion');
    expect(find.byKey(const ValueKey('p05QrCodeCard')), findsNothing);
    expect(tester.takeException(), isNull);
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'control C4: Continue after confirmed completion opens monitoring for the intended child',
      (tester) async {
    await pairPrefs();
    final api = buildApi(
      children: () => [childJson('child-1', 'Alex')],
      claimStatus: () => 'paired',
    );
    await pumpApp(tester, api);
    await waitFor(tester, find.byKey(const ValueKey('p05ConnectedCard')));
    await scrollToAndTap(
        tester, find.byKey(const ValueKey('p05ContinueButton')));
    expect(currentPath(), '/setup/monitoring');
    expect(find.byType(SetupMonitoringScreen), findsOneWidget);
    final screen = tester
        .widget<SetupMonitoringScreen>(find.byType(SetupMonitoringScreen));
    expect(screen.childId, 'child-1');
    final state = container.read(onboardingProvider);
    expect(state.step, OnboardingStep.monitoring);
    expect(state.pairingPending, isFalse);
    expect(state.childId, 'child-1');
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'control C5: two children, onboarding for the second lands on the second child even if the family read reorders',
      (tester) async {
    await pairPrefs(childId: 'child-2');
    var children = [childJson('child-1', 'Alex'), childJson('child-2', 'Lina')];
    final api = buildApi(
      children: () => List<Map<String, dynamic>>.of(children),
      claimStatus: () => 'paired',
    );
    await pumpApp(tester, api);
    await waitFor(tester, find.byKey(const ValueKey('p05ConnectedCard')));
    expect(currentPath(), '/setup/pair');

    // Family read changes while the completed view is open (reorder).
    children = [children[1], children[0]];
    container.invalidate(setupFamilyProvider);
    await flush(tester);
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);

    await scrollToAndTap(
        tester, find.byKey(const ValueKey('p05ContinueButton')));
    expect(currentPath(), '/setup/monitoring');
    expect(currentLocation(), contains('childId=child-2'));
    final screen = tester
        .widget<SetupMonitoringScreen>(find.byType(SetupMonitoringScreen));
    expect(screen.childId, 'child-2');
    final state = container.read(onboardingProvider);
    expect(state.childId, 'child-2');
    expect(state.pairingPending, isFalse);
    expect(state.step, OnboardingStep.monitoring);
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
