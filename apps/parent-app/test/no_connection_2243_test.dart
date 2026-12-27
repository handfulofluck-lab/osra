import 'dart:async';

import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/core/session_scope.dart';
import 'package:familyshield_parent/features/auth/login_screen.dart';
import 'package:familyshield_parent/features/auth/no_connection_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/push_registration.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// osra#2243: opened without internet, the app showed the sign-in page although the sign-in was saved, and stayed
/// there when the internet came back.
void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = AppLocalizationsEn();
  const storage = FlutterSecureStorage();

  late Object? Function() familyAnswer;
  late FakeApiClient api;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'saved-token', 'refresh': 'saved-refresh'});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      kServerUrlKey: 'http://testserver',
      // This family was open on the phone before, so its answer is taken over without the checks for a new one.
      kLastSessionIdentityPreferenceKey: 'http://testserver|par-1|fam-1',
    });
    familyAnswer = () => const FakeNetworkError();
    api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => familyAnswer(),
      'POST /v1/auth/logout': (_) => const FakeNetworkError(),
    });
  });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> openApp(WidgetTester tester) async {
    await tester.pumpWidget(SessionScope(
      controller: SessionScopeController(tokenStore: api.sessionTokenStore),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        pushTokenSourceProvider.overrideWithValue(const UnavailablePushTokenSource()),
        wsProvider.overrideWith((_) async => null),
      ],
      child: const FamilyShieldApp(),
    ));
    await settle(tester);
  }

  /// Takes the app off the screen, so none of its timers outlives the test.
  Future<void> closeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
  }

  int attempts() => api.requests.where((r) => r.path == '/v1/family/me').length;
  Finder reason(String text) => find.descendant(of: find.byType(NoConnectionScreen), matching: find.text(text));

  testWidgets('without internet the parent stays signed in and nothing of a family shows', (tester) async {
    await openApp(tester);

    expect(find.byType(LoginScreen), findsNothing);
    expect(reason(en.onboardingNoNetwork), findsOneWidget);
    expect(reason(en.noConnectionStaysSignedIn), findsOneWidget);
    expect(find.text(en.settingsSignOut), findsNothing, reason: 'the server could not end the session');
    expect(await storage.read(key: 'jwt'), 'saved-token');
    expect(await storage.read(key: 'refresh'), 'saved-refresh');
    final state = ProviderScope.containerOf(tester.element(find.byType(NoConnectionScreen))).read(authProvider);
    expect((state.isAuthenticated, state.parent, state.family), (false, null, null));
    expect(api.requests.map((r) => r.path).toSet(), {'/v1/family/me'}, reason: 'no page asks for family data');
    await closeApp(tester);
  });

  testWidgets('the app goes on by itself when the internet is back', (tester) async {
    await openApp(tester);
    await tester.pump(NoConnectionScreen.offlinePause);
    expect(find.byType(NoConnectionScreen), findsOneWidget);
    expect(attempts(), 2);

    familyAnswer = familyMeTwoChildren;
    await tester.pump(NoConnectionScreen.offlinePause);
    await settle(tester);

    expect(find.byType(NoConnectionScreen), findsNothing);
    expect(find.byType(DashboardScreen), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('it tries at once when the app comes to the front, and not while it is away', (tester) async {
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    await openApp(tester);
    for (final state in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump(const Duration(minutes: 5));
    expect(attempts(), 1);

    familyAnswer = familyMeTwoChildren;
    for (final state in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);

    expect(find.byType(DashboardScreen), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('"Try again" tries at once', (tester) async {
    await openApp(tester);
    familyAnswer = familyMeTwoChildren;
    await tester.tap(find.text(en.tryAgain));
    await settle(tester);

    expect(find.byType(DashboardScreen), findsOneWidget);
    await closeApp(tester);
  });

  testWidgets('a server that answers 503 does not sign the parent out, and is asked less and less often',
      (tester) async {
    familyAnswer = () => const FakeHttpError(503);
    await openApp(tester);
    expect(reason(en.errorServerUnavailable), findsOneWidget);
    expect(find.text(en.settingsSignOut), findsOneWidget);
    expect(await storage.read(key: 'jwt'), 'saved-token');

    for (var i = 0; i < 600; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(attempts(), inInclusiveRange(10, 15), reason: 'after 5, 10, 20 and 40 seconds, then once a minute');
    await closeApp(tester);
  });

  testWidgets('an answer that is not from OSRA does not sign the parent out', (tester) async {
    familyAnswer = () => '<html>Hotel Wi-Fi</html>';
    await openApp(tester);
    expect(find.byType(NoConnectionScreen), findsOneWidget);
    expect(await storage.read(key: 'jwt'), 'saved-token');
    await closeApp(tester);
  });

  testWidgets('a sign-in that the server refuses still leads to the sign-in page', (tester) async {
    familyAnswer = () => const FakeHttpError(401, {'error': 'unauthorized'});
    await openApp(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(await storage.read(key: 'jwt'), isNull);
    await closeApp(tester);
  });

  testWidgets('a sign-in refused while waiting also leads to the sign-in page', (tester) async {
    await openApp(tester);
    familyAnswer = () => const FakeHttpError(401, {'error': 'unauthorized'});
    await tester.pump(NoConnectionScreen.offlinePause);
    await settle(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(await storage.read(key: 'jwt'), isNull);
    await closeApp(tester);
  });

  testWidgets('without a saved sign-in the sign-in page opens, also offline', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    await openApp(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(attempts(), 0);
    await closeApp(tester);
  });

  testWidgets('"Sign out" works while the server is busy, and a late answer does not sign the parent in again',
      (tester) async {
    familyAnswer = () => const FakeHttpError(503);
    await openApp(tester);
    final late = Completer<Object?>();
    familyAnswer = () => FakeDeferred(late.future);
    await tester.pump(NoConnectionScreen.offlinePause);
    expect(attempts(), 2);

    await tester.tap(find.text(en.settingsSignOut));
    await settle(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(await storage.read(key: 'jwt'), isNull);
    expect(await storage.read(key: 'refresh'), isNull);

    late.complete(familyMeTwoChildren());
    await settle(tester);
    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.byType(DashboardScreen), findsNothing);
    await closeApp(tester);
  });
}
