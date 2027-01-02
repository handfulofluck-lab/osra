import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/pairing/pair_p05_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Family-list refresh after an Allow approval for P-05 (#1793). Uses the real
/// app/router and pending-claim fixture, holds the approve/deny POST with
/// FakeDeferred, and asserts relative family-read boundaries without fixed
/// startup counts. Never returns paired.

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

  int familyReads(FakeApiClient api) => api.requests
      .where((r) => r.method == 'GET' && r.path == '/v1/family/me')
      .length;

  int decisionCalls(FakeApiClient api, String action) => api.requests
      .where((r) =>
          r.method == 'POST' &&
          r.path == '/v1/devices/pair/claims/claim-1/$action')
      .length;

  String currentPath() => container.read(routerProvider).routerDelegate
      .currentConfiguration.uri.path;

  for (final scenario in [
    'allow-success',
    'deny-success',
    'allow-503',
    'back-before-allow',
  ]) {
    testWidgets(
        'Z3 $scenario: relative family reads stay flat while held and refresh only on Allow success',
        (tester) async {
      await pairPrefs();
      final gate = Completer<Object?>();
      final api = FakeApiClient({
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
              'status': 'pending',
              'deviceName': "Sam's phone",
              'dataCleared': false,
            },
        'POST /v1/devices/pair/claims/claim-1/approve': (_) =>
            FakeDeferred(gate.future),
        'POST /v1/devices/pair/claims/claim-1/deny': (_) =>
            FakeDeferred(gate.future),
      });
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
      container = ProviderScope.containerOf(
          tester.element(find.byType(FamilyShieldApp)));
      for (var i = 0; i < 60; i++) {
        if (find
            .byKey(const ValueKey('p05ConfirmDeviceCard'))
            .evaluate()
            .isNotEmpty) {
          break;
        }
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const ValueKey('p05ConfirmDeviceCard')), findsOneWidget);
      final readsBeforeTap = familyReads(api);

      if (scenario == 'back-before-allow') {
        await tester.tap(find.byType(BackButton).first);
        await flush(tester);
        await tester.pump(const Duration(seconds: 5));
        await flush(tester);
        // #2624: the child page reads the children again on the way back, exactly once. Nothing else reads: the
        // unanswered phone adds no refresh of its own.
        expect(familyReads(api), readsBeforeTap + 1,
            reason: 'Back before answering reads the children once for the child page, and nothing more');
        expect(currentPath(), '/setup/child');
        expect(decisionCalls(api, 'approve'), 0);
        expect(decisionCalls(api, 'deny'), 0);
      } else {
        final allow = scenario != 'deny-success';
        final buttonKey = ValueKey(allow ? 'p05ConfirmLinkButton' : 'p05DeclineButton');
        await tester.scrollUntilVisible(find.byKey(buttonKey), 200,
            scrollable: find.byType(Scrollable).first);
        await tester.pump();
        await tester.tap(find.byKey(buttonKey));
        await flush(tester, frames: 5);

        // While the decision POST is held: exactly one decision, no refresh.
        expect(decisionCalls(api, allow ? 'approve' : 'deny'), 1);
        expect(decisionCalls(api, allow ? 'deny' : 'approve'), 0);
        expect(familyReads(api), readsBeforeTap,
            reason: 'no family refresh while the decision is in flight');

        if (scenario == 'allow-503') {
          gate.complete(const FakeHttpError(503));
        } else {
          gate.complete({'ok': true});
        }
        await flush(tester);
        final readsAfterAnswer = familyReads(api);
        if (scenario == 'allow-success') {
          expect(readsAfterAnswer, readsBeforeTap + 1,
              reason: 'Allow success refreshes the family list exactly once');
          expect(find.byKey(const ValueKey('p05ApprovedCard')),
              findsOneWidget);
          expect(find.byKey(const ValueKey('p05ConnectedCard')), findsNothing);
        } else {
          expect(readsAfterAnswer, readsBeforeTap,
              reason: '$scenario must add no family refresh');
        }
        if (scenario == 'deny-success') {
          expect(find.byKey(const ValueKey('p05DeniedCard')), findsOneWidget);
        }

        // Idle for five seconds: no hidden extra read.
        await tester.pump(const Duration(seconds: 5));
        await flush(tester);
        expect(familyReads(api), readsAfterAnswer,
            reason: 'idle time after the decision adds no family refresh');
      }

      await flush(tester);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  }
}
