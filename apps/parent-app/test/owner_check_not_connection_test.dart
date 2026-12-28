import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/client.dart';
import 'package:familyshield_parent/api/permission_errors.dart';
import 'package:familyshield_parent/core/owner_presence.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/remove_child_screen.dart';
import 'package:familyshield_parent/l10n/app_copy.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// Stands in for the server behind the real [ApiClient], so the real owner check decides first. What gets
/// here was really sent.
class _Server implements HttpClientAdapter {
  _Server({this.offline = false, this.status = 200});

  final bool offline;
  final int status;
  final List<RequestOptions> sent = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    sent.add(options);
    if (offline) {
      throw DioException(requestOptions: options, type: DioExceptionType.connectionError);
    }
    return ResponseBody.fromString(jsonEncode({'error': 'boom'}), status, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

/// Reads come from the made-up family; every DELETE goes through the real client with its owner check.
class _GuardedApi extends FakeApiClient {
  _GuardedApi(OwnerPresence answer, _Server server)
      : _real = ApiClient(
          ownerPresence: OwnerPresenceGate.forTest(
            isSupported: () async => answer != OwnerPresence.unavailable,
            authenticate: (_) async => answer == OwnerPresence.authorised,
          ),
        ),
        super({...standardRoutes(), 'GET /v1/family/me': (_) => familyMeTwoChildren()}) {
    _real.raw.options.baseUrl = 'http://testserver';
    _real.raw.httpClientAdapter = server;
    super.raw.interceptors.insert(
      0,
      InterceptorsWrapper(onRequest: (options, handler) async {
        if (options.method != 'DELETE') return handler.next(options);
        try {
          handler.resolve(await _real.raw.delete<dynamic>(options.path, data: options.data));
        } on DioException catch (e) {
          handler.reject(e);
        }
      }),
    );
  }

  final ApiClient _real;
}

/// The two places that ask the phone's owner first: how to get there, and the keys on them.
class _Place {
  const _Place(this.name, this.path, this.password, this.confirm, this.error);
  final String name;
  final String path;
  final String password;
  final String confirm;
  final String error;
}

const _device = _Place('Remove device', '/v1/devices/dev-1', 'removeDevicePasswordField',
    'removeDeviceConfirmButton', 'removeDeviceError');
const _child = _Place('Remove child', '/v1/family/children/child-1', 'removeChildPasswordField',
    'removeChildConfirmButton', 'removeChildError');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'token-1'});
    SharedPreferences.setMockInitialValues({});
    // The real client names the app's version in each request.
    PackageInfo.setMockInitialValues(
        appName: 'OSRA', packageName: 'test', version: '1.0.0', buildNumber: '1', buildSignature: '');
  });

  Future<AppLocalizations> submit(
    WidgetTester tester,
    _Place place,
    OwnerPresence answer,
    _Server server, {
    String language = 'en',
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final l10n = lookupAppLocalizations(Locale(language));
    AppCopy.set(l10n);
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [apiClientProvider.overrideWithValue(_GuardedApi(answer, server))],
      child: localizedTestApp(
        identical(place, _device)
            ? const ChildDetailScreen(childId: 'child-1')
            : const RemoveChildScreen(childId: 'child-1'),
        locale: Locale(language),
      ),
    ));
    await tester.pumpAndSettle();
    if (identical(place, _device)) {
      await tester.tap(find.byKey(const ValueKey('deviceActionsMenu-dev-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('removeDeviceMenuItem-dev-1')));
      await tester.pumpAndSettle();
    }
    await tester.enterText(find.byKey(ValueKey(place.password)), 'TypedPassword1!');
    await tester.pump();
    await tester.tap(find.byKey(ValueKey(place.confirm)));
    await tester.pumpAndSettle();
    return l10n;
  }

  String? errorOf(WidgetTester tester, _Place place) =>
      tester.widget<Text>(find.byKey(ValueKey(place.error))).data;

  for (final place in [_device, _child]) {
    for (final answer in [OwnerPresence.cancelled, OwnerPresence.unavailable]) {
      // Mutant: dropping ownerPresenceErrorText from either page brings back its old sentence, which is
      // about the connection or about a removal that was never sent.
      testWidgets('${place.name}, unlock window ${answer.name}: nothing is sent and the page says why',
          (tester) async {
        for (final language in AppLocalizations.supportedLocales.map((l) => l.languageCode)) {
          final server = _Server();
          final l10n = await submit(tester, place, answer, server, language: language);

          expect(server.sent, isEmpty, reason: language);
          final expected = answer == OwnerPresence.unavailable
              ? l10n.ownerPresenceNoLockTitle
              : l10n.ownerPresenceCancelled;
          expect(errorOf(tester, place), expected, reason: language);
          expect(find.text(expected), findsOneWidget, reason: 'said once ($language)');
          expect(find.byType(SnackBar), findsNothing, reason: language);
          expect(
            tester.widget<TextField>(find.byKey(ValueKey(place.password))).controller!.text,
            'TypedPassword1!',
            reason: 'the typed password stays ($language)',
          );
          expect(tester.widget<FilledButton>(find.byKey(ValueKey(place.confirm))).onPressed, isNotNull,
              reason: 'one tap repeats it ($language)');
        }
      });
    }

    testWidgets('${place.name}: a lost connection still says so', (tester) async {
      final server = _Server(offline: true);
      final l10n = await submit(tester, place, OwnerPresence.authorised, server);

      expect(server.sent.single.path, place.path);
      expect(
        errorOf(tester, place),
        identical(place, _device)
            ? l10n.errorNoConnection
            : l10n.deleteChildFailed('\u2068Alex\u2069'),
      );
    });
  }

  // Mutant: letting an answered request fall to removeDeviceFailed blames the connection again.
  testWidgets('Remove device: an answer from the server is never blamed on the connection', (tester) async {
    for (final (status, text) in [
      (500, (AppLocalizations l) => l.errorServerUnavailable),
      (404, (AppLocalizations l) => l.errorSomethingWentWrong),
    ]) {
      final l10n = await submit(tester, _device, OwnerPresence.authorised, _Server(status: status));
      expect(errorOf(tester, _device), text(l10n), reason: '$status');
      expect(errorOf(tester, _device), isNot(contains('connection')), reason: '$status');
    }
  });

  test('every shared error line knows the refusal, so a later guarded action cannot blame the connection', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    for (final (result, text) in [
      (OwnerPresence.cancelled, l10n.ownerPresenceCancelled),
      (OwnerPresence.unavailable, l10n.ownerPresenceNoLockTitle),
    ]) {
      final error = DioException(
        requestOptions: RequestOptions(path: '/v1/devices/dev-1'),
        type: DioExceptionType.cancel,
        error: OwnerPresenceRequired(result),
      );
      expect(friendlyErrorText(l10n, error, () => 'fallback'), text);
      expect(saveErrorText(l10n, error), text);
    }
  });
}
