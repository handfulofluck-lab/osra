import 'dart:async';

import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/main.dart' as parent;
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

class FaultingPreferences implements SharedPreferences {
  FaultingPreferences(
    Map<String, Object?> initial, {
    this.falseRemovals = const {},
    this.failIdentityMarker = false,
    this.gateIdentityRead = false,
    this.gateRemovalKey,
    this.serverWriteFailure,
  })  : durable = Map.of(initial),
        cache = Map.of(initial);

  final Map<String, Object?> durable;
  Map<String, Object?> cache;
  final Set<String> falseRemovals;
  final bool failIdentityMarker;
  final bool gateIdentityRead;
  final String? gateRemovalKey;
  String? serverWriteFailure;
  final identityRead = Completer<void>();
  final resumeIdentityRead = Completer<void>();
  final removalStarted = Completer<void>();
  final resumeRemoval = Completer<void>();
  var _identityGateArmed = true;
  var _removalGateArmed = true;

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
    if (gateRemovalKey == key && _removalGateArmed) {
      _removalGateArmed = false;
      removalStarted.complete();
      await resumeRemoval.future;
    }
    return true;
  }

  @override
  Future<bool> setString(String key, String value) async {
    cache[key] = value;
    if (failIdentityMarker && key == kLastSessionIdentityPreferenceKey) {
      return false;
    }
    if (key == kServerUrlKey) {
      if (serverWriteFailure == 'false') return false;
      if (serverWriteFailure == 'thrown') {
        throw StateError('server write failed');
      }
      if (serverWriteFailure == 'cache-only') return true;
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

class FaultingPreferencesStore extends SharedPreferencesStorePlatform {
  FaultingPreferencesStore(this.preferences);

  final FaultingPreferences preferences;

  String _plainKey(String key) =>
      key.startsWith('flutter.') ? key.substring('flutter.'.length) : key;

  @override
  Future<Map<String, Object>> getAll() async => {
        for (final entry in preferences.durable.entries)
          if (entry.value != null) 'flutter.${entry.key}': entry.value!,
      };

  @override
  Future<bool> remove(String key) => preferences.remove(_plainKey(key));

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final plainKey = _plainKey(key);
    if (value is String) return preferences.setString(plainKey, value);
    preferences.cache[plainKey] = value;
    preferences.durable[plainKey] = value;
    return true;
  }

  @override
  Future<bool> clear() async {
    preferences.cache.clear();
    preferences.durable.clear();
    return true;
  }
}

void useFaultingPreferences(FaultingPreferences preferences) {
  SharedPreferences.resetStatic();
  SharedPreferencesStorePlatform.instance =
      FaultingPreferencesStore(preferences);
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


class _GenerationFaults {
  bool failPendingWrite = false;
  bool failNextCommit = false;
}

class _MemoryGenerationPreferences implements SharedPreferencesAsync {
  final Map<String, Object?> entries = {};
  final faults = _GenerationFaults();

  @override
  Future<int?> getInt(String key) async => entries[key] as int?;

  @override
  Future<void> setInt(String key, int value) async {
    if (key == kSessionGenerationPendingPreferenceKey &&
        faults.failPendingWrite) {
      throw StateError('session_generation_pending_write_failed');
    }
    if (key == kSessionGenerationPreferenceKey && faults.failNextCommit) {
      faults.failNextCommit = false;
      throw StateError('session_generation_commit_failed');
    }
    entries[key] = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FaultingActivationStore extends SessionTokenStore {
  bool failRebind = false;
  bool failAdvance = false;

  @override
  Future<bool> rebindPairToNextGeneration(int generation) async {
    if (failRebind) return false;
    return super.rebindPairToNextGeneration(generation);
  }

  @override
  Future<void> advanceGeneration() async {
    if (failAdvance) {
      throw StateError('session_generation_pending_write_failed');
    }
    return super.advanceGeneration();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(
        {kServerUrlKey: 'http://testserver'});
  });

  test('production notification cancellation propagates plugin failure',
      () async {
    // Mutant: swallow cancelAll's rejection; startup or a server switch commits
    // even though A's delivered OS notifications may still be present.
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var cancellations = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'cancelAll') cancellations++;
      throw PlatformException(code: 'cancel-failed');
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    await expectLater(
      FlutterLocalNotifier.cancelAll(),
      throwsA(isA<PlatformException>()),
    );
    expect(cancellations, 1);
  });

  test('false removals fail closed and preserve durable account state',
      () async {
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

  test('a false identity marker write fails closed after durable reload',
      () async {
    final preferences = FaultingPreferences(
      {kLastSessionIdentityPreferenceKey: 'identity-a'},
      failIdentityMarker: true,
    );
    await expectLater(
      recordLastSessionIdentity('identity-b', preferences: preferences),
      throwsStateError,
    );
    await preferences.reload();
    expect(
        preferences.getString(kLastSessionIdentityPreferenceKey), 'identity-a');
  });

  testWidgets(
      'auth activation publishes B only after durable cleanup and marker success',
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
      FlutterSecureStorage.setMockInitialValues(
          {'jwt': 'token-b', 'refresh': 'refresh-b'});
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
          sessionNotificationCleanupProvider.overrideWithValue(() async {}),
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
            'http://testserver|par-1|fam-1',
            reason: failure);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets(
      'a gated stale bootstrap cannot clean or overwrite the successor identity',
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

  testWidgets(
      'a false removal keeps credentials and the persisted URL on server A',
      (tester) async {
    // Mutant: apply or persist server B before strict cleanup; a rejected
    // removal then leaves server A's credentials pointed at server B.
    const serverA = 'http://server-a';
    const serverB = 'http://server-b';
    final preferences = FaultingPreferences(
      {
        kServerUrlKey: serverA,
        kLastSessionIdentityPreferenceKey: '$serverA|parent-a|fam-a',
        'onboarding_child_id': 'child-a',
      },
      falseRemovals: {'onboarding_child_id'},
    );
    useFaultingPreferences(preferences);
    FlutterSecureStorage.setMockInitialValues({});
    final api = FakeApiClient(standardRoutes());
    final sessionController = SessionScopeController(
      tokenStore: api.sessionTokenStore,
    );
    await api.sessionTokenStore.writeSession(0, 'token-a', 'refresh-a');
    late ProviderContainer container;
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {}),
      ],
      child: Consumer(builder: (context, ref, _) {
        container = ProviderScope.containerOf(context);
        return const SizedBox.shrink();
      }),
    ));
    final notifier = container.read(serverUrlProvider.notifier);
    await notifier.ensureApplied();

    final changed = notifier.setServerUrl(serverB);
    final failure = expectLater(changed, throwsStateError);
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await failure;

    expect(container.read(serverUrlProvider), serverA);
    expect(api.raw.options.baseUrl, serverA);
    expect(preferences.durable[kServerUrlKey], serverA);
    expect(await api.sessionTokenStore.readAccess(0), 'token-a');
    expect(sessionController.generation, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final writeFailure in ['false', 'thrown', 'cache-only']) {
    testWidgets(
        'a $writeFailure server write keeps state, Dio and durable storage on A',
        (tester) async {
      // Mutant: ignore setString's result/error or skip reload/read-back;
      // server B becomes active without a truthful durable acknowledgment.
      const serverA = 'http://server-a';
      const serverB = 'http://server-b';
      final preferences = FaultingPreferences(
        {
          kServerUrlKey: serverA,
          kLastSessionIdentityPreferenceKey: '$serverA|parent-a|fam-a',
        },
        serverWriteFailure: writeFailure,
      );
      useFaultingPreferences(preferences);
      FlutterSecureStorage.setMockInitialValues({});
      final api = FakeApiClient(standardRoutes());
      final sessionController = SessionScopeController(
        tokenStore: api.sessionTokenStore,
      );
      await api.sessionTokenStore.writeSession(0, 'token-a', 'refresh-a');
      late ProviderContainer container;
      await tester.pumpWidget(SessionScope(
        controller: sessionController,
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {}),
        ],
        child: Consumer(builder: (context, ref, _) {
          container = ProviderScope.containerOf(context);
          return const SizedBox.shrink();
        }),
      ));
      final notifier = container.read(serverUrlProvider.notifier);
      await notifier.ensureApplied();

      await expectLater(notifier.setServerUrl(serverB), throwsStateError);

      expect(container.read(serverUrlProvider), serverA);
      expect(api.raw.options.baseUrl, serverA);
      expect(preferences.durable[kServerUrlKey], serverA);
      final cached = await SharedPreferences.getInstance();
      expect(cached.getString(kServerUrlKey), serverA);
      expect(await api.sessionTokenStore.readAccess(0), 'token-a');
      expect(sessionController.generation, 0);

      preferences.serverWriteFailure = 'cache-only';
      await cached.setString(kServerUrlKey, serverB);
      await notifier.ensureApplied();
      expect(container.read(serverUrlProvider), serverA);
      expect(api.raw.options.baseUrl, serverA);
      expect(sessionController.generation, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'the sign-in button handles a thrown server write without logging in',
      (tester) async {
    // Mutant: let setServerUrl's exception escape _saveServer; the button
    // reports an uncaught StateError. Continuing after the failure sends login.
    const serverA = 'http://server-a';
    const serverB = 'http://server-b';
    final preferences = FaultingPreferences(
      {kServerUrlKey: serverA},
      serverWriteFailure: 'thrown',
    );
    useFaultingPreferences(preferences);
    FlutterSecureStorage.setMockInitialValues({});
    final api = FakeApiClient(standardRoutes());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {}),
      ],
      child: localizedTestApp(const LoginScreen(debug: true, builtIn: '')),
    ));
    await tester.pumpAndSettle();

    Finder field(String label) =>
        find.ancestor(of: find.text(label), matching: find.byType(TextField));
    await tester.enterText(
        find.byKey(const ValueKey('loginServerField')), serverB);
    await tester.enterText(field('Email'), 'parent@example.test');
    await tester.enterText(field('Password'), 'twelve-chars-ok');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(api.calls('POST', '/v1/auth/login'), isEmpty);
    expect(
      find.text(
          "Couldn't save your changes. Your changes are still here — try again."),
      findsOneWidget,
    );
    expect(api.raw.options.baseUrl, serverA);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a gated server change cannot clean or advance a replacement root',
      (tester) async {
    // Mutant: sample the generation after an await or omit the post-cleanup
    // fence; the resumed server A call removes B state and advances B's root.
    const serverA = 'http://server-a';
    const serverB = 'http://server-b';
    final preferences = FaultingPreferences(
      {
        kServerUrlKey: serverA,
        kLastSessionIdentityPreferenceKey: '$serverA|parent-a|fam-a',
        'onboarding_complete': true,
        'onboarding_child_id': 'child-a',
      },
      gateRemovalKey: 'onboarding_complete',
    );
    useFaultingPreferences(preferences);
    FlutterSecureStorage.setMockInitialValues({});
    final api = FakeApiClient(standardRoutes());
    final sessionController = SessionScopeController(
      tokenStore: api.sessionTokenStore,
    );
    late ProviderContainer container;
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {}),
      ],
      child: Consumer(builder: (context, ref, _) {
        container = ProviderScope.containerOf(context);
        return const SizedBox.shrink();
      }),
    ));
    await container.read(serverUrlProvider.notifier).ensureApplied();
    final changed =
        container.read(serverUrlProvider.notifier).setServerUrl(serverB);
    for (var i = 0; i < 40 && !preferences.removalStarted.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(preferences.removalStarted.isCompleted, isTrue);

    sessionController.advance();
    await tester.pump();
    const successor = '$serverB|parent-b|fam-b';
    await recordLastSessionIdentity(successor, preferences: preferences);
    preferences.durable['onboarding_child_id'] = 'child-b';
    preferences.cache['onboarding_child_id'] = 'child-b';
    preferences.durable['alerts_seen_state_v1'] = '{"alert-b":true}';
    preferences.cache['alerts_seen_state_v1'] = '{"alert-b":true}';
    preferences.resumeRemoval.complete();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await changed;

    expect(sessionController.generation, 1);
    expect(api.raw.options.baseUrl, serverA);
    expect(preferences.durable[kServerUrlKey], serverA);
    expect(preferences.durable[kLastSessionIdentityPreferenceKey], successor);
    expect(preferences.durable['onboarding_child_id'], 'child-b');
    expect(preferences.durable['alerts_seen_state_v1'], '{"alert-b":true}');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a removal-gated identity change writes neither stale cleanup nor marker',
      (tester) async {
    // Mutant: omit the cleanup predicate or the check between cleanup and the
    // marker; resumed A cleanup removes B values or overwrites B's marker.
    final preferences = FaultingPreferences(
      {
        kServerUrlKey: 'http://testserver',
        kLastSessionIdentityPreferenceKey:
            'http://testserver|parent-old|fam-old',
        'onboarding_complete': true,
        'onboarding_child_id': 'child-old',
        'alerts_seen_state_v1': '{"alert-old":true}',
      },
      gateRemovalKey: 'onboarding_complete',
    );
    FlutterSecureStorage.setMockInitialValues({});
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
    for (var i = 0; i < 40 && !preferences.removalStarted.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(preferences.removalStarted.isCompleted, isTrue);

    sessionController.advance();
    await tester.pump();
    const successor = 'http://testserver|parent-b|fam-b';
    await recordLastSessionIdentity(successor, preferences: preferences);
    preferences.durable['onboarding_child_id'] = 'child-b';
    preferences.cache['onboarding_child_id'] = 'child-b';
    preferences.durable['alerts_seen_state_v1'] = '{"alert-b":true}';
    preferences.cache['alerts_seen_state_v1'] = '{"alert-b":true}';
    preferences.resumeRemoval.complete();
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(preferences.durable[kLastSessionIdentityPreferenceKey], successor);
    expect(preferences.durable['onboarding_child_id'], 'child-b');
    expect(preferences.durable['alerts_seen_state_v1'], '{"alert-b":true}');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final failure in ['rebind', 'advance']) {
    testWidgets(
        'failed $failure on first different-account activation keeps A identity and retry advances B in a fresh container',
        (tester) async {
      // Mutant: keep recording B before rebind/advance without restoring the
      // previous identity; retry skips the different-identity branch and runs B
      // in A's existing container at generation 0.
      const server = 'http://testserver';
      const identityA = '$server|par-1|fam-1';
      const identityB = '$server|parent-b|fam-b';
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        kServerUrlKey: server,
        kLastSessionIdentityPreferenceKey: identityA,
      });
      final store = _FaultingActivationStore();
      if (failure == 'rebind') {
        store.failRebind = true;
      } else {
        store.failAdvance = true;
      }
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/login': (_) => {
              'token': 'token-b',
              'refreshToken': 'refresh-b',
            },
        'GET /v1/family/me': (_) => emptyFamilyB(),
        'POST /v1/auth/logout': (_) => {'ok': true},
      }, tokenStore: store);
      final sessionController =
          SessionScopeController(tokenStore: store);
      var cancellations = 0;
      late ProviderContainer current;
      await tester.pumpWidget(SessionScope(
        controller: sessionController,
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            cancellations++;
          }),
        ],
        child: Consumer(builder: (context, ref, _) {
          current = ProviderScope.containerOf(context);
          ref.watch(authProvider);
          return const SizedBox.shrink();
        }),
      ));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final containerA = current;
      final prefs = await SharedPreferences.getInstance();

      final first = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await first;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(cancellations, 1, reason: failure);
      expect(containerA.read(authProvider).isAuthenticated, isFalse,
          reason: failure);
      expect(containerA.read(authProvider).parent, isNull, reason: failure);
      expect(sessionController.generation, 0, reason: failure);
      expect(identical(current, containerA), isTrue, reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityA,
          reason: failure);

      store.failRebind = false;
      store.failAdvance = false;
      final retry = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await retry;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(cancellations, 2, reason: failure);
      expect(sessionController.generation, 1, reason: failure);
      expect(identical(current, containerA), isFalse, reason: failure);
      expect(current.read(authProvider).isAuthenticated, isTrue,
          reason: failure);
      expect(current.read(authProvider).parent?.id, 'parent-b',
          reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityB,
          reason: failure);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final failure in ['rebind', 'advance']) {
    testWidgets(
        'after a failed $failure, a restarted app stays signed out or recovers B in a fresh container',
        (tester) async {
      // Mutant: leaving the identity marker at B after the partial activation;
      // a restarted app takes the same-account branch and runs B at generation 0.
      const server = 'http://testserver';
      const identityA = '$server|par-1|fam-1';
      const identityB = '$server|parent-b|fam-b';
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        kServerUrlKey: server,
        kLastSessionIdentityPreferenceKey: identityA,
      });
      final store = _FaultingActivationStore()
        ..failRebind = failure == 'rebind'
        ..failAdvance = failure == 'advance';
      final routes = <String, FakeRoute>{
        ...standardRoutes(),
        'POST /v1/auth/login': (_) => {
              'token': 'token-b',
              'refreshToken': 'refresh-b',
            },
        'GET /v1/family/me': (_) => emptyFamilyB(),
        'POST /v1/auth/logout': (_) => {'ok': true},
      };
      final api = FakeApiClient(routes, tokenStore: store);
      final sessionController = SessionScopeController(tokenStore: store);
      var cancellations = 0;
      late ProviderContainer current;
      await tester.pumpWidget(SessionScope(
        controller: sessionController,
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            cancellations++;
          }),
        ],
        child: Consumer(builder: (context, ref, _) {
          current = ProviderScope.containerOf(context);
          ref.watch(authProvider);
          return const SizedBox.shrink();
        }),
      ));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final containerA = current;
      final prefs = await SharedPreferences.getInstance();
      final first = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await first;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(cancellations, 1, reason: failure);
      expect(containerA.read(authProvider).isAuthenticated, isFalse,
          reason: failure);
      expect(sessionController.generation, 0, reason: failure);
      expect(identical(current, containerA), isTrue, reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityA,
          reason: failure);

      // Simulate a process restart: new store/controller over the same durable
      // prefs and secure storage; the failed first controller is unmounted.
      await tester.pumpWidget(const SizedBox.shrink());
      final restartedStore = SessionTokenStore();
      final restartedController =
          SessionScopeController(tokenStore: restartedStore);
      final restartedApi = FakeApiClient(routes, tokenStore: restartedStore);
      var restartedCancellations = 0;
      late ProviderContainer restartedCurrent;
      await tester.pumpWidget(SessionScope(
        controller: restartedController,
        overrides: [
          apiClientProvider.overrideWithValue(restartedApi),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            restartedCancellations++;
          }),
        ],
        child: Consumer(builder: (context, ref, _) {
          restartedCurrent = ProviderScope.containerOf(context);
          ref.watch(authProvider);
          return const SizedBox.shrink();
        }),
      ));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      if (failure == 'rebind') {
        // Identity rolled back to A, pair still at generation 0: the restarted
        // bootstrap re-enters different-identity activation and advances to 1.
        expect(restartedCancellations, 1);
        expect(restartedController.generation, 1);
        expect(restartedCurrent.read(authProvider).isAuthenticated, isTrue);
        expect(restartedCurrent.read(authProvider).parent?.id, 'parent-b');
        expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityB);
      } else {
        // Pair was rebound to generation 1 before advance threw: a generation-0
        // process cannot authenticate it and starts signed out.
        expect(restartedCancellations, 0);
        expect(restartedController.generation, 0);
        expect(restartedCurrent.read(authProvider).isAuthenticated, isFalse);
        expect(restartedCurrent.read(authProvider).parent, isNull);
        expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityA);

        final restartedInitial = restartedCurrent;
        final retry = restartedInitial
            .read(authProvider.notifier)
            .login('b@example.test', 'good-password');
        for (var i = 0; i < 40; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await retry;
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(restartedCancellations, 1);
        expect(restartedController.generation, 1);
        expect(identical(restartedCurrent, restartedInitial), isFalse);
        expect(restartedCurrent.read(authProvider).isAuthenticated, isTrue);
        expect(restartedCurrent.read(authProvider).parent?.id, 'parent-b');
        expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityB);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final failure in ['rebind', 'advance']) {
    testWidgets(
        'unmarked upgraded A: failed $failure keeps B out of the old container and retry advances in a fresh one',
        (tester) async {
      // Mutant: rolling back to a removed marker when there was no previous
      // identity lets retry take the same-account branch in A's container at gen 0.
      const server = 'http://testserver';
      const identityB = '$server|parent-b|fam-b';
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        kServerUrlKey: server,
      });
      final store = _FaultingActivationStore();
      if (failure == 'rebind') {
        store.failRebind = true;
      } else {
        store.failAdvance = true;
      }
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/login': (_) => {
              'token': 'token-b',
              'refreshToken': 'refresh-b',
            },
        'GET /v1/family/me': (_) => emptyFamilyB(),
        'POST /v1/auth/logout': (_) => {'ok': true},
      }, tokenStore: store);
      final sessionController = SessionScopeController(tokenStore: store);
      var cancellations = 0;
      late ProviderContainer current;
      await tester.pumpWidget(SessionScope(
        controller: sessionController,
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            cancellations++;
          }),
        ],
        child: Consumer(builder: (context, ref, _) {
          current = ProviderScope.containerOf(context);
          ref.watch(authProvider);
          return const SizedBox.shrink();
        }),
      ));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final containerA = current;
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), isNull);

      final first = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await first;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(cancellations, 1, reason: failure);
      expect(containerA.read(authProvider).isAuthenticated, isFalse,
          reason: failure);
      expect(containerA.read(authProvider).parent, isNull, reason: failure);
      expect(sessionController.generation, 0, reason: failure);
      expect(identical(current, containerA), isTrue, reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), isNotNull,
          reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), isNot(identityB),
          reason: failure);

      store.failRebind = false;
      store.failAdvance = false;
      final retry = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await retry;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(cancellations, 2, reason: failure);
      expect(sessionController.generation, 1, reason: failure);
      expect(identical(current, containerA), isFalse, reason: failure);
      expect(current.read(authProvider).isAuthenticated, isTrue,
          reason: failure);
      expect(current.read(authProvider).parent?.id, 'parent-b',
          reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityB,
          reason: failure);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final failure in ['pending', 'commit']) {
    testWidgets(
        'real $failure preference write failure leaves a responsive sign-in screen and retry advances in a fresh container',
        (tester) async {
      // Mutant: skipping the error state when the failed advance already
      // superseded the request leaves authProvider loading forever; identity
      // rollback without the sentinel lets retry reuse A's container at gen 0.
      const server = 'http://testserver';
      const identityA = '$server|par-1|fam-1';
      const identityB = '$server|parent-b|fam-b';
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({
        'onboarding_complete': true,
        kServerUrlKey: server,
        kLastSessionIdentityPreferenceKey: identityA,
      });
      final generationPrefs = _MemoryGenerationPreferences();
      if (failure == 'pending') {
        generationPrefs.faults.failPendingWrite = true;
      } else {
        generationPrefs.faults.failNextCommit = true;
      }
      final store = SessionTokenStore(preferences: generationPrefs);
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/login': (_) => {
              'token': 'token-b',
              'refreshToken': 'refresh-b',
            },
        'GET /v1/family/me': (_) => emptyFamilyB(),
        'POST /v1/auth/logout': (_) => {'ok': true},
      }, tokenStore: store);
      final sessionController = SessionScopeController(tokenStore: store);
      var cancellations = 0;
      await tester.pumpWidget(SessionScope(
        controller: sessionController,
        overrides: [
          apiClientProvider.overrideWithValue(api),
          sessionNotificationCleanupProvider.overrideWithValue(() async {
            cancellations++;
          }),
        ],
        child: localizedTestApp(
          const LoginScreen(debug: true, builtIn: ''),
        ),
      ));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final containerA = ProviderScope.containerOf(
          tester.element(find.byType(LoginScreen)));
      final prefs = await SharedPreferences.getInstance();
      final first = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await first;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final failedAuth = containerA.read(authProvider);
      expect(cancellations, 1, reason: failure);
      expect(failedAuth.isAuthenticated, isFalse, reason: failure);
      expect(failedAuth.parent, isNull, reason: failure);
      expect(failedAuth.loading, isFalse, reason: failure);
      expect(failedAuth.error, 'unexpected_error', reason: failure);
      expect(sessionController.generation, 1, reason: failure);
      expect(
          identical(
              ProviderScope.containerOf(
                  tester.element(find.byType(LoginScreen))),
              containerA),
          isTrue,
          reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityA,
          reason: failure);
      final signIn = find.widgetWithText(FilledButton, 'Sign in');
      expect(tester.widget<FilledButton>(signIn).onPressed, isNotNull,
          reason: '$failure must leave the sign-in action responsive');

      generationPrefs.faults.failPendingWrite = false;
      generationPrefs.faults.failNextCommit = false;
      final retry = containerA
          .read(authProvider.notifier)
          .login('b@example.test', 'good-password');
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      await retry;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }
      final containerB = ProviderScope.containerOf(
          tester.element(find.byType(LoginScreen)));
      expect(cancellations, 2, reason: failure);
      expect(identical(containerB, containerA), isFalse, reason: failure);
      expect(containerB.read(authProvider).isAuthenticated, isTrue,
          reason: failure);
      expect(containerB.read(authProvider).parent?.id, 'parent-b',
          reason: failure);
      expect(sessionController.generation, 2, reason: failure);
      expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityB,
          reason: failure);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets(
      'real commit-write failure leaves pending markers that restart recovery rolls forward signed out',
      (tester) async {
    // Mutant: leave pending=1 and committed=0 committed without roll-forward;
    // the restarted app must not stay wedged or expose B's credentials.
    const server = 'http://testserver';
    const identityA = '$server|par-1|fam-1';
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'onboarding_complete': true,
      kServerUrlKey: server,
      kLastSessionIdentityPreferenceKey: identityA,
    });
    final generationPrefs = _MemoryGenerationPreferences()
      ..faults.failNextCommit = true;
    final store = SessionTokenStore(preferences: generationPrefs);
    final api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/auth/login': (_) => {
            'token': 'token-b',
            'refreshToken': 'refresh-b',
          },
      'GET /v1/family/me': (_) => emptyFamilyB(),
      'POST /v1/auth/logout': (_) => {'ok': true},
    }, tokenStore: store);
    final sessionController = SessionScopeController(tokenStore: store);
    late ProviderContainer current;
    await tester.pumpWidget(SessionScope(
      controller: sessionController,
      overrides: [
        apiClientProvider.overrideWithValue(api),
        sessionNotificationCleanupProvider.overrideWithValue(() async {}),
      ],
      child: Consumer(builder: (context, ref, _) {
        current = ProviderScope.containerOf(context);
        ref.watch(authProvider);
        return const SizedBox.shrink();
      }),
    ));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    final first = current
        .read(authProvider.notifier)
        .login('b@example.test', 'good-password');
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await first;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(current.read(authProvider).loading, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(kLastSessionIdentityPreferenceKey), identityA);
    expect(generationPrefs.entries[kSessionGenerationPendingPreferenceKey], 1);
    expect(generationPrefs.entries[kSessionGenerationPreferenceKey], isNull);
    await tester.pumpWidget(const SizedBox.shrink());

    final restartedStore = SessionTokenStore(preferences: generationPrefs);
    await parent.restoreStartupSession(
      restartedStore,
      cancelNotifications: () async {},
    );
    expect(restartedStore.generation, 1);
    expect(generationPrefs.entries[kSessionGenerationPreferenceKey], 1);
    expect(generationPrefs.entries[kSessionGenerationPendingPreferenceKey], 1);
    expect(await restartedStore.readAccess(1), isNull);
    expect(await restartedStore.readRefresh(1), isNull);
  });
}
