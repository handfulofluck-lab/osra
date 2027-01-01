import 'dart:async';
import 'dart:convert';
import 'dart:ui' show Locale;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/notification_levels_provider.dart'
    show NotificationLevel, WakeNotificationLevels;
import 'package:familyshield_parent/providers/server_provider.dart'
    show kServerUrlKey;
import 'package:familyshield_parent/push/alert_notification.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/push/notification_history.dart';

class GatedGenerationReadStore extends InMemorySharedPreferencesStore {
  GatedGenerationReadStore.withData(super.data) : super.withData();

  final generationReadStarted = Completer<void>();
  final resumeGenerationRead = Completer<void>();
  final generationCommitStarted = Completer<void>();
  final resumeGenerationCommit = Completer<void>();
  final historyWriteStarted = Completer<void>();
  final finishHistoryWrite = Completer<void>();
  var _gateGenerationRead = false;
  var _gateGenerationCommit = false;
  var _failGenerationCommit = false;

  void gateNextGenerationRead() => _gateGenerationRead = true;

  void gateNextGenerationCommit() => _gateGenerationCommit = true;

  void failNextGenerationCommit() => _failGenerationCommit = true;

  @override
  Future<Map<String, Object>> getAll() async {
    if (_gateGenerationRead) {
      _gateGenerationRead = false;
      generationReadStarted.complete();
      await resumeGenerationRead.future;
    }
    return super.getAll();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    if (key == 'flutter.$kSessionGenerationPreferenceKey') {
      if (_failGenerationCommit) {
        _failGenerationCommit = false;
        throw StateError('synthetic generation commit failure');
      }
      if (_gateGenerationCommit) {
        _gateGenerationCommit = false;
        generationCommitStarted.complete();
        await resumeGenerationCommit.future;
      }
    }
    if (key.startsWith('flutter.push.presented.')) {
      if (!historyWriteStarted.isCompleted) historyWriteStarted.complete();
      await finishHistoryWrite.future;
    }
    return super.setValue(valueType, key, value);
  }
}

