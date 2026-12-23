import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1259 (UI/UX Bureau): the sign-in screen asks for the authenticator code only when the server needs it.
///
/// Mutants, each failing the row named beside it:
/// - Put the code field back on the first step: row 1.
/// - Fold `mfa_required` into "Invalid authentication code" in the provider again, or never set
///   `_mfaStep`: row 2 (an error line, no second step).
/// - Send the code step's request without the email or password: row 2 and row 5.
/// - Go back to step 1 on a wrong code, or show it as a general error line: row 3.
/// - Keep the password after "Use a different account", or clear the email: row 4.
/// - Drop the submit on the sixth digit: row 6.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  setUpAll(loadFrameFonts);

  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  /// A server with two-step verification on: the right password alone answers `mfa_required`, and so
  /// does a wrong code (`services/api/src/routes/auth.ts`, the TOTP branch of `/login`).
  FakeApiClient mfaServer() => FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/login': (req) {
          if (req.body['password'] != 'good-password') {
            return const FakeHttpError(401, {'error': 'invalid_credentials'});
          }
          if (req.body['code'] != '123456') return const FakeHttpError(401, {'error': 'mfa_required'});
          return {'token': 'jwt-mfa', 'refreshToken': 'refresh-mfa'};
        },
      });

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<ProviderContainer> pumpLogin(
    WidgetTester tester,
    FakeApiClient api, {
    Locale locale = const Locale('en'),
    bool dark = false,
    bool narrow = false,
  }) async {
    tester.view.physicalSize = Size(narrow ? 320 : 390, narrow ? 1500 : 900);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final container = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(container.dispose);
    final router = GoRouter(routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => const RepaintBoundary(key: ValueKey('frameRoot'), child: LoginScreen()),
      ),
    ]);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp.router(
        routerConfig: router,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        darkTheme: withFrameFonts(AppTheme.dark),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      ),
    ));
    await flush(tester);
    return container;
  }

  Future<void> signIn(WidgetTester tester, AppLocalizations l10n, {String password = 'good-password'}) async {
    final server = find.byKey(const ValueKey('loginServerField'));
    if (server.evaluate().isNotEmpty) await tester.enterText(server, 'https://api.staging.osratech.com');
    await tester.enterText(find.widgetWithText(TextField, l10n.emailLabel), 'qa@osratech.com');
    await tester.enterText(find.widgetWithText(TextField, l10n.passwordLabel), password);
    await tester.ensureVisible(find.text(l10n.signIn));
    await tester.pump();
    await tester.tap(find.text(l10n.signIn));
    await flush(tester);
  }

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey(key)));
    await flush(tester);
  }

  final step = find.byKey(const ValueKey('mfaLoginStep'));
  final codeField = find.byKey(const ValueKey('mfaLoginCode'));

  testWidgets('#1259 1: the first step has email and password and no code field', (tester) async {
    await pumpLogin(tester, mfaServer());

    expect(find.widgetWithText(TextField, en.emailLabel), findsOneWidget);
    expect(find.widgetWithText(TextField, en.passwordLabel), findsOneWidget);
    expect(codeField, findsNothing);
    expect(step, findsNothing);
    expect(find.text(en.mfaCodeFieldLabel), findsNothing);
    expect(find.text('Authenticator code'), findsNothing);
  });

  testWidgets('#1259 2: mfa_required opens the code step with no error, and the code goes with the same email and password', (tester) async {
    final api = mfaServer();
    final container = await pumpLogin(tester, api);
    await signIn(tester, en);

    expect(api.calls('POST', '/v1/auth/login').single.body.containsKey('code'), isFalse);
    expect(step, findsOneWidget);
    expect(find.text(en.mfaLoginStepTitle), findsOneWidget);
    expect(find.text(en.mfaLoginStepBody), findsOneWidget);
    expect(find.text(en.mfaCodeFieldLabel), findsOneWidget);
    expect(find.byKey(const ValueKey('loginError')), findsNothing,
        reason: 'being asked for the code is not a failure');
    expect(find.widgetWithText(TextField, en.passwordLabel), findsNothing);
    expect(container.read(authProvider).isAuthenticated, isFalse);

    await tester.enterText(codeField, '12345');
    await tapKey(tester, 'mfaLoginVerify');
    expect(api.calls('POST', '/v1/auth/login'), hasLength(1), reason: 'five digits are not a code');
  });

  testWidgets('#1259 3: a wrong code shows the field error, clears the field and stays on the code step', (tester) async {
    final api = mfaServer();
    await pumpLogin(tester, api);
    await signIn(tester, en);

    await tester.enterText(codeField, '00000');
    await tester.enterText(codeField, '000000');
    await flush(tester);

    expect(step, findsOneWidget);
    expect(find.text(en.mfaLoginCodeWrong), findsOneWidget);
    expect(tester.widget<TextField>(codeField).decoration!.errorText, en.mfaLoginCodeWrong);
    expect(tester.widget<TextField>(codeField).controller!.text, isEmpty);
    expect(find.byKey(const ValueKey('loginError')), findsNothing);
    expect(find.widgetWithText(TextField, en.passwordLabel), findsNothing, reason: 'not back on step 1');
  });

  testWidgets('#1259 4: Use a different account returns to step 1 with the email kept and the password gone', (tester) async {
    await pumpLogin(tester, mfaServer());
    await signIn(tester, en);
    await tapKey(tester, 'mfaLoginBack');

    expect(step, findsNothing);
    final email = tester.widget<TextField>(find.widgetWithText(TextField, en.emailLabel));
    final password = tester.widget<TextField>(find.widgetWithText(TextField, en.passwordLabel));
    expect(email.controller!.text, 'qa@osratech.com');
    expect(password.controller!.text, isEmpty);
    expect(find.byKey(const ValueKey('loginError')), findsNothing);
  });

  testWidgets('#1259 5: the right code signs in, sent with the email and password from step 1', (tester) async {
    final api = mfaServer();
    final container = await pumpLogin(tester, api);
    await signIn(tester, en);

    await tester.enterText(codeField, '12345');
    await tester.enterText(codeField, '123456');
    await flush(tester);

    expect(api.calls('POST', '/v1/auth/login').last.body,
        {'email': 'qa@osratech.com', 'password': 'good-password', 'code': '123456'});
    expect(await const FlutterSecureStorage().read(key: 'jwt'), 'jwt-mfa');
    expect(container.read(authProvider).isAuthenticated, isTrue);
  });

  testWidgets('#1259 6: the sixth digit submits by itself, and Arabic-Indic digits are accepted', (tester) async {
    final api = mfaServer();
    final container = await pumpLogin(tester, api);
    await signIn(tester, en);

    await tester.enterText(codeField, '١٢٣٤٥٦');
    await flush(tester);

    expect(api.calls('POST', '/v1/auth/login').last.body['code'], '123456');
    expect(container.read(authProvider).isAuthenticated, isTrue);
  });

  testWidgets('#1259 8: six pasted letters are not a code: nothing is sent, by paste or by Verify', (tester) async {
    // Codex's finding on #1670: the field checked length only, and a numeric keyboard does not restrict
    // paste. Mutant: drop the formatter and the six-digit guard -> a second sign-in request is sent.
    final api = mfaServer();
    await pumpLogin(tester, api);
    await signIn(tester, en);
    final before = api.calls('POST', '/v1/auth/login').length;

    await tester.enterText(codeField, 'abcdef');
    await flush(tester);
    expect(api.calls('POST', '/v1/auth/login'), hasLength(before));
    expect(tester.widget<TextField>(codeField).controller!.text, isEmpty);

    // Mixed paste keeps only the digits; five digits are not a code either.
    await tester.enterText(codeField, '12a3 4-5');
    await flush(tester);
    expect(tester.widget<TextField>(codeField).controller!.text, '12345');
    await tapKey(tester, 'mfaLoginVerify');
    await flush(tester);
    expect(api.calls('POST', '/v1/auth/login'), hasLength(before));
    expect(step, findsOneWidget);
  });

  testWidgets('#1259 9 (osra-security#168): a seven-digit Arabic-Indic paste is not truncated into a code', (tester) async {
    // Mutant: maxLength with the default truncating enforcement -> the field trims the paste to six
    // digits and onChanged auto-submits it (a second POST carrying 123456).
    final api = mfaServer();
    final container = await pumpLogin(tester, api);
    await signIn(tester, en);
    final before = api.calls('POST', '/v1/auth/login').length;

    await tester.enterText(codeField, '١٢٣٤٥٦٧');
    await flush(tester);

    expect(tester.widget<TextField>(codeField).controller!.text, '١٢٣٤٥٦٧',
        reason: 'the whole paste must reach the exact-length guard');
    expect(api.calls('POST', '/v1/auth/login'), hasLength(before), reason: 'an overlong paste is never submitted');
    expect(container.read(authProvider).isAuthenticated, isFalse);

    // Verify on the overlong value: still no request, and the field reports it.
    await tapKey(tester, 'mfaLoginVerify');
    expect(api.calls('POST', '/v1/auth/login'), hasLength(before));
    expect(find.text(en.mfaLoginCodeWrong), findsOneWidget);

    // Correcting the paste to six mixed-script digits clears the error and submits once.
    await tester.enterText(codeField, '١٢3٤٥6');
    await flush(tester);
    expect(api.calls('POST', '/v1/auth/login'), hasLength(before + 1));
    expect(api.calls('POST', '/v1/auth/login').last.body['code'], '123456');
    expect(container.read(authProvider).isAuthenticated, isTrue);
  });

  testWidgets('#1259 7: a wrong password stays on step 1 with the wrong-password line', (tester) async {
    await pumpLogin(tester, mfaServer());
    await signIn(tester, en, password: 'bad-password');

    expect(step, findsNothing);
    expect(find.text(en.onboardingWrongPassword), findsOneWidget);
  });

  // Frames for the UI/UX Bureau: step 1, step 2, step 2 with the error; EN and AR, light and dark,
  // 390 and 320 at 200%. Written only when OSRA_FRAME_DIR is set; the assertions run always.
  for (final state in ['step1', 'step2', 'step2-error']) {
    for (final locale in [const Locale('en'), const Locale('ar')]) {
      for (final dark in [false, true]) {
        for (final narrow in [false, true]) {
          final name = '$state-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('#1259 frame $name', (tester) async {
            final l10n = lookupAppLocalizations(locale);
            await pumpLogin(tester, mfaServer(), locale: locale, dark: dark, narrow: narrow);
            if (state == 'step1') {
              expect(codeField, findsNothing);
            } else {
              await signIn(tester, l10n);
              expect(step, findsOneWidget);
              if (state == 'step2-error') {
                await tester.enterText(codeField, '000000');
                await flush(tester);
                expect(find.text(l10n.mfaLoginCodeWrong), findsOneWidget);
              }
            }
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '1259-$name.png');
          });
        }
      }
    }
  }
}
