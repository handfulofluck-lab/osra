// #1443: turning on two-step verification keeps this phone signed in, and the
// login screen offers "Forgot password?".
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/auth/forgot_password_screen.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_enroll_screen.dart';
import 'package:familyshield_parent/features/settings/recovery_codes_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = FlutterSecureStorage();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'old-access', 'refresh': 'old-refresh'});
    SharedPreferences.setMockInitialValues({});
  });

  final codes = [for (var i = 0; i < 10; i++) 'ABCD-EFGH-JKMN-PQR$i'];

  Map<String, FakeRoute> routes({FakeRoute? verify, FakeRoute? reset}) => {
        ...standardRoutes(),
        'GET /v1/auth/mfa/status': (_) => {'mfaEnabled': false, 'totpEnabled': false, 'otpChannel': 'sms'},
        'POST /v1/auth/mfa/enroll': (_) => {
              'secret': 'JBSWY3DPEHPK3PXP',
              'otpauthUrl': 'otpauth://totp/OSRA:qa%40osratech.com?secret=JBSWY3DPEHPK3PXP&issuer=OSRA',
            },
        'POST /v1/auth/mfa/verify': verify ??
            (_) => {
                  'ok': true,
                  'mfaEnabled': true,
                  'recoveryCodes': codes,
                  'recoveryCodesIssuedAt': '2026-12-03T07:00:00.000Z',
                  'token': 'new-access',
                  'refreshToken': 'new-refresh',
                  'otherSessionsSignedOut': true,
                },
        'POST /v1/auth/logout': (_) => {'ok': true},
        'POST /v1/auth/reset/request': reset ?? (_) => {'ok': true},
      };

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pump(
    WidgetTester tester,
    Widget home,
    FakeApiClient api, {
    Locale locale = const Locale('en'),
    TextDirection? direction,
    Size size = const Size(400, 1200),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(home, locale: locale, textDirection: direction),
    ));
    await flush(tester);
  }

  /// Settings stand-in: opens enrolment the way the two-step settings screen does.
  Widget settingsHome() => Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              key: const ValueKey('openEnroll'),
              onPressed: () => Navigator.of(context)
                  .push<void>(MaterialPageRoute(builder: (_) => const MfaEnrollScreen())),
              child: const Text('settings-home'),
            ),
          ),
        ),
      );

  /// #894: a first authenticator asks for the password.
  Future<void> givePassword(WidgetTester tester) async {
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('reauthPassword')), 'good-password');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await flush(tester);
    await tester.pumpAndSettle();
  }

  Future<void> enrolAndSaveCodes(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('openEnroll')));
    await flush(tester);
    await givePassword(tester);
    await tester.enterText(find.byKey(const ValueKey('mfaEnrollCode')), '123456');
    await tester.tap(find.byKey(const ValueKey('mfaVerifyButton')));
    await flush(tester);
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryCodesScreen), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('recoveryCodesSavedCheck')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('recoveryCodesConfirm')));
    await flush(tester);
    await tester.pumpAndSettle();
  }

  group('#1443 turning on two-step verification', () {
    testWidgets('keeps this phone signed in: stores the new session, no sign-out, says others were signed out',
        (tester) async {
      final api = FakeApiClient(routes());
      await pump(tester, settingsHome(), api);
      await enrolAndSaveCodes(tester);

      expect(await storage.read(key: 'jwt'), 'new-access');
      expect(await storage.read(key: 'refresh'), 'new-refresh');
      expect(api.calls('POST', '/v1/auth/logout'), isEmpty);
      expect(find.byType(MfaEnrollScreen), findsNothing);
      expect(find.text('settings-home'), findsOneWidget);
      expect(find.text('Two-step verification is on. Your other devices were signed out.'), findsOneWidget);
    });

    testWidgets('a server that re-issues no session keeps the old sign-in-again path', (tester) async {
      final api = FakeApiClient(routes(
        verify: (_) => {'ok': true, 'mfaEnabled': true, 'recoveryCodes': codes},
      ));
      await pump(tester, settingsHome(), api);
      await tester.tap(find.byKey(const ValueKey('openEnroll')));
      await flush(tester);
      await givePassword(tester);
      await tester.enterText(find.byKey(const ValueKey('mfaEnrollCode')), '123456');
      await tester.tap(find.byKey(const ValueKey('mfaVerifyButton')));
      await flush(tester);
      await tester.pumpAndSettle();
      final codesScreen = tester.widget<RecoveryCodesScreen>(find.byType(RecoveryCodesScreen));
      expect(codesScreen.batch.sessionKept, isFalse);
      // The stored session is untouched (the server revoked it; sign-out follows on exit).
      expect(await storage.read(key: 'jwt'), 'old-access');
    });

    testWidgets('a recovery token never writes a session, even if one came back', (tester) async {
      final api = FakeApiClient(routes());
      await pump(tester, const MfaEnrollScreen(recoveryToken: 'recovery-token'), api);
      await tester.enterText(find.byKey(const ValueKey('mfaEnrollCode')), '123456');
      await tester.tap(find.byKey(const ValueKey('mfaVerifyButton')));
      await flush(tester);
      await tester.pumpAndSettle();
      final codesScreen = tester.widget<RecoveryCodesScreen>(find.byType(RecoveryCodesScreen));
      expect(codesScreen.batch.sessionKept, isFalse);
      expect(await storage.read(key: 'jwt'), 'old-access');
    });

    testWidgets('a delayed MFA verify cannot replace a successor session',
        (tester) async {
      // Mutants: capture generation after the response, or omit it when
      // ApiClient.storeSession is called; either replaces successor-access.
      final response = Completer<Object?>();
      final api = FakeApiClient(routes(
        verify: (_) => FakeDeferred(response.future),
      ));
      await pump(tester, const MfaEnrollScreen(), api);
      await givePassword(tester);
      await tester.enterText(find.byKey(const ValueKey('mfaEnrollCode')), '123456');
      await tester.tap(find.byKey(const ValueKey('mfaVerifyButton')));
      await flush(tester);
      api.sessionTokenStore.advanceGeneration();
      await api.sessionTokenStore.writeSession(
          1, 'successor-access', 'successor-refresh');
      response.complete({
        'ok': true,
        'mfaEnabled': true,
        'recoveryCodes': codes,
        'recoveryCodesIssuedAt': '2026-12-03T07:00:00.000Z',
        'token': 'old-mfa-access',
        'refreshToken': 'old-mfa-refresh',
        'otherSessionsSignedOut': true,
      });
      await flush(tester);
      await tester.pumpAndSettle();

      expect(await storage.read(key: 'jwt'), 'successor-access');
      expect(await storage.read(key: 'refresh'), 'successor-refresh');
    });
  });

  group('#1443 Forgot password', () {
    testWidgets('the login screen offers it and carries the typed email', (tester) async {
      final api = FakeApiClient(routes());
      await pump(tester, const LoginScreen(), api);
      expect(find.text('Forgot password?'), findsOneWidget);
      final server = find.byKey(const ValueKey('loginServerField'));
      if (server.evaluate().isNotEmpty) await tester.enterText(server, 'https://api.staging.osratech.com');
      await tester.enterText(find.widgetWithText(TextField, 'Email'), 'parent@example.com');
      await tester.ensureVisible(find.byKey(const ValueKey('forgotPassword')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('forgotPassword')));
      await flush(tester);
      await tester.pumpAndSettle();
      expect(find.byType(ForgotPasswordScreen), findsOneWidget);
      expect(find.text('Reset your password'), findsOneWidget);
      expect(find.text('parent@example.com'), findsOneWidget);
    });

    testWidgets('sends the request and shows the same confirmation for any address', (tester) async {
      final api = FakeApiClient(routes());
      await pump(tester, const ForgotPasswordScreen(), api);
      await tester.enterText(find.byKey(const ValueKey('forgotPasswordEmail')), ' parent@example.com ');
      await tester.tap(find.byKey(const ValueKey('forgotPasswordSubmit')));
      await flush(tester);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/auth/reset/request').single.body, {'email': 'parent@example.com'});
      expect(find.byKey(const ValueKey('forgotPasswordSent')), findsOneWidget);
    });

    testWidgets('an empty email is refused before any request', (tester) async {
      final api = FakeApiClient(routes());
      await pump(tester, const ForgotPasswordScreen(), api);
      await tester.tap(find.byKey(const ValueKey('forgotPasswordSubmit')));
      await flush(tester);
      expect(api.calls('POST', '/v1/auth/reset/request'), isEmpty);
      expect(find.text('Enter your email.'), findsOneWidget);
    });

    testWidgets('a 503 says try again, never "check your connection"', (tester) async {
      final api = FakeApiClient(routes(reset: (_) => const FakeHttpError(503, {'error': 'reset_unavailable'})));
      await pump(tester, const ForgotPasswordScreen(), api);
      await tester.enterText(find.byKey(const ValueKey('forgotPasswordEmail')), 'parent@example.com');
      await tester.tap(find.byKey(const ValueKey('forgotPasswordSubmit')));
      await flush(tester);
      await tester.pumpAndSettle();
      expect(find.text("We couldn't send the link right now. Try again in a minute."), findsOneWidget);
      expect(find.byKey(const ValueKey('forgotPasswordSent')), findsNothing);
    });

    testWidgets('no connection says so', (tester) async {
      final api = FakeApiClient(routes(reset: (_) => const FakeNetworkError()));
      await pump(tester, const ForgotPasswordScreen(), api);
      await tester.enterText(find.byKey(const ValueKey('forgotPasswordEmail')), 'parent@example.com');
      await tester.tap(find.byKey(const ValueKey('forgotPasswordSubmit')));
      await flush(tester);
      await tester.pumpAndSettle();
      expect(find.text("Couldn't reach OSRA. Check your connection and try again."), findsOneWidget);
    });

    testWidgets('Arabic + RTL at 320x568: form and confirmation do not overflow', (tester) async {
      final api = FakeApiClient(routes());
      await pump(tester, const ForgotPasswordScreen(), api,
          locale: const Locale('ar'), direction: TextDirection.rtl, size: const Size(320, 568));
      expect(find.text('إعادة تعيين كلمة المرور'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byKey(const ValueKey('forgotPasswordEmail')), 'parent@example.com');
      await tester.tap(find.byKey(const ValueKey('forgotPasswordSubmit')));
      await flush(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('forgotPasswordSent')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
