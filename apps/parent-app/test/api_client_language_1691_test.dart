import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/l10n/app_copy.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';

class _FakeAdapter implements HttpClientAdapter {
  final List<RequestOptions> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    return ResponseBody.fromString(
      jsonEncode({'ok': true}),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// #1691: every API call carries the language the app is showing, so the server can send the WhatsApp
/// sign-in code in it. Mutant: dropping the header in the request interceptor fails every row.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  for (final code in kSupportedLanguageCodes) {
    test('sign-in and phone-code requests carry Accept-Language: $code', () async {
      AppCopy.set(lookupAppLocalizations(Locale(code)));
      final adapter = _FakeAdapter();
      final client = ApiClient();
      client.raw.options.baseUrl = 'http://testserver';
      client.raw.httpClientAdapter = adapter;

      await client.raw.post('/v1/auth/login', data: {'email': 'a@example.test', 'password': 'x'});
      await client.raw.post('/v1/auth/phone/start', data: {'phoneNumber': '+10000000000'});

      expect(adapter.calls, hasLength(2));
      for (final call in adapter.calls) {
        expect(call.headers['Accept-Language'], code);
      }
    });
  }
}
