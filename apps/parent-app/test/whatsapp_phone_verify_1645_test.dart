import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/phone_mfa_api.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_settings_screen.dart';
import 'package:familyshield_parent/features/settings/phone_mfa_messages.dart';
import 'package:familyshield_parent/features/settings/phone_verify_screen.dart';
import 'package:familyshield_parent/features/settings/sms_codes_section.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1645: Parent phone verification & 2FA over WhatsApp (resend countdown timer,
/// fallback line for parents without WhatsApp, channel-aware copy across all 7 locales).
///
/// Mutants covered:
/// - M-P1: omitting WhatsApp intro/sent copy or fallback line breaks PhoneVerifyScreen WhatsApp assertions.
/// - M-P2: leaving the resend button enabled during the 60s countdown, or failing to re-enable at 0,
///         breaks the resend countdown timer widget test.
/// - M-P3: failing to cancel the countdown timer on dispose breaks Flutter's pending-timer test guard.
/// - M-P4: falling back to SMS error sentences in WhatsApp mode or missing any of the 7 locales breaks
///         the 7-locale completeness & error-mapping tests.
/// - M-P5: defaulting omitted/failed channel state to `'whatsapp'` instead of `'sms'` breaks the F1
///         channel-default alignment probes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));

  setUpAll(loadFrameFonts);
  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Widget home,
    FakeApiClient api, {
    Locale locale = const Locale('en'),
    bool dark = false,
    bool narrow = false,
    double height = 1200,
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
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        home: RepaintBoundary(key: const ValueKey('frameRoot'), child: home),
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

  Map<String, FakeRoute> whatsappRoutes({
    bool verified = false,
    bool mfaSmsEnabled = false,
    FakeRoute? start,
    FakeRoute? confirm,
    FakeRoute? login,
  }) =>
      {
        ...standardRoutes(),
        'GET /v1/auth/mfa/status': (_) => {
              'mfaEnabled': mfaSmsEnabled,
              'totpEnabled': false,
              'mfaSmsEnabled': mfaSmsEnabled,
              'phoneVerified': verified,
              'maskedPhone': verified ? '***67' : null,
              'otpChannel': 'whatsapp',
            },
        'POST /v1/auth/phone/start': start ??
            (_) => {
                  'challengeId': 'ch-wa-1',
                  'purpose': 'link_phone',
                  'maskedPhone': '***67',
                  'expiresAt': '2026-12-11T08:10:00.000Z',
                  'deliveryStatus': 'accepted',
                  'channel': 'whatsapp',
                  'resendAfterSeconds': 60,
                },
        'POST /v1/auth/phone/confirm': confirm ??
            (req) => req.body['code'] == '654321'
                ? {'ok': true, 'phoneVerified': true, 'maskedPhone': '***67', 'sessionsRevoked': false}
                : const FakeHttpError(401, {'error': 'invalid_code', 'channel': 'whatsapp'}),
        if (login != null) 'POST /v1/auth/login': login,
      };

  testWidgets('PhoneVerifyScreen shows WhatsApp copy, enforces 60s resend countdown, shows fallback, and disposes timer cleanly',
      (tester) async {
    var startCalls = 0;
    final api = FakeApiClient(whatsappRoutes(
      start: (_) {
        startCalls += 1;
        return {
          'challengeId': 'ch-wa-$startCalls',
          'purpose': 'link_phone',
          'maskedPhone': '***67',
          'expiresAt': '2026-12-11T08:10:00.000Z',
          'deliveryStatus': 'accepted',
          'channel': 'whatsapp',
          'resendAfterSeconds': 60,
        };
      },
    ));

    await pump(tester, const PhoneVerifyScreen(), api);

    // Pre-send: tells parent the code comes on WhatsApp + fallback line (no SMS option).
    expect(find.text(en.phoneWhatsAppIntro), findsOneWidget);
    expect(find.text(en.phoneWhatsAppFallback), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+971 50 123 4567');
    await tester.tap(find.byKey(const ValueKey('phoneSendCode')));
    await flush(tester);

    expect(startCalls, 1);
    expect(find.text(en.phoneWhatsAppCodeSent(phoneEnding('***67'))), findsOneWidget);
    expect(find.text(en.phoneWhatsAppFallback), findsOneWidget);

    // Resend button is disabled while counting down.
    TextButton resendBtn() => tester.widget<TextButton>(find.byKey(const ValueKey('phoneResend')));
    expect(resendBtn().onPressed, isNull);
    expect(find.text(en.phoneResendIn(60)), findsOneWidget);

    // Wrong code shows WhatsApp-specific inline error.
    await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '000000');
    await tester.tap(find.byKey(const ValueKey('phoneConfirm')));
    await flush(tester);
    expect(find.text(en.whatsappErrWrongCode), findsOneWidget);

    // Advance 30s -> still disabled and counting down.
    await tester.pump(const Duration(seconds: 30));
    expect(resendBtn().onPressed, isNull);
    expect(find.text(en.phoneResendIn(30)), findsOneWidget);

    // Advance remaining 30s -> re-enabled and shows "Send a new code".
    await tester.pump(const Duration(seconds: 30));
    expect(resendBtn().onPressed, isNotNull);
    expect(find.text(en.phoneResend), findsOneWidget);

    // Tap resend -> second start call + restarts 60s timer.
    await tester.tap(find.byKey(const ValueKey('phoneResend')));
    await flush(tester);
    expect(startCalls, 2);
    expect(resendBtn().onPressed, isNull);

    // Unmount mid-countdown -> timer must cancel cleanly (no pending timer assertion failure).
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('SmsCodesSection and LoginScreen render WhatsApp copy when otpChannel is whatsapp', (tester) async {
    final api = FakeApiClient(whatsappRoutes(
      verified: true,
      mfaSmsEnabled: false,
      login: (req) => const FakeHttpError(401, {
        'error': 'mfa_sms_required',
        'challengeId': 'login-wa-1',
        'maskedPhone': '***67',
        'expiresAt': '2026-12-11T08:05:00.000Z',
        'channel': 'whatsapp',
        'recoveryOptions': ['recovery_code', 'mfa_reset'],
      }),
    ));

    await pump(tester, const Scaffold(body: SingleChildScrollView(child: SmsCodesSection())), api);
    expect(find.text(en.whatsappSectionTitle), findsOneWidget);
    expect(find.text(en.whatsappStatusOff), findsOneWidget);
    expect(find.text(en.whatsappTurnOnButton), findsOneWidget);

    // Login screen WhatsApp challenge step.
    await pump(tester, const LoginScreen(), api);
    final server = find.byKey(const ValueKey('loginServerField'));
    if (server.evaluate().isNotEmpty) {
      await tester.enterText(server, 'https://api.staging.osratech.com');
    }
    await tester.enterText(find.widgetWithText(TextField, en.emailLabel), 'qa@osratech.com');
    await tester.enterText(find.widgetWithText(TextField, en.passwordLabel), 'good-password');
    await tester.ensureVisible(find.text(en.signIn));
    await tester.pump();
    await tester.tap(find.text(en.signIn));
    await flush(tester);

    expect(find.byKey(const ValueKey('smsLoginStep')), findsOneWidget);
    expect(find.text(en.whatsappLoginTitle), findsOneWidget);
    expect(find.text(en.whatsappLoginBody(phoneEnding('***67'))), findsOneWidget);
  });

  test('all 7 locales have complete non-empty WhatsApp OTP copy and error sentences without raw codes', () {
    for (final code in ['en', 'ar', 'fr', 'ms', 'id', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      final strings = [
        l10n.phoneWhatsAppIntro,
        l10n.phoneWhatsAppCodeSent('67'),
        l10n.phoneResendIn(45),
        l10n.phoneWhatsAppFallback,
        l10n.whatsappLoginTitle,
        l10n.whatsappLoginBody('67'),
        l10n.whatsappSectionTitle,
        l10n.whatsappSectionBody,
        l10n.whatsappStatusOn,
        l10n.whatsappStatusOff,
        l10n.whatsappTurnOnButton,
        l10n.whatsappTurnOffButton,
        l10n.whatsappErrCountry,
        l10n.whatsappErrUnavailable,
        l10n.whatsappErrDisabled,
        l10n.whatsappErrDeliveryFailed,
        l10n.whatsappErrWrongCode,
      ];
      for (final s in strings) {
        expect(s.trim(), isNotEmpty, reason: 'empty WhatsApp string in $code');
      }
      expect(l10n.phoneWhatsAppCodeSent('67'), contains('67'));
      expect(l10n.phoneResendIn(45), contains('45'));
      expect(l10n.whatsappLoginBody('67'), contains('67'));

      final generic = l10n.mfaRequestFailed;
      for (final errCode in kPhoneMfaErrorCodes) {
        final msg = phoneMfaErrorText(l10n, errCode, atLogin: true, channel: 'whatsapp');
        expect(msg, isNot(generic), reason: '$errCode fell through in $code (whatsapp)');
        expect(msg.contains('_'), isFalse, reason: '$errCode leaked raw code in $code (whatsapp)');
      }
    }
  });

  testWidgets('omitted or failed channel defaults to sms on SmsCodesSection to match server resolveOtpChannel({}) (#1649 F1)',
      (tester) async {
    // Mutant M-P5: defaulting omitted JSON / failed status to `'whatsapp'` fails these assertions.
    final omittedStatus = PhoneMfaStatus.fromJson(const <String, dynamic>{});
    expect(omittedStatus.otpChannel, 'sms');
    expect(omittedStatus.isWhatsApp, isFalse);

    final omittedChallenge = PhoneChallenge.fromJson(const <String, dynamic>{'challengeId': 'ch-default'});
    expect(omittedChallenge, isNotNull);
    expect(omittedChallenge!.channel, 'sms');
    expect(omittedChallenge.isWhatsApp, isFalse);

    expect(phoneMfaErrorText(en, 'invalid_code'), en.phoneErrWrongCode);

    final failingApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/auth/mfa/status': (_) => const FakeHttpError(500, {'error': 'internal_error'}),
    });
    await pump(tester, const Scaffold(body: SingleChildScrollView(child: SmsCodesSection())), failingApi);
    expect(find.text(en.whatsappSectionTitle), findsNothing);
    expect(find.text(en.phoneSectionTitle), findsOneWidget);
  });

  testWidgets('failed status defaults to sms on PhoneVerifyScreen (#1649 F1)', (tester) async {
    final failingApi = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/auth/mfa/status': (_) => const FakeHttpError(500, {'error': 'internal_error'}),
    });
    await pump(tester, const PhoneVerifyScreen(), failingApi);
    expect(find.text(en.phoneWhatsAppIntro), findsNothing);
    expect(find.text(en.phoneWhatsAppFallback), findsNothing);
  });

  group('WhatsApp frames (written only with OSRA_FRAME_DIR)', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final dark in const [false, true]) {
        for (final narrow in const [false, true]) {
          final suffix = '${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';

          testWidgets('frame: whatsapp-settings-$suffix', (tester) async {
            final api = FakeApiClient(whatsappRoutes(verified: true, mfaSmsEnabled: false));
            await pump(
              tester,
              const MfaSettingsScreen(mfaEnabledOverride: false),
              api,
              locale: locale,
              dark: dark,
              narrow: narrow,
              height: narrow ? 2600 : 1500,
            );
            await tester.ensureVisible(find.byKey(const ValueKey('smsCodesSection')));
            await tester.pump();
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'whatsapp-settings-$suffix.png');
          });

          testWidgets('frame: whatsapp-phone-intro-$suffix', (tester) async {
            final api = FakeApiClient(whatsappRoutes());
            await pump(
              tester,
              const PhoneVerifyScreen(),
              api,
              locale: locale,
              dark: dark,
              narrow: narrow,
              height: narrow ? 1500 : 900,
            );
            expect(find.byKey(const ValueKey('phoneChannelIntro')), findsOneWidget);
            expect(find.byKey(const ValueKey('phoneWhatsAppFallback')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'whatsapp-phone-intro-$suffix.png');
          });

          testWidgets('frame: whatsapp-phone-code-$suffix', (tester) async {
            final api = FakeApiClient(whatsappRoutes(
              confirm: (_) => const FakeHttpError(401, {'error': 'invalid_code', 'channel': 'whatsapp'}),
            ));
            await pump(
              tester,
              const PhoneVerifyScreen(),
              api,
              locale: locale,
              dark: dark,
              narrow: narrow,
              height: narrow ? 1600 : 950,
            );
            await tester.enterText(find.byKey(const ValueKey('phoneNumberField')), '+971501234567');
            await tapKey(tester, 'phoneSendCode');
            await tester.enterText(find.byKey(const ValueKey('phoneCodeField')), '000000');
            await tapKey(tester, 'phoneConfirm');
            expect(find.byKey(const ValueKey('phoneWhatsAppFallback')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'whatsapp-phone-code-$suffix.png');
            await tester.pumpWidget(const SizedBox.shrink());
            await tester.pump();
          });

          testWidgets('frame: whatsapp-login-$suffix', (tester) async {
            final api = FakeApiClient(whatsappRoutes(
              verified: true,
              mfaSmsEnabled: true,
              login: (_) => const FakeHttpError(401, {
                'error': 'mfa_sms_required',
                'challengeId': 'login-wa-frame',
                'maskedPhone': '***67',
                'channel': 'whatsapp',
                'recoveryOptions': ['recovery_code', 'mfa_reset'],
              }),
            ));
            await pump(
              tester,
              const LoginScreen(),
              api,
              locale: locale,
              dark: dark,
              narrow: narrow,
              height: narrow ? 1500 : 900,
            );
            final l10n = lookupAppLocalizations(locale);
            final server = find.byKey(const ValueKey('loginServerField'));
            if (server.evaluate().isNotEmpty) {
              await tester.enterText(server, 'https://api.staging.osratech.com');
            }
            await tester.enterText(find.widgetWithText(TextField, l10n.emailLabel), 'qa@osratech.com');
            await tester.enterText(find.widgetWithText(TextField, l10n.passwordLabel), 'good-password');
            await tester.ensureVisible(find.byIcon(Icons.login));
            await tester.pump();
            await tester.tap(find.byIcon(Icons.login));
            await flush(tester);
            expect(find.byKey(const ValueKey('smsLoginStep')), findsOneWidget);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'whatsapp-login-$suffix.png');
          });
        }
      }
    }
  });
}
