import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/providers/server_provider.dart';

/// Answers requests from a callback instead of a socket. Dio still runs its
/// interceptor chain, which is what these tests are about.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.respond);

  final FutureOr<ResponseBody> Function(RequestOptions options) respond;
  final List<RequestOptions> calls = [];

  List<RequestOptions> callsTo(String path) => [
        for (final call in calls)
          if (call.path == path) call
      ];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    return respond(options);
  }

  @override
  void close({bool force = false}) {}
}

class _GatedTokenStore extends SessionTokenStore {
  Completer<void>? gate;
  final retryReadStarted = Completer<void>();

  @override
  Future<String?> readAccess(int generation) async {
    final currentGate = gate;
    if (currentGate != null) {
      if (!retryReadStarted.isCompleted) retryReadStarted.complete();
      await currentGate.future;
    }
    return super.readAccess(generation);
  }
}

class _ClearRefusingTokenStore extends SessionTokenStore {
  @override
  Future<bool> clear(int generation) async => false;
}

class _GenerationWriteFaults {
  bool failReads = false;
  bool failCommits = false;
  bool gateCommits = false;
}

class _MemoryPreferences implements SharedPreferencesAsync {
  final entries = <String, Object?>{};
  final faults = _GenerationWriteFaults();
  final generationCommitStarted = Completer<void>();
  final resumeGenerationCommit = Completer<void>();

  @override
  Future<Set<String>> getKeys({Set<String>? allowList}) async =>
      allowList == null
          ? entries.keys.toSet()
          : entries.keys.toSet().intersection(allowList);

  @override
  Future<Map<String, Object?>> getAll({Set<String>? allowList}) async => {
        for (final key in await getKeys(allowList: allowList))
          key: entries[key],
      };

  @override
  Future<int?> getInt(String key) async {
    if (faults.failReads && key == kSessionGenerationPreferenceKey) {
      throw StateError('generation read failed');
    }
    return entries[key] as int?;
  }

  @override
  Future<void> setBool(String key, bool value) async => entries[key] = value;

  @override
  Future<void> setInt(String key, int value) async {
    if (key == kSessionGenerationPreferenceKey && value > 0) {
      if (faults.failCommits) throw StateError('generation commit failed');
      if (faults.gateCommits) {
        faults.gateCommits = false;
        generationCommitStarted.complete();
        await resumeGenerationCommit.future;
      }
    }
    entries[key] = value;
  }

  @override
  Future<void> clear({Set<String>? allowList}) async {
    entries.removeWhere((key, _) => allowList?.contains(key) ?? true);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ResponseBody jsonBody(int status, Object body) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

/// The 401 body the classifier reads, as the API sends it.
Response<dynamic> unauthorized(String error) => Response<dynamic>(
      requestOptions: RequestOptions(path: '/v1/auth/test'),
      statusCode: 401,
      data: {'error': error},
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues(
        {'jwt': 'old-token', 'refresh': 'refresh-1'});
  });

  ApiClient clientWith(_FakeAdapter adapter, {SessionTokenStore? store}) {
    final client = ApiClient(sessionTokenStore: store);
    client.raw.options.baseUrl = 'http://testserver';
    client.raw.httpClientAdapter = adapter;
    return client;
  }