class RecordingAlertAdapter implements HttpClientAdapter {
  final calls = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    return ResponseBody.fromString(
      jsonEncode([
        {
          'id': 'reconstructed-a',
          'severity': 'warning',
          'category': 'screen_time_exceeded',
          'title': 'Screen time',
          'body': 'Synthetic',
          'metadata': const <String, dynamic>{},
          'createdAt': '2026-12-15T10:00:00.000Z',
          'acknowledged': false,
        }
      ]),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json']
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class GatedHistoryEntries implements SharedPreferencesAsync {
  final entries = <String, Object?>{};
  final writeStarted = Completer<void>();
  final finishWrite = Completer<void>();

  @override
  Future<Set<String>> getKeys({Set<String>? allowList}) async {
    final keys = entries.keys.toSet();
    return allowList == null ? keys : keys.intersection(allowList);
  }

  @override
  Future<Map<String, Object?>> getAll({Set<String>? allowList}) async => {
        for (final key in await getKeys(allowList: allowList))
          key: entries[key],
      };

  @override
  Future<void> setInt(String key, int value) async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await finishWrite.future;
    entries[key] = value;
  }

  @override
  Future<void> setBool(String key, bool value) async => entries[key] = value;

  @override
  Future<void> clear({Set<String>? allowList}) async {
    entries.removeWhere((key, _) => allowList!.contains(key));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// #360: a wake must show the parent what is new, once, and nothing at all when
/// there is no session. These rows hold that without a phone, a plugin or a
/// network — the handler's decisions are pure, and [BackgroundAlertWake] takes
/// every side effect as a seam.

Alert alert(
  String id, {
  bool acknowledged = false,
  String? at = '2026-10-26T10:00:00.000Z',
  String title = 'Screen time',
  String body = 'Time is up for Alex',
  String category = 'screen_time_exceeded',
}) =>
    Alert.fromJson({
      'id': id,
      'severity': 'warning',
      'category': category,
      'title': title,
      'body': body,
      'metadata': const <String, dynamic>{},
      'createdAt': at,
      'acknowledged': acknowledged,
    });

class RecordingNotifier implements LocalNotifier {
  final List<VisibleAlert> shown = [];
  final List<VisibleAlert> dismissed = [];

  @override
  Future<void> show(VisibleAlert alert) async => shown.add(alert);

  @override
  Future<void> dismiss(VisibleAlert alert) async => dismissed.add(alert);
}

class GatedNotifier extends RecordingNotifier {
  final started = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<void> show(VisibleAlert alert) async {
    if (!started.isCompleted) started.complete();
    await gate.future;
    await super.show(alert);
  }
}

/// The identity mapping, for the rows that are about the wake's flow rather than
/// about what the lock screen says.
VisibleAlert passthrough(Alert a) =>
    VisibleAlert(alertId: a.id, title: a.title, body: a.body);

/// Posts everything except one id, which throws — the shape of a platform
/// channel that refuses mid-loop (#395 review F5).
class ThrowingNotifier implements LocalNotifier {
  ThrowingNotifier({required this.failOn});
  final String failOn;

  @override
  Future<void> show(VisibleAlert alert) async {
    if (alert.alertId == failOn) throw StateError('post failed');
  }

  @override
  Future<void> dismiss(VisibleAlert alert) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final grouped in [false, true]) {
    // Mutant: remembering every surplus ID silences a failed concurrent post.
    test(
        'overflow preserves another presenter’s failed delivery for retry (grouped=$grouped)',
        () async {
      final first = Alert.fromJson({
        'id': 'A',
        'category': 'sos',
        'title': 'Test',
        'body': 'Test',
        'severity': 'warning',
        'createdAt': '2026-10-26T10:00:00Z',
        'metadata': {
          if (grouped) ...{'pushDeliveryId': 'one', 'pushDeliverySeq': 1}
        },
      });
      final page = [
        first,
        for (var i = 0; i < 5; i++)
          alert('B$i', category: 'sos', at: '2026-10-26T10:01:0${i}Z')
      ];
      final claims = AlertPresentationClaimer();
      final key = planNotifications(alerts: [first], alreadyShown: {})
          .toShow
          .single
          .key;
      final history = <String>{};
      final notifier = RecordingNotifier();
      final wake = BackgroundAlertWake(
        readJwt: () async => 'fixture',
        fetchAlerts: (_) async => AlertFetchOk(page),
        notifier: notifier,
        claimer: claims,
        readShown: (_) async => {...history},
        writeShown: (keys) async => history.addAll(keys),
        toVisible: passthrough,
      );
      expect(claims.tryClaim(key), isTrue);
      expect(await wake.run(), WakeOutcome.shown);
      expect(history, {'B0', 'B1', 'B2', 'B3', 'B4'});
      expect(claims.tryClaim(key), isFalse);
      claims.release(key); // The first presenter failed without recording A.
      expect(await wake.run(), WakeOutcome.shown);
      expect(notifier.shown.map((item) => item.alertId),
          ['B0', 'B1', 'B2', 'B3', 'B4', 'A']);
      expect(await wake.run(), WakeOutcome.nothingNew);
    });
  }

  group('planNotifications', () {
    test(
        'shows unacknowledged alerts oldest first, so the newest wins the shade',
        () {
      final plan = planNotifications(
        alerts: [
          alert('c', at: '2026-10-26T12:00:00.000Z'),
          alert('a', at: '2026-10-26T10:00:00.000Z'),
          alert('b', at: '2026-10-26T11:00:00.000Z'),
        ],
        alreadyShown: const {},
      );

      expect(plan.toShow.map((delivery) => delivery.alert.id), ['a', 'b', 'c']);
      expect(plan.remember, ['a', 'b', 'c']);
    });

    test('never shows an alert the parent already acknowledged in the app', () {
      final plan = planNotifications(
        alerts: [alert('seen', acknowledged: true), alert('new')],
        alreadyShown: const {},
      );

      expect(plan.toShow.map((delivery) => delivery.alert.id), ['new']);
    });

    test('never shows the same alert twice across wakes', () {
      final plan = planNotifications(
          alerts: [alert('a'), alert('b')], alreadyShown: const {'a'});

      expect(plan.toShow.map((delivery) => delivery.alert.id), ['b']);
      expect(plan.remember, ['b']);
    });

    test('drops a duplicate id inside one page', () {
      final plan = planNotifications(
          alerts: [alert('a'), alert('a')], alreadyShown: const {});

      expect(plan.toShow.map((delivery) => delivery.alert.id), ['a']);
    });

    test('keeps the newest when the backlog is larger than the cap', () {
      final plan = planNotifications(
        alerts: [
          for (var i = 0; i < 8; i++)
            alert('a$i', at: '2026-10-26T0$i:00:00.000Z'),
        ],
        alreadyShown: const {},
        max: 3,
      );

      expect(
          plan.toShow.map((delivery) => delivery.alert.id), ['a5', 'a6', 'a7']);
      // …and every fresh id is remembered, not only the three shown, so the
      // dropped backlog cannot dribble back out on a later wake (#395 review).
      expect(plan.remember, ['a0', 'a1', 'a2', 'a3', 'a4', 'a5', 'a6', 'a7']);
    });

    // Mutant: taking only the newest entries ignores the protected categories.
    test(
        'mixed notification priority preserves chronology, capacity and history',
        () {
      final page = [
        alert('call', category: 'sos'),
        alert('changed', category: 'tamper', at: '2026-10-26T10:01:00Z'),
        alert('old', at: '2026-10-26T10:02:00Z'),
        alert('new', at: '2026-10-26T10:03:00Z'),
        alert('seen', category: 'sos', acknowledged: true),
      ];
      final plan = planNotifications(
          alerts: page.reversed.toList(), alreadyShown: const {}, max: 3);
      expect(plan.toShow.map((d) => d.key), ['call', 'changed', 'new']);
      expect(plan.remember, ['call', 'changed', 'old', 'new']);
      expect(
          planNotifications(alerts: page, alreadyShown: plan.remember.toSet())
              .isEmpty,
          isTrue);
    });

    // Mutant: a single protected tier lets later tamper alerts take all slots.
    test('SOS gets first choice and the newest within each category wins', () {
      final page = [
        alert('old', category: 'sos'),
        alert('new', category: 'sos', at: '2026-10-26T10:01:00Z'),
        alert('changed', category: 'tamper', at: '2026-10-26T10:02:00Z'),
      ];
      final plan =
          planNotifications(alerts: page, alreadyShown: const {}, max: 1);
      expect(plan.toShow.single.key, 'new');
      expect(plan.remember, ['old', 'new', 'changed']);
      expect(
          planNotifications(alerts: page, alreadyShown: const {}, max: 0)
              .toShow,
          isEmpty);
    });

    test('treats an unparseable date as the oldest rather than the newest', () {
      final plan = planNotifications(
        alerts: [
          alert('no-date', at: null),
          alert('dated', at: '2026-10-26T10:00:00.000Z')
        ],
        alreadyShown: const {},
      );

      expect(plan.toShow.map((delivery) => delivery.alert.id),
          ['no-date', 'dated']);
    });

    test('is empty when there is nothing new, and remembers nothing', () {
      final plan = planNotifications(
          alerts: [alert('a', acknowledged: true)], alreadyShown: const {'b'});

      expect(plan.isEmpty, isTrue);
      expect(plan.remember, isEmpty);
    });
  });

  group('BackgroundAlertWake', () {
    late RecordingNotifier notifier;
    late Set<String> stored;
    late int writes;

    setUp(() {
      notifier = RecordingNotifier();
      stored = {};
      writes = 0;
    });

    BackgroundAlertWake wake({
      String? jwt = 'session-token',
      Object? fetch,
      Future<Object> Function(String)? fetchAlerts,
    }) =>
        BackgroundAlertWake(
          readJwt: () async => jwt,
          fetchAlerts:
              fetchAlerts ?? (_) async => fetch ?? AlertFetchOk([alert('a')]),
          notifier: notifier,
          readShown: (_) async => {...stored},
          writeShown: (ids) async {
            writes++;
            stored.addAll(ids);
          },
          toVisible: passthrough,
        );

    Alert notice(String id, String category, String severity, {String? type}) =>
        Alert.fromJson({
          'id': id,
          'category': category,
          'severity': severity,
          'title': id,
          'body': 'Synthetic',
          'metadata': {if (type != null) 'type': type},
          'createdAt': '2026-12-07T12:00:00.000Z',
          'acknowledged': false,
        });

    // Mutant: relying only on the API's decision to skip a push replays both quiet rows
    // when an unrelated wake fetches the unread page. Filtering all restarts loses C.
    for (final grouped in [true, false]) {
      test(
          'an unrelated wake keeps routine restarts and updates in the feed only (grouped=$grouped)',
          () async {
        final page = [
          notice('A', 'device_restarted', 'info'),
          notice('B', 'tamper', 'info', type: 'replaced'),
          notice('C', 'device_restarted', 'warning'),
          notice('D', 'tamper', 'info', type: 'device_replaced'),
          notice('E', 'tamper', 'warning', type: 'replaced'),
        ];
        final handler = BackgroundAlertWake(
          presentGroupedDeliveries: grouped,
          readJwt: () async => 'fixture',
          fetchAlerts: (_) async => AlertFetchOk(page),
          notifier: notifier,
          readShown: (_) async => {...stored},
          writeShown: (ids) async => stored.addAll(ids),
          toVisible: passthrough,
        );
        await handler.run();
        await handler.run();
        expect(notifier.shown.map((row) => row.alertId), ['C', 'D', 'E']);
        expect(stored, {'C', 'D', 'E'});
        expect(page.every((row) => !row.acknowledged), isTrue);
      });
    }

    // Mutant: filtering after the five-row cap lets quiet updates displace a real SOS.
    test('routine updates do not consume the notification budget', () {
      final page = [
        notice('A', 'sos', 'critical'),
        for (var i = 0; i < 5; i++)
          notice('B$i', 'tamper', 'info', type: 'replaced'),
      ];
      final plan = planNotifications(alerts: page, alreadyShown: const {});
      expect(plan.toShow.map((row) => row.key), ['A']);
      expect(plan.remember, ['A']);
      expect(notificationHistoryKeys(page), {'A'});
    });

    // Mutants: applying levels after the cap, or omitting them on the
    // second history read, loses the only eligible notification.
    for (final since in [false, true]) {
      test(
          'five in-app entries leave room for SOS, even after re-enabling (since=$since)',
          () async {
        final page = [
          alert('urgent', category: 'sos', at: '2026-12-06T12:00:00Z'),
          for (var i = 0; i < 5; i++)
            alert('geo$i', category: 'geofence', at: '2026-12-06T12:01:00Z'),
        ];
        final handler = BackgroundAlertWake(
          readJwt: () async => 'fixture',
          fetchAlerts: (_) async => AlertFetchOk(page),
          notifier: notifier,
          readShown: (_) async => {...stored},
          writeShown: (ids) async => stored.addAll(ids),
          toVisible: passthrough,
          readLevels: (_) async => since
              ? WakeNotificationLevels(const {},
                  onSince: {'geofence': DateTime.utc(2026, 12, 6, 12, 2)})
              : const WakeNotificationLevels(
                  {'geofence': NotificationLevel.appOnly}),
        );
        expect(await handler.run(), WakeOutcome.shown);
        expect(await handler.run(), WakeOutcome.nothingNew);
        expect(notifier.shown.map((row) => row.alertId), ['urgent']);
        expect(stored, page.map((item) => item.id).toSet());
      });
    }

    // Mutant: applying today's wording merely because a previous day's
    // unresolved request is unread, or inferring expiry from the phone clock.
    test(
        'only the server-expired daily request stays out of the notification plan',
        () {
      Alert request(String id, bool? expired) => Alert.fromJson({
            'id': id,
            'category': 'app_blocked',
            'metadata': {
              'requestType': 'time',
              'reason': 'daily_limit',
              'minutes': 30
            },
            'createdAt': '2026-12-06T20:01:00Z',
            if (expired != null) 'timeRequestExpired': expired,
          });
      final page = [
        request('prior', true),
        request('active', false),
        request('legacy', null)
      ];
      final plan = planNotifications(alerts: page, alreadyShown: const {});
      expect(plan.toShow.map((item) => item.key), ['active', 'legacy']);
      expect(page.first.acknowledged, isFalse);
    });

    test('a superseded session does not fetch or present', () async {
      var fetched = false;
      final handler = BackgroundAlertWake(
        isSessionCurrent: () async => false,
        readJwt: () async => 'session-a',
        fetchAlerts: (_) async {
          fetched = true;
          return AlertFetchOk([alert('a')]);
        },
        notifier: notifier,
        readShown: (_) async => {},
        writeShown: (_) async => writes++,
        toVisible: passthrough,
      );
      expect(await handler.run(), WakeOutcome.superseded);
      expect(fetched, isFalse);
      expect(notifier.shown, isEmpty);
      expect(writes, 0);
    });

    test('a generation change during fetch prevents presentation and history',
        () async {
      var current = true;
      final started = Completer<void>();
      final fetched = Completer<Object>();
      final handler = BackgroundAlertWake(
        isSessionCurrent: () async => current,
        readJwt: () async => 'session-a',
        fetchAlerts: (_) async {
          if (!started.isCompleted) started.complete();
          return fetched.future;
        },
        notifier: notifier,
        readShown: (_) async => {},
        writeShown: (_) async => writes++,
        toVisible: passthrough,
      );
      final outcome = handler.run();
      await started.future;
      current = false;
      fetched.complete(AlertFetchOk([alert('a')]));
      expect(await outcome, WakeOutcome.superseded);
      expect(notifier.shown, isEmpty);
      expect(writes, 0);
    });

    test(
        'a generation change during show dismisses the exact notification and writes no history',
        () async {
      var current = true;
      final gated = GatedNotifier();
      final handler = BackgroundAlertWake(
        isSessionCurrent: () async => current,
        readJwt: () async => 'session-a',
        fetchAlerts: (_) async => AlertFetchOk([alert('a')]),
        notifier: gated,
        readShown: (_) async => {},
        writeShown: (_) async => writes++,
        toVisible: passthrough,
      );
      final outcome = handler.run();
      await gated.started.future;
      current = false;
      gated.gate.complete();
      expect(await outcome, WakeOutcome.superseded);
      expect(gated.shown.map((item) => item.alertId), ['a']);
      expect(gated.dismissed.map((item) => item.alertId), ['a']);
      expect(writes, 0);
    });

    test(
        'a generation change during writeShown dismisses presentation and old history stays invisible after cleanup',
        () async {
      // Mutants: returning shown immediately after writeShown, or recording unscoped history after cleanup.
      SharedPreferences.setMockInitialValues(
          {kSessionGenerationPreferenceKey: 1});
      final entries = GatedHistoryEntries();
      final history = NotificationHistory(storage: entries);
      final handler = BackgroundAlertWake(
        isSessionCurrent: () async {
          final prefs = await SharedPreferences.getInstance();
          return prefs.getInt(kSessionGenerationPreferenceKey) == 1;
        },
        readJwt: () async => 'session-a',
        fetchAlerts: (_) async => AlertFetchOk([alert('a')]),
        notifier: notifier,
        readShown: history.read,
        writeShown: history.record,
        toVisible: passthrough,
      );

      final outcome = handler.run();
      await entries.writeStarted.future;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kSessionGenerationPreferenceKey, 2);
      await history.clearAndVerify();
      entries.finishWrite.complete();

      expect(await outcome, WakeOutcome.superseded);
      expect(notifier.dismissed.map((item) => item.alertId), ['a']);
      expect(await history.read({'a'}), isEmpty);
    });

    test(
        'a pending history record cannot adopt the successor generation after cleanup',
        () async {
      // Mutant: leaving buildWake's history unbound lets record sample B after
      // the last pre-write check and persist A under push.presented.g2.
      final store = GatedGenerationReadStore.withData({
        'flutter.$kSessionGenerationPreferenceKey': 1,
      });
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      var generation = 1;
      final wake = await buildWake(
        readSessionGeneration: () async => generation,
      );
      expect(await wake.isSessionCurrent(), isTrue);

      store.gateNextGenerationRead();
      final recording = wake.writeShown({'a'});
      await Future.any([
        store.generationReadStarted.future,
        store.historyWriteStarted.future,
      ]);
      if (store.historyWriteStarted.isCompleted) {
        store.resumeGenerationRead.complete();
      }
      generation = 2;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kSessionGenerationPreferenceKey, 2);
      await NotificationHistory().clearAndVerify();
      if (!store.resumeGenerationRead.isCompleted) {
        store.resumeGenerationRead.complete();
      }
      store.finishHistoryWrite.complete();
      await recording;
      await prefs.reload();

      expect(prefs.getKeys(), contains('push.presented.g1.a'));
      expect(prefs.getKeys(), isNot(contains('push.presented.g2.a')));
    });

    test('shows nothing and fetches nothing when the parent is signed out',
        () async {
      var fetched = false;
      final w = BackgroundAlertWake(
        readJwt: () async => null,
        fetchAlerts: (_) async {
          fetched = true;
          return AlertFetchOk([alert('a')]);
        },
        notifier: notifier,
        readShown: (_) async => {},
        writeShown: (_) async => writes++,
        toVisible: passthrough,
      );

      expect(await w.run(), WakeOutcome.signedOut);
      expect(fetched, isFalse);
      expect(notifier.shown, isEmpty);
      expect(writes, 0);
    });

    test('a 401 ends the wake without showing or refreshing anything',
        () async {
      final outcome = await wake(fetch: const AlertFetchUnauthorized()).run();

      expect(outcome, WakeOutcome.unauthorized);
      expect(notifier.shown, isEmpty);
      expect(writes, 0);
    });

    test(
        'a failed fetch shows nothing and stores nothing, so the next wake retries',
        () async {
      final outcome =
          await wake(fetch: const AlertFetchFailed('connectionError')).run();

      expect(outcome, WakeOutcome.failed);
      expect(notifier.shown, isEmpty);
      expect(writes, 0);
    });

    test('a thrown fetch is a failure, not a crash', () async {
      final outcome =
          await wake(fetchAlerts: (_) async => throw StateError('boom')).run();

      expect(outcome, WakeOutcome.failed);
      expect(notifier.shown, isEmpty);
    });

    test('shows the new alerts and remembers their ids', () async {
      final outcome = await wake(
          fetch: AlertFetchOk(
              [alert('a'), alert('b', at: '2026-10-26T11:00:00.000Z')])).run();

      expect(outcome, WakeOutcome.shown);
      expect(notifier.shown.map((v) => v.alertId), ['a', 'b']);
      expect(stored, {'a', 'b'});
      // One note per notification, so a stop in between forgets one at most (osra#2088).
      expect(writes, 2);
    });

    for (final failedRead in [1, 2]) {
      test('history read $failedRead failure still presents a new alert',
          () async {
        // Mutant: propagate either history read failure and abort presentation.
        var reads = 0;
        final w = BackgroundAlertWake(
          readJwt: () async => 'session-token',
          fetchAlerts: (_) async => AlertFetchOk([alert('a')]),
          notifier: notifier,
          readShown: (_) async {
            if (++reads == failedRead)
              throw StateError('unreadable preferences');
            return {};
          },
          writeShown: (ids) async => stored.addAll(ids),
          toVisible: passthrough,
        );

        expect(await w.run(), WakeOutcome.shown);
        expect(reads, 2);
        expect(notifier.shown.map((item) => item.alertId), ['a']);
        expect(stored, {'a'});
      });
    }

    test('a second wake over the same page shows nothing and writes nothing',
        () async {
      final page = AlertFetchOk([alert('a')]);
      await wake(fetch: page).run();
      final before = writes;

      expect(await wake(fetch: page).run(), WakeOutcome.nothingNew);
      expect(notifier.shown.map((v) => v.alertId), ['a']);
      expect(writes, before);
    });

    test(
        'an already shown unread alert stays quiet after 51 newer notifications',
        () async {
      // Restoring a 50-entry limit causes the last wake to replay the first alert.
      final older = alert('first-unread');
      expect(await wake(fetch: AlertFetchOk([older])).run(), WakeOutcome.shown);
      for (var index = 0; index < 51; index++) {
        final timestamp = DateTime.utc(2026, 10, 27)
            .add(Duration(minutes: index))
            .toIso8601String();
        final newer = alert('newer-$index', at: timestamp);
        expect(
            await wake(fetch: AlertFetchOk([newer])).run(), WakeOutcome.shown);
      }

      expect(notifier.shown.length, 52);
      expect(await wake(fetch: AlertFetchOk([older])).run(),
          WakeOutcome.nothingNew);
      expect(notifier.shown.where((item) => item.alertId == older.id),
          hasLength(1));
    });

    test(
        'shows exactly the new alert when a capped backlog is followed by one more',
        () async {
      // 8 waiting, cap 5: the first wake shows the newest 5 and remembers all 8.
      final first = [
        for (var i = 0; i < 8; i++)
          alert('a$i', at: '2026-10-26T0$i:00:00.000Z')
      ];
      await wake(fetch: AlertFetchOk(first)).run();
      expect(notifier.shown.length, 5);

      // A 9th arrives. Only it is new — the three the cap dropped are not.
      final second = [...first, alert('a8', at: '2026-10-26T09:00:00.000Z')];
      notifier.shown.clear();
      expect(await wake(fetch: AlertFetchOk(second)).run(), WakeOutcome.shown);
      expect(notifier.shown.map((v) => v.alertId), ['a8']);
    });

    test(
        'a post that fails is not stored and is a failure, not a crash, so the next wake shows it again',
        () async {
      final w = BackgroundAlertWake(
        readJwt: () async => 'session-token',
        fetchAlerts: (_) async => AlertFetchOk(
            [alert('a'), alert('b', at: '2026-10-26T11:00:00.000Z')]),
        notifier: ThrowingNotifier(failOn: 'b'),
        readShown: (_) async => {...stored},
        writeShown: (ids) async {
          writes++;
          stored.addAll(ids);
        },
        toVisible: passthrough,
      );

      // #395 review F5: without this, moving writeShown before the posts survives
      // the suite, and a throw escapes the background isolate.
      expect(await w.run(), WakeOutcome.failed);
      // 'a' was shown before 'b' failed, so it is noted and doesn't ring twice (osra#2088).
      expect(writes, 1);
      expect(stored, {'a'});
      expect(
          await wake(
              fetch: AlertFetchOk([
            alert('a'),
            alert('b', at: '2026-10-26T11:00:00.000Z')
          ])).run(),
          WakeOutcome.shown);
      expect(notifier.shown.map((v) => v.alertId), ['b']);
    });

    test('a 401 reads the session exactly once, so there is no refresh attempt',
        () async {
      // #395 review claim 3: "no refresh" must be a test, not a grep. A refresh
      // would have to read the stored refresh token, which means a second read
      // of the session; one read and no write is the observable shape of
      // "terminal".
      var reads = 0;
      final w = BackgroundAlertWake(
        readJwt: () async {
          reads++;
          return 'expired-token';
        },
        fetchAlerts: (_) async => const AlertFetchUnauthorized(),
        notifier: notifier,
        readShown: (_) async => {},
        writeShown: (_) async => writes++,
        toVisible: passthrough,
      );

      expect(await w.run(), WakeOutcome.unauthorized);
      expect(reads, 1);
      expect(notifier.shown, isEmpty);
      expect(writes, 0);
    });
  });

