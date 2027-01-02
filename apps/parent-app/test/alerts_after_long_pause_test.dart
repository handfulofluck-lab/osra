import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/server_provider.dart'
    show kServerUrlKey;
import 'package:familyshield_parent/push/alert_notification.dart';
import 'package:familyshield_parent/push/app_read_alerts.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:familyshield_parent/push/notification_history.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// osra#2088: a push to a signed-in Android parent phone is never silent, the sign-in is kept fresh by the open
/// app, and a late notification says when its alert was recorded.

final en = lookupAppLocalizations(const Locale('en'));

Alert alertOf(
  String id, {
  String category = 'tamper',
  DateTime? at,
  Map<String, dynamic> metadata = const {},
}) =>
    Alert.fromJson({
      'id': id,
      'severity': 'critical',
      'category': category,
      'title': 'server words',
      'body': 'server words',
      'metadata': metadata,
      'createdAt': (at ?? DateTime.now()).toUtc().toIso8601String(),
      'acknowledged': false,
    });

class Shade implements LocalNotifier {
  Shade(this.clock);
  final Duration Function() clock;
  final shown = <VisibleAlert>[];
  final heardAt = <Duration>[];

  /// What is on the screen: one row per id, like the system's shade.
  final rows = <String, VisibleAlert>{};

  @override
  Future<void> show(VisibleAlert alert) async {
    shown.add(alert);
    heardAt.add(clock());
    rows[alert.alertId] = alert;
  }

  @override
  Future<void> dismiss(VisibleAlert alert) async => rows.remove(alert.alertId);
}

/// The server's side of a sign-in: seven days, one use per refresh token, and a token seen twice ends every
/// session of the account (`services/api/src/routes/auth.ts`).
class SignInServer implements HttpClientAdapter {
  SignInServer(this.now);
  DateTime now;
  int _serial = 0;
  final live = <String>{};
  final used = <String>{};
  final renewals = <String>[];
  final loggedOut = <String>[];
  bool accountSignedOut = false;

  /// An answer to a renewal instead of the usual one, given before (`usesToken` false) or after the token is used.
  ({int status, Object? body, bool usesToken})? renewalAnswer;

  /// Runs in the middle of a renewal, before (`true`) or after the token is used up.
  FutureOr<void> Function(bool before)? onRenewal;

  String jwt() {
    String part(Object o) =>
        base64Url.encode(utf8.encode(jsonEncode(o))).replaceAll('=', '');
    final iat = now.millisecondsSinceEpoch ~/ 1000;
    return '${part({'alg': 'none'})}.${part({
          'iat': iat,
          'exp': iat + 7 * 86400,
          'n': ++_serial
        })}.x';
  }

  String refreshToken() {
    final token = 'refresh-${++_serial}';
    live.add(token);
    return token;
  }

  bool accepts(String? header) {
    if (accountSignedOut || header == null) return false;
    final claims = jsonDecode(utf8.decode(base64Url.decode(
            base64Url.normalize(header.split(' ').last.split('.')[1]))))
        as Map;
    return now.millisecondsSinceEpoch ~/ 1000 < (claims['exp'] as int);
  }

  ResponseBody _json(int status, Object body) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json']
      });

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    if (options.path == '/v1/auth/logout') {
      loggedOut.add((options.data as Map)['refreshToken'] as String);
      return _json(200, {'ok': true});
    }
    if (options.path == '/v1/auth/token/refresh') {
      final token = (options.data as Map)['refreshToken'] as String;
      renewals.add(token);
      final answer = renewalAnswer;
      ResponseBody given() => answer!.body == null
          ? ResponseBody.fromString('<html>', answer.status, headers: {
              Headers.contentTypeHeader: ['text/html']
            })
          : _json(answer.status, answer.body!);
      if (answer != null && !answer.usesToken) return given();
      await onRenewal?.call(true);
      if (used.contains(token)) {
        accountSignedOut = true;
        return _json(401, {'error': 'refresh_token_reused'});
      }
      if (accountSignedOut || !live.remove(token)) {
        return _json(401, {'error': 'invalid_refresh_token'});
      }
      used.add(token);
      await onRenewal?.call(false);
      if (answer != null) return given();
      return _json(200, {'token': jwt(), 'refreshToken': refreshToken()});
    }
    return accepts(options.headers['Authorization'] as String?)
        ? _json(200, const [])
        : _json(401, {'error': 'unauthorized'});
  }

  @override
  void close({bool force = false}) {}
}

