import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/plan/family_plan.dart';
import 'package:familyshield_parent/features/settings/delete_account_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// #442 PR 2: the in-app half of account deletion.
///
/// Two deletions share this screen, and picking the wrong one is the failure that matters: an owner's
/// `DELETE /v1/me` refuses with `owner_must_delete_family`, and a co-parent's `DELETE /v1/family`
/// refuses with `owner_role_required` — neither deletes, but a parent who is shown the wrong action has
/// been told the wrong thing about their family. So the scope comes from the role, and these rows pin
/// which request each role makes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Mq fakeApi({Map<String, dynamic>? familyMe, FakeRoute? onDelete}) {
    final me = familyMe ?? familyMeTwoChildren();
    return Mq(me: me, onDelete: onDelete);
  }

  Future<void> pumpScreen(WidgetTester tester, Mq api, {Locale locale = const Locale('en')}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api.client)],
      child: localizedTestApp(const DeleteAccountScreen(), locale: locale),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Types the email into the confirmation field and forks the re-auth dialog to `password`.
  Future<void> confirmWith(WidgetTester tester, String email) async {
    await tester.enterText(find.byKey(const ValueKey('deleteAccountConfirm')), email);
    await tester.pump();
    // The screen is a long scroll, so on the 800x600 surface the button can start below the fold.
    await tester.ensureVisible(find.byKey(const ValueKey('deleteAccountSubmit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('deleteAccountSubmit')));
    await tester.pumpAndSettle();
    // Asserted here so a missed tap fails at the tap rather than three steps later (#469 review).
    expect(find.text('Confirm it is you'), findsOneWidget);
    // The dialog's own keys, as `mfa_screens_test.dart` drives it: `find.byType(TextField).first` is
    // the screen's email field, still mounted behind the dialog.
    await tester.enterText(find.byKey(const ValueKey('reauthPassword')), 'good-password');
    await tester.tap(find.byKey(const ValueKey('reauthConfirm')));
    await flush(tester);
  }

  testWidgets('R1 the owner is shown the family deletion and DELETE /v1/family is sent', (tester) async {
    FlutterSecureStorage.setMockInitialValues({'refresh': 'refresh-token-1'});
    final api = fakeApi();
    await pumpScreen(tester, api);

    expect(find.text('Delete account'), findsWidgets);
    expect(find.textContaining('deletes your whole family'), findsOneWidget);
    expect(find.textContaining('The family and its children stay.'), findsNothing);

    await confirmWith(tester, 'qa@osratech.com');

    expect(api.client.calls('DELETE', '/v1/family'), hasLength(1));
    expect(api.client.calls('DELETE', '/v1/me'), isEmpty);
    expect(api.client.calls('DELETE', '/v1/family').single.body['password'], 'good-password');
    // The success path: `logout()` revokes the refresh token server-side when one is stored (#464's
    // ADR-0014 ordering), and nothing is reported as failed. Mutant: drop the `logout()` call and the
    // first line goes red; the guarded navigation means a missing router no longer shows an error.
    expect(api.client.calls('POST', '/v1/auth/logout'), hasLength(1));
    expect(find.byKey(const ValueKey('deleteAccountError')), findsNothing);

  });

  testWidgets('R2 a co-parent is shown the self deletion and DELETE /v1/me is sent', (tester) async {
    final me = familyMeTwoChildren();
    (me['parent'] as Map<String, dynamic>)['role'] = 'co-parent';
    FlutterSecureStorage.setMockInitialValues({'refresh': 'refresh-token-1'});
    final api = fakeApi(familyMe: me);
    await pumpScreen(tester, api);

    expect(find.textContaining('deletes your account and signs you out'), findsOneWidget);
    expect(find.textContaining('deletes your whole family'), findsNothing);

    await confirmWith(tester, 'qa@osratech.com');

    expect(api.client.calls('DELETE', '/v1/me'), hasLength(1));
    expect(api.client.calls('DELETE', '/v1/family'), isEmpty);
    expect(api.client.calls('POST', '/v1/auth/logout'), hasLength(1));
    expect(find.byKey(const ValueKey('deleteAccountError')), findsNothing);

    // Mutant: decide the scope from anything but the role and this pair of rows swaps.
  });

  testWidgets('R3 the email comparison trims and ignores case', (tester) async {
    final api = fakeApi();
    await pumpScreen(tester, api);

    final button = () => tester.widget<FilledButton>(find.byKey(const ValueKey('deleteAccountSubmit')));
    expect(button().onPressed, isNull, reason: 'empty confirmation');

    // Mutant: compare the raw strings and `QA@…` with a trailing space leaves the button dead.
    await tester.enterText(find.byKey(const ValueKey('deleteAccountConfirm')), '  QA@Osratech.com  ');
    await tester.pump();
    expect(button().onPressed, isNotNull);

    await tester.enterText(find.byKey(const ValueKey('deleteAccountConfirm')), 'someone@else.dev');
    await tester.pump();
    expect(button().onPressed, isNull);
  });

  // Mutant: leave the line break out, and at the end of a line the @ stands beside the colon, easy to misread.
  for (final language in ['ar', 'ur']) {
    testWidgets('the address to type has a line of its own in $language', (tester) async {
      await pumpScreen(tester, fakeApi(), locale: Locale(language));
      final text = tester.widget<Text>(find.byKey(const ValueKey('deleteAccountTypeEmail'))).data!;
      expect(text.split('\n').last, ltrIsolateEmail('qa@osratech.com'));
    });
  }

  testWidgets('the address to type stands above the field, and is its name for screen readers, once', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpScreen(tester, fakeApi());
    final field = find.byKey(const ValueKey('deleteAccountConfirm'));
    final text = find.byKey(const ValueKey('deleteAccountTypeEmail'));
    expect(tester.getBottomLeft(text).dy, lessThanOrEqualTo(tester.getTopLeft(field).dy));
    expect(tester.widget<Text>(text).data, 'Type your email to confirm: ${ltrIsolateEmail('qa@osratech.com')}');
    final named = find.bySemanticsLabel(RegExp('Type your email to confirm'));
    expect(named, findsOneWidget);
    final data = tester.getSemantics(field).getSemanticsData();
    expect(data.label, startsWith('Type your email to confirm: qa@osratech.com'));
    expect(data.flagsCollection.isTextField, isTrue);
    semantics.dispose();
  });

  testWidgets('R4 a refusal renders its sentence and deletes nothing', (tester) async {
    final api = fakeApi(
      onDelete: (_) => const FakeHttpError(409, {'error': 'consent_records_held'}),
    );
    await pumpScreen(tester, api);
    await confirmWith(tester, 'qa@osratech.com');

    expect(find.byKey(const ValueKey('deleteAccountError')), findsOneWidget);
    expect(find.textContaining('consent records for a child in another family'), findsOneWidget);
    expect(find.textContaining('consent_records_held'), findsNothing);
    // Mutant: swallow the refusal and the parent is left on a screen that looks like it worked.
    expect(find.byKey(const ValueKey('deleteAccountSubmit')), findsOneWidget);
  });

  testWidgets('R4b in the 24 hours after a completed reset it says from when it works', (tester) async {
    final api = fakeApi(
      onDelete: (_) => const FakeHttpError(409, {'error': 'recent_two_step_reset', 'retryAt': '2026-12-29T10:30:00.000Z'}),
    );
    await pumpScreen(tester, api);
    await confirmWith(tester, 'qa@osratech.com');

    expect(find.textContaining('Two-step verification was reset on your account.'), findsOneWidget);
    expect(find.byKey(const ValueKey('deleteAccountSubmit')), findsOneWidget);
  });

  testWidgets('R5 while the overview is in flight the screen shows a spinner and neither copy', (tester) async {
    // Through the real screen and provider: the overview answers only when the row says so. Mutant:
    // default the overview (or the scope) while loading and a deletion copy appears before the role
    // is known. The request is answered before the row ends, so no Timer is left pending (#469 review).
    final overview = Completer<Object?>();
    final client = FakeApiClient({
      ...standardRoutes(familyMe: familyMeTwoChildren()),
      'GET /v1/family/me': (_) => FakeDeferred(overview.future),
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(client)],
      child: localizedTestApp(const DeleteAccountScreen()),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('deletes your whole family'), findsNothing);
    expect(find.textContaining('deletes your account and signs you out'), findsNothing);
    expect(find.byKey(const ValueKey('deleteAccountConfirm')), findsNothing);

    overview.complete(familyMeTwoChildren());
    await tester.pumpAndSettle();
    expect(find.textContaining('deletes your whole family'), findsOneWidget);
  });

  testWidgets('R5b OverviewNotLoaded with no overview is a spinner and neither copy', (tester) async {
    // At the widget, deliberately: the `FakePending` sentinel leaves a pending Timer and Flutter's test
    // binding fails the row for it, so a screen-level version cannot pass. Claude's fault m7 (a scope
    // defaulted while loading) is still caught here, because this is the widget that would be edited.
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(fakeApi().client)],
      child: localizedTestApp(const Scaffold(body: OverviewNotLoaded(overview: null, child: SizedBox()))),
    ));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.textContaining('deletes your whole family'), findsNothing);
    expect(find.textContaining('deletes your account and signs you out'), findsNothing);
  });

  testWidgets('R6 a failed overview shows the error and a Retry, not a spinner forever', (tester) async {
    final api = Mq(
      me: familyMeTwoChildren(),
      failFamilyMe: true,
    );
    await pumpScreen(tester, api);

    expect(find.text('Could not load your family. Check your connection and try again.'), findsOneWidget);
    expect(find.byKey(const ValueKey('deleteAccountRetry')), findsOneWidget);
    expect(find.textContaining('deletes your whole family'), findsNothing);
    // Mutant: keep the spinner and the parent waits on a screen that will never answer.
  });

  group('the store goes on charging after a deletion (#620)', () {
    const text = 'Deleting your account doesn’t cancel your subscription.';
    final notice = find.byKey(const ValueKey('deleteAccountStillBilled'));

    Map<String, dynamic> plan(String status, {String? store = 'google_play', bool renews = true}) => {
          'plan': 'family',
          'status': status,
          'until': '2099-01-01T00:00:00.000Z',
          'auto_renews': renews,
          'manage_on': store,
          'store_account_id': 'a' * 32,
        };

    Future<FakeApiClient> pumpPlan(WidgetTester tester, FakeRoute answer, {bool enabled = true, String role = 'owner', String locale = 'en'}) async {
      final me = familyMeTwoChildren();
      (me['parent'] as Map<String, dynamic>)['role'] = role;
      final client = FakeApiClient({...standardRoutes(familyMe: me), 'GET /v1/family/entitlement': answer});
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(client),
          planEnabledProvider.overrideWithValue(enabled),
        ],
        child: localizedTestApp(const DeleteAccountScreen(), locale: Locale(locale)),
      ));
      await tester.pumpAndSettle();
      return client;
    }

    for (final (store, name) in [('google_play', 'Google Play'), ('app_store', 'the App Store')]) {
      testWidgets('the owner is told to cancel in $name first, above the confirmation', (tester) async {
        await pumpPlan(tester, (_) => plan('active', store: store));
        expect(find.textContaining(text), findsOneWidget);
        expect(find.textContaining(name), findsOneWidget);
        final field = find.byKey(const ValueKey('deleteAccountConfirm'), skipOffstage: false);
        expect(tester.getBottomLeft(notice).dy, lessThan(tester.getTopLeft(field).dy));
      });
    }

    for (final status in ['grace', 'on_hold', 'paused', 'pending']) {
      testWidgets('also while the plan is $status', (tester) async {
        await pumpPlan(tester, (_) => plan(status, renews: false));
        expect(find.textContaining(text), findsOneWidget);
      });
    }

    testWidgets('not when the subscription is already cancelled, or no store bills the family', (tester) async {
      await pumpPlan(tester, (_) => plan('active', renews: false));
      expect(notice, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pumpPlan(tester, (_) => plan('active', store: null));
      expect(notice, findsNothing);
    });

    testWidgets('not to a co-parent, and not in a build without the plan; neither asks the server', (tester) async {
      final coParent = await pumpPlan(tester, (_) => plan('active'), role: 'co-parent');
      expect(notice, findsNothing);
      expect(coParent.calls('GET', '/v1/family/entitlement'), isEmpty);
      await tester.pumpWidget(const SizedBox());
      final off = await pumpPlan(tester, (_) => plan('active'), enabled: false);
      expect(notice, findsNothing);
      expect(off.calls('GET', '/v1/family/entitlement'), isEmpty);
    });

    testWidgets('a plan that cannot be read says so, can be tried again, and does not block the deletion', (tester) async {
      var fail = true;
      await pumpPlan(tester, (_) => fail ? const FakeHttpError(500, {'error': 'x'}) : plan('active'));
      expect(find.text('Couldn’t load your plan.'), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('deleteAccountConfirm')), 'qa@osratech.com');
      await tester.pump();
      final submit = find.byKey(const ValueKey('deleteAccountSubmit'), skipOffstage: false);
      expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);
      fail = false;
      final retry = find.byKey(const ValueKey('deleteAccountPlanRetry'));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.textContaining(text), findsOneWidget);
    });
  });
}

/// A fake API plus the keys this screen needs, so each row states only what it varies.
class Mq {
  Mq({required Map<String, dynamic> me, FakeRoute? onDelete, bool failFamilyMe = false})
      : client = FakeApiClient({
          ...standardRoutes(familyMe: me),
          if (failFamilyMe) 'GET /v1/family/me': (_) => const FakeHttpError(500, {'error': 'boom'}),
          'POST /v1/auth/logout': (_) => {'ok': true},
          'DELETE /v1/family': onDelete ?? (_) => {'deleted': 'family'},
          'DELETE /v1/me': onDelete ?? (_) => {'deleted': 'parent'},
        });

  final FakeApiClient client;
}