  group('wake reconstruction during generation commit', () {
    late GatedGenerationReadStore store;
    late RecordingAlertAdapter adapter;
    late List<Map<Object?, Object?>> presentations;
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');

    setUp(() {
      store = GatedGenerationReadStore.withData({
        'flutter.$kServerUrlKey': 'http://testserver',
      });
      SharedPreferencesStorePlatform.instance = store;
      SharedPreferences.resetStatic();
      FlutterSecureStorage.setMockInitialValues({'jwt': 'session-a'});
      adapter = RecordingAlertAdapter();
      presentations = <Map<Object?, Object?>>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'show') {
          presentations.add(Map<Object?, Object?>.from(call.arguments as Map));
        }
        return null;
      });
      store.finishHistoryWrite.complete();
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    Future<void> expectReconstructedWakeFailsClosed() async {
      Future<int?> readCommittedGeneration() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        return prefs.getInt(kSessionGenerationPreferenceKey);
      }

      final wake = await buildWake(
        httpClientAdapter: adapter,
        readSessionGeneration: readCommittedGeneration,
      );
      final outcome = await wake.run();
      expect(
        adapter.calls.where((call) => call.path == '/v1/alerts'),
        isEmpty,
      );
      expect(presentations, isEmpty);
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      expect(
        prefs.getKeys().where((key) => key.startsWith('push.presented.')),
        isEmpty,
      );
      expect(outcome, WakeOutcome.superseded);
    }

