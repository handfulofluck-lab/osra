import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/onboarding/setup_monitoring_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/features/pairing/pair_qr_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Repeat-Continue behavior for P-05 (#1793): exactly one accepted completion
/// per confirmed pairing attempt, while a genuine later pairing still completes
/// normally.

void main() {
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

  FakeApiClient routerApi() => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => {
              'family': {'id': 'fam-1', 'name': 'QA Family', 'region': 'US'},
              'parent': parentJson(),
              'parents': [parentJson()],
              'children': [childJson('child-1', 'Alex')],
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
              'status': 'paired',
              'deviceName': "Sam's phone",
              'deviceId': 'dev-1',
            },
        'GET /v1/rules/child-1': (_) => ruleSetPayload('child-1'),
        'PATCH /v1/rules/child-1': (_) => {'ok': true},
      });

  Future<void> flush(WidgetTester tester, {int frames = 20}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pairPrefs() async {
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: false,
      kOnboardingStepKey: 'pair',
      kOnboardingChildIdKey: 'child-1',
    });
    FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token'});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('server_url', 'http://testserver');
    await prefs.setString(
        'parent_last_session_identity_v1', 'http://testserver|par-1|fam-1');
  }

  FakeApiClient directApi({required String code}) => FakeApiClient({
        ...standardRoutes(),
        'POST /v1/devices/pair': (_) => {
              'code': code,
              'expiresAt': DateTime.now()
                  .toUtc()
                  .add(const Duration(minutes: 10))
                  .toIso8601String(),
            },
        'GET /v1/devices/pair/$code/claim': (_) => {
              'claimId': 'claim-1',
              'status': 'paired',
              'deviceName': "Sam's phone",
              'deviceId': 'dev-1',
            },
      });

  Future<void> pumpDirect(WidgetTester tester, FakeApiClient api,
      {required void Function() onContinue, Key? key}) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.pumpWidget(ProviderScope(
      key: key,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p05PairEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp(
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PairingQrScreen(
          childId: 'child-1',
          childName: 'Alex',
          onContinue: onContinue,
        ),
      ),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);
  }

  testWidgets(
      'fail-first: two taps on Continue before the next frame invoke the completion callback once per confirmed attempt',
      (tester) async {
    var accepted = 0;
    await pumpDirect(tester, directApi(code: '482913'),
        onContinue: () => accepted++);
    final continueButton =
        find.byKey(const ValueKey('p05ContinueButton'));
    await tester.tap(continueButton);
    await tester.tap(continueButton);
    await tester.pump(const Duration(milliseconds: 50));
    expect(accepted, 1,
        reason: 'one confirmed attempt accepts exactly one completion');

    // A genuine subsequent pairing (new screen/attempt) still completes once.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpDirect(tester, directApi(code: '777777'),
        onContinue: () => accepted++, key: UniqueKey());
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    await tester.tap(find.byKey(const ValueKey('p05ContinueButton')));
    await tester.pump(const Duration(milliseconds: 50));
    expect(accepted, 2,
        reason: 'a later genuine pairing still completes exactly once');
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets(
      'fail-first C4 through the real router: two taps on Continue produce one monitoring completion write',
      (tester) async {
    await pairPrefs();
    final api = routerApi();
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
    for (var i = 0; i < 60; i++) {
      if (find.byKey(const ValueKey('p05ConnectedCard')).evaluate().isNotEmpty) {
        break;
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byKey(const ValueKey('p05ConnectedCard')), findsOneWidget);

    var monitoringWrites = 0;
    container.listen<OnboardingState>(onboardingProvider, (prev, next) {
      if (next.step == OnboardingStep.monitoring) {
        monitoringWrites++;
      }
    });

    final continueButton =
        find.byKey(const ValueKey('p05ContinueButton'));
    await tester.scrollUntilVisible(continueButton, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.pump();
    await tester.tap(continueButton);
    await tester.tap(continueButton);
    await flush(tester);

    expect(monitoringWrites, 1,
        reason: 'one accepted completion writes the monitoring step once');
    expect(
        container
            .read(routerProvider)
            .routerDelegate
            .currentConfiguration
            .uri
            .path,
        '/setup/monitoring');
    expect(find.byType(SetupMonitoringScreen), findsOneWidget);
    expect(
        tester
            .widget<SetupMonitoringScreen>(find.byType(SetupMonitoringScreen))
            .childId,
        'child-1');
    final state = container.read(onboardingProvider);
    expect(state.childId, 'child-1');
    expect(state.pairingPending, isFalse);
    await flush(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
