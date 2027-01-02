import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/client_identity.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/background_push.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter([this.body = const {'ok': true}]);

  final Map<String, Object?> body;
  final List<RequestOptions> calls = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls.add(options);
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json']
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ApiClient sends the exact parent build header', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    PackageInfo.setMockInitialValues(
      appName: 'OSRA',
      packageName: 'com.osratech.osraparent',
      version: '1.2.3',
      buildNumber: '42',
      buildSignature: '',
    );
    FlutterSecureStorage.setMockInitialValues({'jwt': 'token'});
    final adapter = _FakeAdapter();
    final client = ApiClient();
    client.raw.options.baseUrl = 'http://testserver';
    client.raw.httpClientAdapter = adapter;

    await client.raw.get('/v1/family/me');

    expect(adapter.calls, hasLength(1));
    expect(
      adapter.calls.single.headers['X-OSRA-Client'],
      'parent-app/1.2.3+42 (android)',
    );
  });

  test('background alert wake sends the same parent build header', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    PackageInfo.setMockInitialValues(
      appName: 'OSRA',
      packageName: 'com.osratech.osraparent',
      version: '1.2.3',
      buildNumber: '42',
      buildSignature: '',
    );
    FlutterSecureStorage.setMockInitialValues({'jwt': 'token'});
    final adapter = _FakeAdapter();
    SharedPreferences.setMockInitialValues(
        {kServerUrlKey: 'http://testserver'});

    final wake = await buildWake(
      httpClientAdapter: adapter,
      readSessionGeneration: () async => 0,
    );
    expect(await wake.run(), WakeOutcome.nothingNew);
    expect(adapter.calls, hasLength(1));
    expect(
      adapter.calls.single.headers['X-OSRA-Client'],
      'parent-app/1.2.3+42 (android)',
    );
  });

  test('a wake with a help message sends exactly two requests, both with the header', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    PackageInfo.setMockInitialValues(
      appName: 'OSRA',
      packageName: 'com.osratech.parent',
      version: '1.2.3',
      buildNumber: '42',
      buildSignature: '',
    );
    FlutterSecureStorage.setMockInitialValues({'jwt': 'token'});
    final adapter = _FakeAdapter({
      'items': <Object?>[],
      'meta': {'total': 0, 'helpRequests': true},
    });
    SharedPreferences.setMockInitialValues(
        {kServerUrlKey: 'http://testserver'});

    final wake = await buildWake(
      httpClientAdapter: adapter,
      readSessionGeneration: () async => 0,
    );
    expect(await wake.run(), WakeOutcome.nothingNew);
    expect(adapter.calls.map((call) => call.path),
        ['/v1/alerts', '/v1/help-requests']);
    for (final call in adapter.calls) {
      expect(
          call.headers['X-OSRA-Client'], 'parent-app/1.2.3+42 (android)');
    }
  });

  test('identity is cached per client and names the iOS build', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    var reads = 0;
    final dio = createParentDio(
      'http://testserver',
      loader: () async {
        reads++;
        return PackageInfo(
          appName: 'OSRA',
          packageName: 'com.osratech.osraparent',
          version: '0.4.0',
          buildNumber: '7',
          buildSignature: '',
        );
      },
    );
    final adapter = _FakeAdapter();
    dio.httpClientAdapter = adapter;

    await dio.get('/v1/family/me');
    await dio.get('/v1/alerts');

    expect(reads, 1);
    expect(adapter.calls, hasLength(2));
    for (final call in adapter.calls) {
      expect(call.headers['X-OSRA-Client'], 'parent-app/0.4.0+7 (ios)');
    }
  });
}
