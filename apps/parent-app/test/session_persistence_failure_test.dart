import 'dart:async';

import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';

class FaultingPreferences implements SharedPreferences {
  FaultingPreferences(
    Map<String, Object?> initial, {
    this.falseRemovals = const {},
    this.failIdentityMarker = false,
    this.gateIdentityRead = false,
  })  : durable = Map.of(initial),
        cache = Map.of(initial);

  final Map<String, Object?> durable;
  Map<String, Object?> cache;
  final Set<String> falseRemovals;
  final bool failIdentityMarker;
  final bool gateIdentityRead;
  final identityRead = Completer<void>();
  final resumeIdentityRead = Completer<void>();
  var _identityGateArmed = true;

  @override
  Set<String> getKeys() => cache.keys.toSet();

  @override
  String? getString(String key) => cache[key] as String?;

  @override
  bool? getBool(String key) => cache[key] as bool?;

  @override
  bool containsKey(String key) => cache.containsKey(key);

  @override
  Future<bool> remove(String key) async {
    cache.remove(key);
    if (falseRemovals.contains(key)) return false;
    durable.remove(key);
    return true;
  }

  @override
  Future<bool> setString(String key, String value) async {
    cache[key] = value;
    if (failIdentityMarker && key == kLastSessionIdentityPreferenceKey) {
      return false;
    }
    durable[key] = value;
    return true;
  }

  @override
  Future<void> reload() async {
    if (gateIdentityRead && _identityGateArmed) {
      _identityGateArmed = false;
      identityRead.complete();
      await resumeIdentityRead.future;
    }
    cache = Map.of(durable);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({kServerUrlKey: 'http://testserver'});
  });

  test('false removals fail closed and preserve durable account state', () async {
    for (final key in [
      'alerts_bulk_state_v1',
      'onboarding_child_id',
      'setup_routine_owed:child-a',
    ]) {
      final preferences = FaultingPreferences(
        {key: 'old-a-value'},
        falseRemovals: {key},
      );
      await expectLater(
        clearDifferentIdentityState(preferences: preferences),
        throwsStateError,
        reason: key,
      );
      expect(preferences.durable[key], 'old-a-value', reason: key);
    }
  });

  test('a false identity marker write fails closed after durable reload', () async {
    final preferences = FaultingPreferences(
      {kLastSessionIdentityPreferenceKey: 'identity-a'},
      failIdentityMarker: true,
    );
    await expectLater(
      recordLastSessionIdentity('identity-b', preferences: preferences),
      throwsStateError,
    );
    await preferences.reload();
    expect(preferences.getString(kLastSessionIdentityPreferenceKey), 'identity-a');
  });

  testWidgets('auth activation publishes B only after durable cleanup and marker success',
      (tester) async {
    for (final failure in ['healthy', 'unmarked', 'remove', 'marker']) {
      final preferences = FaultingPreferences(
        {
          kServerUrlKey: 'http://testserver',
          if (failure != 'unmarked')
            kLastSessionIdentityPreferenceKey: 'http://testserver|par-1|fam-1',
          'onboarding_child_id': 'child-a',
        },
        falseRemovals: failure == 'remove' ? {'onboarding_child_id'} : const {},
        failIdentityMarker: failure == 'marker',
      );
      FlutterSecureStorage.setMockInitialValues({'jwt': 'token-b', 'refresh': 'refresh-b'});
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => emptyFamilyB(),
      });
      final sessionController = SessionScopeController(
        tokenStore: api.sessionTokenStore,
      );
      await api.sessionTokenStore.writeSession(0, 'token-b', 'refresh-b');
      late ProviderContainer container;
      await tester.pumpWidget(SessionScope(
        controller: sessionController,
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionPreferencesProvider.overrideWithValue(() async => preferences),
        ],
        child: Consumer(builder: (context, ref, _) {
          container = ProviderScope.containerOf(context);
          ref.watch(authProvider);
          return const SizedBox.shrink();
        }),
      ));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      final auth = container.read(authProvider);
      if (failure == 'healthy' || failure == 'unmarked') {
        expect(auth.parent?.id, 'parent-b');
        expect(preferences.durable['onboarding_child_id'], isNull);
        expect(preferences.durable[kLastSessionIdentityPreferenceKey],
            'http://testserver|parent-b|fam-b');
      } else {
        expect(auth.isAuthenticated, isFalse, reason: failure);
        expect(preferences.durable[kLastSessionIdentityPreferenceKey],
            'http://testserver|par-1|fam-1', reason: failure);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('a gated stale bootstrap cannot clean or overwrite the successor identity',
      (tester) async {
    // Mutant: remove the generation check after isDifferentSessionIdentity;
    // the resumed A bootstrap removes child-b and writes parent-a's marker.
    final preferences = FaultingPreferences(
      {
        kServerUrlKey: 'http://testserver',
        kLastSessionIdentityPreferenceKey:
            'http://testserver|parent-old|fam-old',
        'onboarding_child_id': 'child-old',
      },
      gateIdentityRead: true,
    );
    FlutterSecureStorage.setMockInitialValues(
        {'jwt': 'token-a', 'refresh': 'refresh-a'});
    final familyA = emptyFamilyB();
    familyA['family'] = {
      ...Map<String, dynamic>.from(familyA['family'] as Map),
      'id': 'fam-a',
    };
    familyA['parent'] = {
      ...Map<String, dynamic>.from(familyA['parent'] as Map),
      'id': 'parent-a',
      'familyId': 'fam-a',
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => familyA,
    });
    final sessionController = SessionScopeController(
      tokenStore: api.sessionTokenStore,
    );
    await api.sessionTokenStore.writeSession(0, 'token-a', 'refresh-a');
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionPreferencesProvider.overrideWithValue(() async => preferences),
      ],
      child: Consumer(builder: (context, ref, _) {
        ref.watch(authProvider);
        return const SizedBox.shrink();
      }),
    ));
    for (var i = 0; i < 40 && !preferences.identityRead.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(preferences.identityRead.isCompleted, isTrue);

    api.sessionTokenStore.advanceGeneration();
    const successor = 'http://testserver|parent-b|fam-b';
    await recordLastSessionIdentity(successor, preferences: preferences);
    preferences.durable['onboarding_child_id'] = 'child-b';
    preferences.cache['onboarding_child_id'] = 'child-b';
    preferences.resumeIdentityRead.complete();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(preferences.durable[kLastSessionIdentityPreferenceKey], successor);
    expect(preferences.durable['onboarding_child_id'], 'child-b');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
