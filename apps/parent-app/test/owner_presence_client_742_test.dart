import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/app_messenger.dart';
import 'package:familyshield_parent/l10n/app_copy.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/core/owner_presence.dart';

/// Answers requests from a callback instead of a socket. Dio still runs its interceptor chain, which is
/// what these tests are about: the owner-presence gate sits in `onRequest` and must decide before the
/// adapter ever sees the call.
class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.respond);

  final ResponseBody Function(RequestOptions options) respond;
  final List<RequestOptions> calls = [];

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

ResponseBody jsonBody(int status, Object body) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );

/// #742: the assertions in the PR that are about the **transport**, not the policy — a refused prompt
/// must leave the adapter untouched, and a safe call must reach it without ever asking the owner.
///
/// Mutants: moving the guard after `handler.next`, or gating every mutation, fails one of these two rows
/// in opposite directions.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'token-1'});
    // #742: the prompt reason now comes from the catalogue only — no literal in code — so a test that
    // expects an approved request to go through must install one, exactly as `app.dart` does.
    AppCopy.set(AppLocalizationsEn());
  });

  ApiClient gated(OwnerPresence answer, _FakeAdapter adapter) {
    final client = ApiClient(
      ownerPresence: OwnerPresenceGate.forTest(
        // `unavailable` is the phone having nothing to ask for, so it must come from `isSupported`, not
        // from a refused prompt: a true here would make every row below a `cancelled` in disguise.
        isSupported: () async => answer != OwnerPresence.unavailable,
        authenticate: (_) async => answer == OwnerPresence.authorised,
      ),
    );
    client.raw.options.baseUrl = 'http://testserver';
    client.raw.httpClientAdapter = adapter;
    return client;
  }

  test('a refused prompt sends no byte and the exception says why', () async {
    final adapter = _FakeAdapter((_) => jsonBody(200, {'ok': true}));
    final client = gated(OwnerPresence.cancelled, adapter);

    await expectLater(
      client.raw.delete('/v1/devices/dev-1'),
      throwsA(isA<DioException>()
          .having((e) => e.type, 'type', DioExceptionType.cancel)
          .having((e) => e.error, 'error', isA<OwnerPresenceRequired>())),
    );
    expect(adapter.calls, isEmpty, reason: 'the request must not reach the adapter');
  });

  test('a phone with nothing to ask for also sends no byte, and says why', () async {
    final adapter = _FakeAdapter((_) => jsonBody(200, {'ok': true}));
    final client = gated(OwnerPresence.unavailable, adapter);

    await expectLater(
      client.raw.delete('/v1/family/children/child-1'),
      throwsA(isA<DioException>()
          .having((e) => e.type, 'type', DioExceptionType.cancel)
          .having(
            (e) => (e.error as OwnerPresenceRequired).result,
            'result',
            OwnerPresence.unavailable,
          )),
    );
    expect(adapter.calls, isEmpty);
  });

  test('an approved prompt lets the same call through, once', () async {
    final adapter = _FakeAdapter((_) => jsonBody(200, {'deleted': true}));
    final client = gated(OwnerPresence.authorised, adapter);

    final response = await client.raw.delete('/v1/devices/dev-1');
    expect(response.statusCode, 200);
    expect(adapter.calls, hasLength(1));
    expect(adapter.calls.single.method, 'DELETE');
  });

  test('a safe mutation never consults the owner and still reaches the adapter', () async {
    final adapter = _FakeAdapter((_) => jsonBody(200, {'saved': true}));
    final client = gated(OwnerPresence.cancelled, adapter);

    final response = await client.raw.post('/v1/rules/child-1', data: {'bedtime': '21:00'});
    expect(response.statusCode, 200);
    expect(adapter.calls, hasLength(1));
    expect(adapter.calls.single.path, '/v1/rules/child-1');
  });

  test('a similar-looking path is not gated either', () async {
    final adapter = _FakeAdapter((_) => jsonBody(200, {'ok': true}));
    final client = gated(OwnerPresence.cancelled, adapter);

    await client.raw.delete('/v1/devices/dev-1/rules');
    expect(adapter.calls, hasLength(1), reason: 'only the exact unpair call asks the owner');
  });
}