class BrokenSettings extends InMemorySharedPreferencesStore {
  BrokenSettings() : super.empty();

  /// How many more reads fail.
  int failures = 1000;
  int reads = 0;

  @override
  Future<Map<String, Object>> getAllWithParameters(
      GetAllParameters parameters) async {
    reads++;
    if (failures > 0) {
      failures--;
      throw PlatformException(code: 'settings');
    }
    return super.getAllWithParameters(parameters);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(configureDateFormatting);

  group('a push whose alerts cannot be read', () {
    /// Runs one wake on a fake clock and returns the shade.
    Shade push(
      FakeAsync time,
      Future<Object> Function(String jwt) fetch, {
      bool sos = false,
      bool appOpen = false,
      Future<String?> Function()? readJwt,
      Shade? shade,
      List<Set<String>>? remembered,
      List<WakeOutcome>? outcomes,
    }) {
      final start = time.elapsed;
      final row = shade ?? Shade(() => time.elapsed - start);
      unawaited(BackgroundAlertWake(
        readJwt: readJwt ?? () async => 'sign-in',
        fetchAlerts: fetch,
        notifier: row,
        readShown: (_) async => {},
        writeShown: (keys) async => remembered?.add(keys),
        toVisible: (a) => VisibleAlert.from(a, l10n: en, isEnglish: true),
        unreadNotice: ({required bool sos}) =>
            VisibleAlert.unread(l10n: en, sos: sos),
        appRenewsSignIn: appOpen,
        claimer: AlertPresentationClaimer(),
      ).run(sos: sos).then((o) => outcomes?.add(o)));
      time.flushMicrotasks();
      return row;
    }

    Future<Object> refused(String _) async => const AlertFetchUnauthorized();

    test('rows 1 and 2: an expired sign-in is heard at once, an SOS as an SOS',
        () {
      fakeAsync((time) {
        final remembered = <Set<String>>[];
        final sos = push(time, refused, sos: true, remembered: remembered);
        expect(sos.shown.single.title, en.alertTitleSos);
        expect(sos.shown.single.body, en.alertBodySos);
        expect(sos.heardAt.single, Duration.zero);

        final other = push(time, refused, remembered: remembered);
        expect(other.shown.single.title, 'OSRA alert');
        expect(other.shown.single.body, en.alertPushBodyGeneric);
        for (final row in [sos.shown.single, other.shown.single]) {
          expect(row.quiet, isFalse);
        }
        // Nothing counts as shown, so the real alert still comes.
        expect(remembered, isEmpty);
      });
    });

    // #2031. Mutant: leave out the `helpUnread` branch in run(), and the child's message makes no sound.
    test("a child's message that can't be read is heard, and a readable page without news stays silent", () {
      fakeAsync((time) {
        final outcomes = <WakeOutcome>[];
        final unread = push(time, (_) async => const AlertFetchOk([], helpUnread: true), outcomes: outcomes);
        expect(unread.shown.single.body, en.alertPushBodyGeneric);
        expect(unread.shown.single.quiet, isFalse);
        final nothing = push(time, (_) async => const AlertFetchOk([]), outcomes: outcomes);
        expect(nothing.shown, isEmpty);
        expect(outcomes, [WakeOutcome.nothingNew, WakeOutcome.nothingNew]);
      });
    });

    test('row 3: two pushes are both heard and leave one row', () {
      fakeAsync((time) {
        final shade = push(time, refused);
        push(time, refused, shade: shade);
        expect(shade.shown, hasLength(2));
        expect(shade.rows, hasLength(1));
      });
    });

    test('a later alert neither replaces an SOS row nor repeats its words', () {
      fakeAsync((time) {
        final shade = push(time, refused, sos: true);
        push(time, refused, shade: shade);
        expect(shade.rows.values.map((r) => r.title),
            [en.alertTitleSos, en.alertPushTitleGeneric]);
      });
    });

    final failures = <String, Future<Object> Function(String)>{
      'server error': (_) async => const AlertFetchFailed('badResponse'),
      'no network': (_) async => const AlertFetchFailed('connectionError'),
      'a crash in the read': (_) async => throw StateError('boom'),
      'an answer that never comes': (_) => Completer<Object>().future,
    };
    for (final entry in failures.entries) {
      test('row 4: ${entry.key} is heard after 5 or 6 seconds, once', () {
        fakeAsync((time) {
          final shade = push(time, entry.value, sos: true);
          time.elapse(const Duration(seconds: 4));
          expect(shade.shown, isEmpty);
          time.elapse(const Duration(minutes: 1));
          expect(shade.shown.single.body, en.alertBodySos);
          expect(shade.heardAt.single,
              lessThanOrEqualTo(const Duration(seconds: 6)));
        });
      });
    }

    test('a second try that works brings the alert itself and no notice', () {
      fakeAsync((time) {
        var tries = 0;
        final shade = push(
          time,
          (_) async => ++tries == 1
              ? const AlertFetchFailed('connectionError')
              : AlertFetchOk([alertOf('a')]),
        );
        time.elapse(const Duration(seconds: 2));
        expect(shade.shown.map((r) => r.alertId), ['a']);
      });
    });

    test('a slow answer: notice first, then the alert takes its place', () {
      fakeAsync((time) {
        final outcomes = <WakeOutcome>[];
        final shade = push(
          time,
          (_) => Future.delayed(const Duration(seconds: 9),
              () => AlertFetchOk([alertOf('a')])),
          outcomes: outcomes,
        );
        time.elapse(const Duration(seconds: 7));
        expect(shade.rows.values.single.isUnreadNotice, isTrue);
        time.elapse(const Duration(seconds: 3));
        expect(shade.rows.keys, ['a']);
        expect(outcomes, [WakeOutcome.shown]);
      });
    });

    test('row 5: signed out is silent, also when it happens during the read',
        () {
      fakeAsync((time) {
        final before = push(time, refused, readJwt: () async => null);
        String? jwt = 'sign-in';
        final during = push(
          time,
          (_) async {
            jwt = null;
            return const AlertFetchUnauthorized();
          },
          sos: true,
          readJwt: () async => jwt,
        );
        time.elapse(const Duration(minutes: 1));
        expect(before.shown, isEmpty);
        expect(during.shown, isEmpty);
      });
    });

    // Mutant: read an error of the storage as "signed out".
    test('a storage that cannot be read is heard, an SOS as an SOS', () {
      fakeAsync((time) {
        Future<String?> broken() => Future.error(PlatformException(code: 'keystore'));
        final other = push(time, refused, readJwt: broken);
        final sos = push(time, refused, sos: true, readJwt: broken);
        final stuck = push(time, refused, readJwt: () => Completer<String?>().future);
        time.elapse(const Duration(minutes: 1));
        expect(other.shown.map((r) => r.title), [en.alertPushTitleGeneric]);
        expect(sos.shown.map((r) => r.title), [en.alertTitleSos]);
        expect(stuck.shown.map((r) => r.title), [en.alertPushTitleGeneric]);
        for (final shade in [other, sos, stuck]) {
          expect(shade.heardAt.single, lessThan(const Duration(seconds: 10)));
        }
      });
    });

    test('a storage that works at the second try brings the alert itself', () {
      fakeAsync((time) {
        var tries = 0;
        final shade = push(
          time,
          (_) async => AlertFetchOk([alertOf('a')]),
          readJwt: () async =>
              tries++ == 0 ? throw PlatformException(code: 'keystore') : 'sign-in',
        );
        time.elapse(const Duration(minutes: 1));
        expect(shade.shown.map((r) => r.alertId), ['a']);
      });
    });

    test('with the app open, the wake waits for the app to renew', () {
      fakeAsync((time) {
        var jwt = 'old';
        final shade = push(
          time,
          (token) async => token == 'new'
              ? AlertFetchOk([alertOf('a')])
              : const AlertFetchUnauthorized(),
          appOpen: true,
          readJwt: () async => jwt,
        );
        Timer(const Duration(milliseconds: 500), () => jwt = 'new');
        time.elapse(const Duration(seconds: 20));
        expect(shade.shown.map((r) => r.alertId), ['a']);
      });
    });
  });

  group('on the phone', () {
    const channel = MethodChannel('dexterous.com/flutter/local_notifications');
    late List<MethodCall> calls;

    Future<void> run(TargetPlatform platform, {bool sos = false}) async {
      debugDefaultTargetPlatformOverride = platform;
      if (platform == TargetPlatform.android) {
        AndroidFlutterLocalNotificationsPlugin.registerWith();
      } else {
        IOSFlutterLocalNotificationsPlugin.registerWith();
      }
      final server = SignInServer(DateTime.now());
      final expired = server.jwt();
      server.now = server.now.add(const Duration(days: 8));
      FlutterSecureStorage.setMockInitialValues({'jwt': expired});
      final wake = await buildWake(httpClientAdapter: server);
      expect(await wake.run(sos: sos), WakeOutcome.unauthorized);
      expect(server.renewals, isEmpty);
    }

    setUp(() {
      SharedPreferences.setMockInitialValues(
          {kServerUrlKey: 'http://testserver'});
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'initialize' ? true : null;
      });
    });
    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      SharedPreferencesAsyncPlatform.instance = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    List<Map> shown() => [
          for (final c in calls)
            if (c.method == 'show') c.arguments as Map
        ];

    test('Android gets the same loud row twice, and the open app takes it down',
        () async {
      await run(TargetPlatform.android);
      await run(TargetPlatform.android);
      await run(TargetPlatform.android, sos: true);
      expect(shown(), hasLength(3));
      expect(shown()[0]['id'], shown()[1]['id']);
      expect(shown()[2]['id'], isNot(shown()[0]['id']));
      expect(shown()[2]['title'], en.alertTitleSos);
      for (final row in shown()) {
        final specifics = row['platformSpecifics'] as Map;
        expect(specifics['channelId'], FlutterLocalNotifier.channelId);
        expect(specifics['playSound'], isTrue);
        expect(specifics['onlyAlertOnce'], isFalse);
        expect(row['payload'], anyOf(isNull, isEmpty));
      }
      expect(
          (await SharedPreferencesAsync().getKeys())
              .where((k) => k.startsWith('push.presented.')),
          isEmpty);

      calls.clear();
      await FlutterLocalNotifier.dismissUnreadNotices();
      expect(calls.where((c) => c.method == 'cancel'), hasLength(2));
    });

    test('a damaged sign-in record is heard, and no record is silent',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      FlutterSecureStorage.setMockInitialValues(
          {'parent_session_pair_v1': 'damaged'});
      final server = SignInServer(DateTime.now());
      expect(await (await buildWake(httpClientAdapter: server)).run(sos: true),
          WakeOutcome.failed);
      expect(shown().map((r) => r['title']), [en.alertTitleSos]);
      calls.clear();
      FlutterSecureStorage.setMockInitialValues({});
      expect(await (await buildWake(httpClientAdapter: server)).run(sos: true),
          WakeOutcome.signedOut);
      expect(shown(), isEmpty);
    });

