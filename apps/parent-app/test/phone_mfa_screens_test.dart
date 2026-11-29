import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/phone_mfa_api.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_recovery_screen.dart';
import 'package:familyshield_parent/features/auth/mfa_reset_request_screen.dart';
import 'package:familyshield_parent/features/auth/sms_login_verify_screen.dart';
import 'package:familyshield_parent/features/onboarding/onboarding_messages.dart';
import 'package:familyshield_parent/features/settings/mfa_settings_screen.dart';
import 'package:familyshield_parent/features/settings/phone_mfa_messages.dart';
import 'package:familyshield_parent/features/settings/phone_verify_screen.dart';
import 'package:familyshield_parent/features/settings/recovery_codes_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/mfa_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'server_url': 'https://api.example.invalid'});
  });

  Widget wrap(
    Widget child,
    FakeApiClient api, {
    Locale locale = const Locale('en'),
    TextDirection? textDirection,
    double textScale = 1.0,
  }) {
    return ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MediaQuery(
        data: MediaQueryData(
          size: const Size(400, 800),
          textScaler: TextScaler.linear(textScale),
        ),
        child: localizedTestApp(
          child,
          locale: locale,
          textDirection: textDirection,
          theme: AppTheme.light,
        ),
      ),
    );
  }

  /// Mutant: expose any raw snake_case API error code on screen (UI/UX Bureau `#1323` note 3).
  test('maps every Item 13 API error code to a plain localized sentence in EN and AR with zero raw codes', () {
    final en = AppLocalizationsEn();
    final ar = AppLocalizationsAr();
    final rawCodes = <String>[
      'mfa_required',
      'invalid_code',
      'too_many_attempts',
      'challenge_locked',
      'mfa_sms_unavailable',
      'invalid_or_expired_challenge',
      'sms_cooldown_active',
      'sms_daily_limit_reached',
      'sms_global_limit_reached',
      'phone_country_not_allowed',
      'invalid_phone_number',
      'reauth_required',
      'phone_not_verified',
      'sms_temporarily_unavailable',
      'sms_disabled',
      'sms_delivery_failed',
    ];

    for (final code in rawCodes) {
      final kind = PhoneMfaApi.failureKindFromCode(code);
      final enMsg = phoneMfaFailureText(en, kind);
      final arMsg = phoneMfaFailureText(ar, kind);
      expect(enMsg, isNotEmpty);
      expect(arMsg, isNotEmpty);
      expect(enMsg, isNot(contains('_')), reason: 'raw code leaked in EN for $code: $enMsg');
      expect(arMsg, isNot(contains('_')), reason: 'raw code leaked in AR for $code: $arMsg');

      final loginEn = onboardingAuthError(en, code);
      final loginAr = onboardingAuthError(ar, code);
      expect(loginEn, isNot(contains('_')), reason: 'raw code leaked in login EN for $code: $loginEn');
      expect(loginAr, isNot(contains('_')), reason: 'raw code leaked in login AR for $code: $loginAr');
    }
  });

  /// Mutant: skip `/v1/auth/phone/start` or `/confirm` payload wiring, or fail to display masked phone.
  testWidgets('PhoneVerifyScreen links a new phone end-to-end and normalises Arabic-Indic digits', (tester) async {
    final api = FakeApiClient({
      'POST /v1/auth/phone/start': (req) {
        expect(req.body['phoneNumber'], '+971501112233');
        return {
          'challengeId': 'ch-link-1',
          'purpose': 'link_phone',
          'maskedPhone': '***33',
          'expiresAt': '2026-11-30T00:10:00Z',
          'deliveryStatus': 'accepted',
        };
      },
      'POST /v1/auth/phone/confirm': (req) {
        expect(req.body['challengeId'], 'ch-link-1');
        expect(req.body['code'], '123456');
        return {
          'ok': true,
          'phoneVerified': true,
          'maskedPhone': '***33',
          'sessionsRevoked': false,
        };
      },
    });

    await tester.pumpWidget(wrap(const PhoneVerifyScreen(), api));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('phoneVerifyNumberField')), '+971 50-111-2233');
    await tester.tap(find.byKey(const ValueKey('phoneVerifySendCode')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('phoneVerifyChallengeMasked')), findsOneWidget);
    expect(find.text('***33'), findsOneWidget);

    // Arabic-Indic digits are normalized before POST /v1/auth/phone/confirm.
    await tester.enterText(find.byKey(const ValueKey('phoneVerifyCodeField')), '١٢٣٤٥٦');
    await tester.tap(find.byKey(const ValueKey('phoneVerifyConfirmButton')));
    await tester.pumpAndSettle();

    expect(api.requests.where((r) => r.path == '/v1/auth/phone/start'), hasLength(1));
    expect(api.requests.where((r) => r.path == '/v1/auth/phone/confirm'), hasLength(1));
  });

  /// Mutant: allow changing a verified phone without re-auth, or ignore `sessionsRevoked: true`.
  testWidgets('PhoneVerifyScreen requires re-auth on phone change and sets session-ended notice on confirm', (tester) async {
    final api = FakeApiClient({
      'POST /v1/auth/phone/start': (req) {
        expect(req.body['phoneNumber'], '+971509998877');
        expect(req.body['password'], 'SecretPass123!');
        return {
          'challengeId': 'ch-chg-1',
          'purpose': 'change_phone',
          'maskedPhone': '***77',
          'expiresAt': '2026-11-30T00:10:00Z',
          'deliveryStatus': 'accepted',
        };
      },
      'POST /v1/auth/phone/confirm': (req) => {
            'ok': true,
            'phoneVerified': true,
            'maskedPhone': '***77',
            'sessionsRevoked': true,
          },
      'POST /v1/auth/logout': (_) => {'ok': true},
    });

    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: Builder(builder: (context) {
          container = ProviderScope.containerOf(context);
          return localizedTestApp(
            const PhoneVerifyScreen(isChange: true, currentMaskedPhone: '***33'),
            theme: AppTheme.light,
          );
        }),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('***33'), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('phoneVerifyNumberField')), '+971509998877');
    await tester.tap(find.byKey(const ValueKey('phoneVerifySendCode')));
    await tester.pumpAndSettle();

    // Re-auth dialog appears before sending SMS.
    expect(find.byKey(const ValueKey('reauthPassword')), findsOneWidget);
    await tester.enterText(find.byKey(const ValueKey('reauthPassword')), 'SecretPass123!');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('phoneVerifyCodeField')), '654321');
    await tester.tap(find.byKey(const ValueKey('phoneVerifyConfirmButton')));
    await tester.pumpAndSettle();

    expect(container.read(loginNoticeProvider), kLoginNoticeMfaSessionEnded);
  });

  /// Mutant: omit recovery codes display when enabling SMS 2FA or fail to render masked phone in settings.
  testWidgets('MfaSettingsScreen displays masked phone, enables SMS 2FA with re-auth, and shows one-time recovery codes', (tester) async {
    final api = FakeApiClient({
      'GET /v1/auth/mfa/reset/pending': (_) => {'pending': <dynamic>[]},
      'GET /v1/auth/mfa/status': (_) => {
            'mfaEnabled': false,
            'totpEnabled': false,
            'mfaSmsEnabled': false,
            'phoneVerified': true,
            'maskedPhone': '***33',
          },
      'POST /v1/auth/mfa/sms/enable': (req) {
        expect(req.body['password'], 'SecretPass123!');
        return {
          'ok': true,
          'mfaEnabled': true,
          'mfaSmsEnabled': true,
          'maskedPhone': '***33',
          'recoveryCodes': ['ABCD-1234', 'EFGH-5678'],
          'recoveryCodesIssuedAt': '2026-11-29T18:00:00Z',
        };
      },
    });

    await tester.pumpWidget(wrap(const MfaSettingsScreen(mfaEnabledOverride: false), api));
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('phoneMfaToggleSmsButton')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('phoneMfaSettingsMasked')), findsOneWidget);
    expect(find.text('***33'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('phoneMfaToggleSmsButton')));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const ValueKey('reauthPassword')), 'SecretPass123!');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryCodesScreen), findsOneWidget);
    expect(find.text('ABCD-1234'), findsOneWidget);
  });

  /// Mutant: treat `mfa_sms_required` as a generic error instead of opening SmsLoginVerifyScreen,
  /// or fail to complete `/v1/auth/login/sms-verify`.
  testWidgets('LoginScreen routes mfa_sms_required to SmsLoginVerifyScreen and completes sign-in', (tester) async {
    final api = FakeApiClient({
      'POST /v1/auth/login': (_) => const FakeHttpError(401, {
            'error': 'mfa_sms_required',
            'challengeId': 'ch-login-1',
            'maskedPhone': '***89',
            'expiresAt': '2026-11-30T00:05:00Z',
            'recoveryOptions': ['recovery_code', 'mfa_reset'],
          }),
      'POST /v1/auth/login/sms-verify': (req) {
        expect(req.body['challengeId'], 'ch-login-1');
        expect(req.body['code'], '246810');
        return {'token': 'jwt-sms-ok', 'refreshToken': 'ref-sms-ok'};
      },
      'GET /v1/family/me': (_) => {
            'parent': {
              'id': 'p-1',
              'email': 'mom@example.invalid',
              'displayName': 'Mom',
              'role': 'owner',
              'mfaEnabled': true,
            },
            'family': {'id': 'f-1', 'name': 'Home', 'region': 'OTHER', 'children': <dynamic>[]},
          },
    });

    final router = GoRouter(
      initialLocation: '/login',
      routes: [
        GoRoute(
          path: '/login',
          builder: (_, __) => const LoginScreen(debug: false, builtIn: 'https://api.example.invalid'),
        ),
        GoRoute(
          path: '/',
          builder: (_, __) => const Scaffold(body: Text('SIGNED_IN_HOME')),
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'mom@example.invalid');
    await tester.enterText(fields.at(1), 'CorrectHorseBatteryStaple1!');
    await tester.tap(find.byType(FilledButton).first);
    await tester.pumpAndSettle();

    expect(find.byType(SmsLoginVerifyScreen), findsOneWidget);
    expect(find.text('***89'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('smsLoginCodeField')), '246810');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('smsLoginSubmit')));
    await tester.tap(find.byKey(const ValueKey('smsLoginSubmit')));
    await tester.pumpAndSettle();

    expect(find.text('SIGNED_IN_HOME'), findsOneWidget);
  });

  /// Mutant: hide recovery/reset paths when SMS is unavailable on login (`401 mfa_sms_unavailable`).
  testWidgets('LoginScreen shows plain notice and recovery/reset actions on mfa_sms_unavailable', (tester) async {
    final api = FakeApiClient({
      'POST /v1/auth/login': (_) => const FakeHttpError(401, {
            'error': 'mfa_sms_unavailable',
            'deliveryStatus': 'disabled',
            'recoveryOptions': ['recovery_code', 'mfa_reset'],
          }),
    });

    await tester.pumpWidget(
      wrap(const LoginScreen(debug: false, builtIn: 'https://api.example.invalid'), api),
    );
    await tester.pumpAndSettle();

    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'mom@example.invalid');
    await tester.enterText(fields.at(1), 'CorrectHorseBatteryStaple1!');
    await tester.tap(find.byType(FilledButton).first);
    await tester.pumpAndSettle();

    final errWidget = tester.widget<Text>(find.byKey(const ValueKey('loginError')));
    expect(errWidget.data, isNot(contains('mfa_sms_unavailable')));
    expect(find.byKey(const ValueKey('loginSmsUnavailableRecovery')), findsOneWidget);
    expect(find.byKey(const ValueKey('loginSmsUnavailableReset')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const ValueKey('loginSmsUnavailableReset')));
    await tester.tap(find.byKey(const ValueKey('loginSmsUnavailableReset')));
    await tester.pumpAndSettle();
    expect(find.byType(MfaResetRequestScreen), findsOneWidget);
  });

  /// Mutant: hardcode horizontal rows without wrapping -> overflows on 320px at 200% text scale.
  testWidgets('all Item 13 screens render cleanly at 320px width and 200% text scale with zero overflow', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = FakeApiClient({
      'GET /v1/auth/mfa/reset/pending': (_) => {'pending': <dynamic>[]},
      'GET /v1/auth/mfa/status': (_) => {
            'mfaEnabled': true,
            'totpEnabled': true,
            'mfaSmsEnabled': true,
            'phoneVerified': true,
            'maskedPhone': '***33',
          },
    });

    // 1. MfaSettingsScreen at 320px / 200%
    await tester.pumpWidget(
      wrap(const MfaSettingsScreen(mfaEnabledOverride: true), api, textScale: 2.0),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('phoneMfaTotpPriorityNote')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('phoneMfaTotpPriorityNote')), findsOneWidget);

    // 2. PhoneVerifyScreen (change flow) at 320px / 200%
    await tester.pumpWidget(
      wrap(const PhoneVerifyScreen(isChange: true, currentMaskedPhone: '***33'), api, textScale: 2.0),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // 3. SmsLoginVerifyScreen at 320px / 200%
    await tester.pumpWidget(
      wrap(
        const SmsLoginVerifyScreen(email: 'mom@example.invalid', password: 'pw'),
        api,
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(MfaRecoveryScreen), findsNothing);
  });

  /// Mutant: drop RTL directionality or omit LTR isolation around masked phone endings in Arabic.
  testWidgets('all Item 13 screens render cleanly in Arabic RTL at 320px / 200% and isolate masked numbers LTR', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = FakeApiClient({
      'GET /v1/auth/mfa/reset/pending': (_) => {'pending': <dynamic>[]},
      'GET /v1/auth/mfa/status': (_) => {
            'mfaEnabled': true,
            'totpEnabled': false,
            'mfaSmsEnabled': true,
            'phoneVerified': true,
            'maskedPhone': '***45',
          },
    });

    // 1. MfaSettingsScreen in Arabic RTL
    await tester.pumpWidget(
      wrap(
        const MfaSettingsScreen(mfaEnabledOverride: true),
        api,
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('phoneMfaSectionTitle')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(Directionality.of(tester.element(find.byKey(const ValueKey('phoneMfaSectionTitle')))), TextDirection.rtl);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('phoneMfaSettingsMasked')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(Directionality.of(tester.element(find.byKey(const ValueKey('phoneMfaSettingsMasked')))), TextDirection.ltr);

    // 2. PhoneVerifyScreen in Arabic RTL
    await tester.pumpWidget(
      wrap(
        const PhoneVerifyScreen(isChange: true, currentMaskedPhone: '***45'),
        api,
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(Directionality.of(tester.element(find.byKey(const ValueKey('phoneVerifyCurrentMasked')))), TextDirection.ltr);

    // 3. SmsLoginVerifyScreen in Arabic RTL
    await tester.pumpWidget(
      wrap(
        const SmsLoginVerifyScreen(email: 'mom@example.invalid', password: 'pw'),
        api,
        locale: const Locale('ar'),
        textDirection: TextDirection.rtl,
        textScale: 2.0,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(Directionality.of(tester.element(find.byKey(const ValueKey('smsLoginMaskedPhone')))), TextDirection.ltr);
  });
}
