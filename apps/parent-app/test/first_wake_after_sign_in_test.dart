import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate;

import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/notification_levels_provider.dart' show kNotificationCategories;
import 'package:familyshield_parent/providers/server_provider.dart'
    show kServerUrlKey;
import 'package:familyshield_parent/push/alert_notification.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/push/notification_history.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// osra#2088: a phone that was just signed in has no history of what it showed. Alerts from before the sign-in wait
/// in the list and don't ring; an open SOS and everything after the sign-in do. The rows sign in through the real
/// app code and then run the real wake against a server with its own clock.
class FamilyServer implements HttpClientAdapter {
  FamilyServer(this.now);

  /// The server's clock. The phone's clock is the real one of the test machine.
  DateTime now;
  String parentId = 'parent-1';
  bool texts = false;
  bool tokensSayWhen = true;
  bool saysTime = true;
  final alerts = <Map<String, dynamic>>[];
  final writes = <String>[];
  int _serial = 0;

  Map<String, dynamic> session() {
    String part(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final iat = now.millisecondsSinceEpoch ~/ 1000;
    final claims = {
      if (tokensSayWhen) 'iat': iat,
      'exp': iat + 7 * 86400,
      'n': ++_serial,
    };
    return {
      'token': '${part({'alg': 'none'})}.${part(claims)}.x',
      'refreshToken': 'refresh-$_serial',
    };
  }

  void alert(
    String id, {
    required DateTime at,
    String category = 'tamper',
    String severity = 'warning',
    String? type,
    List<DateTime> deliveries = const [],
    bool acknowledged = false,
  }) {
    final sent = [
      for (final (i, time) in deliveries.indexed)
        {'id': '$id-$i', 'seq': i + 1, 'createdAt': time.toIso8601String()},
    ];
    alerts
      ..removeWhere((a) => a['id'] == id)
      ..add({
        'id': id,
        'severity': severity,
        'category': category,
        'title': 'server words',
        'body': 'server words',
        'metadata': {
          if (type != null) 'type': type,
          if (sent.isNotEmpty) ...{
            'pushDeliveryId': sent.last['id'],
            'pushDeliverySeq': sent.last['seq'],
            'pushDeliveries': sent,
          },
        },
        'createdAt': at.toIso8601String(),
        'lastActivityAt': now.toIso8601String(),
        'acknowledged': acknowledged,
      });
  }

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    ResponseBody json(Object body, [int status = 200]) =>
        ResponseBody.fromString(jsonEncode(body), status, headers: {
          Headers.contentTypeHeader: ['application/json'],
          if (saysTime) 'date': [HttpDate.format(now)],
        });
    if (options.path.startsWith('/v1/alerts') && options.method != 'GET') {
      writes.add('${options.method} ${options.path}');
    }
    return switch (options.path) {
      '/v1/auth/login' when texts => json({
          'error': 'mfa_sms_required',
          'challengeId': 'challenge-1',
          'maskedPhone': '•••• 12',
        }, 401),
      '/v1/auth/login' ||
      '/v1/auth/login/sms-verify' ||
      '/v1/auth/token/refresh' =>
        json(session()),
      '/v1/family/me' => json({
          'family': {'id': 'family-of-$parentId', 'name': 'Test', 'region': 'EU'},
          'parent': {
            'id': parentId,
            'familyId': 'family-of-$parentId',
            'email': 'test@example.com',
            'displayName': 'Test Parent',
            'role': 'owner',
          },
          'children': const [],
          'devices': const [],
        }),
      '/v1/alerts' =>
        json([for (final a in alerts) if (a['acknowledged'] == false) a]),
      _ => json(const {}),
    };
  }

  @override
  void close({bool force = false}) {}
}

class _Shade implements LocalNotifier {
  _Shade(this.shown, [this.onShow]);
  final List<String> shown;
  final Future<void> Function()? onShow;

