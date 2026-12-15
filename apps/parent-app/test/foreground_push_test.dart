import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/providers/notification_levels_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/foreground_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/push/notification_tap.dart';

/// #1028: Foreground push handling in the Parent app — shares the exact
/// `toVisible -> LocalNotifier.show -> writeShown` pipeline and cross-handler
/// [AlertPresentationClaimer] with the background handler, selects a single
/// presenter on iOS when the server sends a visible APNs alert, routes native
/// notification taps to `/alerts/:id`, and obeys the #317 three-shape rule.
Alert _alert(
  String id, {
  String at = '2026-11-24T09:00:00.000Z',
  String category = 'social_concern',
}) =>
    Alert.fromJson({
      'id': id,
      'severity': 'warning',
      'category': category,
      'title': 'Social concern in WhatsApp',
      'body': 'Flagged message',
      'metadata': const <String, dynamic>{'app': 'whatsapp'},
      'createdAt': at,
      'acknowledged': false,
    });

class _RecordingNotifier implements LocalNotifier {
  final List<VisibleAlert> shown = [];

  @override
  Future<void> show(VisibleAlert alert) async => shown.add(alert);

  @override
  Future<void> dismiss(VisibleAlert alert) async {}
}

class _FlakyNotifier implements LocalNotifier {
  final List<VisibleAlert> shown = [];
  bool shouldFail = true;

  @override
  Future<void> show(VisibleAlert alert) async {
    if (shouldFail) throw StateError('post failed');
    shown.add(alert);
  }

  @override
  Future<void> dismiss(VisibleAlert alert) async {}
}

class _GatedGenerationReadStore extends InMemorySharedPreferencesStore {
  _GatedGenerationReadStore.withData(super.data) : super.withData();

  final readStarted = Completer<void>();
  final resumeRead = Completer<void>();
  var _gateNextRead = false;

  void gateNextRead() => _gateNextRead = true;

  @override
  Future<Map<String, Object>> getAll() async {
    if (_gateNextRead) {
      _gateNextRead = false;
      readStarted.complete();
      await resumeRead.future;
    }
    return super.getAll();
  }
}