    test('a failed commit permits no fetch, presentation or history write',
        () async {
      // Mutant: buildWake reads committed=0 but ignores pending=1 and presents A.
      store.failNextGenerationCommit();
      final session = SessionTokenStore();
      await expectLater(session.advanceGeneration(), throwsStateError);

      await expectReconstructedWakeFailsClosed();
    });

    test('a gated commit permits no fetch, presentation or history write',
        () async {
      // Mutant: reconstructing from committed=0 while the commit is gated wakes A.
      store.gateNextGenerationCommit();
      final session = SessionTokenStore();
      final advancement = session.advanceGeneration();
      await store.generationCommitStarted.future;
      try {
        await expectReconstructedWakeFailsClosed();
      } finally {
        store.resumeGenerationCommit.complete();
        await advancement;
      }
    });
  });

  group('split legacy writer and async generation stores', () {
    late RecordingAlertAdapter adapter;
    late List<Map<Object?, Object?>> presentations;
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');

    setUp(() {
      SharedPreferences.setMockInitialValues(
          {kServerUrlKey: 'http://testserver'});
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      FlutterSecureStorage.setMockInitialValues({'jwt': 'session-a'});
      adapter = RecordingAlertAdapter();
      presentations = <Map<Object?, Object?>>[];
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'initialize') return true;
        if (call.method == 'show') {
          presentations.add(Map<Object?, Object?>.from(call.arguments as Map));
        }
        return null;
      });
    });

    tearDown(() {
      SharedPreferencesAsyncPlatform.instance = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
    });

    test('default wake sees writer generation 1 with an empty async store',
        () async {
      final writer = SessionTokenStore();
      await writer.restore();
      await writer.advanceGeneration();

      expect(
          await SharedPreferencesAsync()
              .getInt(kSessionGenerationPreferenceKey),
          isNull);
      expect(await readPersistedSessionGeneration(), 1);
      final wake = await buildWake(httpClientAdapter: adapter);
      expect(await wake.isSessionCurrent(), isTrue);
    });

    test('default wake rejects pending-only generation state', () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(kSessionGenerationPendingPreferenceKey, 1);

      expect(await readPersistedSessionGeneration(), isNull);
      final wake = await buildWake(httpClientAdapter: adapter);
      expect(await wake.run(), WakeOutcome.superseded);
      expect(
        adapter.calls.where((call) => call.path == '/v1/alerts'),
        isEmpty,
      );
      expect(presentations, isEmpty);
      expect(
        (await SharedPreferencesAsync().getKeys())
            .where((key) => key.startsWith('push.presented.')),
        isEmpty,
      );
    });

    test('stale async generation 7 cannot satisfy writer generation 1',
        () async {
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.withData({
        kSessionGenerationPreferenceKey: 7,
      });
      final writer = SessionTokenStore();
      await writer.restore();
      await writer.advanceGeneration();

      expect(await isPersistedSessionGenerationCurrent(7), isFalse);
      expect(await isPersistedSessionGenerationCurrent(1), isTrue);
    });

    for (final staleAsyncGeneration in <int?>[null, 7]) {
      test(
          'committed generation 1 accepts its current token pair (stale async=$staleAsyncGeneration)',
          () async {
        SharedPreferencesAsyncPlatform.instance = staleAsyncGeneration == null
            ? InMemorySharedPreferencesAsync.empty()
            : InMemorySharedPreferencesAsync.withData({
                kSessionGenerationPreferenceKey: staleAsyncGeneration,
              });
        final writer = SessionTokenStore();
        await writer.restore();
        await writer.advanceGeneration();
        expect(await writer.writeSession(1, 'token-a', 'refresh-a'), isTrue);

        expect(await readPersistedSessionGeneration(), 1);
        final wake = await buildWake(httpClientAdapter: adapter);
        expect(await wake.readJwt(), 'token-a');
        final outcome = await wake.run();
        expect(
          adapter.calls.where((call) => call.path == '/v1/alerts'),
          hasLength(1),
        );
        expect(presentations, hasLength(1));
        expect(
          await SharedPreferencesAsync().getKeys(),
          contains('push.presented.g1.reconstructed-a'),
        );
        expect(outcome, WakeOutcome.shown);
      });
    }
  });

  group('the lock screen speaks the parent\'s language, and only generic text',
      () {
    final ar = lookupAppLocalizations(const Locale('ar'));
    final en = lookupAppLocalizations(const Locale('en'));

    test(
        'an Arabic family gets the Arabic category title, not the server English',
        () {
      final visible = VisibleAlert.from(
          alert('a', title: 'YouTube video flagged: cats'),
          l10n: ar,
          isEnglish: false);

      expect(visible.title, ar.alertTitleDailyLimit);
      expect(visible.title, isNot(contains('YouTube')));
    });

    test(
        'an unknown category under Arabic gives the generic Arabic title, never the server text',
        () {
      final visible = VisibleAlert.from(
        alert('a',
            category: 'brand_new_type', title: 'Some new server wording'),
        l10n: ar,
        isEnglish: false,
      );

      expect(visible.title, ar.alertTitleGeneric);
    });

    test('the body is generic and never the alert body', () {
      final visible = VisibleAlert.from(
          alert('a', body: 'searched: how to hide cuts'),
          l10n: en,
          isEnglish: true);

      expect(visible.body, en.alertPushBodyGeneric);
      expect(visible.body, isNot(contains('searched')));
    });

    test(
        'resolveAlertLanguage: stored wins, system follows the device across all 7 locales, unknown becomes English',
        () {
      expect(resolveAlertLanguage('ar', const Locale('en')), 'ar');
      expect(resolveAlertLanguage('en', const Locale('ar')), 'en');
      expect(resolveAlertLanguage('tr', const Locale('en')), 'tr');
      expect(resolveAlertLanguage('ur', const Locale('en')), 'ur');
      expect(resolveAlertLanguage('id', const Locale('en')), 'id');
      expect(resolveAlertLanguage('ms', const Locale('en')), 'ms');
      expect(resolveAlertLanguage('fr', const Locale('en')), 'fr');
      expect(resolveAlertLanguage('system', const Locale('ar')), 'ar');
      expect(resolveAlertLanguage('system', const Locale('ur')), 'ur');
      expect(resolveAlertLanguage('system', const Locale('fr')), 'fr');
      expect(resolveAlertLanguage(null, const Locale('ar')), 'ar');
      expect(resolveAlertLanguage(null, const Locale('tr')), 'tr');
      expect(resolveAlertLanguage(null, const Locale('id')), 'id');
      expect(resolveAlertLanguage(null, const Locale('ms')), 'ms');
      expect(resolveAlertLanguage(null, const Locale('fr')), 'fr');
      expect(resolveAlertLanguage(null, const Locale('de')), 'en');
      expect(resolveAlertLanguage('klingon', const Locale('en')), 'en');
    });
  });

  group('resolveBackgroundBaseUrl', () {
    test('the URL the parent typed wins, normalized', () {
      expect(resolveBackgroundBaseUrl(' 192.168.1.5:3000/ '),
          'http://192.168.1.5:3000');
    });

    test(
        'unusable input with no compile-time default is null, so the wake makes no request',
        () {
      // kDefaultServerUrl is "" in a test build (it is a compile-time define and
      // the app ships it blank on purpose), so this is the tester-build case the
      // review measured: every wake used to fail on an empty base URL.
      expect(resolveBackgroundBaseUrl(null), isNull);
      expect(resolveBackgroundBaseUrl(''), isNull);
      expect(resolveBackgroundBaseUrl('not a url'), isNull);
    });
  });

  group('persisted background session generation', () {
    test(
        'same generation is current, a changed generation and a read failure are not',
        () async {
      var stored = 1;
      Future<int?> read() async => stored;
      expect(await isPersistedSessionGenerationCurrent(1, read: read), isTrue);
      stored = 2;
      expect(await isPersistedSessionGenerationCurrent(1, read: read), isFalse);
      expect(
        await readPersistedSessionGeneration(
            read: () async => throw StateError('unreadable')),
        isNull,
      );
    });
  });
}
