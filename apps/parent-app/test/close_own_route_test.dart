import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app.dart';
import 'package:familyshield_parent/features/auth/mfa_reset_waiting_screen.dart';
import 'package:familyshield_parent/features/children/consent_screen.dart';
import 'package:familyshield_parent/features/children/edit_birth_date_sheet.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/settings/change_password_screen.dart';
import 'package:familyshield_parent/features/settings/mfa_enroll_screen.dart';
import 'package:familyshield_parent/features/settings/phone_verify_screen.dart';
import 'package:familyshield_parent/features/social/call_text_list.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/close_own_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'birth_date_picker.dart';
import 'fake_api_client.dart';

typedef _Case = ({
  /// What the parent is on; the sheet, dialog or page opens from it.
  Widget Function() page,

  /// Opens it, fills it in and stops before the save.
  Future<void> Function(WidgetTester tester) fill,
  Finder save,

  /// The request that is held back, and its answer.
  String route,
  Object? answer,

  /// Something that is only on the screen while it is open.
  Finder own,
});

/// #2456, Ahmed's finding: a sheet that the parent closes by hand while its save is ending must not close the page
/// below it as well.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  Finder key(String value) => find.byKey(ValueKey(value));
  const child = Child(id: 'child-1', familyId: 'fam-1', displayName: 'Alex');

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  /// Fixed pumps: some of these pages keep a timer alive. The requests go through chained zero-length timers.
  Future<void> frames(WidgetTester tester, {int ms = 100}) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(Duration(milliseconds: ms));
    }
  }

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await frames(tester);
    await tester.tap(what);
    await frames(tester);
  }

  Widget opener(void Function(BuildContext) open) => Scaffold(
        body: Builder(
          builder: (context) => TextButton(key: const ValueKey('open'), onPressed: () => open(context), child: const Text('open')),
        ),
      );

  Map<String, dynamic> rules() => {
        ...ruleSetPayload('child-1'),
        'rulesVersion': 5,
        'socialMonitoring': {'whatsapp': true},
        'textFeatures': {'callTextList': true, 'textCheck': true},
      };

  final cases = <String, _Case>{
    'calls and texts': (
      page: () => const Scaffold(body: SingleChildScrollView(child: CallTextListCard(childId: 'child-1'))),
      fill: (tester) async {
        await tap(tester, key('callTextListTile'));
        await tap(tester, key('callTextListShow'));
      },
      save: key('callTextListSave'),
      route: 'PUT /v1/rules/child-1',
      answer: rules(),
      own: find.byType(CallTextListSheet),
    ),
    'date of birth': (
      page: () => opener((context) => showEditBirthDateSheet(context, child)),
      fill: (tester) async {
        await tap(tester, key('open'));
        await pickBirthDate(tester, const ValueKey('editBirthDateField'), DateTime(2012, 2, 29));
      },
      save: key('editBirthDateSave'),
      route: 'PATCH /v1/family/children/child-1',
      answer: {'id': 'child-1'},
      own: find.byType(EditBirthDateSheet),
    ),
    'a new child': (
      page: () => opener((context) => showDialog<void>(context: context, builder: (_) => const AddChildDialog())),
      fill: (tester) async {
        await tap(tester, key('open'));
        await tap(tester, find.byType(CheckboxListTile));
        await tap(tester, find.text(en.continueLabel));
        await tester.enterText(find.widgetWithText(TextField, en.childNameLabel), 'Alex');
        await pickBirthDate(tester, const ValueKey('addChildBirthDate'), DateTime(2015, 2, 3));
      },
      save: find.widgetWithText(FilledButton, en.addChild),
      route: 'POST /v1/family/children',
      answer: {'id': 'child-9'},
      own: find.byType(AddChildDialog),
    ),
    'consent given': (
      page: () => const ConsentScreen(childId: 'child-1'),
      fill: (tester) async {
        await tap(tester, key('consentGrantButton'));
        await tap(tester, find.byType(CheckboxListTile));
      },
      save: key('consentGrantConfirm'),
      route: 'POST /v1/family/children/child-1/consent',
      answer: {'id': 'consent-2'},
      own: key('consentGrantConfirm'),
    ),
    'consent withdrawn': (
      page: () => const ConsentScreen(childId: 'child-1'),
      fill: (tester) async {
        await tap(tester, key('consentRevokeButton'));
        await tester.enterText(key('consentRevokeName'), 'Alex');
        await frames(tester);
      },
      save: key('consentRevokeConfirm'),
      route: 'POST /v1/family/children/child-1/consent/revoke',
      answer: {'count': 1, 'devicesNotified': 1},
      own: key('consentRevokeConfirm'),
    ),
    'a place on the map': (
      page: () => opener((context) =>
          showGeofenceCreateDialog(context, children: const [child], initialCenter: const LatLng(25.3, 51.5))),
      fill: (tester) async {
        await tap(tester, key('open'));
        await tester.enterText(find.byType(TextField), 'School');
        await frames(tester);
      },
      save: find.text(en.familyMapCreate),
      route: 'POST /v1/location/geofences',
      answer: {'id': 'fence-1'},
      own: find.byType(GeofenceCreateDialog),
    ),
    'the end of a two-step reset': (
      page: () => MfaResetWaitingScreen(
            progress: MfaResetProgress(
              requestId: 'req-1',
              stage: MfaResetStage.window,
              email: 'qa@osratech.com',
              windowEndsAt: DateTime.now().toUtc().subtract(const Duration(minutes: 5)),
            ),
          ),
      fill: (tester) async {
        await tap(tester, key('mfaResetFinish'));
        await tester.enterText(key('mfaResetFinishPassword'), 'good-password');
        await frames(tester);
      },
      save: key('mfaResetFinishSubmit'),
      route: 'POST /v1/auth/mfa/reset/complete',
      answer: {'recoveryToken': 'recovery-token'},
      own: key('mfaResetFinishSubmit'),
    ),
    'the code of a two-step reset': (
      page: () => MfaResetWaitingScreen(
            progress: MfaResetProgress(
              requestId: 'req-1',
              stage: MfaResetStage.awaitingWitness,
              email: 'qa@osratech.com',
              codeExpiresAt: DateTime.now().toUtc().add(const Duration(minutes: 8)),
            ),
          ),
      fill: (tester) async {
        await tap(tester, key('mfaResetHaveCode'));
        await tester.enterText(key('mfaResetWitnessCode'), '12345678');
        await frames(tester);
      },
      save: key('mfaResetWitnessSubmit'),
      route: 'POST /v1/auth/mfa/reset/witness',
      answer: {
        'ok': true,
        'state': 'witness_passed',
        'windowEndsAt': DateTime.now().toUtc().add(const Duration(hours: 72)).toIso8601String(),
      },
      own: key('mfaResetWitnessSubmit'),
    ),
    'a phone number': (
      page: () => opener((context) => Navigator.of(context)
          .push<bool>(MaterialPageRoute(builder: (_) => const PhoneVerifyScreen()))),
      fill: (tester) async {
        await tap(tester, key('open'));
        await tester.enterText(key('phoneNumberField'), '+971501234567');
        await tap(tester, key('phoneSendCode'));
        await tester.enterText(key('phoneCodeField'), '654321');
        await frames(tester);
      },
      save: key('phoneConfirm'),
      route: 'POST /v1/auth/phone/confirm',
      answer: {'ok': true, 'phoneVerified': true, 'maskedPhone': '***67', 'sessionsRevoked': false},
      own: find.byType(PhoneVerifyScreen),
    ),
    'a new password': (
      page: () => opener((context) => context.push('/settings/password')),
      fill: (tester) async {
        await tap(tester, key('open'));
        await tester.enterText(key('cpCurrent'), 'old-password-1');
        await tester.enterText(key('cpNew'), 'brand-new-password');
        await tester.enterText(key('cpAgain'), 'brand-new-password');
        await frames(tester);
      },
      save: key('cpSubmit'),
      route: 'POST /v1/auth/password',
      answer: {'ok': true, 'token': 'new-jwt', 'refreshToken': 'new-refresh'},
      own: find.byType(ChangePasswordScreen),
    ),
  };

  /// These are pages of the router, and those close only from the top.
  const routerPages = {'consent withdrawn', 'a new password'};

  for (final MapEntry(key: name, value: c) in cases.entries) {
    group(name, () {
      late FakeApiClient api;
      late GoRouter router;
      late Completer<Object?> held;

      String place() => router.routerDelegate.currentConfiguration.last.matchedLocation;
      bool sent() => api.requests.any((r) => '${r.method} ${r.path}' == c.route);

      Future<void> openAndSave(WidgetTester tester) async {
        tester.view.physicalSize = const Size(800, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        held = Completer<Object?>();
        final routes = standardRoutes();
        final me = Map<String, dynamic>.from(
            await Future.value(routes['GET /v1/family/me']!(RecordedRequest(method: 'GET', path: '/v1/family/me'))) as Map);
        me['devices'] = [
          for (final d in me['devices'] as List) {...d as Map<String, dynamic>, 'platform': 'android', 'clientFlavour': 'full'},
        ];
        api = FakeApiClient({
          ...routes,
          'GET /v1/family/me': (_) => me,
          'GET /v1/rules/child-1': (_) => rules(),
          if (name == 'consent given')
            'GET /v1/family/children/child-1/consent': (_) => consentStatusPayload(active: false, records: const []),
          'POST /v1/auth/phone/start': (_) => {
                'challengeId': 'ch-1',
                'purpose': 'link_phone',
                'maskedPhone': '***67',
                'expiresAt': '2026-12-23T08:10:00.000Z',
                'deliveryStatus': 'accepted',
                'channel': 'whatsapp',
                'resendAfterSeconds': 60,
              },
          c.route: (_) => FakeDeferred(held.future),
        });
        router = GoRouter(initialLocation: '/first', routes: [
          GoRoute(path: '/first', builder: (_, __) => const Scaffold(body: Text('first'))),
          GoRoute(path: '/second', builder: (_, __) => c.page()),
          GoRoute(path: '/top', builder: (_, __) => const Scaffold(body: Text('top'))),
          ...appRoutes,
        ]);
        addTearDown(router.dispose);
        await tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            clockProvider.overrideWithValue(() => DateTime(2026, 12, 23)),
          ],
          child: MaterialApp.router(
            theme: AppTheme.light,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router,
          ),
        ));
        await frames(tester);
        unawaited(router.push('/second'));
        await frames(tester);
        await c.fill(tester);
        expect(c.own, findsWidgets);
        await tester.ensureVisible(c.save);
        await frames(tester);
        await tester.tap(c.save);
        await frames(tester);
        expect(sent(), isTrue);
      }

      testWidgets('closes itself when the save works', (tester) async {
        await openAndSave(tester);
        held.complete(c.answer);
        await frames(tester);
        expect(c.own, findsNothing);
        if (name != 'the end of a two-step reset') expect(place(), '/second');
        expect(tester.takeException(), isNull);
      });

      testWidgets('closed by hand as the save ends: the page below stays', (tester) async {
        await openAndSave(tester);
        await tester.binding.handlePopRoute();
        await tester.pump(const Duration(milliseconds: 10));
        expect(c.own, findsWidgets, reason: 'still sliding away');
        int consentReads() => api.calls('GET', '/v1/family/children/child-1/consent').length;
        final reads = consentReads();
        held.complete(c.answer);
        await frames(tester, ms: 1);
        expect(c.own, findsWidgets, reason: 'the answer came while it was sliding away');
        await frames(tester);
        expect(c.own, findsNothing);
        expect(place(), '/second');
        // That page shows the consent, so it must not stay on the old one.
        if (name.startsWith('consent')) expect(consentReads(), greaterThan(reads));
        expect(tester.takeException(), isNull);
      });

      testWidgets('something opened on top as the save ends: that stays', (tester) async {
        await openAndSave(tester);
        unawaited(showDialog<void>(
          context: tester.element(c.own.first),
          builder: (_) => const AlertDialog(title: Text('on top')),
        ));
        await frames(tester);
        held.complete(c.answer);
        await frames(tester);
        // After the reset the app goes on to set up the new two-step sign-in, in place of whatever is on top.
        expect(name == 'the end of a two-step reset' ? find.byType(MfaEnrollScreen) : find.text('on top'), findsOneWidget);
        expect(c.own, routerPages.contains(name) ? findsWidgets : findsNothing);
        expect(tester.takeException(), isNull);
      });
    });
  }

  testWidgets('a page with nothing below it stays', (tester) async {
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      page = context;
      return const Text('only page');
    })));
    closeOwnRoute(page);
    await tester.pumpAndSettle();
    expect(find.text('only page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
