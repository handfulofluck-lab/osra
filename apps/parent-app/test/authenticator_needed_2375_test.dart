import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/remove_child_screen.dart';
import 'package:familyshield_parent/features/children/reset_pin_screen.dart';
import 'package:familyshield_parent/features/settings/delete_account_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_enroll_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_settings_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #2375: a parent who signs in with text-message codes has no authenticator code to type.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Object status({required bool totp}) => {'mfaEnabled': true, 'totpEnabled': totp, 'mfaSmsEnabled': true, 'phoneVerified': true};
  const unreadable = FakeHttpError(500, {'error': 'internal_error'});
  const reenroll = FakeHttpError(401, {'error': 'mfa_reenroll_required'});

  final device = Device.fromJson({'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Pixel 7a'});

  // Each page: how it is opened, its password and code fields, and the request it sends.
  final pages = {
    'Reset PIN': (
      home: ResetPinScreen(device: device) as Widget,
      open: null as String?,
      password: 'resetPinPassword',
      code: 'resetPinCode',
      send: 'resetPinSend',
      route: 'POST /v1/devices/dev-1/reset-pin',
    ),
    'Delete child': (
      home: const RemoveChildScreen(childId: 'child-1') as Widget,
      open: null as String?,
      password: 'removeChildPasswordField',
      code: 'removeChildCodeField',
      send: 'removeChildConfirmButton',
      route: 'DELETE /v1/family/children/child-1',
    ),
    'Remove device': (
      home: const ChildDetailScreen(childId: 'child-1') as Widget,
      open: 'dev-1' as String?,
      password: 'removeDevicePasswordField',
      code: 'removeDeviceCodeField',
      send: 'removeDeviceConfirmButton',
      route: 'DELETE /v1/devices/dev-1',
    ),
  };

  Finder key(String k) => find.byKey(ValueKey(k));

  for (final MapEntry(key: name, value: page) in pages.entries) {
    group(name, () {
      late Object Function() mfaStatus;

      Future<FakeApiClient> pump(WidgetTester tester, {bool mfa = true}) async {
        tester.view.physicalSize = const Size(400, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final me = familyMeTwoChildren();
        (me['parent'] as Map<String, dynamic>)['mfaEnabled'] = mfa;
        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/family/me': (_) => me,
          'GET /v1/auth/mfa/status': (_) => mfaStatus(),
          page.route: (_) => reenroll,
        });
        await tester.pumpWidget(ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: localizedTestApp(page.home),
        ));
        // The status is asked for only after the family has answered, and nothing moves on the page in between.
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        if (page.open case final id?) {
          final menu = key('deviceActionsMenu-$id');
          await tester.scrollUntilVisible(menu, 200, scrollable: find.byType(Scrollable).first);
          await tester.tap(menu);
          await tester.pumpAndSettle();
          await tester.tap(find.text(en.removeDevice).last);
          await tester.pumpAndSettle();
        }
        return api;
      }

      void expectSetUpPage() {
        expect(find.text(en.authenticatorNeeded), findsOneWidget);
        expect(key('setUpAuthenticator'), findsOneWidget);
        for (final gone in [page.password, page.code, page.send]) {
          expect(key(gone), findsNothing);
        }
        // The 24-hour wait applies to a PIN only.
        expect(find.text(en.resetPinAfterAuthenticator), name == 'Reset PIN' ? findsOneWidget : findsNothing);
      }

      void expectProofPage({bool code = true}) {
        expect(find.text(en.authenticatorNeeded), findsNothing);
        expect(key('setUpAuthenticator'), findsNothing);
        expect(key(page.password), findsOneWidget);
        expect(key(page.code), code ? findsOneWidget : findsNothing);
      }

      testWidgets('text-message codes only: says what to do and opens Two-step verification', (tester) async {
        mfaStatus = () => status(totp: false);
        await pump(tester);
        expectSetUpPage();

        await tester.tap(key('setUpAuthenticator'));
        await tester.pumpAndSettle();
        expect(find.byType(MfaSettingsScreen), findsOneWidget);

        // Set up now: on the way back the page asks for the proof.
        mfaStatus = () => status(totp: true);
        Navigator.of(tester.element(find.byType(MfaSettingsScreen))).pop();
        await tester.pumpAndSettle();
        expectProofPage();
      });

      testWidgets('with an authenticator the page is as before', (tester) async {
        mfaStatus = () => status(totp: true);
        await pump(tester);
        expectProofPage();
      });

      testWidgets('without two-step verification the status is not even read', (tester) async {
        mfaStatus = () => status(totp: false);
        final api = await pump(tester, mfa: false);
        expectProofPage(code: false);
        expect(api.calls('GET', '/v1/auth/mfa/status'), isEmpty);
      });

      testWidgets('status unreadable: as before, and the server\'s refusal shows the same text', (tester) async {
        mfaStatus = () => unreadable;
        await pump(tester);
        expectProofPage();

        if (name == 'Reset PIN') {
          await tester.enterText(key('resetPinNew'), '4729');
          await tester.enterText(key('resetPinRepeat'), '4729');
        }
        await tester.enterText(key(page.password), 'test-password');
        await tester.enterText(key(page.code), '000000');
        await tester.pump();
        await tester.tap(key(page.send));
        await tester.pumpAndSettle();
        expectSetUpPage();
        expect(find.text(en.deleteChildWrongProof), findsNothing);
        expect(find.text(en.resetPinWrongProof), findsNothing);
      });
    });
  }

  group('Delete account (#2379)', () {
    Future<FakeApiClient> pump(WidgetTester tester, FakeRoute mfaStatus) async {
      tester.view.physicalSize = const Size(400, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final me = familyMeTwoChildren();
      (me['parent'] as Map<String, dynamic>)['mfaEnabled'] = true;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => me,
        'GET /v1/auth/mfa/status': mfaStatus,
        'DELETE /v1/family': (_) => reenroll,
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const DeleteAccountScreen()),
      ));
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      return api;
    }

    void expectSetUpPage() {
      expect(find.text(en.authenticatorNeeded), findsOneWidget);
      expect(key('setUpAuthenticator'), findsOneWidget);
      expect(key('deleteAccountConfirm'), findsNothing);
      expect(key('deleteAccountSubmit'), findsNothing);
      expect(key('deleteAccountCancel'), findsOneWidget);
      expect(find.text(en.resetPinAfterAuthenticator), findsNothing);
    }

    testWidgets('text-message codes only: says so before anything is typed', (tester) async {
      await pump(tester, (_) => status(totp: false));
      expectSetUpPage();
    });

    testWidgets('with an authenticator the page is as before', (tester) async {
      await pump(tester, (_) => status(totp: true));
      expect(key('deleteAccountSubmit'), findsOneWidget);
      expect(key('setUpAuthenticator'), findsNothing);
    });

    testWidgets('status unreadable: the server\'s refusal shows the same page', (tester) async {
      final api = await pump(tester, (_) => unreadable);
      await tester.enterText(
          key('deleteAccountConfirm'), (familyMeTwoChildren()['parent'] as Map<String, dynamic>)['email'] as String);
      await tester.pump();
      await tester.tap(key('deleteAccountSubmit'));
      await tester.pumpAndSettle();
      await tester.enterText(key('reauthPassword'), 'test-password');
      await tester.tap(key('reauthConfirm'));
      await tester.pumpAndSettle();
      expect(api.calls('DELETE', '/v1/family').length, 1);
      expectSetUpPage();
    });
  });

  for (final totp in [false, true]) {
    testWidgets('Two-step verification offers to ${totp ? 'replace' : 'set up'} the authenticator', (tester) async {
      final api = FakeApiClient({...standardRoutes(), 'GET /v1/auth/mfa/status': (_) => status(totp: totp)});
      await tester.pumpWidget(ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(const MfaSettingsScreen(mfaEnabledOverride: true)),
      ));
      await tester.pumpAndSettle();
      expect(find.text(totp ? en.mfaReplaceAuthenticator : en.mfaSetupAuthenticator), findsOneWidget);
    });
  }

  testWidgets('back from setting it up, Two-step verification asks again and offers to replace it', (tester) async {
    var totp = false;
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/auth/mfa/status': (_) => status(totp: totp)});
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const MfaSettingsScreen(mfaEnabledOverride: true)),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('mfaSetupButton')));
    await tester.pumpAndSettle();
    // The set-up asks for the password first (#894).
    await tester.tap(find.text(en.cancel));
    await tester.pumpAndSettle();
    totp = true;
    Navigator.of(tester.element(find.byType(MfaEnrollScreen))).pop();
    await tester.pumpAndSettle();
    expect(find.text(en.mfaReplaceAuthenticator), findsOneWidget);
  });
}