  group('refresh exemption is per route, not the whole /v1/auth prefix', () {
    RequestOptions options(String path, {Object? data}) =>
        RequestOptions(path: path, method: 'POST', data: data);

    test('credential-only routes never refresh, even on a session-shaped 401',
        () {
      for (final path in [
        '/v1/auth/login',
        '/v1/auth/register',
        '/v1/auth/logout',
        '/v1/auth/token/refresh',
        '/v1/auth/reset/request',
        '/v1/auth/reset/confirm',
        '/v1/auth/mfa/recover',
        '/v1/auth/mfa/reset/request',
        '/v1/auth/mfa/reset/confirm',
        '/v1/auth/mfa/reset/witness',
        '/v1/auth/mfa/reset/status',
        '/v1/auth/mfa/reset/complete',
      ]) {
        expect(shouldRefreshOn401(options(path), unauthorized('unauthorized')),
            isFalse,
            reason: path);
      }
    });

    test('session-carrying routes refresh on the session\'s own 401', () {
      for (final path in [
        '/v1/auth/mfa/reset/pending',
        '/v1/auth/mfa/reset/approve',
        '/v1/auth/mfa/recovery-codes',
        '/v1/auth/logout-all',
        '/v1/auth/mfa/enroll',
        '/v1/auth/mfa/verify',
      ]) {
        expect(shouldRefreshOn401(options(path), unauthorized('unauthorized')),
            isTrue,
            reason: path);
        expect(
            shouldRefreshOn401(options(path), unauthorized('session_revoked')),
            isTrue,
            reason: path);
      }
    });

    test(
        'a credential refusal on a session route is the answer, not an expired session',
        () {
      // /mfa/verify answers 401 invalid_code for a mistyped code, /mfa/enroll and
      // /mfa/recovery-codes 401 reauth_required for a mistyped password. A refresh
      // replays the same wrong secret, and a failed one deletes both tokens.
      expect(
          shouldRefreshOn401(
              options('/v1/auth/mfa/verify'), unauthorized('invalid_code')),
          isFalse);
      expect(
          shouldRefreshOn401(
              options('/v1/auth/mfa/enroll'), unauthorized('reauth_required')),
          isFalse);
      expect(
          shouldRefreshOn401(options('/v1/auth/mfa/recovery-codes'),
              unauthorized('reauth_required')),
          isFalse);
    });

    test('#1108: a wrong password on a device route is the answer, and an expired session still refreshes', () {
      const path = '/v1/devices/dev-1/reset-pin';
      expect(shouldRefreshOn401(options(path), unauthorized('reauth_failed')), isFalse);
      expect(shouldRefreshOn401(options(path), unauthorized('mfa_reenroll_required')), isFalse);
      expect(shouldRefreshOn401(options(path), unauthorized('unauthorized')), isTrue);
      expect(shouldRefreshOn401(options('/v1/devices/dev-1/command'), unauthorized('unauthorized')), isTrue);
    });

    test('an auth 401 without a readable error body does not refresh', () {
      expect(shouldRefreshOn401(options('/v1/auth/mfa/verify')), isFalse);
      expect(
        shouldRefreshOn401(
          options('/v1/auth/mfa/verify'),
          Response<dynamic>(
            requestOptions: RequestOptions(path: '/v1/auth/mfa/verify'),
            statusCode: 401,
            data: '<html>nope</html>',
          ),
        ),
        isFalse,
      );
    });

    test('a non-auth route refreshes without needing a body', () {
      expect(shouldRefreshOn401(options('/v1/family/me')), isTrue);
    });

    test('cancel is classified by its body: token = link, requestId = session',
        () {
      expect(
        shouldRefreshOn401(
          options('/v1/auth/mfa/reset/cancel',
              data: {'token': 'mailbox-token'}),
          unauthorized('invalid_or_expired_token'),
        ),
        isFalse,
      );
      expect(
        shouldRefreshOn401(
          options('/v1/auth/mfa/reset/cancel', data: {'requestId': 'req-1'}),
          unauthorized('unauthorized'),
        ),
        isTrue,
      );
    });

    test('a purpose-scoped token is never swapped for the stored session', () {
      final request = RequestOptions(
        path: '/v1/auth/mfa/enroll',
        method: 'POST',
        extra: {'authToken': 'recovery-token'},
      );
      expect(shouldRefreshOn401(request), isFalse);
      final retried = RequestOptions(
        path: '/v1/family/me',
        method: 'GET',
        extra: {'retried': true},
      );
      expect(shouldRefreshOn401(retried), isFalse);
    });
  });

  group('behaviour through the interceptor', () {
    test('GET /mfa/reset/pending refreshes an expired session and retries',
        () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') {
          return jsonBody(
              200, {'token': 'new-token', 'refreshToken': 'refresh-2'});
        }
        if (options.path == '/v1/auth/mfa/reset/pending') {
          return options.headers['Authorization'] == 'Bearer old-token'
              ? jsonBody(401, {'error': 'unauthorized'})
              : jsonBody(200, {'requests': <dynamic>[]});
        }
        return jsonBody(404, {'error': 'no_route'});
      });
      final client = clientWith(adapter);

      final res = await client.raw.get('/v1/auth/mfa/reset/pending');

