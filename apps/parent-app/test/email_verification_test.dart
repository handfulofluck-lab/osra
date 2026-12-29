import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/auth/auth_messages.dart';
import 'package:familyshield_parent/features/auth/verify_email_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1305 item 12 (ADR-0051, Task 5): the Parent app's half of email verification.
void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadFrameFonts);

  setUp(() {
    installNoopLocalNotifications();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final en = lookupAppLocalizations(const Locale('en'));

  Map<String, dynamic> familyMe({bool? verified, bool? required, bool? sent}) {
    final base = familyMeTwoChildren();
    final parent = Map<String, dynamic>.from(base['parent'] as Map);
    if (verified != null) parent['emailVerified'] = verified;
    if (required != null) parent['emailVerificationRequired'] = required;
    if (sent != null) parent['emailVerificationSent'] = sent;
    return {...base, 'parent': parent, if (required == true && verified == false) 'children': <dynamic>[]};
  }

  Future<void> register(ProviderContainer c, {String password = 'good-password'}) =>
      c.read(authProvider.notifier).register(
            email: 'new@osratech.com',
            password: password,
            displayName: 'Sam',
            familyName: 'Rivera',
            region: 'AE',
            consentTextVersion: 'signup-v1',
            consentLocale: 'en',
          );

  ProviderContainer containerFor(FakeApiClient api) {
    final c = ProviderContainer(overrides: [apiClientProvider.overrideWithValue(api)]);
    addTearDown(c.dispose);
    return c;
  }

  group('Parent.fromJson', () {
    test('an older server sends neither flag: nothing to ask', () {
      final p = Parent.fromJson(const {'id': 'p', 'familyId': 'f', 'email': 'e', 'displayName': 'd'});
      expect(p.needsEmailVerification, isFalse);
    });
    test('a new unverified account must confirm', () {
      final p = Parent.fromJson(const {
        'id': 'p', 'familyId': 'f', 'email': 'e', 'displayName': 'd',
        'emailVerified': false, 'emailVerificationRequired': true,
      });
      expect(p.needsEmailVerification, isTrue);
    });
    test('a legacy unverified account is not stopped', () {
      final p = Parent.fromJson(const {
        'id': 'p', 'familyId': 'f', 'email': 'e', 'displayName': 'd',
        'emailVerified': false, 'emailVerificationRequired': false,
      });
      expect(p.needsEmailVerification, isFalse);
    });
  });

  group('register', () {
    test('a 202 without a session signs in with the typed details, then loads the family', () async {
      final api = FakeApiClient({
        ...standardRoutes(familyMe: familyMe(verified: false, required: true)),
        'POST /v1/auth/register': (_) => const {'accepted': true, 'verificationRequired': true},
      });
      final c = containerFor(api);
      await register(c);
      final state = c.read(authProvider);
      expect(state.isAuthenticated, isTrue);
      expect(state.parent?.needsEmailVerification, isTrue);
      final paths = api.requests.map((r) => '${r.method} ${r.path}').toList();
      expect(paths, containsAllInOrder(['POST /v1/auth/register', 'POST /v1/auth/login', 'GET /v1/family/me']));
      final login = api.requests.firstWhere((r) => r.path == '/v1/auth/login');
      expect(login.body, {'email': 'new@osratech.com', 'password': 'good-password'});
    });

    test('a 202 whose details cannot sign in says only "check your inbox"', () async {
      // Mutant: surfacing invalid_credentials (or email_taken) here would tell a stranger the address exists.
      final api = FakeApiClient({
        ...standardRoutes(),
        'POST /v1/auth/register': (_) => const {'accepted': true, 'verificationRequired': true},
      });
      final c = containerFor(api);
      await register(c, password: 'someone-elses');
      final state = c.read(authProvider);
      expect(state.isAuthenticated, isFalse);
      expect(state.error, kRegisterCheckInbox);
      expect(authErrorText(en, state.error), en.registerCheckInbox);
    });

    test('an older server that still returns a token signs in once, without a second login', () async {
      final api = FakeApiClient(standardRoutes());
      final c = containerFor(api);
      await register(c);
      expect(c.read(authProvider).isAuthenticated, isTrue);
      expect(api.requests.where((r) => r.path == '/v1/auth/login'), isEmpty);
    });
  });

  group('VerifyEmailScreen', () {
    Future<FakeApiClient> pump(
      WidgetTester tester, {
      required List<Object> familyMeSequence,
      Object? resend,
      Locale locale = const Locale('en'),
      bool dark = false,
      bool narrow = false,
    }) async {
      tester.view.physicalSize = Size(narrow ? 320 : 390, 900);
      tester.view.devicePixelRatio = 1.0;
      tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      var reads = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) =>
            familyMeSequence[reads < familyMeSequence.length ? reads++ : familyMeSequence.length - 1],
        'POST /v1/me/email-verification/resend': (_) =>
            resend ?? const {'accepted': true, 'verificationRequired': true},
      });
      await const FlutterSecureStorage().write(key: 'jwt', value: 'jwt-token');
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          const RepaintBoundary(key: ValueKey('frameRoot'), child: VerifyEmailScreen()),
          locale: locale,
          theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        ),
      ));
      await tester.pumpAndSettle();
      return api;
    }

    testWidgets('names the address the link went to', (tester) async {
      await pump(tester, familyMeSequence: [familyMe(verified: false, required: true)]);
      expect(find.text(en.verifyEmailBody('\u2066qa@osratech.com\u2069')), findsOneWidget);
    });

    testWidgets('"I\'ve confirmed it" re-reads the server and says "not yet" while still unverified',
        (tester) async {
      final api = await pump(tester, familyMeSequence: [familyMe(verified: false, required: true)]);
      final before = api.requests.where((r) => r.path == '/v1/family/me').length;
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      expect(api.requests.where((r) => r.path == '/v1/family/me').length, before + 1);
      expect(find.text(en.verifyEmailNotYet), findsOneWidget);
    });

    testWidgets('temporary server failure on confirmation keeps the session and permits retry', (tester) async {
      final api = await pump(tester, familyMeSequence: [
        familyMe(verified: false, required: true),
        const FakeHttpError(503),
        familyMe(verified: true, required: true),
      ]);
      final container = ProviderScope.containerOf(tester.element(find.byType(VerifyEmailScreen)));
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      expect(api.requests.where((r) => r.path == '/v1/family/me'), hasLength(2));
      // Replacing the confirmation recheck with cold-start restoration signs the parent out here.
      expect(container.read(authProvider).isAuthenticated, isTrue);
      expect(container.read(authProvider).parent?.needsEmailVerification, isTrue);
      expect(find.text(en.verifyEmailCheckFailed), findsOneWidget);
      expect(find.text(en.verifyEmailNotYet), findsNothing);
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      expect(container.read(authProvider).parent?.needsEmailVerification, isFalse);
    });

    testWidgets('a revoked session on confirmation returns the parent to signed out', (tester) async {
      await pump(tester, familyMeSequence: [
        familyMe(verified: false, required: true),
        const FakeHttpError(401, {'error': 'session_revoked'}),
      ]);
      final container = ProviderScope.containerOf(tester.element(find.byType(VerifyEmailScreen)));
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      // Treating a revoked session as retryable would leave the parent signed in here.
      expect(container.read(authProvider).isAuthenticated, isFalse);
      expect(await const FlutterSecureStorage().read(key: 'jwt'), isNull);
    });

    testWidgets('once the server says verified, no "not yet" line and the parent no longer needs it',
        (tester) async {
      await pump(tester, familyMeSequence: [
        familyMe(verified: false, required: true),
        familyMe(verified: true, required: true),
      ]);
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      expect(find.text(en.verifyEmailNotYet), findsNothing);
      final container = ProviderScope.containerOf(tester.element(find.byType(VerifyEmailScreen)));
      expect(container.read(authProvider).parent?.needsEmailVerification, isFalse);
    });

    Future<void> leaveAndReturn(WidgetTester tester) async {
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
    }

    testWidgets('coming back after confirming moves on without a tap', (tester) async {
      await pump(tester, familyMeSequence: [
        familyMe(verified: false, required: true),
        familyMe(verified: true, required: true),
      ]);
      await leaveAndReturn(tester);
      final container = ProviderScope.containerOf(tester.element(find.byType(VerifyEmailScreen)));
      expect(container.read(authProvider).parent?.needsEmailVerification, isFalse);
    });

    testWidgets('coming back without confirming says nothing and keeps the button', (tester) async {
      final api = await pump(tester, familyMeSequence: [familyMe(verified: false, required: true)]);
      final before = api.requests.where((r) => r.path == '/v1/family/me').length;
      await leaveAndReturn(tester);
      expect(api.requests.where((r) => r.path == '/v1/family/me').length, before + 1);
      expect(find.byKey(const ValueKey('verifyEmailNote')), findsNothing);
      expect(tester.widget<FilledButton>(find.byKey(const ValueKey('verifyEmailCheck'))).onPressed, isNotNull);
    });

    testWidgets('the read on return is silent, and a tap during it does not ask the server twice', (tester) async {
      final answer = Completer<Object>();
      final api = await pump(tester, familyMeSequence: [
        familyMe(verified: false, required: true),
        FakeDeferred(answer.future),
      ]);
      int reads() => api.requests.where((r) => r.path == '/v1/family/me').length;
      await leaveAndReturn(tester);
      expect(reads(), 2);
      // Mutant: sharing the button's busy flag shows a spinner that the parent did not ask for.
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      answer.complete(familyMe(verified: false, required: true));
      await tester.pumpAndSettle();
      expect(reads(), 2);
      expect(find.text(en.verifyEmailNotYet), findsOneWidget);
    });

    testWidgets('resend posts once and shows one line for sent, cooldown and daily limit', (tester) async {
      final api = await pump(tester, familyMeSequence: [familyMe(verified: false, required: true)]);
      await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
      await tester.pumpAndSettle();
      expect(api.requests.where((r) => r.path == '/v1/me/email-verification/resend'), hasLength(1));
      expect(find.text(en.verifyEmailResent), findsOneWidget);
    });

    testWidgets('a failed resend request says so and can be tried again', (tester) async {
      await pump(tester,
          familyMeSequence: [familyMe(verified: false, required: true)],
          resend: const FakeHttpError(503));
      await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
      await tester.pumpAndSettle();
      expect(find.text(en.verifyEmailResendFailed), findsOneWidget);
      expect(tester.widget<OutlinedButton>(find.byKey(const ValueKey('verifyEmailResend'))).onPressed, isNotNull);
    });

    final notSent = en.verifyEmailSendFailed('\u2066qa@osratech.com\u2069');
    final check = find.byKey(const ValueKey('verifyEmailCheck'));
    final resendButton = find.byKey(const ValueKey('verifyEmailResend'));

    /// The next step is the filled button and stands first.
    void expectMainButton(WidgetTester tester, {required Finder main, required Finder other}) {
      expect(tester.widget(main), isA<FilledButton>());
      expect(tester.widget(other), isA<OutlinedButton>());
      expect(tester.getTopLeft(main).dy, lessThan(tester.getTopLeft(other).dy));
    }

    /// The reason stands above both buttons, in the error colour, and a screen reader hears it when it appears.
    void expectNotSentPage(WidgetTester tester) {
      expectMainButton(tester, main: resendButton, other: check);
      final reason = find.text(notSent);
      expect(tester.getBottomLeft(reason).dy, lessThan(tester.getTopLeft(resendButton).dy));
      expect(tester.widget<Text>(reason).style?.color, Theme.of(tester.element(reason)).colorScheme.error);
      expect(
        find.ancestor(of: reason, matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.liveRegion == true)),
        findsOneWidget,
      );
    }

    testWidgets('without a connection the parent reads about the connection, not about our sending (#2251)',
        (tester) async {
      await pump(tester,
          familyMeSequence: [familyMe(verified: false, required: true)], resend: const FakeNetworkError());
      await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
      await tester.pumpAndSettle();
      expect(find.text(en.verifyEmailResendFailed), findsOneWidget);
      expect(find.text(notSent), findsNothing);
      expect(find.byKey(const ValueKey('verifyEmailBody')), findsOneWidget);
    });

    testWidgets('a new link that our server could not send also ends the earlier one (#2251)', (tester) async {
      await pump(tester,
          familyMeSequence: [familyMe(verified: false, required: true, sent: true)],
          resend: const FakeHttpError(503, {'error': 'verification_unavailable'}));
      expect(find.byKey(const ValueKey('verifyEmailBody')), findsOneWidget);
      expectMainButton(tester, main: check, other: resendButton);
      await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('verifyEmailBody')), findsNothing);
      expect(find.text(notSent), findsOneWidget);
      expect(find.text(en.verifyEmailResendFailed), findsNothing);
      expectNotSentPage(tester);
      // The earlier link no longer works, so "open the link first" would be wrong.
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      expect(find.text(en.verifyEmailNotYet), findsNothing);
      expect(find.text(notSent), findsOneWidget);
    });

    testWidgets('an email that never went out is not announced, and a new link can be sent (#2251)', (tester) async {
      await pump(tester, familyMeSequence: [familyMe(verified: false, required: true, sent: false)]);
      expect(find.byKey(const ValueKey('verifyEmailBody')), findsNothing);
      expect(find.text(notSent), findsOneWidget);
      expectNotSentPage(tester);
      await tester.tap(find.byKey(const ValueKey('verifyEmailCheck')));
      await tester.pumpAndSettle();
      expect(find.text(en.verifyEmailNotYet), findsNothing);
      expect(find.text(notSent), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('verifyEmailBody')), findsOneWidget);
      expect(find.text(en.verifyEmailResent), findsOneWidget);
      expect(find.text(notSent), findsNothing);
      expectMainButton(tester, main: check, other: resendButton);
    });

    testWidgets('when the new link fails too, the screen still names no link (#2251)', (tester) async {
      await pump(tester,
          familyMeSequence: [familyMe(verified: false, required: true, sent: false)],
          resend: const FakeHttpError(503, {'error': 'verification_unavailable'}));
      await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('verifyEmailBody')), findsNothing);
      expect(find.text(notSent), findsOneWidget);
    });

    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final dark in const [false, true]) {
        for (final narrow in const [false, true]) {
          final name =
              'verify-email-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('frame: $name', (tester) async {
            await pump(tester,
                familyMeSequence: [familyMe(verified: false, required: true)],
                locale: locale,
                dark: dark,
                narrow: narrow);
            await tester.tap(find.byKey(const ValueKey('verifyEmailResend')));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '$name.png');
          });
        }
      }
    }
  });
}
