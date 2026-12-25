import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/push_api.dart';
import 'package:familyshield_parent/features/settings/settings_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/push_registration.dart';
import 'package:flutter/foundation.dart' show ValueKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

class _Phone implements PushTokenSource {
  @override
  Future<PushPermission> requestPermission() async => PushPermission.granted;

  @override
  Future<String?> token() async => 'this-phones-push-token';
}

/// osra-security#110: "Sign out" either ends the session and the alerts on the server, or says that it could not.
void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();

  late Object? removal;
  late Object? logout;
  late FakeApiClient api;
  late PushRegistration push;
  late AuthNotifier auth;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'access', 'refresh': 'renewal'});
    SharedPreferences.setMockInitialValues({kServerUrlKey: 'http://testserver'});
    removal = {'removed': 1};
    logout = {'ok': true};
    api = FakeApiClient({
      ...standardRoutes(),
      'POST /v1/me/push-token': (_) => {'id': 'push-1'},
      'DELETE /v1/me/push-token': (_) => removal,
      'POST /v1/auth/logout': (request) {
        final answer = logout;
        if (answer is DioException Function(RequestOptions)) throw answer(RequestOptions(path: request.path));
        return answer;
      },
    });
    push = PushRegistration(api: PushApi(api), source: _Phone());
    auth = AuthNotifier(api, push: push, cancelNotifications: () async {});
  });

  tearDown(() => auth.dispose());

  Future<void> open() async {
    await auth.bootstrap();
    expect(auth.state.isAuthenticated, isTrue);
  }

  Iterable<String> sent() => api.requests.map((r) => '${r.method} ${r.path}');
  Future<bool> tokensSaved() async =>
      await storage.read(key: 'jwt') != null && await storage.read(key: 'refresh') != null;

  test('before this run has registered, the phone still takes itself off the push list', () async {
    await open();
    expect(push.registeredToken, isNull);

    expect(await auth.signOut(), isTrue);

    final removals = api.calls('DELETE', '/v1/me/push-token');
    expect(removals.single.body, {'token': 'this-phones-push-token'});
    expect(sent().toList().indexOf('DELETE /v1/me/push-token'),
        lessThan(sent().toList().indexOf('POST /v1/auth/logout')));
    expect(auth.state.isAuthenticated, isFalse);
    expect(await tokensSaved(), isFalse);
  });

  for (final (name, answer) in <(String, Object)>[
    ('there is no internet', const FakeNetworkError()),
    ('the server answers with an error', const FakeHttpError(503)),
    ('there are too many requests', const FakeHttpError(429)),
  ]) {
    test('the parent stays signed in when the phone cannot be taken off the push list: $name', () async {
      await open();
      await push.register();
      removal = answer;

      expect(await auth.signOut(), isFalse);

      expect(auth.state.isAuthenticated, isTrue);
      expect(await tokensSaved(), isTrue);
      expect(sent(), isNot(contains('POST /v1/auth/logout')));
      await pumpEventQueue();
      expect(push.registeredToken, 'this-phones-push-token', reason: 'the alerts go on');

      removal = {'removed': 1};
      expect(await auth.signOut(), isTrue, reason: 'the next try works');
      expect(await tokensSaved(), isFalse);
    });
  }

  test('the parent stays signed in when the connection is lost before the session could be ended', () async {
    await open();
    await push.register();
    logout = (RequestOptions options) => DioException(
        requestOptions: options, type: DioExceptionType.connectionError, error: const SocketException('no route'));

    expect(await auth.signOut(), isFalse);

    expect(auth.state.isAuthenticated, isTrue);
    expect(await tokensSaved(), isTrue);
    await pumpEventQueue();
    expect(push.registeredToken, 'this-phones-push-token');
  });

  test('a lost answer to the end of the session signs out: the renewal token may be used up', () async {
    await open();
    logout =
        (RequestOptions options) => DioException(requestOptions: options, type: DioExceptionType.receiveTimeout);

    expect(await auth.signOut(), isTrue);
    expect(await tokensSaved(), isFalse);
  });

  test('a session that the server has already ended does not hold the parent', () async {
    await open();
    removal = const FakeHttpError(401, {'error': 'session_revoked'});

    expect(await auth.signOut(), isTrue);
    expect(auth.state.isAuthenticated, isFalse);
  });

  test('two taps are one sign-out', () async {
    await open();
    expect(await Future.wait([auth.signOut(), auth.signOut()]), [true, true]);
    expect(api.calls('POST', '/v1/auth/logout'), hasLength(1));
  });

  testWidgets('Settings says that signing out did not work', (tester) async {
    removal = const FakeNetworkError();
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        pushTokenSourceProvider.overrideWithValue(_Phone()),
      ],
      child: localizedTestApp(const SettingsScreen()),
    ));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('settingsRow-signOut'));
    await tester.scrollUntilVisible(row, 200);
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.text(AppLocalizationsEn().signOutFailed), findsOneWidget);
    expect(await tokensSaved(), isTrue);
  });

  // Ahmed on osra#2244: the other rows build the network library's errors by hand.
  group('a real socket', () {

    Future<DioException> renewAt(int port) async {
      final client = ApiClient();
      client.raw.options.baseUrl = 'http://127.0.0.1:$port';
      try {
        await client.raw.post('/v1/auth/token/refresh', data: {'refreshToken': 'renewal'});
      } on DioException catch (e) {
        return e;
      }
      fail('the renewal had no answer');
    }

    test('a server that reads the renewal and hangs up may have used the token', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final read = Completer<String>();
        server.listen((socket) {
          final text = StringBuffer();
          socket.listen((bytes) {
            text.write(String.fromCharCodes(bytes));
            if ('$text'.contains('renewal') && !read.isCompleted) {
              read.complete('$text');
              socket.destroy();
            }
          });
        });
        addTearDown(server.close);

        final failure = await renewAt(server.port);
        expect(await read.future, contains('renewal'));
        expect(ApiClient.leftTokenUnused(failure), isFalse);
      }, _RealSockets());
    });

    test('a port that nobody listens on never got the token', () async {
      await HttpOverrides.runWithHttpOverrides(() async {
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        final port = server.port;
        await server.close();
        expect(ApiClient.leftTokenUnused(await renewAt(port)), isTrue);
      }, _RealSockets());
    });
  });
}

class _RealSockets extends HttpOverrides {}