  @override
  Future<void> show(VisibleAlert alert) async {
    shown.add(alert.alertId);
    await onShow?.call();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureDateFormatting);
  const channel = MethodChannel('dexterous.com/flutter/local_notifications');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final en = lookupAppLocalizations(const Locale('en'));

  late FamilyServer server;
  late ProviderContainer app;
  late List<Map<Object?, Object?>> posts;

  ProviderContainer start() => ProviderContainer(overrides: [
        apiClientProvider.overrideWith((ref) {
          final api = ApiClient(
            sessionTokenStore:
                ref.watch(sessionScopeControllerProvider).tokenStore,
            now: () => server.now,
          );
          api.raw.httpClientAdapter = server;
          return api;
        }),
      ]);

  /// Deleting the app and installing it again: nothing is left on the phone.
  void install() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kServerUrlKey: 'http://testserver'});
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
    app = start();
  }

  Future<void> signIn() async {
    await app.read(authProvider.notifier).login('test@example.com', 'password');
    expect(app.read(authProvider).isAuthenticated, isTrue);
  }

  SessionTokenStore store() =>
      app.read(sessionScopeControllerProvider).tokenStore;

  /// The alerts one push rings for, by id.
  Future<List<String>> ring() async {
    posts.clear();
    final wake = await buildWake(httpClientAdapter: server);
    expect(await wake.run(), anyOf(WakeOutcome.shown, WakeOutcome.nothingNew));
    return [
      for (final post in posts) (post['payload'] as String).split(':').last
    ];
  }

  DateTime ago(Duration time) => server.now.subtract(time);

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    posts = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'show') posts.add(call.arguments as Map);
      return call.method == 'initialize' ? true : null;
    });
    server = FamilyServer(DateTime.now().toUtc());
    install();
  });

  tearDown(() {
    app.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    SharedPreferencesAsyncPlatform.instance = null;
  });

  // Mutants: no start point; the phone's clock instead of the server's (the two shifted rows).
  for (final (name, shift) in [
    ('with the right time', Duration.zero),
    ('a day fast', const Duration(days: -1)),
    ('a day slow', const Duration(days: 1)),
  ]) {
    test('a phone $name: old alerts stay silent, a new one rings once', () async {
      server.now = DateTime.now().toUtc().add(shift);
      for (var day = 1; day <= 7; day++) {
        server.alert('old-$day', at: ago(Duration(days: day)));
      }
      server.alert('just-before', at: ago(const Duration(seconds: 2)));
      await signIn();
      expect(await ring(), isEmpty);

      server.now = server.now.add(const Duration(seconds: 2));
      server.alert('new', at: server.now);
      expect(await ring(), ['new']);
      expect(await ring(), isEmpty);
      // They are still unread for the family: the phone told the server nothing about them.
      expect(server.alerts, hasLength(9));
      expect(server.writes, isEmpty);
    });
  }

  // Mutants: silence every category; let an SOS through that was answered.
  test('an SOS that is still open rings, however old; an answered one does not',
      () async {
    server
      ..alert('old', at: ago(const Duration(days: 2)))
      ..alert('open-sos', category: 'sos', severity: 'critical', at: ago(const Duration(days: 2)))
      ..alert('answered-sos',
          category: 'sos',
          severity: 'critical',
          at: ago(const Duration(hours: 1)),
          acknowledged: true);
    await signIn();
    expect(await ring(), ['open-sos']);
    expect(await ring(), isEmpty);
  });

  // Mutants: silence urgent ones too; let every urgent one through; let ordinary ones through for a day.
  test('an urgent alert from the 24 hours before the sign-in rings once', () async {
    server
      ..alert('urgent-25h', severity: 'critical', at: ago(const Duration(hours: 25)))
      ..alert('urgent-23h', severity: 'critical', at: ago(const Duration(hours: 23)))
      ..alert('ordinary-1h', at: ago(const Duration(hours: 1)))
      ..alert('info-1h', severity: 'info', at: ago(const Duration(hours: 1)));
    await signIn();
    expect(await ring(), ['urgent-23h']);
    expect(await ring(), isEmpty);
    expect(server.writes, isEmpty);
  });

  // Mutant: count the 24 hours from now instead of from the sign-in.
  test('the 24 hours count back from the sign-in, not from the push', () async {
    server.alert('urgent', severity: 'critical', at: ago(const Duration(hours: 20)));
    await signIn();
    server.now = server.now.add(const Duration(hours: 10));
    expect(await ring(), ['urgent']);
  });

  // Mutant: post urgent alerts outside the limit.
  for (final count in [5, 7]) {
    test('$count urgent alerts together stay within five per push, the open SOS first', () async {
      server.alert('sos', category: 'sos', severity: 'critical', at: ago(const Duration(days: 3)));
      for (var hour = 1; hour <= count; hour++) {
        server.alert('urgent-$hour', severity: 'critical', at: ago(Duration(hours: hour)));
      }
      await signIn();
      expect(await ring(), ['sos', 'urgent-4', 'urgent-3', 'urgent-2', 'urgent-1']);
      expect(await ring(), isEmpty);
    });
  }

  // Mutants: the newest take the slots whatever their level; a locked category goes before an urgent chat; an urgent
  // chat goes before an urgent removal of protection or an SOS.
  test('more alerts than fit: urgent ones go before ordinary ones, and nothing rings twice', () async {
    server
      ..alert('sos', category: 'sos', severity: 'critical', at: ago(const Duration(days: 3)))
      ..alert('removal', severity: 'critical', at: ago(const Duration(hours: 23)))
      ..alert('chat', category: 'social_concern', severity: 'critical', at: ago(const Duration(hours: 22)));
    await signIn();
    for (var i = 1; i <= 5; i++) {
      server.now = server.now.add(const Duration(minutes: 1));
      server.alert('ordinary-$i', category: i.isEven ? 'tamper' : 'social_concern', at: server.now);
    }
    expect(await ring(), ['sos', 'removal', 'chat', 'ordinary-2', 'ordinary-4']);
    expect(await ring(), isEmpty);

    // Four newer urgent chats and an SOS fill every slot but one: the removal keeps it.
    server.alert('sos-2', category: 'sos', severity: 'critical', at: server.now);
    server.alert('removal-2', severity: 'critical', at: server.now);
    for (var i = 1; i <= 4; i++) {
      server.now = server.now.add(const Duration(minutes: 1));
      server.alert('chat-$i', category: 'social_concern', severity: 'critical', at: server.now);
    }
    expect(await ring(), unorderedEquals(['sos-2', 'removal-2', 'chat-2', 'chat-3', 'chat-4']));
    expect(await ring(), isEmpty);
  });

  // Mutant: go by the alert's own time instead of the time of each delivery.
  test('an old group of messages rings for its new message only', () async {
    final first = ago(const Duration(days: 1));
    final second = ago(const Duration(hours: 20));
    server.alert('chat',
        category: 'social_concern', at: first, deliveries: [first, second]);
    await signIn();
    expect(await ring(), isEmpty);
    server.now = server.now.add(const Duration(minutes: 5));
    server.alert('chat',
        category: 'social_concern',
        at: first,
        deliveries: [first, second, server.now]);
    expect(await ring(), ['chat']);
    expect(await ring(), isEmpty);
  });

  // Mutant: a sign-in over a session that is still stored keeps the first one's time.
  test('signing in again without signing out first: the same', () async {
    await signIn();
    server.now = server.now.add(const Duration(hours: 1));
    server.alert('between', at: server.now);
    server.now = server.now.add(const Duration(hours: 1));
    await signIn();
    expect(await ring(), isEmpty);
  });

  // Mutant: no start point after the first sign-in on a phone.
  test('signing out and in again on the same phone behaves the same', () async {
    server.alert('first', at: ago(const Duration(days: 1)));
    await signIn();
    server.now = server.now.add(const Duration(hours: 1));
    server.alert('seen', at: server.now);
    expect(await ring(), ['seen']);

    await app.read(authProvider.notifier).logout();
    server.now = server.now.add(const Duration(hours: 1));
    server.alert('while-signed-out', at: server.now);
    server.now = server.now.add(const Duration(hours: 1));
    await signIn();
    expect(await ring(), isEmpty);
    server.now = server.now.add(const Duration(minutes: 1));
    server.alert('new', at: server.now);
    expect(await ring(), ['new']);
  });

  // Mutant: lose the time when the session moves on for another parent.
  test('another parent signs in on the same phone: the same', () async {
    await signIn();
    await app.read(authProvider.notifier).logout();
    server
      ..parentId = 'parent-2'
      ..alert('old', at: ago(const Duration(days: 1)));
    await app.read(authProvider.notifier).login('test@example.com', 'password');
    // The app starts its screens again for the new parent, with the sign-in it moved on.
    final generation = store().generation;
    app.dispose();
    app = start();
    await store().restore();
    expect(store().generation, generation);
    await app.read(authProvider.notifier).bootstrap();
    expect(app.read(authProvider).parent?.id, 'parent-2');
    expect(await ring(), isEmpty);
    server.now = server.now.add(const Duration(minutes: 1));
    server.alert('new', at: server.now);
    expect(await ring(), ['new']);
  });

  test('a sign-in with a texted code: the same', () async {
    server
      ..texts = true
      ..alert('old', at: ago(const Duration(days: 1)));
    final auth = app.read(authProvider.notifier);
    await auth.login('test@example.com', 'password');
    await auth.verifySmsLogin('123456');
    expect(app.read(authProvider).isAuthenticated, isTrue);
    expect(await ring(), isEmpty);
    server.now = server.now.add(const Duration(minutes: 1));
    server.alert('new', at: server.now);
    expect(await ring(), ['new']);
  });

  // Mutants: every new token starts again, or drops the time.
  group('an alert whose push was lost still rings after', () {
    Future<void> lostThen(Future<void> Function() change) async {
      server.alert('old', at: ago(const Duration(days: 1)));
      await signIn();
      server.now = server.now.add(const Duration(hours: 1));
      server.alert('lost', at: server.now);
      server.now = server.now.add(const Duration(days: 2));
      final before = await store().readAccess(store().generation);
      await change();
      expect(await store().readAccess(store().generation), isNot(before));
      expect(await ring(), ['lost']);
    }

    test('the open app renewed the sign-in',
        () => lostThen(() => app.read(apiClientProvider).renewSessionIfOld()));

    test('a refused request renewed the sign-in', () => lostThen(() async {
          final generation = store().generation;
          final refresh = await store().readRefresh(generation);
          final next = server.session();
          await store().completeRefresh(generation, refresh!,
              next['token'] as String, next['refreshToken'] as String);
        }));

    test('the password was changed', () => lostThen(() async {
          final next = server.session();
          await app.read(authProvider.notifier).adoptSession(
              next['token'] as String, next['refreshToken'] as String);
        }));

    test('two-step verification was switched on', () => lostThen(() async {
          final next = server.session();
          await app.read(apiClientProvider).storeSession(
              next['token'] as String, next['refreshToken'] as String);
        }));
  });

  // Mutant: treat a missing time as "now".
  test('an app update changes nothing, also after the next renewal', () async {
    server
      ..alert('known', at: ago(const Duration(days: 2)))
      ..alert('missed', at: ago(const Duration(days: 1)));
    final old = server.session();
    // What the app before this change stored, and one alert it had shown.
    FlutterSecureStorage.setMockInitialValues({
      'jwt': old['token'] as String,
      'refresh': old['refreshToken'] as String,
      'parent_session_pair_v1': jsonEncode({
        'generation': 0,
        'access': old['token'],
        'refresh': old['refreshToken'],
      }),
    });
    await SharedPreferencesAsync().setInt('push.presented.known', 1);
    expect(await ring(), ['missed']);

    server.now = server.now.add(const Duration(days: 2));
    await app.read(apiClientProvider).renewSessionIfOld();
    server.alert('later', at: ago(const Duration(days: 1)));
    expect(await ring(), ['later']);
  });

  test('a sign-in that does not say when it was made silences nothing',
      () async {
    server
      ..tokensSayWhen = false
      ..alert('old', at: ago(const Duration(days: 1)));
    await signIn();
    expect(await ring(), ['old']);
  });

  // Mutant: let a failed read of the sign-in's time end the wake.
  test('a time that cannot be read silences nothing', () async {
    final shown = <String>[];
    final wake = BackgroundAlertWake(
      readJwt: () async => 'token',
      fetchAlerts: (_) async => AlertFetchOk([
        Alert.fromJson({
          'id': 'old',
          'severity': 'critical',
          'category': 'tamper',
          'title': 'server words',
          'body': 'server words',
          'createdAt': ago(const Duration(days: 1)).toIso8601String(),
          'acknowledged': false,
        }),
      ]),
      notifier: _Shade(shown),
      readShown: (_) async => {},
      writeShown: (_) async {},
      readSignedInAt: () async => throw PlatformException(code: 'locked'),
      toVisible: (alert) =>
          VisibleAlert(alertId: alert.id, title: alert.title, body: alert.body),
    );
    expect(await wake.run(), WakeOutcome.shown);
    expect(shown, ['old']);
  });

  group('a day after it was recorded', () {
    // What the phone noted is gone, as if Android had stopped the app or the note couldn't be read.
    Future<void> forget() => NotificationHistory().clear();

    // Mutants: no age limit; go by the phone's clock (the shifted rows).
    for (final shift in [Duration.zero, const Duration(days: 3), const Duration(days: -3)]) {
      test('good news no longer rings, a danger still does (phone off by ${shift.inDays} days)', () async {
        server.now = DateTime.now().toUtc().add(shift);
        await signIn();
        server.now = server.now.add(const Duration(minutes: 1));
        server
          ..alert('protected', category: 'tamper', type: 'setup_complete', severity: 'info', at: server.now)
          ..alert('message', category: 'social_concern', severity: 'warning', at: server.now)
          ..alert('sos', category: 'sos', severity: 'critical', at: server.now);
        expect(await ring(), unorderedEquals(['protected', 'message', 'sos']));
        await forget();
        server.now = server.now.add(const Duration(hours: 23));
        expect(await ring(), unorderedEquals(['protected', 'message', 'sos']));
        await forget();
        server.now = server.now.add(const Duration(hours: 2));
        expect(await ring(), unorderedEquals(['message', 'sos']));
        expect(server.writes, isEmpty);
      });
    }

    // One row for each type. Mutants: take any name out of the lists, or put one in.
    group('by type', () {
      final now = DateTime.utc(2026, 12, 31, 12);
      bool rings(String category, {String? type, String severity = 'warning', Duration age = const Duration(days: 2)}) =>
          planNotifications(
            alerts: [
              Alert.fromJson({
                'id': 'x',
                'severity': severity,
                'category': category,
                'createdAt': now.subtract(age).toIso8601String(),
                'acknowledged': false,
                'metadata': {if (type != null) 'type': type},
              }),
            ],
            alreadyShown: const {},
            serverNow: now,
          ).toShow.isNotEmpty;

      const informs = {
        'screen_time_exceeded', 'geofence', 'install_request', 'app_first_used', 'ring',
      };
      for (final category in {
        ...serverAlertCategories,
        ...kNotificationCategories,
        'device_pin_reset',
        'after_restore',
        'consent_wait',
        'service_pause',
        'not_known_yet',
      }) {
        test('$category: ${informs.contains(category) ? 'silent' : 'rings'} after a day', () {
          expect(rings(category), !informs.contains(category));
          expect(rings(category, age: const Duration(hours: 24)), isTrue);
          expect(rings(category, severity: 'critical'), isTrue);
        });
      }

      // One type, split by severity. An ordinary restart never rings, at any age. Mutants: put the category into
      // `kOnlyInforms`; let everything but `warning` be silent; take the split out.
      for (final (severity, informs) in [('info', true), ('warning', false), ('not_known_yet', false)]) {
        test('device_restarted, $severity: ${informs ? 'silent' : 'rings'} after a day', () {
          expect(rings('device_restarted', severity: severity), !informs);
          final alert = Alert.fromJson({
            'id': 'x', 'severity': severity, 'category': 'device_restarted', 'acknowledged': false,
          });
          expect(alertOnlyInforms(alert), informs);
        });
      }

      const goodNews = ['setup_complete', 'replaced', 'location_restored', 'accessibility_restored'];
      const attention = [
        'accessibility', 'accessibility_off', 'agent_data_cleared', 'app_uninstalled', 'battery_exemption_lost',
        'battery_setting_opened', 'block_bypass', 'computer_zone_changed', 'consent_withdrawn',
        'content_filter_disconnected', 'device_admin_removed', 'device_replaced', 'device_silent',
        'location_disabled', 'lock_page_disturbed', 'lock_screen_missing', 'miui_launch_blocked',
        'notifications_off', 'overlay_revoked', 'parent_pin_count_reset', 'parent_pin_locked', 'parent_pin_set',
        'permission_missing', 'precise_location_off', 'private_dns_bypass', 'protection_ended',
        'protection_on_again', 'protection_removed_for_uninstall', 'protection_screen_opened', 'proxy_disabled',
        'proxy_failed', 'restriction_store_write_failed', 'setup_incomplete', 'setup_incomplete_permissions',
        'time_zone_check', 'tray_offline_fallback', 'tray_pipe_create_failed', 'unlocked_by_parent_pin',
        'unpaired_by_parent_pin', 'not_known_yet',
      ];
      for (final type in goodNews) {
        test('$type: silent after a day', () => expect(rings('tamper', type: type), isFalse));
      }
      for (final type in attention) {
        test('$type: rings after a day', () => expect(rings('tamper', type: type), isTrue));
      }

      // A child asks for time or an app in the same category as a blocked app.
      test('an open request rings after a day', () {
        final alert = Alert.fromJson({
          'id': 'x',
          'severity': 'info',
          'category': 'app_blocked',
          'createdAt': now.subtract(const Duration(days: 2)).toIso8601String(),
          'acknowledged': false,
          'metadata': {'requestType': 'access', 'requestId': 'r'},
        });
        expect(planNotifications(alerts: [alert], alreadyShown: const {}, serverNow: now).toShow, hasLength(1));
      });
    });

    // A parent whose phone was off for a day. Mutants: hold every old alert back; write no note.
    test('a 30 hour old message alert and an unknown type ring once and not a second time', () async {
      await signIn();
      server.now = server.now.add(const Duration(minutes: 1));
      server
        ..alert('message', category: 'social_concern', severity: 'info', at: server.now)
        ..alert('unknown', category: 'not_known_yet', severity: 'info', at: server.now)
        ..alert('installed', category: 'install_request', severity: 'info', at: server.now);
      server.now = server.now.add(const Duration(hours: 30));
      expect(await ring(), unorderedEquals(['message', 'unknown']));
      expect(await ring(), isEmpty);
    });

    // Mutant: take the alert's own time for a group.
    test('an old group still rings for its new entry', () async {
      await signIn();
      final first = server.now.add(const Duration(seconds: 1));
      server.now = server.now.add(const Duration(days: 3));
      server.alert('place', category: 'geofence', at: first, deliveries: [first, server.now]);
      expect(await ring(), ['place']);
    });

    // Mutant: treat a missing time as the phone's time.
    test('a server that does not say its time silences nothing', () async {
      server
        ..saysTime = false
        ..now = DateTime.now().toUtc().subtract(const Duration(days: 5));
      await signIn();
      server.now = server.now.add(const Duration(seconds: 1));
      server.alert('old', category: 'geofence', at: server.now);
      server.now = server.now.add(const Duration(days: 3));
      expect(await ring(), ['old']);
    });
  });

  group('what was shown is noted at once', () {
    late List<String> shown;
    late Set<String> note;
    BackgroundAlertWake wake({
      required Future<void> Function(Set<String>) write,
      Future<void> Function()? onShow,
    }) =>
        BackgroundAlertWake(
          readJwt: () async => 'token',
          fetchAlerts: (_) async => AlertFetchOk([
            for (final id in ['a', 'b', 'c'])
              Alert.fromJson({
                'id': id,
                'severity': 'warning',
                'category': 'tamper',
                'createdAt': server.now.toIso8601String(),
                'acknowledged': false,
              }),
          ]),
          notifier: _Shade(shown, onShow),
          claimer: AlertPresentationClaimer(),
          readShown: (_) async => {...note},
          writeShown: write,
          toVisible: (alert) => VisibleAlert(alertId: alert.id, title: '', body: ''),
        );
    setUp(() {
      shown = [];
      note = {};
    });

    // Mutant: write the note once, after the last notification.
    test('Android stops the app at the third one: only that one rings again', () async {
      final stopped = Completer<void>();
      unawaited(wake(
        write: (keys) async => note.addAll(keys),
        onShow: () => shown.length == 3 ? stopped.future : Future.value(),
      ).run());
      await pumpEventQueue();
      expect(shown, ['a', 'b', 'c']);
      expect(note, {'a', 'b'});
    });

    // Mutant: let a failed note stop the wake; give up the note after one failure.
    test('a note that fails once holds nothing up and is written at the end', () async {
      var tries = 0;
      expect(
          await wake(write: (keys) async {
            if (++tries == 1) throw PlatformException(code: 'busy');
            note.addAll(keys);
          }).run(),
          WakeOutcome.shown);
      expect(shown, ['a', 'b', 'c']);
      expect(note, {'a', 'b', 'c'});
    });
  });

  // The edges Biso asked for (8252511938).
  test('the edges: 24 hours to the second, and the second of the sign-in', () {
    final signedIn = DateTime.utc(2026, 12, 30, 12);
    List<String> planned(String severity, Duration before) => [
          for (final d in planNotifications(
            alerts: [
              Alert.fromJson({
                'id': 'x',
                'severity': severity,
                'category': 'tamper',
                'createdAt': signedIn.subtract(before).toIso8601String(),
                'acknowledged': false,
              }),
            ],
            alreadyShown: const {},
            signedInAt: signedIn,
          ).toShow)
            d.alert.id,
        ];
    expect(planned('critical', const Duration(hours: 24)), ['x']);
    expect(planned('critical', const Duration(hours: 24, milliseconds: 1)), isEmpty);
    expect(planned('warning', Duration.zero), ['x']);
    expect(planned('warning', const Duration(milliseconds: 1)), isEmpty);
  });

  // Ahmed's report named message alerts without the time.
  test('a message alert shown late says when it happened, like any other', () async {
    server.now = ago(const Duration(days: 2));
    await signIn();
    server.now = server.now.add(const Duration(days: 1));
    server
      ..alert('chat',
          category: 'social_concern', at: server.now, deliveries: [server.now])
      ..alert('protected', at: server.now);
    expect(await ring(), unorderedEquals(['chat', 'protected']));
    final bodies = {for (final post in posts) post['body'] as String};
    expect(bodies, hasLength(1));
    expect(bodies.single, startsWith('Recorded by OSRA yesterday at '));
    expect(bodies.single, endsWith('\n${en.alertPushBodyGeneric}'));
  });
}
