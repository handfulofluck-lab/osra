import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_settings_screen.dart';
import 'package:familyshield_parent/features/settings/phone_mfa_messages.dart';
import 'package:familyshield_parent/features/settings/phone_verify_screen.dart';
import 'package:familyshield_parent/features/settings/recovery_codes_screen.dart';
import 'package:familyshield_parent/features/settings/sms_codes_section.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/mfa_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1305 item 13 / ADR-0052: the parent side of phone-code two-step verification, wired to the routes
/// merged in #1323. Every API error code must read as a plain sentence (UI/UX Bureau 7256353423).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  final ar = lookupAppLocalizations(const Locale('ar'));

  setUpAll(loadFrameFonts);
  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Map<String, dynamic> status({
    bool verified = false,
    bool sms = false,
    bool totp = false,
    String otpChannel = 'sms',
  }) =>
      {
        'mfaEnabled': sms || totp,
        'totpEnabled': totp,
        'mfaSmsEnabled': sms,
        'phoneVerified': verified,
        'maskedPhone': verified ? '***23' : null,
        'otpChannel': otpChannel,
      };

  Map<String, FakeRoute> routes({
    Map<String, dynamic>? mfaStatus,
    FakeRoute? start,
    FakeRoute? confirm,
    FakeRoute? enable,
    FakeRoute? disable,
    FakeRoute? login,
    FakeRoute? smsVerify,
  }) =>
      {
        ...standardRoutes(),
        'GET /v1/auth/mfa/status': (_) => mfaStatus ?? status(),
        'POST /v1/auth/phone/start': start ??
            (_) => {
                  'challengeId': 'ch-1',
                  'purpose': 'link_phone',
                  'maskedPhone': '***23',
                  'expiresAt': '2026-11-30T08:10:00.000Z',
                  'deliveryStatus': 'accepted',
                  'channel': 'sms',
                  'resendAfterSeconds': 60,
                },
        'POST /v1/auth/phone/confirm': confirm ??
            (req) => req.body['code'] == '123456'
                ? {'ok': true, 'phoneVerified': true, 'maskedPhone': '***23', 'sessionsRevoked': false}
                : const FakeHttpError(401, {'error': 'invalid_code'}),
        'POST /v1/auth/mfa/sms/enable': enable ??
            (_) => {
                  'ok': true,
                  'mfaEnabled': true,
                  'mfaSmsEnabled': true,
                  'maskedPhone': '***23',
                  'recoveryCodes': ['ABCD-EFGH-JKMN-PQRS', 'BCDE-FGHJ-KMNP-QRST'],
                  'recoveryCodesIssuedAt': '2026-11-30T08:00:00.000Z',
                },
        'POST /v1/auth/mfa/sms/disable': disable ?? (_) => {'ok': true, 'mfaSmsEnabled': false},
        'POST /v1/auth/logout': (_) => {'ok': true},
        if (login != null) 'POST /v1/auth/login': login,
        'POST /v1/auth/login/sms-verify': smsVerify ??
            (req) => req.body['code'] == '654321'
                ? {'token': 'jwt-sms', 'refreshToken': 'refresh-sms'}
                : const FakeHttpError(401, {'error': 'invalid_code'}),
      };

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget home,
    FakeApiClient api, {
    Locale locale = const Locale('en'),
    bool dark = false,
    bool narrow = false,
    double height = 1400,
  }) async {
    tester.view.physicalSize = Size(narrow ? 320 : 390, height);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final container = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: routedTestApp(
        RepaintBoundary(key: const ValueKey('frameRoot'), child: home),
        locale: locale,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
      ),
    ));
    await flush(tester);
    return container;
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    final finder = find.byKey(ValueKey(key));
    await tester.ensureVisible(finder);
    await tester.pump();
    await tester.tap(finder);
    await flush(tester);
  }

  Future<void> reauth(WidgetTester tester) async {
    await tester.enterText(find.byKey(const ValueKey('reauthPassword')), 'good-password');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await flush(tester);
  }

  group('error sentences', () {
    test('every ADR-0052 error code has its own plain sentence in EN and AR', () {
      // Mutant: drop a case, and that code falls through to the generic "That did not work".
      for (final l10n in [en, ar]) {
        final generic = l10n.mfaRequestFailed;
        for (final code in kPhoneMfaErrorCodes) {
          final text = phoneMfaErrorText(l10n, code, atLogin: true);
          expect(text, isNot(generic), reason: '$code fell through in ${l10n.localeName}');
          expect(text.contains('_'), isFalse, reason: '$code leaks a raw code in ${l10n.localeName}');
        }
        expect(phoneMfaErrorText(l10n, 'something_new'), generic);
      }
    });
  });

  test('a masked number shows only its trailing digits, kept left to right (UI/UX 7259617761)', () {
    // Mutant: pass the server's '***23' straight into the sentence.
    expect(phoneEnding('***23'), isolateLtr('23'));
    expect(phoneEnding(null), isolateLtr(''));
    expect(en.phoneStatusVerified(phoneEnding('***23')).contains('*'), isFalse);
  });

  test('in Arabic the example number lays out as one left-to-right run (UI/UX 7259617761 item 2)', () {
    // Mutant: drop the isolate, and "+971 50 123 4567" splits into right-to-left pieces ("4567 … 971+").
    for (final text in [
      ar.phoneNumberHelper(isolateLtr(kPhoneExample)),
      phoneMfaErrorText(ar, 'invalid_phone_number'),
    ]) {
      final painter = TextPainter(text: TextSpan(text: text), textDirection: TextDirection.rtl)..layout();
      double x(int at) =>
          painter.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + 1)).first.left;
      expect(x(text.indexOf('+')), lessThan(x(text.indexOf('4567'))), reason: text);
      painter.dispose();
    }
  });

  group('settings: text-message codes', () {
    testWidgets('no phone yet: add a number, confirm the texted code, and the status re-reads', (tester) async {
      var verified = false;
      final api = FakeApiClient({
        ...routes(),
        'GET /v1/auth/mfa/status': (_) => status(verified: verified),
        'POST /v1/auth/phone/confirm': (req) {
          if (req.body['code'] != '123456') return const FakeHttpError(401, {'error': 'invalid_code'});
          verified = true;
          return {'ok': true, 'phoneVerified': true, 'maskedPhone': '***23', 'sessionsRevoked': false};
        },
      });
      await pump(tester, const MfaSettingsScreen(), api);
      expect(find.text(en.phoneStatusNone), findsOneWidget);
      expect(find.text(en.smsStatusOff), findsOneWidget);
      // No toggle until a number is verified.
      expect(find.byKey(const ValueKey('smsToggleButton')), findsNothing);

      await tapKey(tester, 'smsPhoneButton');
      expect(find.byType(PhoneVerifyScreen), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+971 50 123 4523');
      await tapKey(tester, 'phoneSendCode');
      final start = api.calls('POST', '/v1/auth/phone/start').single;
      expect(start.body['phoneNumber'], '+971501234523');
      expect(start.body.containsKey('password'), isFalse, reason: 'a first number needs no proof');
      expect(find.text(en.phoneCodeSent(phoneEnding('***23'))), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '000000');
      await tapKey(tester, 'phoneConfirm');
      expect(find.text(en.phoneErrWrongCode), findsOneWidget);
      // On the code field itself, not below the buttons (UI/UX 7259617761 item 3).
      expect(find.byKey(const ValueKey('phoneError')), findsNothing);
      expect(tester.widget<TextField>(find.byKey(const ValueKey('phoneCodeField'))).decoration?.errorText,
          en.phoneErrWrongCode);
      expect(find.text('invalid_code'), findsNothing);

      await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '123456');
      await tapKey(tester, 'phoneConfirm');
      expect(find.byType(PhoneVerifyScreen), findsNothing);
      expect(find.text(en.phoneStatusVerified(phoneEnding('***23'))), findsOneWidget);
      expect(find.byKey(const ValueKey('smsToggleButton')), findsOneWidget);
    });

    testWidgets('a refused number reads as a sentence, never as the API code', (tester) async {
      final api = FakeApiClient(routes(
        start: (_) => const FakeHttpError(400, {'error': 'phone_country_not_allowed'}),
      ));
      await pump(tester, const PhoneVerifyScreen(), api);
      await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+1 555 0100');
      await tapKey(tester, 'phoneSendCode');
      expect(find.text(en.phoneErrCountry), findsOneWidget);
      expect(find.textContaining('phone_country'), findsNothing);
    });

    testWidgets('changing a verified number asks for the password, then signs out when sessions end',
        (tester) async {
      FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-old', 'refresh': 'refresh-old'});
      // Mutant: skip the proof (the server answers reauth_required), or stay signed in on a revoked session.
      final api = FakeApiClient(routes(
        mfaStatus: status(verified: true),
        start: (req) => req.body['password'] == 'good-password'
            ? {'challengeId': 'ch-2', 'purpose': 'change_phone', 'maskedPhone': '***99', 'channel': 'sms'}
            : const FakeHttpError(401, {'error': 'reauth_required'}),
        confirm: (_) => {'ok': true, 'phoneVerified': true, 'maskedPhone': '***99', 'sessionsRevoked': true},
      ));
      final container = await pump(tester, const PhoneVerifyScreen(isChange: true), api);
      await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+971501234599');
      await tapKey(tester, 'phoneSendCode');
      expect(find.byKey(const ValueKey('reauthPassword')), findsOneWidget);
      await reauth(tester);
      expect(api.calls('POST', '/v1/auth/phone/start').single.body['password'], 'good-password');
      await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '123456');
      await tapKey(tester, 'phoneConfirm');
      expect(find.byKey(const ValueKey('routeLogin')), findsOneWidget);
      expect(container.read(loginNoticeProvider), kLoginNoticeSecurityChanged);
      expect(api.calls('POST', '/v1/auth/logout'), isNotEmpty);
    });

    testWidgets('an ended challenge drops the password proof, so a new code asks for it again', (tester) async {
      // Ahmed 7259760525. Mutant: keep the proof, and "Send a new code" silently resends the old password.
      final api = FakeApiClient(routes(
        mfaStatus: status(verified: true),
        start: (req) => req.body['password'] == 'good-password'
            ? {'challengeId': 'ch-3', 'purpose': 'change_phone', 'maskedPhone': '***99', 'channel': 'sms'}
            : const FakeHttpError(401, {'error': 'reauth_required'}),
        confirm: (_) => const FakeHttpError(401, {'error': 'invalid_or_expired_challenge'}),
      ));
      await pump(tester, const PhoneVerifyScreen(isChange: true), api);
      await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+971501234599');
      await tapKey(tester, 'phoneSendCode');
      await reauth(tester);
      await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '123456');
      await tapKey(tester, 'phoneConfirm');
      expect(find.text(en.phoneErrExpired), findsOneWidget);
      await tapKey(tester, 'phoneResend');
      expect(find.byKey(const ValueKey('reauthPassword')), findsOneWidget);
    });

    testWidgets('turning codes on shows the new recovery codes, then signs out', (tester) async {
      FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-old', 'refresh': 'refresh-old'});
      final api = FakeApiClient(routes(mfaStatus: status(verified: true)));
      final container = await pump(tester, const Scaffold(body: SingleChildScrollView(child: SmsCodesSection())), api);
      expect(find.text(en.smsTurnOnButton), findsOneWidget);
      await tapKey(tester, 'smsToggleButton');
      await reauth(tester);
      expect(api.calls('POST', '/v1/auth/mfa/sms/enable').single.body['password'], 'good-password');
      expect(find.byType(RecoveryCodesScreen), findsOneWidget);
      expect(find.text('ABCD-EFGH-JKMN-PQRS'), findsOneWidget);
      // Nothing is signed out while the codes are still on screen.
      expect(api.calls('POST', '/v1/auth/logout'), isEmpty);
      // The parent ticks "I saved them" and leaves the codes screen the only way it allows.
      await tapKey(tester, 'recoveryCodesSavedCheck');
      await tapKey(tester, 'recoveryCodesConfirm');
      expect(container.read(loginNoticeProvider), kLoginNoticeSecurityChanged);
      expect(api.calls('POST', '/v1/auth/logout'), isNotEmpty);
      expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
      expect(find.byKey(const ValueKey('routeLogin')), findsOneWidget);
    });

    testWidgets('a refused proof when turning codes off is a sentence and nothing changes', (tester) async {
      final api = FakeApiClient(routes(
        mfaStatus: status(verified: true, sms: true),
        disable: (_) => const FakeHttpError(401, {'error': 'totp_reauth_required'}),
      ));
      final container = await pump(tester, const Scaffold(body: SingleChildScrollView(child: SmsCodesSection())), api);
      expect(find.text(en.smsStatusOn), findsOneWidget);
      await tapKey(tester, 'smsToggleButton');
      await reauth(tester);
      expect(find.text(en.phoneErrAuthenticatorNeeded), findsOneWidget);
      expect(container.read(loginNoticeProvider), isNull);
      expect(api.calls('POST', '/v1/auth/logout'), isEmpty);
    });
  });

  group('sign-in with a texted code', () {
    FakeRoute smsLogin() => (req) => req.body['password'] == 'good-password'
        ? const FakeHttpError(401, {
            'error': 'mfa_sms_required',
            'challengeId': 'login-ch',
            'maskedPhone': '***23',
            'expiresAt': '2026-11-30T08:05:00.000Z',
            'channel': 'sms',
            'recoveryOptions': ['recovery_code', 'mfa_reset'],
          })
        : const FakeHttpError(401, {'error': 'invalid_credentials'});

    Future<void> signIn(WidgetTester tester) async {
      final server = find.byKey(const ValueKey('loginServerField'));
      if (server.evaluate().isNotEmpty) await tester.enterText(server, 'https://api.staging.osratech.com');
      await tester.enterText(find.widgetWithText(TextField, en.emailLabel), 'qa@osratech.com');
      await tester.enterText(find.widgetWithText(TextField, en.passwordLabel), 'good-password');
      await tester.ensureVisible(find.text(en.signIn));
      await tester.pump();
      await tester.tap(find.text(en.signIn));
      await flush(tester);
    }

    testWidgets('the password answers with the code step; a wrong code stays on it; the right one signs in',
        (tester) async {
      // Mutant: treat mfa_sms_required as "Invalid authentication code" (the pre-item-13 behaviour).
      final api = FakeApiClient(routes(login: smsLogin()));
      final container = await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      expect(find.byKey(const ValueKey('smsLoginStep')), findsOneWidget);
      expect(find.text(en.smsLoginBody(phoneEnding('***23'))), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), '111111');
      await tapKey(tester, 'smsLoginVerify');
      expect(find.byKey(const ValueKey('smsLoginStep')), findsOneWidget);
      expect(find.text(en.phoneErrWrongCode), findsOneWidget);

      await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), '654321');
      await tapKey(tester, 'smsLoginVerify');
      final verify = api.calls('POST', '/v1/auth/login/sms-verify');
      expect(verify.last.body, {'challengeId': 'login-ch', 'code': '654321'});
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'jwt-sms');
      expect(container.read(authProvider).isAuthenticated, isTrue);
    });

    testWidgets('osra-security#168: an overlong or short pasted code is never sent, by Verify or otherwise', (tester) async {
      // Mutant: the default truncating maxLength -> the field trims seven digits to six and Verify sends them.
      final api = FakeApiClient(routes(login: smsLogin()));
      await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      final field = find.byKey(const ValueKey('smsLoginCode'));

      await tester.enterText(field, '۱۲۳۴۵۶۷');
      await tester.pump();
      expect(tester.widget<TextField>(field).controller!.text, '۱۲۳۴۵۶۷');
      await tapKey(tester, 'smsLoginVerify');
      expect(api.calls('POST', '/v1/auth/login/sms-verify'), isEmpty);
      expect(find.text(en.phoneErrWrongCode), findsOneWidget);

      // A short paste is not sent either.
      await tester.enterText(field, '۱۲۳۴۵');
      await tapKey(tester, 'smsLoginVerify');
      expect(api.calls('POST', '/v1/auth/login/sms-verify'), isEmpty);

      // Six mixed-script digits clear the error and are sent once, normalised.
      await tester.enterText(field, '٦٥4٣2١');
      await tapKey(tester, 'smsLoginVerify');
      final verify = api.calls('POST', '/v1/auth/login/sms-verify');
      expect(verify.single.body, {'challengeId': 'login-ch', 'code': '654321'});
    });

    testWidgets('a success that lands after "Start again" installs nothing and revokes its session',
        (tester) async {
      // osra-security#106. Mutant: drop the attempt check, and the late token is saved and the parent signed in.
      final late = Completer<Object?>();
      final api = FakeApiClient(routes(login: smsLogin(), smsVerify: (_) => FakeDeferred(late.future)));
      final container = await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), '654321');
      await tapKey(tester, 'smsLoginVerify');
      // A second submit while the first runs sends nothing.
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await flush(tester);
      expect(api.calls('POST', '/v1/auth/login/sms-verify'), hasLength(1));

      await tapKey(tester, 'smsLoginStartOver');
      late.complete({'token': 'jwt-late', 'refreshToken': 'refresh-late'});
      await flush(tester);
      expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
      expect(container.read(authProvider).isAuthenticated, isFalse);
      expect(find.byKey(const ValueKey('smsLoginStep')), findsNothing);
      expect(api.calls('POST', '/v1/auth/logout').single.body['refreshToken'], 'refresh-late');
    });

    testWidgets('an empty or short code stays on the code step and sends nothing', (tester) async {
      // Codex review 4732426487. Mutant: post it, get the 400, and land on the password form.
      final api = FakeApiClient(routes(login: smsLogin()));
      await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      for (final code in ['', '123']) {
        await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), code);
        await tapKey(tester, 'smsLoginVerify');
        expect(find.byKey(const ValueKey('smsLoginStep')), findsOneWidget);
        expect(find.text(en.phoneErrWrongCode), findsOneWidget);
      }
      expect(api.calls('POST', '/v1/auth/login/sms-verify'), isEmpty);
    });

    testWidgets('"Start again" while the verified session is loading cannot leave it half installed',
        (tester) async {
      // Codex review 4732426480. Mutant: let cancel run during bootstrap, and the parent ends up both
      // "cancelled" and signed in (or with a token on disk and a signed-out screen).
      final family = Completer<Object?>();
      final api = FakeApiClient({
        ...routes(login: smsLogin()),
        'GET /v1/family/me': (_) => FakeDeferred(family.future),
      });
      final container = await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), '654321');
      await tapKey(tester, 'smsLoginVerify');
      expect(api.calls('GET', '/v1/family/me'), isNotEmpty);
      container.read(authProvider.notifier).cancelSmsLogin();
      expect(container.read(authProvider).smsChallenge, isNotNull, reason: 'cancel is a no-op once installing');
      family.complete(familyMeTwoChildren());
      await flush(tester);
      expect(await const FlutterSecureStorage().read(key: 'jwt'), 'jwt-sms');
      expect(container.read(authProvider).isAuthenticated, isTrue);
    });

    testWidgets('a failure that lands after "Start again" does not bring the old code step back', (tester) async {
      final late = Completer<Object?>();
      final api = FakeApiClient(routes(login: smsLogin(), smsVerify: (_) => FakeDeferred(late.future)));
      final container = await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), '111111');
      await tapKey(tester, 'smsLoginVerify');
      await tapKey(tester, 'smsLoginStartOver');
      late.complete(const FakeHttpError(401, {'error': 'invalid_code'}));
      await flush(tester);
      expect(find.byKey(const ValueKey('smsLoginStep')), findsNothing);
      expect(container.read(authProvider).error, isNull);
      expect(container.read(authProvider).smsChallenge, isNull);
    });

    testWidgets('an expired code drops back to the password form with a sentence', (tester) async {
      final api = FakeApiClient(routes(
        login: smsLogin(),
        smsVerify: (_) => const FakeHttpError(401, {'error': 'invalid_or_expired_challenge'}),
      ));
      await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      await tester.enterText(find.byKey(const ValueKey('smsLoginCode')), '654321');
      await tapKey(tester, 'smsLoginVerify');
      expect(find.byKey(const ValueKey('smsLoginStep')), findsNothing);
      expect(find.text(en.phoneErrExpired), findsOneWidget);
    });

    testWidgets('when no text can be sent, the login names the recovery routes, not "invalid code"',
        (tester) async {
      final api = FakeApiClient(routes(
        login: (_) => const FakeHttpError(401, {
          'error': 'mfa_sms_unavailable',
          'deliveryStatus': 'temporarily_failed',
          'recoveryOptions': ['recovery_code', 'mfa_reset'],
        }),
      ));
      await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      expect(find.text(en.smsErrUnavailableAtLogin), findsOneWidget);
      expect(find.text(en.onboardingInvalidMfaCode), findsNothing);
    });

    testWidgets('"Start again" leaves the code step', (tester) async {
      final api = FakeApiClient(routes(login: smsLogin()));
      await pump(tester, const LoginScreen(), api);
      await signIn(tester);
      await tapKey(tester, 'smsLoginStartOver');
      expect(find.byKey(const ValueKey('smsLoginStep')), findsNothing);
      expect(find.text(en.signIn), findsOneWidget);
    });

    testWidgets('the login screen says why the parent was signed out after a security change', (tester) async {
      final api = FakeApiClient(routes());
      final container = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(api)]);
      addTearDown(container.dispose);
      container.read(loginNoticeProvider.notifier).state = kLoginNoticeSecurityChanged;
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: routedTestApp(const LoginScreen()),
      ));
      await flush(tester);
      expect(find.byKey(const ValueKey('loginSecurityNotice')), findsOneWidget);
    });
  });

  group('frames (written only with OSRA_FRAME_DIR)', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final dark in const [false, true]) {
        for (final narrow in const [false, true]) {
          final suffix = '${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('frame: sms-settings-$suffix', (tester) async {
            final api = FakeApiClient(routes(mfaStatus: status(verified: true)));
            await pump(tester, const MfaSettingsScreen(mfaEnabledOverride: false), api,
                locale: locale, dark: dark, narrow: narrow, height: narrow ? 2600 : 1500);
            await tester.ensureVisible(find.byKey(const ValueKey('smsCodesSection')));
            await tester.pump();
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'sms-settings-$suffix.png');
          });
          testWidgets('frame: phone-code-$suffix', (tester) async {
            final api = FakeApiClient(routes(
              confirm: (_) => const FakeHttpError(401, {'error': 'invalid_code'}),
            ));
            await pump(tester, const PhoneVerifyScreen(), api,
                locale: locale, dark: dark, narrow: narrow, height: narrow ? 1400 : 900);
            await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+971501234523');
            await tapKey(tester, 'phoneSendCode');
            await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '000000');
            await tapKey(tester, 'phoneConfirm');
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'phone-code-$suffix.png');
          });
          testWidgets('frame: sms-login-$suffix', (tester) async {
            final api = FakeApiClient(routes(
              login: (_) => const FakeHttpError(401, {
                'error': 'mfa_sms_required',
                'challengeId': 'login-ch',
                'maskedPhone': '***23',
              }),
            ));
            await pump(tester, const LoginScreen(), api,
                locale: locale, dark: dark, narrow: narrow, height: narrow ? 1400 : 900);
            final l10n = lookupAppLocalizations(locale);
            final server = find.byKey(const ValueKey('loginServerField'));
            if (server.evaluate().isNotEmpty) await tester.enterText(server, 'https://api.staging.osratech.com');
            await tester.enterText(find.widgetWithText(TextField, l10n.emailLabel), 'qa@osratech.com');
            await tester.enterText(find.widgetWithText(TextField, l10n.passwordLabel), 'good-password');
            await tester.ensureVisible(find.byIcon(Icons.login));
            await tester.pump();
            await tester.tap(find.byIcon(Icons.login));
            await flush(tester);
            expect(find.byKey(const ValueKey('smsLoginStep')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'sms-login-$suffix.png');
          });
        }
      }
    }
  });
}

/// A localized MaterialApp behind a two-route GoRouter, so the screens' `context.go('/')` after a sign-in and
/// `context.go('/login')` after a sign-out land somewhere real instead of throwing. `/login` shows a
/// marker the tests can find.
Widget routedTestApp(Widget home, {Locale locale = const Locale('en'), ThemeData? theme}) {
  final router = GoRouter(routes: [
    GoRoute(path: '/', builder: (_, __) => home),
    GoRoute(path: '/login', builder: (_, __) => const Scaffold(body: Text('signed-out', key: ValueKey('routeLogin')))),
  ]);
  return MaterialApp.router(
    routerConfig: router,
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: theme,
  );
}