VisibleAlert _toVisible(Alert a) => VisibleAlert(
    alertId: a.id, title: 'title:${a.category}', body: 'generic:${a.id}');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ForegroundPushBridge & cross-handler claim dedupe (#1028)', () {
    test(
        'a foreground message shows once via toVisible -> LocalNotifier.show and persists shown id',
        () async {
      // Mutant: omitting writeShown or skipping notifier.show in foreground wakes breaks this test.
      final notifier = _RecordingNotifier();
      final shownStore = <String>{};
      final claimer = AlertPresentationClaimer();
      final page = [_alert('alert-fg-1')];

      BackgroundAlertWake makeWake() => BackgroundAlertWake(
            readJwt: () async => 'jwt-token',
            fetchAlerts: (_) async => AlertFetchOk(page),
            notifier: notifier,
            readShown: (_) async => Set<String>.from(shownStore),
            writeShown: (ids) async {
              shownStore.addAll(ids);
            },
            toVisible: _toVisible,
            claimer: claimer,
          );

      final bridge = ForegroundPushBridge(runWake: () => makeWake().run());

      expect(await bridge.handleMessage(), WakeOutcome.shown);
      expect(notifier.shown.map((v) => v.alertId), ['alert-fg-1']);
      expect(notifier.shown.single.title, 'title:social_concern');
      expect(shownStore, {'alert-fg-1'});

      // Same foreground alert arriving again is deduped.
      expect(await bridge.handleMessage(), WakeOutcome.nothingNew);
      expect(notifier.shown.length, 1);
    });

    test(
        'overlapping background wake and foreground wake held at readShown present once (Finding 1)',
        () async {
      // Mutant: removing AlertPresentationClaimer.tryClaim lets both handlers read an empty shownStore
      // and both call notifier.show, producing 2 notifications instead of 1.
      final notifier = _RecordingNotifier();
      final shownStore = <String>{};
      final claimer = AlertPresentationClaimer();
      final page = [_alert('alert-overlap-1')];

      var readCount = 0;
      final bothRead = Completer<void>();
      final releaseBoth = Completer<void>();

      BackgroundAlertWake makeWake() => BackgroundAlertWake(
            readJwt: () async => 'jwt-token',
            fetchAlerts: (_) async => AlertFetchOk(page),
            notifier: notifier,
            readShown: (_) async {
              final snapshot = Set<String>.from(shownStore);
              readCount++;
              if (readCount <= 2) {
                if (readCount == 2 && !bothRead.isCompleted) {
                  bothRead.complete();
                }
                await releaseBoth.future;
              }
              return snapshot;
            },
            writeShown: (ids) async {
              shownStore.addAll(ids);
            },
            toVisible: _toVisible,
            claimer: claimer,
          );

      final bgFuture = makeWake().run();
      final fgBridge = ForegroundPushBridge(runWake: () => makeWake().run());
      final fgFuture = fgBridge.handleMessage();

      await bothRead.future;
      releaseBoth.complete();

      final outcomes = await Future.wait([bgFuture, fgFuture]);
      expect(outcomes.where((o) => o == WakeOutcome.shown).length, 1);
      expect(outcomes.where((o) => o == WakeOutcome.nothingNew).length, 1);
      expect(notifier.shown.map((v) => v.alertId), ['alert-overlap-1']);
    });

    test(
        'a delayed wake rechecks an alert after the first presenter releases it',
        () async {
      // A claim alone is insufficient after the faster wake has saved the ID and released it.
      final notifier = _RecordingNotifier();
      final stored = <String>{};
      final claimer = AlertPresentationClaimer();
      final startedSlowRead = Completer<void>();
      final finishSlowRead = Completer<WakeNotificationLevels>();
      BackgroundAlertWake wake({bool delayed = false}) => BackgroundAlertWake(
            readJwt: () async => 'synthetic-session',
            fetchAlerts: (_) async => AlertFetchOk([_alert('same-alert')]),
            notifier: notifier,
            readShown: (_) async => {...stored},
            writeShown: (ids) async => stored.addAll(ids),
            toVisible: _toVisible,
            claimer: claimer,
            readLevels: delayed
                ? (_) {
                    startedSlowRead.complete();
                    return finishSlowRead.future;
                  }
                : null,
          );

      final slow = wake(delayed: true).run();
      await startedSlowRead.future;
      expect(await wake().run(), WakeOutcome.shown);
      finishSlowRead.complete(WakeNotificationLevels.none);

      expect(await slow, WakeOutcome.nothingNew);
      expect(notifier.shown.map((item) => item.alertId), ['same-alert']);
    });

    test(
        'failed presentation releases claim and allows the next wake to retry and show once',
        () async {
      // Mutant: failing to call claimer.releaseAll on notifier.show error permanently blocks retry.
      final notifier = _FlakyNotifier();
      final shownStore = <String>{};
      final claimer = AlertPresentationClaimer();
      final page = [_alert('alert-retry-1')];

      BackgroundAlertWake makeWake() => BackgroundAlertWake(
            readJwt: () async => 'jwt-token',
            fetchAlerts: (_) async => AlertFetchOk(page),
            notifier: notifier,
            readShown: (_) async => Set<String>.from(shownStore),
            writeShown: (ids) async {
              shownStore.addAll(ids);
            },
            toVisible: _toVisible,
            claimer: claimer,
          );

      // First attempt fails -> claim released, nothing written.
      expect(await makeWake().run(), WakeOutcome.failed);
      expect(notifier.shown, isEmpty);
      expect(shownStore, isEmpty);

      // Next attempt succeeds -> shown once and persisted.
      notifier.shouldFail = false;
      final bridge = ForegroundPushBridge(runWake: () => makeWake().run());
      expect(await bridge.handleMessage(), WakeOutcome.shown);
      expect(notifier.shown.map((v) => v.alertId), ['alert-retry-1']);
      expect(shownStore, {'alert-retry-1'});
    });
  });

  group('Single presenter on iOS & native tap routing (Finding 2, #1028)', () {
    test(
        'iOS with native foreground presentation skips local show for visible APNs alert and records id',
        () async {
      // Mutant: always calling runWake() on iOS even when hasNotificationPayload == true causes
      // double banners and double sound on iPhone.
      var wakeCalls = 0;
      final markedIds = <String>[];
      final bridge = ForegroundPushBridge(
        runWake: () async {
          wakeCalls++;
          return WakeOutcome.shown;
        },
        isApplePlatform: true,
        nativeForegroundPresentationEnabled: true,
        markAlertIdShown: (id) async => markedIds.add(id),
      );

      final outcome = await bridge.handleMessage(
        hasNotificationPayload: true,
        data: const {'alertId': 'alert-ios-1'},
      );

      expect(outcome, WakeOutcome.shown);
      expect(wakeCalls, 0);
      expect(markedIds, ['alert-ios-1']);
    });

    test('iOS grouped native wake avoids a second local presenter', () async {
      var wakeCalls = 0;
      final bridge = ForegroundPushBridge(
        runWake: () async {
          wakeCalls++;
          return WakeOutcome.shown;
        },
        isApplePlatform: true,
        nativeForegroundPresentationEnabled: true,
      );

      final outcome =
          await bridge.handleMessage(data: const {'w': '1', 'g': '1'});

      expect(outcome, WakeOutcome.shown);
      expect(wakeCalls, 0);
    });

    test(
        'a delayed native presentation cannot record A under successor generation B',
        () async {
      // Mutant: an unbound NotificationHistory samples B after the queued native
      // presentation and creates push.presented.g2.alert-native-a.
      SharedPreferences.setMockInitialValues({
        kSessionGenerationPreferenceKey: 1,
        kSessionGenerationPendingPreferenceKey: 1,
      });
      final firstWakeStarted = Completer<void>();
      final finishFirstWake = Completer<WakeOutcome>();
      var authoritativeGeneration = 1;
      final bridge = ForegroundPushBridge(
        runWake: () {
          if (!firstWakeStarted.isCompleted) firstWakeStarted.complete();
          return finishFirstWake.future;
        },
        isApplePlatform: true,
        nativeForegroundPresentationEnabled: true,
        readSessionGeneration: () => authoritativeGeneration,
      );

      final first = bridge.handleMessage();
      await firstWakeStarted.future;
      final native = bridge.handleMessage(
        hasNotificationPayload: true,
        data: const {'alertId': 'alert-native-a'},
      );
      await pumpEventQueue();

      final prefs = await SharedPreferences.getInstance();
      authoritativeGeneration = 2;
      await prefs.setInt(kSessionGenerationPreferenceKey, 2);
      await prefs.setInt(kSessionGenerationPendingPreferenceKey, 2);
      finishFirstWake.complete(WakeOutcome.shown);
      expect(await first, WakeOutcome.shown);
      final nativeOutcome = await native;
      await prefs.reload();

      expect(
        prefs.getKeys(),
        isNot(contains('push.presented.g2.alert-native-a')),
      );
      expect(nativeOutcome, WakeOutcome.superseded);
    });

    test('a gated initial durable read cannot select B for A’s native alert',
        () async {
      // Mutant: defer generation selection to an async durable read that resolves
      // after A→B and permits push.presented.g2.alert-native-a.
      final store = _GatedGenerationReadStore.withData({
        'flutter.$kSessionGenerationPreferenceKey': 1,
        'flutter.$kSessionGenerationPendingPreferenceKey': 1,
      });
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = null);
      var authoritativeGeneration = 1;
      final bridge = ForegroundPushBridge(
        runWake: () async => WakeOutcome.nothingNew,
        isApplePlatform: true,
        nativeForegroundPresentationEnabled: true,
        readSessionGeneration: () => authoritativeGeneration,
      );

      final prefs = await SharedPreferences.getInstance();
      store.gateNextRead();
      final native = bridge.handleMessage(
        hasNotificationPayload: true,
        data: const {'alertId': 'alert-native-a'},
      );
      await store.readStarted.future;
      authoritativeGeneration = 2;
      await prefs.setInt(kSessionGenerationPreferenceKey, 2);
      await prefs.setInt(kSessionGenerationPendingPreferenceKey, 2);
      store.resumeRead.complete();
      final outcome = await native;

      expect(
        await SharedPreferencesAsync().getKeys(),
        isNot(contains('push.presented.g2.alert-native-a')),
      );
      expect(outcome, WakeOutcome.superseded);
    });

    test('the default native writer records a same-generation alert', () async {
      SharedPreferences.setMockInitialValues({
        kSessionGenerationPreferenceKey: 1,
        kSessionGenerationPendingPreferenceKey: 1,
      });
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      addTearDown(() => SharedPreferencesAsyncPlatform.instance = null);
      final bridge = ForegroundPushBridge(
        runWake: () async => WakeOutcome.nothingNew,
        isApplePlatform: true,
        nativeForegroundPresentationEnabled: true,
        readSessionGeneration: () => 1,
      );

      final outcome = await bridge.handleMessage(
        hasNotificationPayload: true,
        data: const {'alertId': 'alert-native-current'},
      );

      expect(outcome, WakeOutcome.shown);
      expect(
        await SharedPreferencesAsync().getKeys(),
        contains('push.presented.g1.alert-native-current'),
      );
    });

    test(
        'iOS data-only foreground push (no APNs alert) still uses local presenter',
        () async {
      // Mutant: suppressing all iOS foreground pushes would drop data-only wakes.
      var wakeCalls = 0;
      final bridge = ForegroundPushBridge(
        runWake: () async {
          wakeCalls++;
          return WakeOutcome.shown;
        },
        isApplePlatform: true,
        nativeForegroundPresentationEnabled: true,
      );

      final outcome = await bridge.handleMessage(hasNotificationPayload: false);
      expect(outcome, WakeOutcome.shown);
      expect(wakeCalls, 1);
    });

    test(
        'Android always uses local presenter in foreground even when notification payload is present',
        () async {
      // Mutant: suppressing local show on Android when notification != null leaves foreground silent on Android.
      var wakeCalls = 0;
      final bridge = ForegroundPushBridge(
        runWake: () async {
          wakeCalls++;
          return WakeOutcome.shown;
        },
        isApplePlatform: false,
        nativeForegroundPresentationEnabled: false,
      );

      final outcome = await bridge.handleMessage(hasNotificationPayload: true);
      expect(outcome, WakeOutcome.shown);
      expect(wakeCalls, 1);
    });

    test(
        'tapping a native APNs/FCM notification routes alertId to NotificationTapController',
        () async {
      // Mutant: omitting onMessageOpenedApp / getInitialMessage leaves native banner taps unopened.
      final tapController = NotificationTapController();
      final openedController = StreamController<Map<String, dynamic>>();
      final fgController = StreamController<String>();
      addTearDown(() async {
        await openedController.close();
        await fgController.close();
      });

      final sub = await enablePushAlerts<String>(
        ensureFirebaseInitialized: () async {},
        registerBackgroundHandler: () {},
        configureForegroundPresentation: () async {},
        foregroundMessages: fgController.stream,
        openedMessageData: openedController.stream,
        readInitialMessageData: () async => null,
        isApplePlatform: true,
        hasNotificationPayload: (_) => true,
        extractData: (_) => const {'alertId': 'alert-ios-fg'},
        markAlertIdShown: (_) async {},
        tapController: tapController,
        fetchAlertsForTap: () async => [_alert('alert-ios-tap-1')],
        runWake: () async => WakeOutcome.nothingNew,
      );
      addTearDown(() async => sub?.cancel());

      openedController.add(const {'alertId': 'alert-ios-tap-1'});
      await Future<void>.delayed(Duration.zero);
      expect(tapController.consumePendingAlertId(), 'alert-ios-tap-1');
    });

    test(
        'shipping generic wake payload {w: "1"} routes synchronously to /alerts (never null)',
        () {
      // Mutant: requiring data['alertId'] in recordFcmNotificationTap leaves pendingDestination null
      // for the shipping server wake payload (`services/api/src/lib/push/notify.ts`: { w: "1" }).
      final tapController = NotificationTapController();
      recordFcmNotificationTap(const {'w': '1'}, tapController);
      expect(tapController.pendingDestination, '/alerts');
      expect(
        resolveNotificationAlertRedirect(
          authenticated: true,
          onboardingComplete: true,
          onboardingStep: OnboardingStep.none,
          controller: tapController,
        ),
        '/alerts',
      );
      expect(tapController.pendingDestination, isNull);
    });

    test(
        'warm tap with shipping generic wake {w: "1"} opens /alerts/:id when 1 unacked, /alerts when ambiguous',
        () async {
      // Mutant: skipping authenticated alerts fetch or failing to fall back to /alerts on 2+ unacked alerts
      // either opens null or guesses the wrong alert card.
      final tapController = NotificationTapController();
      final openedController = StreamController<Map<String, dynamic>>();
      final fgController = StreamController<String>();
      addTearDown(() async {
        await openedController.close();
        await fgController.close();
      });

      var fetched = <Alert>[_alert('only-unacked-1')];
      final sub = await enablePushAlerts<String>(
        ensureFirebaseInitialized: () async {},
        registerBackgroundHandler: () {},
        configureForegroundPresentation: () async {},
        foregroundMessages: fgController.stream,
        openedMessageData: openedController.stream,
        readInitialMessageData: () async => null,
        isApplePlatform: true,
        tapController: tapController,
        fetchAlertsForTap: () async => fetched,
        runWake: () async => WakeOutcome.nothingNew,
      );
      addTearDown(() async => sub?.cancel());

      // Single unambiguous unacknowledged alert -> opens /alerts/:id
      openedController.add(const {'w': '1'});
      await Future<void>.delayed(Duration.zero);
      expect(
          tapController.consumePendingDestination(), '/alerts/only-unacked-1');

      // Ambiguous (2 unacknowledged alerts) -> opens /alerts so parent picks the right card
      fetched = [_alert('unacked-a'), _alert('unacked-b')];
      openedController.add(const {'w': '1'});
      await Future<void>.delayed(Duration.zero);
      expect(tapController.consumePendingDestination(), '/alerts');
    });

    test('an FCM alert id must belong to the current account', () async {
      final tapController = NotificationTapController();
      await handleFcmNotificationTap(
        const {'alertId': 'alert-a'},
        controller: tapController,
        fetchAlerts: () async => [_alert('alert-b')],
      );
      expect(tapController.pendingDestination, isNull);
      await handleFcmNotificationTap(
        const {'alertId': 'alert-b'},
        controller: tapController,
        fetchAlerts: () async => [_alert('alert-b')],
      );
      expect(tapController.pendingDestination, '/alerts/alert-b');
    });

    test(
        'a synchronous FCM tap without an account snapshot opens only the alerts feed',
        () {
      // Mutant: recordTap(alertId) here bypasses the authenticated snapshot requirement.
      final tapController = NotificationTapController();
      recordFcmNotificationTap(
          const {'alertId': 'unvalidated-alert'}, tapController);
      expect(tapController.pendingDestination, '/alerts');
    });

    test(
        'an FCM alert id with a null account snapshot opens only the alerts feed',
        () async {
      // Mutant: treating an unavailable snapshot as validation routes directly to an untrusted id.
      final tapController = NotificationTapController();
      await handleFcmNotificationTap(
        const {'alertId': 'unvalidated-alert'},
        controller: tapController,
        fetchAlerts: () async => null,
      );
      expect(tapController.pendingDestination, '/alerts');
    });

    test(
        'an FCM alert id with a failed account snapshot opens only the alerts feed',
        () async {
      final tapController = NotificationTapController();
      await handleFcmNotificationTap(
        const {'alertId': 'unvalidated-alert'},
        controller: tapController,
        fetchAlerts: () async => throw StateError('unauthorized'),
      );
      expect(tapController.pendingDestination, '/alerts');
    });

    test('local payloads use the durable generation, not a process epoch',
        () async {
      // Mutants: encoding notificationTapController.epoch or comparing against it after reconstruction.
      SharedPreferences.setMockInitialValues(
          {kSessionGenerationPreferenceKey: 7});
      final firstProcess = NotificationTapController();
      firstProcess.clear();
      firstProcess.recordLocalTap('v1:7:alert-a');
      await Future<void>.delayed(Duration.zero);
      expect(firstProcess.pendingDestination, '/alerts/alert-a');

      final reconstructed = NotificationTapController();
      reconstructed.clear();
      reconstructed.clear();
      reconstructed.recordLocalTap('v1:7:alert-restarted');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, '/alerts/alert-restarted');

      reconstructed.recordLocalTap('v1:8:other-generation');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, '/alerts/alert-restarted');
      reconstructed.recordLocalTap('alert-untagged-legacy');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, '/alerts/alert-restarted');
    });

    test('local taps reject pending or restored-stale generation records',
        () async {
      // Mutant: read only the committed integer; an old payload remains valid
      // while generation 8 is still pending or its commit failed.
      SharedPreferences.setMockInitialValues({
        kSessionGenerationPreferenceKey: 7,
        kSessionGenerationPendingPreferenceKey: 8,
      });
      final reconstructed = NotificationTapController();

      reconstructed.recordLocalTap('v1:7:stale-after-reconstruction');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, isNull);

      reconstructed.recordLocalTap('v1:8:uncommitted-generation');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, isNull);
    });

    group('split legacy writer and async generation stores', () {
      setUp(() {
        SharedPreferences.setMockInitialValues({});
        SharedPreferencesAsyncPlatform.instance =
            InMemorySharedPreferencesAsync.empty();
      });

      tearDown(() {
        SharedPreferencesAsyncPlatform.instance = null;
      });

      test('tap sees writer generation 1 with an empty async store', () async {
        final writer = SessionTokenStore();
        await writer.restore();
        await writer.advanceGeneration();

        expect(await readNotificationSessionGeneration(), 1);
        final tap = NotificationTapController();
        tap.recordLocalTap('v1:1:alert-writer-1');
        await pumpEventQueue();
        expect(tap.pendingDestination, '/alerts/alert-writer-1');
      });

      test('tap rejects pending-only generation state', () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(kSessionGenerationPendingPreferenceKey, 1);

        expect(await readNotificationSessionGeneration(), isNull);
        final tap = NotificationTapController();
        tap.recordLocalTap('v1:1:uncommitted-alert');
        await pumpEventQueue();
        expect(tap.pendingDestination, isNull);
      });

      for (final staleAsyncGeneration in <int?>[null, 7]) {
        test(
            'committed generation 1 accepts taps (stale async=$staleAsyncGeneration)',
            () async {
          SharedPreferencesAsyncPlatform.instance = staleAsyncGeneration == null
              ? InMemorySharedPreferencesAsync.empty()
              : InMemorySharedPreferencesAsync.withData({
                  kSessionGenerationPreferenceKey: staleAsyncGeneration,
                });
          final writer = SessionTokenStore();
          await writer.restore();
          await writer.advanceGeneration();

          final tap = NotificationTapController();
          tap.recordLocalTap('v1:1:committed-alert');
          await pumpEventQueue();
          expect(tap.pendingDestination, '/alerts/committed-alert');
        });
      }
    });

    test('local notification production captures the durable generation',
        () async {
      // Mutant: taking the payload tag from the process-global tap controller emits v1:0 here.
      SharedPreferences.setMockInitialValues(
          {kSessionGenerationPreferenceKey: 7});
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      const channel =
          MethodChannel('dexterous.com/flutter/local_notifications');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final posts = <Map<Object?, Object?>>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'show') {
          posts.add(Map<Object?, Object?>.from(call.arguments as Map));
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
      });

      await FlutterLocalNotifier().show(
        const VisibleAlert(alertId: 'alert-a', title: 'Alert', body: 'Generic'),
      );

      expect(posts.single['payload'], 'v1:7:alert-a');
    });

    test(
        'a delayed notification resolution cannot repopulate a cleared session queue',
        () async {
      for (final fails in [false, true]) {
        final tapController = NotificationTapController();
        final fetched = Completer<List<Alert>?>();
        final pending = handleFcmNotificationTap(
          const {'w': '1'},
          controller: tapController,
          fetchAlerts: () => fetched.future,
        );
        await Future<void>.delayed(Duration.zero);
        tapController.clear();
        if (fails) {
          fetched.completeError(StateError('late refusal'));
        } else {
          fetched.complete([_alert('late-account-a')]);
        }
        await pending;
        expect(tapController.pendingDestination, isNull,
            reason: 'fails=$fails');
      }
    });

    test(
        'cold tap with shipping generic wake {w: "1"} survives auth gate and opens /alerts after sign-in',
        () async {
      // Mutant: dropping getInitialMessage generic wake or consuming before auth loses the cold-start tap.
      final tapController = NotificationTapController();
      final fgController = StreamController<String>();
      addTearDown(fgController.close);

      final sub = await enablePushAlerts<String>(
        ensureFirebaseInitialized: () async {},
        registerBackgroundHandler: () {},
        configureForegroundPresentation: () async {},
        foregroundMessages: fgController.stream,
        openedMessageData: const Stream.empty(),
        readInitialMessageData: () async => const {'w': '1'},
        isApplePlatform: true,
        tapController: tapController,
        // Signed out during cold start: authenticated fetch returns null.
        fetchAlertsForTap: () async => null,
        runWake: () async => WakeOutcome.nothingNew,
      );
      addTearDown(() async => sub?.cancel());

      await Future<void>.delayed(Duration.zero);
      // Auth gate holds the destination until authenticated.
      expect(
        resolveNotificationAlertRedirect(
          authenticated: false,
          onboardingComplete: true,
          onboardingStep: OnboardingStep.none,
          controller: tapController,
        ),
        isNull,
      );
      expect(tapController.pendingDestination, '/alerts');

      // Once signed in, GoRouter redirect consumes /alerts.
      expect(
        resolveNotificationAlertRedirect(
          authenticated: true,
          onboardingComplete: true,
          onboardingStep: OnboardingStep.none,
          controller: tapController,
        ),
        '/alerts',
      );
      expect(tapController.pendingDestination, isNull);
    });

    test(
        'cold tap with shipping generic wake {w: "1"} when signed in resolves single unacked alert to /alerts/:id',
        () async {
      // Mutant: ignoring fetchAlertsForTap on getInitialMessage opens /alerts even when 1 alert is unambiguous.
      final tapController = NotificationTapController();
      final fgController = StreamController<String>();
      addTearDown(fgController.close);

      final sub = await enablePushAlerts<String>(
        ensureFirebaseInitialized: () async {},
        registerBackgroundHandler: () {},
        configureForegroundPresentation: () async {},
        foregroundMessages: fgController.stream,
        openedMessageData: const Stream.empty(),
        readInitialMessageData: () async => const {'w': '1'},
        isApplePlatform: true,
        tapController: tapController,
        fetchAlertsForTap: () async => [_alert('cold-single-1')],
        runWake: () async => WakeOutcome.nothingNew,
      );
      addTearDown(() async => sub?.cancel());

      await Future<void>.delayed(Duration.zero);
      expect(
        resolveNotificationAlertRedirect(
          authenticated: true,
          onboardingComplete: true,
          onboardingStep: OnboardingStep.none,
          controller: tapController,
        ),
        '/alerts/cold-single-1',
      );
    });
  });

  group('enablePushAlerts (#317 three-shape rule)', () {
    test(
        'no Firebase config means no listener, no background handler, and no crash (#317)',
        () async {
      // Mutant: registering onMessage or presentation options outside the Firebase init guard
      // throws or subscribes when Firebase config is absent.
      var backgroundRegistered = false;
      var presentationConfigured = false;
      final controller = StreamController<String>.broadcast();
      addTearDown(controller.close);

      final sub = await enablePushAlerts<String>(
        ensureFirebaseInitialized: () async =>
            throw StateError('No Firebase config'),
        registerBackgroundHandler: () => backgroundRegistered = true,
        configureForegroundPresentation: () async =>
            presentationConfigured = true,
        foregroundMessages: controller.stream,
        openedMessageData: const Stream.empty(),
        readInitialMessageData: () async => null,
        runWake: () async => WakeOutcome.shown,
      );

      expect(sub, isNull);
      expect(backgroundRegistered, isFalse);
      expect(presentationConfigured, isFalse);
      expect(controller.hasListener, isFalse);
    });

    test(
        'presentation option error falls back to local presentation and keeps onMessage active',
        () async {
      // Mutant: letting configureForegroundPresentation throw out of enablePushAlerts drops onMessage.
      final wakeDone = Completer<void>();
      final controller = StreamController<String>();
      addTearDown(controller.close);

      final sub = await enablePushAlerts<String>(
        ensureFirebaseInitialized: () async {},
        registerBackgroundHandler: () {},
        configureForegroundPresentation: () async =>
            throw UnsupportedError('not iOS'),
        foregroundMessages: controller.stream,
        openedMessageData: const Stream.empty(),
        readInitialMessageData: () async => null,
        isApplePlatform: true,
        hasNotificationPayload: (_) => true,
        extractData: (_) => const {'alertId': 'alert-fallback'},
        runWake: () async {
          if (!wakeDone.isCompleted) wakeDone.complete();
          return WakeOutcome.shown;
        },
      );
      addTearDown(() async => sub?.cancel());

      expect(sub, isNotNull);
      expect(controller.hasListener, isTrue);

      controller.add('wake');
      await wakeDone.future;
    });
  });
}
