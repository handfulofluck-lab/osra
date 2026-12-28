import 'dart:convert';

import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/main.dart' as parent;
import 'package:familyshield_parent/push/notification_history.dart';
import 'package:familyshield_parent/push/notification_tap.dart';
import 'package:familyshield_parent/widgets/error_retry_view.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemoryGenerationPreferences implements SharedPreferencesAsync {
  _MemoryGenerationPreferences(Map<String, int> entries)
      : entries = {...entries};

  final Map<String, Object?> entries;

  @override
  Future<int?> getInt(String key) async => entries[key] as int?;

  @override
  Future<void> setInt(String key, int value) async => entries[key] = value;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> flush(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    notificationTapController.clear();
  });

  testWidgets(
      'failed main startup registers neither local taps nor push alerts',
      (tester) async {
    // Mutant: register either notification path before restore succeeds; the
    // rejected session still acquires process-global notification callbacks.
    SharedPreferences.setMockInitialValues({
      kSessionGenerationPreferenceKey: 0,
      kSessionGenerationPendingPreferenceKey: 2,
    });
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const localChannel =
        MethodChannel('dexterous.com/flutter/local_notifications');
    const firebaseChannel =
        'dev.flutter.pigeon.FirebaseCoreHostApi.initializeCore';
    var localRegistrationCalls = 0;
    var firebaseRegistrationCalls = 0;
    messenger.setMockMethodCallHandler(localChannel, (call) async {
      if (call.method == 'initialize' ||
          call.method == 'getNotificationAppLaunchDetails') {
        localRegistrationCalls++;
      }
      throw PlatformException(code: 'unavailable');
    });
    messenger.setMockMessageHandler(firebaseChannel, (message) async {
      firebaseRegistrationCalls++;
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(localChannel, null);
      messenger.setMockMessageHandler(firebaseChannel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    await parent.main();
    await flush(tester);

    expect(find.byType(ErrorRetryView), findsOneWidget);
    expect(localRegistrationCalls, 0);
    expect(firebaseRegistrationCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  test('cold-start recovery commits once and a second restart stays strict',
      () async {
    // Mutant: reject pending=committed+1 forever, or commit before cleanup;
    // the first restart either cannot start or leaks A's local presentation.
    final generation = _MemoryGenerationPreferences({
      kSessionGenerationPreferenceKey: 0,
      kSessionGenerationPendingPreferenceKey: 1,
    });
    SharedPreferences.setMockInitialValues({
      'onboarding_child_id': 'child-a',
      'alerts_seen_state_v1': '{"alert-a":true}',
      'push.shownAlertIds': <String>['alert-a'],
      'push.presented.alert-a': 1,
      'theme_mode': 'dark',
    });
    final store = SessionTokenStore(preferences: generation);
    await store.writeSession(0, 'token-a', 'refresh-a');
    notificationTapController.recordTap('alert-a');

    await expectLater(store.restore(), throwsStateError);
    await parent.restoreStartupSession(
      store,
      cancelNotifications: () async {},
    );

    expect(store.generation, 1);
    expect(generation.entries[kSessionGenerationPreferenceKey], 1);
    expect(generation.entries[kSessionGenerationPendingPreferenceKey], 1);
    expect(await store.readAccess(1), isNull);
    expect(await store.readRefresh(1), isNull);
    expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
    expect(await const FlutterSecureStorage().read(key: 'refresh'), isNull);
    final raw =
        await const FlutterSecureStorage().read(key: 'parent_session_pair_v1');
    final pair = jsonDecode(raw!) as Map<String, dynamic>;
    expect(pair['access'], isNull);
    expect(pair['refresh'], isNull);
    expect(notificationTapController.pendingDestination, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('onboarding_child_id'), isNull);
    expect(prefs.getString('alerts_seen_state_v1'), isNull);
    expect(prefs.getStringList('push.shownAlertIds'), isNull);
    expect(
      prefs.getKeys().where((key) => key.startsWith('push.presented.')),
      isEmpty,
    );
    expect(await NotificationHistory().read({'alert-a'}), isEmpty);
    expect(prefs.getString('theme_mode'), 'dark');

    final restarted = SessionTokenStore(preferences: generation);
    var cleanups = 0;
    await parent.restoreStartupSession(
      restarted,
      clearAccountState: () async {
        cleanups++;
        await clearDifferentIdentityState();
      },
      cancelNotifications: () async {},
    );

    expect(restarted.generation, 1);
    expect(cleanups, 0);
    expect(generation.entries[kSessionGenerationPreferenceKey], 1);
    expect(generation.entries[kSessionGenerationPendingPreferenceKey], 1);
    expect(notificationTapController.pendingDestination, isNull);
    expect(
      prefs.getKeys().where((key) => key.startsWith('push.presented.')),
      isEmpty,
    );
  });

  testWidgets(
      'failed cleanup renders Retry and a later retry starts signed out',
      (tester) async {
    // Mutant: show the authenticated app after a rejected cleanup, or disable
    // Retry; A's credentials/account state survive into the next root.
    final generation = _MemoryGenerationPreferences({
      kSessionGenerationPreferenceKey: 0,
      kSessionGenerationPendingPreferenceKey: 1,
    });
    SharedPreferences.setMockInitialValues({
      'onboarding_child_id': 'child-a',
      'push.presented.alert-a': 1,
    });
    final store = SessionTokenStore(preferences: generation);
    await store.writeSession(0, 'token-a', 'refresh-a');
    notificationTapController.recordTap('alert-a');
    final controller = SessionScopeController(tokenStore: store);
    addTearDown(controller.dispose);
    var failCleanup = true;
    var cleanupCalls = 0;
    var authenticatedWork = 0;

    await tester.pumpWidget(parent.ParentStartup(
      controller: controller,
      restore: () => parent.restoreStartupSession(
        store,
        clearAccountState: () async {
          cleanupCalls++;
          if (failCleanup) throw StateError('cleanup failed');
          await clearDifferentIdentityState();
        },
        cancelNotifications: () async {},
      ),
      onReady: () => authenticatedWork++,
      child: const Directionality(
        textDirection: TextDirection.ltr,
        child: Text('neutral signed-out child'),
      ),
    ));
    await flush(tester);

    expect(find.byType(ErrorRetryView), findsOneWidget);
    expect(find.text('neutral signed-out child'), findsNothing);
    expect(authenticatedWork, 0);
    expect(cleanupCalls, 1);
    expect(store.generation, 0);
    expect(generation.entries[kSessionGenerationPreferenceKey], 0);
    expect(generation.entries[kSessionGenerationPendingPreferenceKey], 1);
    expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
    expect(await const FlutterSecureStorage().read(key: 'refresh'), isNull);
    final raw =
        await const FlutterSecureStorage().read(key: 'parent_session_pair_v1');
    final pair = jsonDecode(raw!) as Map<String, dynamic>;
    expect(pair['access'], isNull);
    expect(pair['refresh'], isNull);

    failCleanup = false;
    await tester.tap(find.text('Retry'));
    await flush(tester);

    expect(find.byType(ErrorRetryView), findsNothing);
    expect(find.text('neutral signed-out child'), findsOneWidget);
    expect(authenticatedWork, 1);
    expect(cleanupCalls, 2);
    expect(store.generation, 1);
    expect(generation.entries[kSessionGenerationPreferenceKey], 1);
    expect(generation.entries[kSessionGenerationPendingPreferenceKey], 1);
    expect(notificationTapController.pendingDestination, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('onboarding_child_id'), isNull);
    expect(
      prefs.getKeys().where((key) => key.startsWith('push.presented.')),
      isEmpty,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('failed notification cancellation renders Retry and blocks recovery',
      (tester) async {
    // Mutant: swallow or stop awaiting cancellation, allowing committed state
    // and the first session frame after delivered notifications were not removed.
    final generation = _MemoryGenerationPreferences({
      kSessionGenerationPreferenceKey: 0,
      kSessionGenerationPendingPreferenceKey: 1,
    });
    final store = SessionTokenStore(preferences: generation);
    final controller = SessionScopeController(tokenStore: store);
    addTearDown(controller.dispose);
    var readyCalls = 0;

    await tester.pumpWidget(parent.ParentStartup(
      controller: controller,
      restore: () => parent.restoreStartupSession(
        store,
        cancelNotifications: () async =>
            throw StateError('notification cancellation failed'),
      ),
      onReady: () => readyCalls++,
      child: const Text('must not mount'),
    ));
    await flush(tester);

    expect(find.byType(ErrorRetryView), findsOneWidget);
    expect(readyCalls, 0);
    expect(store.generation, 0);
    expect(generation.entries[kSessionGenerationPreferenceKey], 0);
    expect(generation.entries[kSessionGenerationPendingPreferenceKey], 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  final invalidMarkers = <String, Map<String, int>>{
    'negative committed': {
      kSessionGenerationPreferenceKey: -1,
      kSessionGenerationPendingPreferenceKey: 0,
    },
    'negative pending': {
      kSessionGenerationPreferenceKey: 0,
      kSessionGenerationPendingPreferenceKey: -1,
    },
    'pending behind committed': {
      kSessionGenerationPreferenceKey: 2,
      kSessionGenerationPendingPreferenceKey: 1,
    },
    'pending more than one ahead': {
      kSessionGenerationPreferenceKey: 0,
      kSessionGenerationPendingPreferenceKey: 2,
    },
  };
  for (final entry in invalidMarkers.entries) {
    testWidgets('${entry.key} renders Retry without cleanup or app work',
        (tester) async {
      // Mutant: clamp or accept invalid markers and run cleanup; corrupt state
      // becomes an authenticated root instead of a recoverable safe surface.
      final generation = _MemoryGenerationPreferences(entry.value);
      final original = Map<String, Object?>.of(generation.entries);
      final store = SessionTokenStore(preferences: generation);
      final controller = SessionScopeController(tokenStore: store);
      var cleanupCalls = 0;
      var authenticatedWork = 0;

      await tester.pumpWidget(parent.ParentStartup(
        controller: controller,
        restore: () => parent.restoreStartupSession(
          store,
          clearAccountState: () async => cleanupCalls++,
          cancelNotifications: () async {},
        ),
        onReady: () => authenticatedWork++,
        child: const Text('authenticated child'),
      ));
      await flush(tester);

      expect(find.byType(ErrorRetryView), findsOneWidget);
      expect(find.text('authenticated child'), findsNothing);
      expect(cleanupCalls, 0);
      expect(authenticatedWork, 0);
      expect(generation.entries, original);
      await expectLater(store.restore(), throwsStateError);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    });
  }
}
