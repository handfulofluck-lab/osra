import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart' show FamilyShieldApp;
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/settings/settings_screen.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/server_provider.dart';
import 'package:familyshield_parent/push/push_registration.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// M2 (Claude's Wednesday table, moved to K31 at 18:23 UAE): sign out and sign back in, smoothly, on the
/// same device. The back-button half of M2 is already merged in #1365; this file covers the round trip
/// through the shipped app: Settings → Sign out → the sign-in screen → sign in again → dashboard.
///
/// Mutants: make `AuthNotifier.logout` keep the stored tokens and the storage assertion fails; skip the
/// state reset and the router stays on the dashboard; drop the post-login bootstrap and the dashboard
/// never reappears.
void main() {
  installNoopLocalNotifications();
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadFrameFonts);

  const storage = FlutterSecureStorage();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({'jwt': 'jwt-token', 'refresh': 'refresh-1'});
    SharedPreferences.setMockInitialValues({
      kOnboardingCompleteKey: true,
      // The sign-in form refuses to submit without a server; the fake client answers on this one.
      kServerUrlKey: 'http://testserver',
      'parent_last_session_identity_v1': 'http://testserver|par-1|fam-1',
    });
  });

  Map<String, FakeRoute> routes() => {
        ...standardRoutes(),
        'POST /v1/auth/logout': (_) => {'ok': true},
      };

  Future<void> flush(WidgetTester tester, {int frames = 30}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('sign out from Settings returns to sign-in with the tokens cleared, and signing in again '
      'reaches the dashboard', (tester) async {
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final api = FakeApiClient(routes());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        pushTokenSourceProvider.overrideWithValue(const UnavailablePushTokenSource()),
        // The Wednesday build is UX-final: drive the P-07 dashboard and the P-22 Settings body,
        // which is where the Parent app's Sign out row lives.
        p07HomeEnabledProvider.overrideWithValue(true),
        p22SettingsEnabledProvider.overrideWithValue(true),
      ],
      child: const FamilyShieldApp(),
    ));
    await flush(tester);
    await tester.pumpAndSettle();

    // Signed in, on a completed setup: the dashboard's bottom bar is up.
    expect(find.byKey(const ValueKey('p07Tab-settings')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('p07Tab-settings')));
    await flush(tester);
    await tester.pumpAndSettle();

    final signOut = find.byKey(const ValueKey('settingsRow-signOut'));
    expect(signOut, findsOneWidget);
    await tester.ensureVisible(signOut);
    await tester.pumpAndSettle();
    await tester.tap(signOut);
    await flush(tester);
    await tester.pumpAndSettle();

    // The single-device row signs this device out: the session is gone and the sign-in screen is shown.
    expect(await storage.read(key: 'jwt'), isNull);
    expect(await storage.read(key: 'refresh'), isNull);
    expect(find.text('Sign in'), findsWidgets);
    expect(find.byKey(const ValueKey('p07Tab-settings')), findsNothing);

    // This device only: its own refresh token is revoked, and nobody else's session is touched.
    final logoutCalls = api.calls('POST', '/v1/auth/logout');
    expect(logoutCalls, hasLength(1));
    expect((logoutCalls.single.data as Map)['refreshToken'], 'refresh-1');
    expect(api.calls('POST', '/v1/auth/logout-all'), isEmpty);

    // Sign in again on the same device: the form works and the dashboard comes back.
    await tester.enterText(
        find.ancestor(of: find.text('Email'), matching: find.byType(TextField)), 'parent@osratech.com');
    await tester.enterText(
        find.ancestor(of: find.text('Password'), matching: find.byType(TextField)), 'good-password');
    final signInButton = find.widgetWithText(FilledButton, 'Sign in');
    await tester.ensureVisible(signInButton);
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(signInButton).onPressed, isNotNull,
        reason: 'the sign-in action must be enabled for a valid email and password');
    await tester.tap(signInButton);
    await flush(tester);
    await tester.pumpAndSettle();

    // Diagnosis first: did the form actually reach the server?
    expect(api.calls('POST', '/v1/auth/login'), isNotEmpty,
        reason: 'the Sign in button must submit the form');
    final errorLines = find.byKey(const ValueKey('loginError'));
    expect(errorLines, findsNothing,
        reason: errorLines.evaluate().isEmpty
            ? ''
            : 'login error shown: ${tester.widget<Text>(errorLines).data}');
    expect(await storage.read(key: 'jwt'), 'jwt-token');
    expect(find.byKey(const ValueKey('p07Tab-settings')), findsOneWidget);
  });

  // Row 28 of the phone list: no connection, then a connection. Pictures: OSRA_FRAME_DIR=build/frames.
  // Mutants: sign out on the phone although the server can't be reached; leave this phone on the push list.
  testWidgets('without a connection the parent stays signed in and reads why, with one the sign-out finishes',
      (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var offline = false;
    Object? answer(Object? online) => offline ? const FakeNetworkError() : online;
    final api = FakeApiClient({
      for (final MapEntry(:key, :value) in standardRoutes().entries)
        key: (request) => offline ? const FakeNetworkError() : value(request),
      'POST /v1/me/push-token': (_) => answer({'id': 'push-1'}),
      'DELETE /v1/me/push-token': (_) => answer({'removed': 1}),
      'POST /v1/auth/logout': (_) => answer({'ok': true}),
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        pushTokenSourceProvider.overrideWithValue(_Phone()),
        p07HomeEnabledProvider.overrideWithValue(true),
        p22SettingsEnabledProvider.overrideWithValue(true),
      ],
      child: const RepaintBoundary(key: ValueKey('frameRoot'), child: FamilyShieldApp()),
    ));
    await flush(tester);
    await tester.tap(find.byKey(const ValueKey('p07Tab-settings')));
    await flush(tester);
    final signOut = find.byKey(const ValueKey('settingsRow-signOut'));
    await tester.scrollUntilVisible(signOut, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(signOut);
    await flush(tester);

    offline = true;
    await tester.tap(signOut);
    await flush(tester, frames: 15);
    expect(find.text("Couldn't sign out. Check your connection and try again."), findsOneWidget);
    expect(signOut, findsOneWidget, reason: 'still in Settings');
    expect(await storage.read(key: 'jwt'), 'jwt-token');
    expect(await storage.read(key: 'refresh'), 'refresh-1');
    await maybeCaptureFrame(tester, 'row28-1-offline.png');

    offline = false;
    await flush(tester, frames: 120);
    api.requests.clear();
    await tester.tap(signOut);
    await flush(tester);
    expect(find.byKey(const ValueKey('p07Tab-settings')), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Sign in'), findsOneWidget);
    expect(await storage.read(key: 'jwt'), isNull);
    expect(await storage.read(key: 'refresh'), isNull);
    // The phone leaves the push list first, while the session still counts. Then the session ends.
    final order = [
      for (final r in api.requests)
        if (r.path == '/v1/me/push-token' || r.path == '/v1/auth/logout') '${r.method} ${r.path}',
    ];
    expect(order, ['DELETE /v1/me/push-token', 'POST /v1/auth/logout']);
    expect(api.calls('DELETE', '/v1/me/push-token').single.body['token'], 'this-phones-push-token');
    await maybeCaptureFrame(tester, 'row28-2-online.png');
    await tester.pumpWidget(const SizedBox());
  });
}

class _Phone implements PushTokenSource {
  @override
  Future<PushPermission> requestPermission() async => PushPermission.granted;

  @override
  Future<String?> token() async => 'this-phones-push-token';
}