    // Mutant: end the wake when the settings file can't be opened.
    group('a settings file that cannot be opened', () {
      late BrokenSettings settings;
      setUp(() {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        AndroidFlutterLocalNotificationsPlugin.registerWith();
        FlutterSecureStorage.setMockInitialValues({'jwt': 'sign-in'});
        SharedPreferencesStorePlatform.instance = settings = BrokenSettings();
        SharedPreferences.resetStatic();
      });

      Future<WakeOutcome> wake({bool sos = false}) async =>
          (await buildWake(httpClientAdapter: SignInServer(DateTime.now())))
              .run(sos: sos);

      test('is heard, an SOS as an SOS', () async {
        expect(await wake(), WakeOutcome.failed);
        expect(await wake(sos: true), WakeOutcome.failed);
        expect(shown().map((r) => r['title']),
            [en.alertPushTitleGeneric, en.alertTitleSos]);
      });

      test('stays silent when the parent has signed out', () async {
        for (final storage in <Map<String, String>>[
          {},
          {
            'parent_session_pair_v1':
                '{"generation":3,"access":null,"refresh":null}'
          },
        ]) {
          FlutterSecureStorage.setMockInitialValues(storage);
          expect(await wake(sos: true), WakeOutcome.signedOut);
        }
        expect(shown(), isEmpty);
      });

      test('a second try that works goes on as usual', () async {
        settings.failures = 1;
        await wake();
        expect(settings.reads, greaterThan(1));
        expect(settings.failures, 0);
      });

      test('an iPhone adds nothing to the banner of the system', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        IOSFlutterLocalNotificationsPlugin.registerWith();
        expect(await wake(sos: true), WakeOutcome.failed);
        expect(shown(), isEmpty);
      });
    });

    test('only an app on the screen answers a notice or marks an alert as seen',
        () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AndroidFlutterLocalNotificationsPlugin.registerWith();
      final binding = TestWidgetsFlutterBinding.instance;
      final old =
          alertOf('a', at: DateTime.now().subtract(const Duration(hours: 1)));
      Future<int> marks() async => (await SharedPreferencesAsync().getKeys())
          .where((k) => k.startsWith('push.presented.'))
          .length;
      Future<void> read() async {
        noteAlertsRead();
        noteAlertsSeen([old]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      addTearDown(() =>
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await read();
      expect(calls.where((c) => c.method == 'cancel'), isEmpty);
      expect(await marks(), 0);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await read();
      expect(calls.where((c) => c.method == 'cancel'), hasLength(2));
      expect(await marks(), 1);
    });

    test('row 10: the iPhone adds nothing to the banner the system shows',
        () async {
      await run(TargetPlatform.iOS);
      expect(shown(), isEmpty);
    });
  });

  group('the open app keeps the sign-in fresh', () {
    late SignInServer server;
    late SessionTokenStore store;
    var refusals = 0;

    ApiClient open() => ApiClient(sessionTokenStore: store, now: () => server.now)
      ..raw.options.baseUrl = 'http://testserver'
      ..raw.httpClientAdapter = server;

    Future<bool> signInWorks() async =>
        server.accepts('Bearer ${await store.readAccess(0)}');

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      refusals = 0;
      server = SignInServer(DateTime.utc(2026, 12, 1, 8));
      store = SessionTokenStore()..onTerminalSessionRefusal = () => refusals++;
      await store.writeSession(0, server.jwt(), server.refreshToken());
    });

    test('row 7: used daily for eight days, there is no gap', () async {
      for (var day = 0; day < 8; day++) {
        // A push at any hour of the day finds a valid sign-in.
        server.now = server.now.add(const Duration(hours: 24, minutes: 5));
        expect(await signInWorks(), isTrue, reason: 'day $day');
        await open().renewSessionIfOld();
      }
      expect(server.renewals, hasLength(8));
      expect(server.renewals.toSet(), hasLength(8));
      expect(server.accountSignedOut, isFalse);
    });

    test('a sign-in younger than a day is left alone', () async {
      server.now = server.now.add(const Duration(hours: 23));
      await open().renewSessionIfOld();
      expect(server.renewals, isEmpty);
    });

    test('row 6: opened after the seven days, it is renewed once', () async {
      server.now = server.now.add(const Duration(days: 9));
      final api = open();
      await Future.wait([
        api.renewSessionIfOld(),
        for (var i = 0; i < 4; i++) api.raw.get('/v1/alerts'),
      ]);
      expect(server.renewals, hasLength(1));
      expect(await signInWorks(), isTrue);
      expect(server.accountSignedOut, isFalse);
    });

    test('an early renewal and refused requests share one renewal', () async {
      server.now = server.now.add(const Duration(days: 2));
      final api = open();
      await Future.wait([
        api.renewSessionIfOld(),
        api.renewSessionIfOld(),
        api.raw.get('/v1/alerts'),
      ]);
      expect(server.renewals, hasLength(1));
    });

    test('no connection: nothing is lost and it works the next time', () async {
      server.now = server.now.add(const Duration(days: 2));
      server.onRenewal = (_) => throw DioException.connectionError(
            requestOptions: RequestOptions(),
            reason: 'offline',
            error: const SocketException('offline'),
          );
      await open().renewSessionIfOld();
      expect(await signInWorks(), isTrue);
      server.onRenewal = null;
      await open().renewSessionIfOld();
      expect(server.accountSignedOut, isFalse);
      expect(server.used, hasLength(1));
      expect(refusals, 0);
    });

    // Mutant: leaving the token in storage sends it twice, and the server ends every session of the account.
    test('an answer that is lost never signs the account out', () async {
      server.now = server.now.add(const Duration(days: 2));
      server.onRenewal = (before) {
        if (!before) throw const HttpException('connection reset');
      };
      await open().renewSessionIfOld();
      server.onRenewal = null;
      await open().renewSessionIfOld();
      expect(server.renewals, hasLength(1));
      expect(await signInWorks(), isTrue);

      // At its natural end the parent signs in again on this phone. The account's other phones keep going.
      server.now = server.now.add(const Duration(days: 6));
      await expectLater(open().raw.get('/v1/alerts'), throwsA(anything));
      expect(server.renewals, hasLength(1));
      expect(server.accountSignedOut, isFalse);
      expect(refusals, 1);
      expect(await store.readAccess(0), isNull);
    });

    // Mutant: put the token back after every 4xx and every 503.
    for (final (status, error) in [
      (503, 'temporarily_unavailable'),
      (400, 'invalid_input'),
    ]) {
      test('$status $error may come after the token was used: it is not sent again',
          () async {
        server.now = server.now.add(const Duration(days: 2));
        server.renewalAnswer =
            (status: status, body: {'error': error}, usesToken: true);
        await open().renewSessionIfOld();
        server.renewalAnswer = null;
        server.now = server.now.add(const Duration(hours: 2));
        await open().renewSessionIfOld();
        expect(server.renewals, hasLength(1));
        expect(server.accountSignedOut, isFalse);
        expect(await signInWorks(), isTrue);
        expect(refusals, 0);
      });
    }

    for (final (status, body) in [
      (429, {'error': 'rate_limited'}),
      (503, {'error': 'overloaded'}),
      (503, null),
    ]) {
      test('$status ${body?['error'] ?? 'of the balancer'} leaves the token unused: it works later',
          () async {
        server.now = server.now.add(const Duration(days: 2));
        server.renewalAnswer = (status: status, body: body, usesToken: false);
        await open().renewSessionIfOld();
        server.renewalAnswer = null;
        await open().renewSessionIfOld();
        expect(server.renewals, hasLength(2));
        expect(server.used, hasLength(1));
        expect(server.accountSignedOut, isFalse);
        expect(await signInWorks(), isTrue);
      });
    }

    test('the app is closed in the middle: the token is not sent again',
        () async {
      server.now = server.now.add(const Duration(days: 2));
      final started = Completer<void>();
      server.onRenewal = (before) {
        if (before) return null;
        started.complete();
        return Completer<void>().future;
      };
      unawaited(open().renewSessionIfOld());
      await started.future;
      server.onRenewal = null;
      store = SessionTokenStore();
      await open().renewSessionIfOld();
      expect(server.renewals, hasLength(1));
      expect(server.accountSignedOut, isFalse);
      expect(await signInWorks(), isTrue);
    });

    test('signing out during a renewal stays signed out, on the server too',
        () async {
      server.now = server.now.add(const Duration(days: 2));
      server.onRenewal = (before) async {
        if (!before) await store.clear(0);
      };
      await open().renewSessionIfOld();
      expect(await store.readAccess(0), isNull);
      expect(server.loggedOut.single, server.live.single);
    });

    test('a session the server ended is ended here as well', () async {
      server.now = server.now.add(const Duration(days: 2));
      server.used.add((await store.readRefresh(0))!);
      await open().renewSessionIfOld();
      expect(await store.readAccess(0), isNull);
      expect(refusals, 1);
    });
  });

  group('a late notification', () {
    final now = DateTime(2026, 12, 24, 6, 39);
    String? line(DateTime at,
            {String category = 'tamper', Map<String, dynamic> meta = const {}}) =>
        lateAlertLine(
          NotificationDelivery(
              alert: alertOf('a', category: category, at: at, metadata: meta),
              createdAt: at),
          l10n: en,
          now: now,
        );

    test('says when the alert was recorded, across midnight on this phone', () {
      expect(line(DateTime(2026, 12, 23, 15, 52)),
          'Recorded by OSRA yesterday at \u206815:52\u2069');
      expect(line(DateTime(2026, 12, 24, 0, 1)),
          'Recorded by OSRA at \u206800:01\u2069');
      expect(line(DateTime(2026, 12, 23, 23, 59)), contains('yesterday'));
      expect(line(DateTime(2026, 12, 19, 10, 42)), contains('Dec'));
    });

    // Mutant: a date format of its own in the opened alert.
    test('writes the date like the opened alert, in every language', () {
      for (final locale in AppLocalizations.supportedLocales) {
        final l10n = lookupAppLocalizations(locale);
        for (final at in [
          DateTime(2026, 12, 24, 0, 1),
          DateTime(2026, 12, 23, 15, 52),
          DateTime(2026, 12, 19, 10, 42),
          DateTime(2025, 12, 19, 10, 42),
        ]) {
          expect(
            lateAlertLine(
                NotificationDelivery(alert: alertOf('a', at: at), createdAt: at),
                l10n: l10n,
                now: now),
            formatAlertLocalTime(at,
                l10n: l10n, localeName: l10n.localeName, use24Hour: true, now: now),
          );
        }
      }
      expect(line(DateTime(2026, 12, 19, 10, 42)), contains('19 Dec'));
    });

    test('is only late after ten minutes, and an SOS keeps its own rules', () {
      expect(line(now.subtract(const Duration(minutes: 10))), isNull);
      expect(line(now.subtract(const Duration(minutes: 11))), isNotNull);
      expect(line(DateTime(2026, 12, 23), category: 'sos'), isNull);
    });

    test('a line that cannot be written does not cost the alert', () async {
      final shade = Shade(() => Duration.zero);
      final outcome = await BackgroundAlertWake(
        readJwt: () async => 'sign-in',
        fetchAlerts: (_) async => AlertFetchOk([alertOf('a')]),
        notifier: shade,
        readShown: (_) async => {},
        writeShown: (_) async {},
        toVisible: (a) => VisibleAlert.from(a, l10n: en, isEnglish: true),
        lateLine: (_) => throw StateError('no such locale'),
      ).run();
      expect(outcome, WakeOutcome.shown);
      expect(shade.shown.single.body, en.alertPushBodyGeneric);
    });
  });

  group('row 8: an alert seen in the app', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.empty();
    });
    tearDown(() => SharedPreferencesAsyncPlatform.instance = null);

    test('does not ring the next day; a new one and an SOS do', () async {
      final now = DateTime(2026, 12, 24, 6, 39);
      final seen = alertOf('seen', at: now.subtract(const Duration(hours: 1)));
      final grouped = alertOf('grouped',
          category: 'social_concern',
          at: now.subtract(const Duration(hours: 1)),
          metadata: {'pushDeliveryId': 'one', 'pushDeliverySeq': 1});
      final sos = alertOf('sos',
          category: 'sos', at: now.subtract(const Duration(hours: 1)));
      final fresh =
          alertOf('fresh', at: now.subtract(const Duration(seconds: 20)));
      final page = [seen, grouped, sos, fresh];
      final history = NotificationHistory(generation: 0);
      await history.recordSeenInApp(page, now: now);

      final plan = planNotifications(
        alerts: page,
        alreadyShown: await history.read(notificationHistoryKeys(page)),
      );
      expect(plan.toShow.map((d) => d.alert.id), ['sos', 'fresh']);
    });
  });
}
