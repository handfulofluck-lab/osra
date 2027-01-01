import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/create_account_screen.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_child_screen.dart';
import 'package:familyshield_parent/features/onboarding/welcome_p01_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/push/push_registration.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// Welcome opens Sign in and Create account on top of itself, so the router's own location stays `/welcome`.
/// The first tap on either button marks the setup as begun, and the router then looks at that location again.
/// It must leave the open page alone: it used to put a new, empty sign-in page over it, and nothing was sent.
///
/// These tests use the app's real router. Mutant: taking `/welcome` out of the signed-out pages in
/// `routerProvider` fails all of them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({'server_url': 'http://testserver'});
  });

  Map<String, FakeRoute> newFamilyRoutes() => {
        ...standardRoutes(familyMe: {
          ...familyMeTwoChildren(),
          'children': <dynamic>[],
          'devices': <dynamic>[],
        }),
        'GET /v1/consent-copy': (_) => {
              'textVersion': 'signup-v1',
              'purposes': [
                {
                  'key': 'terms_privacy',
                  'required': true,
                  'text': 'I accept the [Terms of Use](https://osratech.com/terms) and I have read the '
                      '[Privacy Policy](https://osratech.com/privacy).',
                  'textHash': 'made-up-hash',
                  'links': {
                    'terms': 'https://osratech.com/terms',
                    'privacy': 'https://osratech.com/privacy',
                  },
                },
              ],
            },
      };

  Future<void> flush(WidgetTester tester, {int frames = 20}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> openFromWelcome(WidgetTester tester, FakeApiClient api, String button,
      {Size size = const Size(400, 2400)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        pushTokenSourceProvider.overrideWithValue(const UnavailablePushTokenSource()),
        p01WelcomeEnabledProvider.overrideWithValue(true),
        // A slow phone needs longer than the page change (300 ms) to store the step.
        onboardingProvider.overrideWith((ref) => OnboardingNotifier(
              tokenStore: api.sessionTokenStore,
              preferencesLoader: () => Future<SharedPreferences>.delayed(
                  const Duration(milliseconds: 600), SharedPreferences.getInstance),
            )..load()),
      ],
      child: const RepaintBoundary(key: ValueKey('frameRoot'), child: FamilyShieldApp()),
    ));
    await flush(tester);
    expect(find.byType(WelcomeP01Screen), findsOneWidget);
    await tester.tap(find.byKey(ValueKey(button)));
    await flush(tester);
  }

  Finder field(String label) => find.ancestor(of: find.text(label), matching: find.byType(TextField));

  testWidgets('on a new phone the first tap on Sign in signs the parent in', (tester) async {
    final api = FakeApiClient(newFamilyRoutes());
    await openFromWelcome(tester, api, 'p01-sign-in');
    expect(find.byType(LoginScreen), findsOneWidget);

    await tester.enterText(field('Email'), 'qa@osratech.com');
    await tester.enterText(field('Password'), 'good-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await flush(tester, frames: 8);
    expect(find.text('qa@osratech.com'), findsOneWidget);
    await flush(tester, frames: 30);

    expect(tester.takeException(), isNull);
    expect(api.calls('POST', '/v1/auth/login'), hasLength(1));
    expect(find.byType(SetupChildScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('on a new phone the first tap on Create account sends the filled form', (tester) async {
    final api = FakeApiClient(newFamilyRoutes());
    await openFromWelcome(tester, api, 'p01-create-account');
    expect(find.byType(CreateAccountScreen), findsOneWidget);

    await tester.enterText(field('Family name'), 'Rivera');
    await tester.enterText(field('Your name'), 'Sam');
    await tester.enterText(field('Email'), 'qa@osratech.com');
    await tester.enterText(field('Password'), 'good-password');
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('createAccountButton')));
    await flush(tester, frames: 8);
    expect(find.byType(CreateAccountScreen), findsOneWidget);
    expect(find.text('qa@osratech.com'), findsOneWidget);
    await flush(tester, frames: 30);

    expect(tester.takeException(), isNull);
    final sent = api.calls('POST', '/v1/auth/register');
    expect(sent, hasLength(1));
    expect(sent.single.body['email'], 'qa@osratech.com');
    expect(find.byType(SetupChildScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a wrong password on a new phone the form is still filled and Back opens Welcome', (tester) async {
    final api = FakeApiClient(newFamilyRoutes());
    await openFromWelcome(tester, api, 'p01-sign-in');
    await tester.enterText(field('Email'), 'qa@osratech.com');
    await tester.enterText(field('Password'), 'wrong-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await flush(tester, frames: 40);

    expect(find.byKey(const ValueKey('loginError')), findsOneWidget);
    expect(find.text('qa@osratech.com'), findsOneWidget);

    await tester.tap(find.byType(BackButton));
    await flush(tester, frames: 40);
    expect(find.byType(WelcomeP01Screen), findsOneWidget);
    expect(find.byType(LoginScreen), findsNothing);
  });

  // Row 26 of the phone list: the app's data is gone, a wrong password, then the right one on the same page.
  // Pictures: OSRA_FRAME_DIR=build/frames flutter test test/first_sign_in_keeps_form_test.dart
  // Mutant: the one named at the top of this file.
  testWidgets('after a wrong password the right one signs in at the first tap', (tester) async {
    final api = FakeApiClient(newFamilyRoutes());
    await openFromWelcome(tester, api, 'p01-sign-in', size: const Size(412, 915));
    await tester.enterText(field('Email'), 'qa@osratech.com');
    await tester.enterText(field('Password'), 'wrong-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await flush(tester, frames: 40);
    expect(find.byKey(const ValueKey('loginError')), findsOneWidget);
    expect(tester.widget<TextField>(field('Email')).controller!.text, 'qa@osratech.com');
    expect(tester.widget<TextField>(field('Password')).controller!.text, 'wrong-password');
    expect(await const FlutterSecureStorage().readAll(), isNot(contains('jwt')));
    await maybeCaptureFrame(tester, 'row26-1-wrong-password.png');

    await tester.enterText(field('Password'), 'good-password');
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await flush(tester, frames: 40);
    expect(tester.takeException(), isNull);
    expect(api.calls('POST', '/v1/auth/login'), hasLength(2));
    expect(find.byKey(const ValueKey('loginError')), findsNothing);
    expect(find.byType(SetupChildScreen), findsOneWidget);
    await maybeCaptureFrame(tester, 'row26-2-signed-in.png');
    await tester.pumpWidget(const SizedBox());
  });
}
