import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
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
import 'package:familyshield_parent/l10n/l10n.dart';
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

class _UnboundFcmCase {
  const _UnboundFcmCase(this.name, this.data, this.fetchAlerts);

  final String name;
  final Map<String, dynamic> data;
  final Future<List<Alert>?> Function() fetchAlerts;
}

class _CountingNotificationTapController extends NotificationTapController {
  var recordTapEntries = 0;
  var recordAlertsFeedTapEntries = 0;
  var recordLocalTapEntries = 0;

  @override
  void recordTap(String? payload) {
    recordTapEntries++;
    super.recordTap(payload);
  }

  @override
  void recordAlertsFeedTap() {
    recordAlertsFeedTapEntries++;
    super.recordAlertsFeedTap();
  }

  @override
  Future<void> recordLocalTap(
    String? payload, {
    Future<List<Alert>?> Function()? fetchAlerts,
    Future<int?> Function()? readGeneration,
  }) {
    recordLocalTapEntries++;
    return super.recordLocalTap(
      payload,
      fetchAlerts: fetchAlerts,
      readGeneration: readGeneration,
    );
  }

  void resetEntryCounts() {
    recordTapEntries = 0;
    recordAlertsFeedTapEntries = 0;
    recordLocalTapEntries = 0;
  }
}

const _preservedAlertId = 'pre-seeded-alert';
const _preservedDestination = '/alerts/pre-seeded-alert';

_CountingNotificationTapController _preservedTapController({int clears = 0}) {
  final controller = _CountingNotificationTapController();
  for (var i = 0; i < clears; i++) {
    controller.clear();
  }
  controller.recordTap(_preservedAlertId);
  expect(controller.pendingDestination, _preservedDestination);
  controller.resetEntryCounts();
  return controller;
}

// Direct counters catch a write-then-clear mutant that final-state checks miss.
void _expectNoNavigationWrites(
  _CountingNotificationTapController controller, {
  int localTapEntries = 0,
}) {
  expect(controller.recordTapEntries, 0);
  expect(controller.recordAlertsFeedTapEntries, 0);
  expect(controller.recordLocalTapEntries, localTapEntries);
}

