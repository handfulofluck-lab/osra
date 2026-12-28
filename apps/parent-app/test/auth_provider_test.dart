import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/features/onboarding/onboarding_messages.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'test_app.dart';

/// Canned GET /v1/family/me payload.
const _familyMe = {
  'family': {'id': 'fam-1', 'name': 'Demo Family', 'region': 'US', 'createdAt': '2026-09-14T00:00:00Z'},
  'parent': {
    'id': 'par-1',
    'familyId': 'fam-1',
    'email': 'demo@osratech.com',
    'displayName': 'Demo Parent',
    'role': 'owner',
    'mfaEnabled': false,
  },
  'children': [
    {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthDate': '2013-06-15', 'screenTimeTodayMinutes': 45},
  ],
  'devices': [
    {
      'id': 'dev-1',
      'childId': 'child-1',
      'platform': 'android',
      'model': 'Pixel 7a',
      'osVersion': '14',
      'status': 'online',
      'batteryPct': 80,
      'lastSeen': '2026-09-14T10:00:00Z',
    },
  ],
};

/// Network-free [ApiClient]: `raw` returns a Dio whose interceptor resolves
/// canned JSON (login with password 'good-password' → token + refreshToken;
/// 'mfa-password' → 401 mfa_required; /v1/family/me → [_familyMe]; anything
/// else → 401). Records the last login body in [loginBody].
class FakeApiClient extends ApiClient {
  Map<String, dynamic>? loginBody;
  Map<String, dynamic>? timezoneBody;
  String? timezoneSource;
  String parentRole = 'owner';
  bool supportsDeviceTimezone = true;
  Completer<void>? timezoneRequestStarted;
  Future<void>? timezoneResponseGate;

  @override
  Dio get raw {
    final dio = Dio(BaseOptions(baseUrl: 'http://testserver'));
    dio.interceptors.add(InterceptorsWrapper(onRequest: (options, handler) async {
      if (options.path == '/v1/auth/login') {
        loginBody = Map<String, dynamic>.from((options.data as Map?) ?? const {});
        final password = loginBody!['password'];
        if (password == 'good-password') {
          handler.resolve(Response(requestOptions: options, data: {'token': 'jwt-token', 'refreshToken': 'refresh-token'}));
        } else if (password == 'mfa-password') {
          handler.reject(DioException(
            requestOptions: options,
            response: Response(requestOptions: options, statusCode: 401, data: {'error': 'mfa_required'}),
            type: DioExceptionType.badResponse,
          ));
        } else if (password == 'reenroll-password') {
          // #183: a recovered account whose new authenticator was never verified.
          handler.reject(DioException(
            requestOptions: options,
            response: Response(requestOptions: options, statusCode: 401, data: {'error': 'mfa_reenroll_required'}),
            type: DioExceptionType.badResponse,
          ));
        } else {
          handler.reject(DioException(
            requestOptions: options,
            response: Response(requestOptions: options, statusCode: 401, data: {'error': 'invalid_credentials'}),
            type: DioExceptionType.badResponse,
          ));
        }
      } else if (options.path == '/v1/family/me') {
        handler.resolve(Response(requestOptions: options, data: {
          ..._familyMe,
          'parent': {
            ..._familyMe['parent'] as Map<String, dynamic>,
            'role': parentRole,
          },
          'family': {
            ..._familyMe['family'] as Map<String, dynamic>,
            if (timezoneSource != null) 'timezoneSource': timezoneSource,
          },
        }));
      } else if (options.path == '/v1/family/me/device-timezone') {
        timezoneBody = Map<String, dynamic>.from(options.data as Map);
        final started = timezoneRequestStarted;
        if (started != null && !started.isCompleted) started.complete();
        final gate = timezoneResponseGate;
        if (gate != null) await gate;
        if (!supportsDeviceTimezone) {
          handler.reject(DioException(
            requestOptions: options,
            response: Response(requestOptions: options, statusCode: 404),
            type: DioExceptionType.badResponse,
          ));
          return;
        }
        handler.resolve(Response(requestOptions: options, data: {
          'family': {
            'id': 'fam-1',
            'timezone': 'Asia/Dubai',
            'timezoneSource': 'device',
            'utcOffsetMinutes': 240,
          },
        }));
      } else {
        handler.reject(DioException(
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: 401, data: {'error': 'invalid_credentials'}),
          type: DioExceptionType.badResponse,
        ));
      }
    }));
    return dio;
  }
}