      expect(res.statusCode, 200);
      expect(adapter.callsTo('/v1/auth/token/refresh'), hasLength(1));
      expect(adapter.callsTo('/v1/auth/mfa/reset/pending'), hasLength(2));
      expect(
          adapter
              .callsTo('/v1/auth/mfa/reset/pending')
              .last
              .headers['Authorization'],
          'Bearer new-token');
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'new-token');
    });

    // osra#2243: which failed renewals leave the parent signed in.
    DioException transport(RequestOptions options, DioExceptionType type, [Object? error]) =>
        DioException(requestOptions: options, type: type, error: error);
    for (final (name, renewal, staysSignedIn) in <(String, FutureOr<ResponseBody> Function(RequestOptions), bool)>[
      (
        'the connection never opened',
        (o) => throw transport(o, DioExceptionType.connectionError, const SocketException('no route')),
        true
      ),
      ('connecting took too long', (o) => throw transport(o, DioExceptionType.connectionTimeout), true),
      ('the balancer had no server', (_) => ResponseBody.fromString('<html></html>', 503), true),
      ('the server was overloaded', (_) => jsonBody(503, {'error': 'overloaded'}), true),
      ('there were too many requests', (_) => jsonBody(429, {'error': 'rate_limited'}), true),
      ('the answer never came', (o) => throw transport(o, DioExceptionType.receiveTimeout), false),
      ('the server failed after using it', (_) => jsonBody(503, {'error': 'temporarily_unavailable'}), false),
      ('the renewal was refused', (_) => jsonBody(401, {'error': 'invalid_refresh_token'}), false),
    ]) {
      test('a renewal keeps the saved sign-in only when the token was surely not used: $name', () async {
        final client = clientWith(_FakeAdapter((options) =>
            options.path == '/v1/auth/token/refresh' ? renewal(options) : jsonBody(401, {'error': 'unauthorized'})));

        late DioException failure;
        try {
          await client.raw.get('/v1/family/me');
        } on DioException catch (e) {
          failure = e;
        }

        const storage = FlutterSecureStorage();
        expect(await storage.read(key: 'jwt'), staysSignedIn ? 'old-token' : isNull);
        expect(await storage.read(key: 'refresh'), staysSignedIn ? 'refresh-1' : isNull);
        expect(failure.response?.statusCode, staysSignedIn ? isNot(401) : 401,
            reason: 'a 401 tells the app that it is signed out');
        expect(failure.requestOptions.path, '/v1/family/me');
      });
    }

    test('a connection lost right after a renewal is not a refused sign-in', () async {
      final client = clientWith(_FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') {
          return jsonBody(200, {'token': 'new-token', 'refreshToken': 'refresh-2'});
        }
        if (options.headers['Authorization'] == 'Bearer old-token') return jsonBody(401, {'error': 'unauthorized'});
        throw transport(options, DioExceptionType.connectionError, const SocketException('no route'));
      }));

      await expectLater(client.raw.get('/v1/family/me'),
          throwsA(isA<DioException>().having((e) => e.type, 'type', DioExceptionType.connectionError)));
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'new-token');
    });

    test(
        'the session form of /cancel refreshes, and keeps its body on the retry',
        () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') {
          return jsonBody(200, {'token': 'new-token'});
        }
        if (options.path == '/v1/auth/mfa/reset/cancel') {
          return options.headers['Authorization'] == 'Bearer old-token'
              ? jsonBody(401, {'error': 'unauthorized'})
              : jsonBody(200, {'ok': true, 'state': 'cancelled_by_parent'});
        }
        return jsonBody(404, {'error': 'no_route'});
      });
      final client = clientWith(adapter);

      final res = await client.raw
          .post('/v1/auth/mfa/reset/cancel', data: {'requestId': 'req-1'});

      expect(res.statusCode, 200);
      expect(adapter.callsTo('/v1/auth/token/refresh'), hasLength(1));
      final retry = adapter.callsTo('/v1/auth/mfa/reset/cancel').last;
      expect(retry.headers['Authorization'], 'Bearer new-token');
      expect(retry.data, {'requestId': 'req-1'});
    });

    test('the link form of /cancel does not refresh', () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/mfa/reset/cancel') {
          return jsonBody(401, {'error': 'invalid_or_expired_token'});
        }
        return jsonBody(200, {'token': 'should-not-be-used'});
      });
      final client = clientWith(adapter);

      await expectLater(
        client.raw.post('/v1/auth/mfa/reset/cancel',
            data: {'token': 'mailbox-token'}),
        throwsA(isA<DioException>()),
      );

      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(adapter.callsTo('/v1/auth/mfa/reset/cancel'), hasLength(1));
    });

    test(
        'POST /mfa/reset/status does not refresh: a wrong password is the answer',
        () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/mfa/reset/status') {
          return jsonBody(401, {'error': 'invalid_credentials'});
        }
        return jsonBody(200, {'token': 'should-not-be-used'});
      });
      final client = clientWith(adapter);

      await expectLater(
        client.raw.post('/v1/auth/mfa/reset/status', data: {
          'email': 'qa@osratech.com',
          'password': 'wrong',
          'requestId': 'req-1',
        }),
        throwsA(isA<DioException>()),
      );

      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(adapter.callsTo('/v1/auth/mfa/reset/status'), hasLength(1));
    });

    test(
        'a purpose-scoped enrolment 401 is not retried with the stored session',
        () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/mfa/enroll') {
          return jsonBody(401, {'error': 'invalid_or_expired_token'});
        }
        return jsonBody(200, {'token': 'should-not-be-used'});
      });
      final client = clientWith(adapter);

      await expectLater(
        client.raw.post(
          '/v1/auth/mfa/enroll',
          data: {'secret': 'X'},
          options: Options(extra: {'authToken': 'recovery-token'}),
        ),
        throwsA(isA<DioException>()),
      );

      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(adapter.callsTo('/v1/auth/mfa/enroll'), hasLength(1));
    });

    test('a wrong code on /mfa/verify is not refreshed and not replayed',
        () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') {
          return jsonBody(
              200, {'token': 'new-token', 'refreshToken': 'refresh-2'});
        }
        if (options.path == '/v1/auth/mfa/verify') {
          return jsonBody(401, {'error': 'invalid_code'});
        }
        return jsonBody(404, {'error': 'no_route'});
      });
      final client = clientWith(adapter);

      await expectLater(
        client.raw.post('/v1/auth/mfa/verify', data: {'code': '000000'}),
        throwsA(isA<DioException>()
            .having((e) => e.response?.statusCode, 'status', 401)),
      );

      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(adapter.callsTo('/v1/auth/mfa/verify'), hasLength(1));
      // A failed refresh deletes both tokens: a typo must not sign the parent out.
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'old-token');
      expect(
          await const FlutterSecureStorage().read(key: 'refresh'), 'refresh-1');
    });

    test('a wrong password on /mfa/enroll is not refreshed either', () async {
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') {
          return jsonBody(
              200, {'token': 'new-token', 'refreshToken': 'refresh-2'});
        }
        if (options.path == '/v1/auth/mfa/enroll') {
          return jsonBody(401, {'error': 'reauth_required'});
        }
        return jsonBody(404, {'error': 'no_route'});
      });
      final client = clientWith(adapter);

      await expectLater(
        client.raw.post('/v1/auth/mfa/enroll', data: {'password': 'wrong'}),
        throwsA(isA<DioException>()
            .having((e) => e.response?.statusCode, 'status', 401)),
      );

      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(adapter.callsTo('/v1/auth/mfa/enroll'), hasLength(1));
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'old-token');
    });

    Future<void> installAccountB(ApiClient client) async {
      client.sessionTokenStore.advanceGeneration();
      await const FlutterSecureStorage().write(key: 'jwt', value: 'token-b');
      await const FlutterSecureStorage()
          .write(key: 'refresh', value: 'refresh-b');
    }

    Future<void> waitForCall(_FakeAdapter adapter, String path) async {
      for (var i = 0; i < 30 && adapter.callsTo(path).isEmpty; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(adapter.callsTo(path), isNotEmpty);
    }

    test('a delayed 401 from a replaced session never starts refresh',
        () async {
      final original = Completer<ResponseBody>();
      final adapter = _FakeAdapter((options) => original.future);
      final client = clientWith(adapter);
      final request = client.raw.get('/v1/family/me');
      final assertion = expectLater(
        request,
        throwsA(isA<DioException>()
            .having((e) => e.response?.statusCode, 'status', 401)),
      );
      await waitForCall(adapter, '/v1/family/me');
      await installAccountB(client);
      original.complete(jsonBody(401, {'error': 'unauthorized'}));
      await assertion;

      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(adapter.callsTo('/v1/family/me'), hasLength(1));
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'token-b');
      expect(
          await const FlutterSecureStorage().read(key: 'refresh'), 'refresh-b');
    });

    test('a late refresh success cannot overwrite or retry a replaced session',
        () async {
      final refreshed = Completer<ResponseBody>();
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') return refreshed.future;
        return jsonBody(401, {'error': 'unauthorized'});
      });
      final client = clientWith(adapter);
      final request = client.raw.get('/v1/family/me');
      final assertion = expectLater(
        request,
        throwsA(isA<DioException>()
            .having((e) => e.response?.statusCode, 'status', 401)),
      );
      await waitForCall(adapter, '/v1/auth/token/refresh');
      await installAccountB(client);
      refreshed.complete(jsonBody(
          200, {'token': 'token-a-late', 'refreshToken': 'refresh-a-late'}));
      await assertion;

      expect(adapter.callsTo('/v1/family/me'), hasLength(1));
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'token-b');
      expect(
          await const FlutterSecureStorage().read(key: 'refresh'), 'refresh-b');
    });

    test('a late refresh refusal cannot clear a replaced session', () async {
      final refreshed = Completer<ResponseBody>();
      final adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') return refreshed.future;
        return jsonBody(401, {'error': 'unauthorized'});
      });
      final client = clientWith(adapter);
      final request = client.raw.get('/v1/family/me');
      final assertion = expectLater(
        request,
        throwsA(isA<DioException>()
            .having((e) => e.response?.statusCode, 'status', 401)),
      );
      await waitForCall(adapter, '/v1/auth/token/refresh');
      await installAccountB(client);
      refreshed.complete(jsonBody(401, {'error': 'session_revoked'}));
      await assertion;

      expect(adapter.callsTo('/v1/family/me'), hasLength(1));
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'token-b');
      expect(
          await const FlutterSecureStorage().read(key: 'refresh'), 'refresh-b');
    });

    for (final refreshSucceeds in [true, false]) {
      test(
          'same-session adoption wins over an older refresh (success: $refreshSucceeds)',
          () async {
        final refreshed = Completer<ResponseBody>();
        final adapter = _FakeAdapter((options) {
          if (options.path == '/v1/auth/token/refresh') return refreshed.future;
          return jsonBody(401, {'error': 'unauthorized'});
        });
        final client = clientWith(adapter);
        final request = client.raw.get('/v1/family/me');
        final assertion = expectLater(
          request,
          throwsA(isA<DioException>()
              .having((e) => e.response?.statusCode, 'status', 401)),
        );
        await waitForCall(adapter, '/v1/auth/token/refresh');
        await client.storeSession('adopted-token', 'adopted-refresh');
        refreshed.complete(refreshSucceeds
            ? jsonBody(
                200, {'token': 'stale-token', 'refreshToken': 'stale-refresh'})
            : jsonBody(401, {'error': 'session_revoked'}));
        await assertion;

        expect(adapter.callsTo('/v1/family/me'), hasLength(1));
        expect(await const FlutterSecureStorage().read(key: 'jwt'),
            'adopted-token');
        expect(await const FlutterSecureStorage().read(key: 'refresh'),
            'adopted-refresh');
      });
    }

    test('a boundary during the retry token read prevents any old retry',
        () async {
      final store = _GatedTokenStore();
      final refreshed = Completer<ResponseBody>();
      late _FakeAdapter adapter;
      adapter = _FakeAdapter((options) {
        if (options.path == '/v1/auth/token/refresh') {
          store.gate = Completer<void>();
          return refreshed.future;
        }
        if (adapter.callsTo('/v1/family/me').length > 1) {
          return jsonBody(200, {'family': 'stale-retry'});
        }
        return jsonBody(401, {'error': 'unauthorized'});
      });
      final client = clientWith(adapter, store: store);
      final request = client.raw.get('/v1/family/me');
      final assertion = expectLater(
        request,
        throwsA(isA<DioException>()
            .having((e) => e.response?.statusCode, 'status', 401)),
      );
      await waitForCall(adapter, '/v1/auth/token/refresh');
      refreshed.complete(
          jsonBody(200, {'token': 'new-token', 'refreshToken': 'refresh-2'}));
      await store.retryReadStarted.future;
      await installAccountB(client);
      store.gate!.complete();
      await assertion;

      expect(adapter.callsTo('/v1/family/me'), hasLength(1));
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'token-b');
      expect(
          await const FlutterSecureStorage().read(key: 'refresh'), 'refresh-b');
    });

    test('session generation persists for a background guard and a new process',
        () async {
      final preferences = _MemoryPreferences();
      final store = SessionTokenStore(preferences: preferences);
      store.advanceGeneration();
      for (var i = 0; i < 20; i++) {
        if (await preferences.getInt(kSessionGenerationPreferenceKey) == 1)
          break;
        await Future<void>.delayed(Duration.zero);
      }
      expect(await preferences.getInt(kSessionGenerationPreferenceKey), 1);
      final restored = SessionTokenStore(preferences: preferences);
      await restored.restore();
      expect(restored.generation, 1);
    });

    test(
        'a generation read failure propagates instead of restoring stale state',
        () async {
      final preferences = _MemoryPreferences()..faults.failReads = true;
      final store = SessionTokenStore(preferences: preferences);

      await expectLater(store.restore(), throwsStateError);
      expect(store.generation, 0);
    });

    test('a failed generation commit leaves reconstruction fail-closed',
        () async {
      // Mutant: fire-and-forget or swallow setInt; reconstruction accepts the
      // previous durable generation after the live process advanced to 1.
      final preferences = _MemoryPreferences()..faults.failCommits = true;
      final store = SessionTokenStore(preferences: preferences);
      Object? writeFailure;
      await Future<void>.sync(() => store.advanceGeneration()).catchError(
        (Object error) => writeFailure = error,
      );

      final restored = SessionTokenStore(preferences: preferences);
      await expectLater(restored.restore(), throwsStateError);
      expect(writeFailure, isStateError);
      expect(store.generation, 1);
    });

    test('a gated generation commit is restored as pending, never current',
        () async {
      // Mutant: persist only one integer; the reconstructed store sees 0 and
      // cannot distinguish a stable session from an incomplete advance to 1.
      final preferences = _MemoryPreferences()..faults.gateCommits = true;
      final store = SessionTokenStore(preferences: preferences);
      final advancement = Future<void>.sync(() => store.advanceGeneration());
      await preferences.generationCommitStarted.future;
      final restored = SessionTokenStore(preferences: preferences);
      try {
        await expectLater(restored.restore(), throwsStateError);
      } finally {
        preferences.resumeGenerationCommit.complete();
        await advancement;
      }
    });

    test('a terminal current-generation refusal advances the root once',
        () async {
      final controller = SessionScopeController();
      final store = controller.tokenStore;
      expect(await store.failRefresh(store.generation, 'refresh-1'), isTrue);
      expect(controller.generation, 1);
      expect(await store.failRefresh(0, 'refresh-1'), isFalse);
      expect(controller.generation, 1);
    });

    test(
        'a completed prior-generation pair is invisible to the successor generation',
        () async {
      final store = SessionTokenStore();
      expect(await store.writeSession(0, 'token-a', 'refresh-a'), isTrue);
      store.advanceGeneration();
      expect(await store.readAccess(1), isNull);
      expect(await store.readRefresh(1), isNull);
      expect(await store.writeSession(1, 'token-b', 'refresh-b'), isTrue);
      expect(await store.readAccess(1), 'token-b');
      expect(await store.readRefresh(1), 'refresh-b');
    });

    test('legacy credentials upgrade to a tagged generation-zero pair',
        () async {
      // Mutant: rejecting the legacy fallback at generation zero strands an
      // existing install instead of migrating it to the tagged pair.
      const storage = FlutterSecureStorage();
      final store = SessionTokenStore();

      expect(await store.readAccess(0), 'old-token');
      expect(await store.readRefresh(0), 'refresh-1');
      expect(await store.writeSession(0, 'upgraded-token', null), isTrue);

      final raw = await storage.read(key: 'parent_session_pair_v1');
      final pair = jsonDecode(raw!) as Map<String, dynamic>;
      expect(pair, {
        'generation': 0,
        'access': 'upgraded-token',
        'refresh': 'refresh-1',
      });
      expect(await store.readAccess(0), 'upgraded-token');
      expect(await store.readRefresh(0), 'refresh-1');
    });

    test('legacy credentials are never read after a generation advance',
        () async {
      // Mutant: retain the unconditional jwt/refresh fallback; generation one
      // resurrects account A after the durable pair was removed.
      final store = SessionTokenStore(preferences: _MemoryPreferences());
      expect(await store.readAccess(0), 'old-token');
      await store.advanceGeneration();

      expect(await store.readAccess(1), isNull);
      expect(await store.readRefresh(1), isNull);
    });

    test('a server switch clears A credentials before any request to B',
        () async {
      // Mutant: leave the legacy mirrors in secure storage; the real Dio
      // interceptor sends A's jwt to B after the root advances.
      const serverA = 'http://server-a';
      const serverB = 'http://server-b';
      FlutterSecureStorage.setMockInitialValues(
          {'jwt': 'token-a', 'refresh': 'refresh-a'});
      SharedPreferences.setMockInitialValues({
        kServerUrlKey: serverA,
        'parent_last_session_identity_v1': '$serverA|parent-a|fam-a',
      });
      final adapter = _FakeAdapter(
          (_) => jsonBody(200, {'family': null, 'children': <dynamic>[]}));
      final client = clientWith(adapter);
      final controller =
          SessionScopeController(tokenStore: client.sessionTokenStore);
      final notifier = ServerUrlNotifier(
        client,
        builtIn: '',
        sessionScope: controller,
        cancelNotifications: () async {},
      );
      await notifier.ensureApplied();

      await notifier.setServerUrl(serverB);
      await client.raw.get('/v1/family/me');

      final requestsToB =
          adapter.calls.where((request) => request.baseUrl == serverB).toList();
      expect(requestsToB, isNotEmpty);
      for (final request in requestsToB) {
        expect(request.headers['Authorization'], isNot('Bearer token-a'));
        final data = request.data;
        if (data is Map) {
          expect(data['refreshToken'], isNot('refresh-a'));
        }
      }
      expect(adapter.callsTo('/v1/auth/token/refresh'), isEmpty);
      expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
      expect(await const FlutterSecureStorage().read(key: 'refresh'), isNull);
      final raw = await const FlutterSecureStorage()
          .read(key: 'parent_session_pair_v1');
      final pair = jsonDecode(raw!) as Map<String, dynamic>;
      expect(pair['access'], isNull);
      expect(pair['refresh'], isNull);
      expect(controller.generation, 1);
      notifier.dispose();
      controller.dispose();
    });

    test('a server switch refuses to advance when credential clearing fails',
        () async {
      // Mutant: ignore clear's result or leave the durable URL on B; a later
      // restart pairs A's retained credentials with B.
      const serverA = 'http://server-a';
      const serverB = 'http://server-b';
      SharedPreferences.setMockInitialValues({
        kServerUrlKey: serverA,
        'parent_last_session_identity_v1': '$serverA|parent-a|fam-a',
      });
      final store = _ClearRefusingTokenStore();
      final client =
          clientWith(_FakeAdapter((_) => jsonBody(200, {})), store: store);
      final controller = SessionScopeController(tokenStore: store);
      final notifier = ServerUrlNotifier(
        client,
        builtIn: '',
        sessionScope: controller,
        cancelNotifications: () async {},
      );
      await notifier.ensureApplied();

      await expectLater(notifier.setServerUrl(serverB), throwsStateError);

      expect(notifier.state, serverA);
      expect(client.raw.options.baseUrl, serverA);
      expect(controller.generation, 0);
      expect(await store.readAccess(0), 'old-token');
      expect(await store.readRefresh(0), 'refresh-1');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(kServerUrlKey), serverA);
      notifier.dispose();
      controller.dispose();
    });

    test('stale session adoption cannot write either token field', () async {
      for (final refresh in ['late-refresh', null]) {
        final store = SessionTokenStore();
        final client = ApiClient(sessionTokenStore: store);
        await store.writeSession(0, 'token-a', 'refresh-a');
        store.advanceGeneration();
        await expectLater(
          client.storeSession('late-token', refresh, generation: 0),
          throwsStateError,
        );
        expect(await store.readAccess(1), isNull);
        expect(await store.readRefresh(1), isNull);
      }
    });
    test('background access rejects a pair from the previous generation',
        () async {
      const storage = FlutterSecureStorage();
      final store = SessionTokenStore();
      await store.writeSession(0, 'token-a', 'refresh-a');
      expect(
        await readSessionAccessToken(storage, expectedGeneration: 1),
        isNull,
      );
      expect(
        await readSessionAccessToken(storage, expectedGeneration: 0),
        'token-a',
      );
    });
  });
}