void _expectPreservedDestination(
  _CountingNotificationTapController controller, {
  int localTapEntries = 0,
}) {
  _expectNoNavigationWrites(controller, localTapEntries: localTapEntries);
  expect(controller.pendingAlertId, _preservedAlertId);
  expect(controller.pendingAlertsFeed, isFalse);
  expect(controller.pendingDestination, _preservedDestination);
}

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

    // Mutant: start the ordinary wake for an SOS push.
    test('an SOS push while the app is open is announced as an SOS', () async {
      final started = <String>[];
      final bridge = ForegroundPushBridge(
        runWake: () async {
          started.add('alert');
          return WakeOutcome.shown;
        },
        runSosWake: () async {
          started.add('sos');
          return WakeOutcome.shown;
        },
      );
      await bridge.handleMessage(data: {'t': 'alert', 's': '1'});
      await bridge.handleMessage(data: {'t': 'alert'});
      expect(started, ['sos', 'alert']);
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

    final unboundFcmCases = <_UnboundFcmCase>[
      _UnboundFcmCase(
        'server alert id present in the snapshot',
        const {'alertId': 'alert-a'},
        () async => [_alert('alert-a')],
      ),
      _UnboundFcmCase(
        'server alert id absent from the snapshot',
        const {'alertId': 'alert-a'},
        () async => [_alert('alert-b')],
      ),
      _UnboundFcmCase(
        'generic server wake with one unacknowledged alert',
        const {'w': '1'},
        () async => [_alert('only-unacked-1')],
      ),
      _UnboundFcmCase(
        'malformed or old native payload',
        const {'payload': 'v1:1:alert-a'},
        () async => [_alert('alert-a')],
      ),
      _UnboundFcmCase(
        'null account snapshot',
        const {'alertId': 'alert-a'},
        () async => null,
      ),
      _UnboundFcmCase(
        'account snapshot reader error',
        const {'alertId': 'alert-a'},
        () async => throw StateError('unauthorized'),
      ),
    ];

    for (final cold in [false, true]) {
      for (final fixture in unboundFcmCases) {
        test(
            '${cold ? 'cold' : 'warm'} ${fixture.name} opens normally with no navigation and one refresh',
            () async {
          // Mutants: routing a snapshot match, guessing from one unacknowledged
          // alert, using an /alerts fallback, or dropping the refresh notification.
          final tapController = _CountingNotificationTapController();
          var refreshes = 0;
          tapController.addListener(() => refreshes++);
          final openedController =
              cold ? null : StreamController<Map<String, dynamic>>();
          final fgController = StreamController<String>();
          addTearDown(() async {
            await openedController?.close();
            await fgController.close();
          });
          final sub = await enablePushAlerts<String>(
            ensureFirebaseInitialized: () async {},
            registerBackgroundHandler: () {},
            configureForegroundPresentation: () async {},
            foregroundMessages: fgController.stream,
            openedMessageData:
                cold ? const Stream.empty() : openedController!.stream,
            readInitialMessageData: () async => cold ? fixture.data : null,
            isApplePlatform: true,
            tapController: tapController,
            fetchAlertsForTap: fixture.fetchAlerts,
            runWake: () async => WakeOutcome.nothingNew,
          );
          addTearDown(() async => sub?.cancel());
          if (!cold) openedController!.add(fixture.data);
          await pumpEventQueue();

          expect(tapController.pendingAlertId, isNull);
          expect(tapController.pendingAlertsFeed, isFalse);
          expect(tapController.pendingDestination, isNull);
          expect(
            resolveNotificationAlertRedirect(
              authenticated: false,
              onboardingComplete: true,
              onboardingStep: OnboardingStep.none,
              controller: tapController,
            ),
            isNull,
          );
          expect(
            resolveNotificationAlertRedirect(
              authenticated: true,
              onboardingComplete: true,
              onboardingStep: OnboardingStep.none,
              controller: tapController,
            ),
            isNull,
            reason: 'null redirect leaves the ordinary first screen in place',
          );
          expect(refreshes, 1);
          _expectNoNavigationWrites(tapController);

          final preserved = _preservedTapController();
          var preservedRefreshes = 0;
          preserved.addListener(() => preservedRefreshes++);
          await handleFcmNotificationTap(
            fixture.data,
            controller: preserved,
            fetchAlerts: fixture.fetchAlerts,
          );
          _expectPreservedDestination(preserved);
          expect(preservedRefreshes, 1);
        });
      }
    }

    test('synchronous native tap recording emits refresh without navigation',
        () {
      final tapController = _CountingNotificationTapController();
      var refreshes = 0;
      tapController.addListener(() => refreshes++);
      recordFcmNotificationTap(const {'w': '1'}, tapController);
      expect(tapController.pendingDestination, isNull);
      expect(
        resolveNotificationAlertRedirect(
          authenticated: true,
          onboardingComplete: true,
          onboardingStep: OnboardingStep.none,
          controller: tapController,
        ),
        isNull,
      );
      expect(refreshes, 1);
      _expectNoNavigationWrites(tapController);

      final preserved = _preservedTapController();
      var preservedRefreshes = 0;
      preserved.addListener(() => preservedRefreshes++);
      recordFcmNotificationTap(const {'w': '1'}, preserved);
      _expectPreservedDestination(preserved);
      expect(preservedRefreshes, 1);
    });

    final unboundLocalCases = <String, (String payload, int generation)>{
      'malformed or old local payload': ('legacy-alert', 1),
      'tag mismatch': ('v1:2:alert-a', 1),
      'A to B stale tag': ('v1:1:alert-a', 2),
      'A to B to A stale tag': ('v1:1:alert-a', 3),
      'null current-account snapshot': ('v1:1:alert-a', 1),
    };
    for (final cold in [false, true]) {
      for (final fixture in unboundLocalCases.entries) {
        test(
            '${cold ? 'cold' : 'warm'} ${fixture.key} emits refresh without local navigation',
            () async {
          // Mutants: ignoring the tag, accepting an untagged legacy ID, treating
          // an unavailable account snapshot as validation, or dropping refresh.
          SharedPreferences.setMockInitialValues({
            kSessionGenerationPreferenceKey: fixture.value.$2,
            kSessionGenerationPendingPreferenceKey: fixture.value.$2,
          });
          final tapController = _CountingNotificationTapController();
          if (cold) {
            tapController.clear();
            tapController.clear();
          }
          var refreshes = 0;
          tapController.addListener(() => refreshes++);
          await tapController.recordLocalTap(
            fixture.value.$1,
            fetchAlerts: () async =>
                fixture.key == 'null current-account snapshot'
                    ? null
                    : [_alert('alert-a')],
          );
          expect(tapController.pendingAlertId, isNull);
          expect(tapController.pendingAlertsFeed, isFalse);
          expect(tapController.pendingDestination, isNull);
          expect(
            resolveNotificationAlertRedirect(
              authenticated: true,
              onboardingComplete: true,
              onboardingStep: OnboardingStep.none,
              controller: tapController,
            ),
            isNull,
            reason: 'null redirect leaves the ordinary first screen in place',
          );
          expect(refreshes, 1);
          _expectNoNavigationWrites(tapController, localTapEntries: 1);

          final preserved = _preservedTapController(clears: cold ? 2 : 0);
          var preservedRefreshes = 0;
          preserved.addListener(() => preservedRefreshes++);
          await preserved.recordLocalTap(
            fixture.value.$1,
            fetchAlerts: () async =>
                fixture.key == 'null current-account snapshot'
                    ? null
                    : [_alert('alert-a')],
          );
          _expectPreservedDestination(preserved, localTapEntries: 1);
          expect(preservedRefreshes, 1);
        });
      }
    }

    for (final cold in [false, true]) {
      test(
          '${cold ? 'cold' : 'warm'} current-tag local tap routes after a normal current-account read',
          () async {
        // Mutants: ignoring the snapshot or rejecting a valid app-posted local
        // notification because process-local epochs changed across reconstruction.
        SharedPreferences.setMockInitialValues({
          kSessionGenerationPreferenceKey: 7,
          kSessionGenerationPendingPreferenceKey: 7,
        });
        final tapController = _CountingNotificationTapController();
        if (cold) {
          tapController.clear();
          tapController.clear();
        }
        var accountReads = 0;
        await tapController.recordLocalTap(
          'v1:7:alert-a',
          fetchAlerts: () async {
            accountReads++;
            return [_alert('alert-a')];
          },
        );
        expect(accountReads, 1);
        expect(tapController.recordLocalTapEntries, 1);
        expect(tapController.recordTapEntries, 1);
        expect(tapController.recordAlertsFeedTapEntries, 0);
        expect(tapController.pendingDestination, '/alerts/alert-a');
        if (cold) {
          expect(
            resolveNotificationAlertRedirect(
              authenticated: false,
              onboardingComplete: true,
              onboardingStep: OnboardingStep.none,
              controller: tapController,
            ),
            isNull,
          );
          expect(tapController.pendingDestination, '/alerts/alert-a');
        }
        expect(
          resolveNotificationAlertRedirect(
            authenticated: true,
            onboardingComplete: true,
            onboardingStep: OnboardingStep.none,
            controller: tapController,
          ),
          '/alerts/alert-a',
        );
        expect(tapController.pendingDestination, isNull);
      });

      for (final failure in [
        'absent id',
        'null snapshot',
        'failed snapshot',
        'reader error',
      ]) {
        test(
            '${cold ? 'cold' : 'warm'} local $failure emits refresh without navigation',
            () async {
          SharedPreferences.setMockInitialValues({
            kSessionGenerationPreferenceKey: 1,
            kSessionGenerationPendingPreferenceKey: 1,
          });
          final tapController = _CountingNotificationTapController();
          var refreshes = 0;
          tapController.addListener(() => refreshes++);
          await tapController.recordLocalTap(
            'v1:1:alert-a',
            fetchAlerts: () async {
              if (failure == 'null snapshot') return null;
              if (failure == 'failed snapshot') {
                throw StateError('snapshot failed');
              }
              return [_alert('alert-b')];
            },
            readGeneration: () async {
              if (failure == 'reader error') throw StateError('reader failed');
              return 1;
            },
          );
          expect(tapController.pendingAlertId, isNull);
          expect(tapController.pendingAlertsFeed, isFalse);
          expect(tapController.pendingDestination, isNull);
          expect(
            resolveNotificationAlertRedirect(
              authenticated: true,
              onboardingComplete: true,
              onboardingStep: OnboardingStep.none,
              controller: tapController,
            ),
            isNull,
          );
          expect(refreshes, 1);
          _expectNoNavigationWrites(tapController, localTapEntries: 1);

          final preserved = _preservedTapController(clears: cold ? 2 : 0);
          var preservedRefreshes = 0;
          preserved.addListener(() => preservedRefreshes++);
          await preserved.recordLocalTap(
            'v1:1:alert-a',
            fetchAlerts: () async {
              if (failure == 'null snapshot') return null;
              if (failure == 'failed snapshot') {
                throw StateError('snapshot failed');
              }
              return [_alert('alert-b')];
            },
            readGeneration: () async {
              if (failure == 'reader error') throw StateError('reader failed');
              return 1;
            },
          );
          _expectPreservedDestination(preserved, localTapEntries: 1);
          expect(preservedRefreshes, 1);
        });
      }
    }

    test('local payloads use the durable generation, not a process epoch',
        () async {
      // Mutants: encoding notificationTapController.epoch or comparing against it after reconstruction.
      SharedPreferences.setMockInitialValues(
          {kSessionGenerationPreferenceKey: 7});
      final firstProcess = _CountingNotificationTapController();
      firstProcess.clear();
      await firstProcess.recordLocalTap('v1:7:alert-a',
          fetchAlerts: () async => [_alert('alert-a')]);
      await Future<void>.delayed(Duration.zero);
      expect(firstProcess.recordLocalTapEntries, 1);
      expect(firstProcess.recordTapEntries, 1);
      expect(firstProcess.recordAlertsFeedTapEntries, 0);
      expect(firstProcess.pendingDestination, '/alerts/alert-a');

      final reconstructed = _CountingNotificationTapController();
      reconstructed.clear();
      reconstructed.clear();
      await reconstructed.recordLocalTap('v1:7:alert-restarted',
          fetchAlerts: () async => [_alert('alert-restarted')]);
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.recordLocalTapEntries, 1);
      expect(reconstructed.recordTapEntries, 1);
      expect(reconstructed.recordAlertsFeedTapEntries, 0);
      expect(reconstructed.pendingDestination, '/alerts/alert-restarted');

      reconstructed.resetEntryCounts();
      var refreshes = 0;
      reconstructed.addListener(() => refreshes++);
      reconstructed.recordLocalTap('v1:8:other-generation');
      await Future<void>.delayed(Duration.zero);
      _expectNoNavigationWrites(reconstructed, localTapEntries: 1);
      expect(reconstructed.pendingDestination, '/alerts/alert-restarted');
      expect(refreshes, 1);
      reconstructed.recordLocalTap('alert-untagged-legacy');
      await Future<void>.delayed(Duration.zero);
      _expectNoNavigationWrites(reconstructed, localTapEntries: 2);
      expect(reconstructed.pendingDestination, '/alerts/alert-restarted');
      expect(refreshes, 2);
    });

    test('local taps reject pending or restored-stale generation records',
        () async {
      // Mutant: read only the committed integer; an old payload remains valid
      // while generation 8 is still pending or its commit failed.
      SharedPreferences.setMockInitialValues({
        kSessionGenerationPreferenceKey: 7,
        kSessionGenerationPendingPreferenceKey: 8,
      });
      final reconstructed = _CountingNotificationTapController();

      reconstructed.recordLocalTap('v1:7:stale-after-reconstruction');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, isNull);
      _expectNoNavigationWrites(reconstructed, localTapEntries: 1);

      reconstructed.recordLocalTap('v1:8:uncommitted-generation');
      await Future<void>.delayed(Duration.zero);
      expect(reconstructed.pendingDestination, isNull);
      _expectNoNavigationWrites(reconstructed, localTapEntries: 2);

      final preserved = _preservedTapController();
      var refreshes = 0;
      preserved.addListener(() => refreshes++);
      preserved.recordLocalTap('v1:7:stale-after-reconstruction');
      await Future<void>.delayed(Duration.zero);
      _expectPreservedDestination(preserved, localTapEntries: 1);
      expect(refreshes, 1);
      preserved.recordLocalTap('v1:8:uncommitted-generation');
      await Future<void>.delayed(Duration.zero);
      _expectPreservedDestination(preserved, localTapEntries: 2);
      expect(refreshes, 2);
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
        final tap = _CountingNotificationTapController();
        await tap.recordLocalTap('v1:1:alert-writer-1',
            fetchAlerts: () async => [_alert('alert-writer-1')]);
        await pumpEventQueue();
        expect(tap.recordLocalTapEntries, 1);
        expect(tap.recordTapEntries, 1);
        expect(tap.recordAlertsFeedTapEntries, 0);
        expect(tap.pendingDestination, '/alerts/alert-writer-1');
      });

      test('tap rejects pending-only generation state', () async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setInt(kSessionGenerationPendingPreferenceKey, 1);

        expect(await readNotificationSessionGeneration(), isNull);
        final tap = _CountingNotificationTapController();
        tap.recordLocalTap('v1:1:uncommitted-alert');
        await pumpEventQueue();
        expect(tap.pendingDestination, isNull);
        _expectNoNavigationWrites(tap, localTapEntries: 1);

        final preserved = _preservedTapController();
        var refreshes = 0;
        preserved.addListener(() => refreshes++);
        preserved.recordLocalTap('v1:1:uncommitted-alert');
        await pumpEventQueue();
        _expectPreservedDestination(preserved, localTapEntries: 1);
        expect(refreshes, 1);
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

          final tap = _CountingNotificationTapController();
          await tap.recordLocalTap('v1:1:committed-alert',
              fetchAlerts: () async => [_alert('committed-alert')]);
          await pumpEventQueue();
          expect(tap.recordLocalTapEntries, 1);
          expect(tap.recordTapEntries, 1);
          expect(tap.recordAlertsFeedTapEntries, 0);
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
      SharedPreferences.setMockInitialValues({
        kSessionGenerationPreferenceKey: 1,
        kSessionGenerationPendingPreferenceKey: 1,
      });
      for (final fails in [false, true]) {
        final tapController = _preservedTapController();
        final fetched = Completer<List<Alert>?>();
        final pending = tapController.recordLocalTap(
          'v1:1:late-account-a',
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
        _expectNoNavigationWrites(tapController, localTapEntries: 1);
      }
    });

    test(
        'cold generic wake stays on the ordinary first screen before and after sign-in',
        () async {
      final tapController = _CountingNotificationTapController();
      var refreshes = 0;
      tapController.addListener(() => refreshes++);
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
        fetchAlertsForTap: () async => null,
        runWake: () async => WakeOutcome.nothingNew,
      );
      addTearDown(() async => sub?.cancel());

      await pumpEventQueue();
      for (final authenticated in [false, true]) {
        expect(
          resolveNotificationAlertRedirect(
            authenticated: authenticated,
            onboardingComplete: true,
            onboardingStep: OnboardingStep.none,
            controller: tapController,
          ),
          isNull,
        );
        expect(tapController.pendingDestination, isNull);
      }
      _expectNoNavigationWrites(tapController);
      expect(refreshes, 1);
    });

    test('cold generic wake never guesses the only unacknowledged alert',
        () async {
      final tapController = _CountingNotificationTapController();
      var refreshes = 0;
      tapController.addListener(() => refreshes++);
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

      await pumpEventQueue();
      expect(tapController.pendingDestination, isNull);
      expect(
        resolveNotificationAlertRedirect(
          authenticated: true,
          onboardingComplete: true,
          onboardingStep: OnboardingStep.none,
          controller: tapController,
        ),
        isNull,
      );
      _expectNoNavigationWrites(tapController);
      expect(refreshes, 1);
    });
  });

  group('account messages (#2397)', () {
    const account = RemoteMessage(
      notification: RemoteNotification(title: 'Title', body: 'Text'),
    );

    // Mutants: run the wake for it -> no text on Android. Show it on iOS too -> twice. Take a push about alerts for
    // one -> its alert is never read.
    for (final (apple, shown) in [(false, 1), (true, 0)]) {
      test('${apple ? 'iOS' : 'Android'} with the app open: the app posts it $shown times, and reads no alerts',
          () async {
        final texts = <(String, String)>[];
        var wakes = 0;
        final controller = StreamController<RemoteMessage>();
        addTearDown(controller.close);
        final sub = await enablePushAlerts<RemoteMessage>(
          ensureFirebaseInitialized: () async {},
          registerBackgroundHandler: () {},
          configureForegroundPresentation: () async {},
          foregroundMessages: controller.stream,
          openedMessageData: const Stream.empty(),
          readInitialMessageData: () async => null,
          isApplePlatform: apple,
          runWake: () async {
            wakes++;
            return WakeOutcome.shown;
          },
          showAccountMessage: (title, body) async => texts.add((title, body)),
        );
        addTearDown(() async => sub?.cancel());
        controller.add(account);
        await pumpEventQueue();
        expect(texts, List.filled(shown, ('Title', 'Text')));
        expect(wakes, 0);
      });
    }

    test('a push about alerts is never taken for one', () {
      expect(accountTextOf(account), (title: 'Title', body: 'Text'));
      expect(accountTextOf(const RemoteMessage(data: {'w': '1'})), isNull);
      for (final data in [
        {'w': '1'},
        {'alertId': 'a'},
      ]) {
        expect(
          accountTextOf(RemoteMessage(
            notification: const RemoteNotification(title: 'Title', body: 'Text'),
            data: data,
          )),
          isNull,
        );
      }
    });

    test('the unfinished set-up names the button exactly as the sign-in screen does, and never support', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        expect(l10n.authMfaReenrollRequired, contains(l10n.mfaRecoveryLink),
            reason: locale.languageCode);
      }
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