void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;
  late FakeApiClient api;

  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    // In-memory shared_preferences so ServerUrlNotifier.load() resolves fast.
    SharedPreferences.setMockInitialValues({});
    api = FakeApiClient();
    container = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(api)]);
  });

  tearDown(() => container.dispose());

  /// Waits for the authProvider factory's fire-and-forget bootstrap() to finish.
  Future<void> settle() async {
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
  }

  for (final supportsHint in [true, false]) {
    test('stored session handles the device timezone hint (API support: $supportsHint)', () async {
      const channel = MethodChannel('dev.familyshield.parent/family_timezone');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'ianaTimezone');
        return 'Asia/Dubai';
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      FlutterSecureStorage.setMockInitialValues({'jwt': 'stored-token'});
      api.timezoneSource = 'default';
      api.supportsDeviceTimezone = supportsHint;
      final requestStarted = Completer<void>();
      api.timezoneRequestStarted = requestStarted;

      container.read(authProvider);
      await requestStarted.future.timeout(const Duration(seconds: 5));
      await settle();

      // Mutants: skip the device hint on a stored session, or fail sign-in on an older API's 404.
      expect(api.timezoneBody, {'familyId': 'fam-1', 'timezone': 'Asia/Dubai'});
      final state = container.read(authProvider);
      expect(state.isAuthenticated, isTrue);
      expect(state.family?.timezoneSource, supportsHint ? 'device' : 'default');
      expect(state.family?.utcOffsetMinutes, supportsHint ? 240 : null);
    });
  }

  for (final scenario in [
    (role: 'co-parent', source: 'default'),
    (role: 'owner', source: 'parent'),
  ]) {
    test('device timezone stays untouched for ${scenario.role} with ${scenario.source} source', () async {
      const channel = MethodChannel('dev.familyshield.parent/family_timezone');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => 'Asia/Dubai');
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      api.parentRole = scenario.role;
      api.timezoneSource = scenario.source;
      final requestStarted = Completer<void>();
      api.timezoneRequestStarted = requestStarted;

      final auth = container.read(authProvider.notifier);
      await settle();
      await auth.login('demo@osratech.com', 'good-password');

      // The background fill crosses the platform channel before it reaches Dio.
      // Removing either guard makes this signal arrive before the timeout.
      await expectLater(
        requestStarted.future.timeout(const Duration(milliseconds: 500)),
        throwsA(isA<TimeoutException>()),
      );
      expect(api.timezoneBody, isNull);
      final state = container.read(authProvider);
      expect(state.isAuthenticated, isTrue);
      expect(state.parent?.role, scenario.role);
      expect(state.family?.timezoneSource, scenario.source);
    });
  }

  test('a slow device timezone hint leaves sign-in usable and cannot restore a logged-out session', () async {
    const channel = MethodChannel('dev.familyshield.parent/family_timezone');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => 'Asia/Dubai');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    api.timezoneSource = 'default';
    final started = Completer<void>();
    final response = Completer<void>();
    api.timezoneRequestStarted = started;
    api.timezoneResponseGate = response.future;

    final auth = container.read(authProvider.notifier);
    await settle();
    final signIn = auth.login('demo@osratech.com', 'good-password');
    await started.future;
    try {
      // Mutants: await the optional PATCH before publishing the session, or apply its response after logout.
      expect(container.read(authProvider).isAuthenticated, isTrue);
      await auth.logout();
    } finally {
      response.complete();
      await signIn;
    }
    await settle();
    expect(container.read(authProvider).isAuthenticated, isFalse);
    expect(container.read(authProvider).family, isNull);
  });

  test('initial state is logged out', () async {
    await settle();
    final state = container.read(authProvider);
    expect(state.isAuthenticated, isFalse);
    expect(state.parent, isNull);
    expect(state.error, isNull);
  });

  test('successful login sets isAuthenticated and loads family', () async {
    await container.read(authProvider.notifier).login('demo@osratech.com', 'good-password');
    final state = container.read(authProvider);
    expect(state.isAuthenticated, isTrue);
    expect(state.loading, isFalse);
    expect(state.parent?.email, 'demo@osratech.com');
    expect(state.family?.name, 'Demo Family');
    expect(state.family?.region, 'US');
  });

  test('failed login (401) sets error and stays logged out', () async {
    await container.read(authProvider.notifier).login('demo@osratech.com', 'wrong-password');
    final state = container.read(authProvider);
    expect(state.isAuthenticated, isFalse);
    expect(state.error, 'invalid_credentials');
  });

  test('successful login stores the refresh token for 401 retries', () async {
    await container.read(authProvider.notifier).login('demo@osratech.com', 'good-password');
    expect(container.read(authProvider).isAuthenticated, isTrue);
    final refresh = await const FlutterSecureStorage().read(key: 'refresh');
    expect(refresh, 'refresh-token');
  });

  test('login sends the MFA code only when non-empty', () async {
    await container.read(authProvider.notifier).login('demo@osratech.com', 'good-password');
    expect(api.loginBody, isNotNull);
    expect(api.loginBody!.containsKey('code'), isFalse);

    await container.read(authProvider.notifier).login('demo@osratech.com', 'good-password', ' 123456 ');
    expect(api.loginBody!['code'], '123456');
  });

  test('#1259: 401 mfa_required is passed through so the sign-in screen can open its code step', () async {
    await container.read(authProvider.notifier).login('demo@osratech.com', 'mfa-password');
    final state = container.read(authProvider);
    expect(state.isAuthenticated, isFalse);
    expect(state.error, kAuthMfaRequired);
  });

  test('#183: mfa_reenroll_required is reported as a missing authenticator, not a wrong code', () async {
    await container.read(authProvider.notifier).login('demo@osratech.com', 'reenroll-password');
    final state = container.read(authProvider);
    expect(state.isAuthenticated, isFalse);
    expect(state.error, isNot('Invalid authentication code'));
    // Issue #199 item 1: the old sentence sent the parent to a recovery code that a recovery has
    // already deleted. #2397: it doesn't send them to support either, which can't reset anything.
    expect(
      state.error,
      'Your two-step verification was reset, but the new authenticator isn\'t set up yet. '
      'Tap "Lost your authenticator?" and request a reset again.',
    );
    expect('${state.error}', isNot(contains('unused recovery code')));
    // The sign-in screens turn this English text into the parent's language; they must recognise it.
    final ar = lookupAppLocalizations(const Locale('ar'));
    expect(onboardingAuthError(ar, '${state.error}'), ar.authMfaReenrollRequired);
  });

  test('logout returns to the logged-out state', () async {
    final notifier = container.read(authProvider.notifier);
    await notifier.login('demo@osratech.com', 'good-password');
    expect(container.read(authProvider).isAuthenticated, isTrue);
    await notifier.logout();
    final state = container.read(authProvider);
    expect(state.isAuthenticated, isFalse);
    expect(state.parent, isNull);
    expect(state.family, isNull);
  });

  test('bootstrap with a stored token restores the session', () async {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'stored-token'});
    final fresh = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(FakeApiClient())]);
    addTearDown(fresh.dispose);
    // Reading the notifier triggers the provider factory (which kicks off
    // bootstrap()); then let the async storage-read + HTTP round-trip settle.
    fresh.read(authProvider.notifier);
    for (var i = 0; i < 4; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    final state = fresh.read(authProvider);
    expect(state.isAuthenticated, isTrue);
    expect(state.parent?.displayName, 'Demo Parent');
  });
}
