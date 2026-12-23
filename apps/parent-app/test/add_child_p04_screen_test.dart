import 'package:familyshield_parent/api/models.dart' as models;
import 'package:familyshield_parent/features/children/add_child_p04_screen.dart';
import 'package:familyshield_parent/features/children/birth_date_field.dart';
import 'package:familyshield_parent/features/onboarding/setup_routine_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_child_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'consent_boxes.dart';
import 'birth_date_picker.dart';
import 'fake_api_client.dart';
import 'test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final en = lookupAppLocalizations(const Locale('en'));
  const birthDate = ValueKey('p04ChildBirthDate');

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  List<RecordedRequest> posts(FakeApiClient api) => api.requests
      .where((r) => r.method == 'POST' && r.path == '/v1/family/children')
      .toList();

  Future<void> pumpForm(
    WidgetTester tester,
    FakeApiClient api, {
    String region = 'EU',
    Locale locale = const Locale('en'),
    ValueChanged<String>? onCreated,
  }) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 27)),
      ],
      child: localizedTestApp(
        Scaffold(
          body: AddChildP04Form(
            jurisdiction: region,
            onCreated: onCreated ?? (_) {},
          ),
        ),
        locale: locale,
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> fillValid(WidgetTester tester) async {
    await tester.enterText(find.byKey(const ValueKey('p04ChildName')), 'Alex');
    await pickBirthDate(tester, birthDate, DateTime(2014, 6, 15));
  }

  Future<void> submit(WidgetTester tester) async {
    await tester.ensureVisible(find.byKey(const ValueKey('p04Submit')));
    await tester.tap(find.byKey(const ValueKey('p04Submit')));
    await tester.pumpAndSettle();
  }

  // #1374, every country. Mutant: send without checking the second box and a child who was never asked is recorded.
  testWidgets('without the child agreement nothing is posted and the error says why', (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    await fillValid(tester);
    await tester.ensureVisible(find.byType(CheckboxListTile).first);
    await tester.tap(find.byType(CheckboxListTile).first);
    await submit(tester);
    expect(posts(api), isEmpty);
    expect(find.text(en.childAgreedRequired), findsOneWidget);
    expect(find.byKey(const ValueKey('p04ConsentError')), findsNothing);
    await tester.ensureVisible(find.byKey(const ValueKey('childAgreed')));
    await tester.tap(find.byKey(const ValueKey('childAgreed')));
    await tester.pumpAndSettle();
    expect(find.text(en.childAgreedRequired), findsNothing);
  });

  testWidgets(
      'unticked guardian affirmation posts nothing and has no jurisdiction picker',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    await fillValid(tester);
    await submit(tester);

    expect(posts(api), isEmpty);
    expect(find.byKey(const ValueKey('p04ConsentError')), findsOneWidget);
    expect(find.text(en.p04GuardianRequired), findsOneWidget);
    expect(find.byKey(const ValueKey('onboardingJurisdiction')), findsNothing);
    expect(find.byKey(const ValueKey('addChildJurisdiction')), findsNothing);
  });

  // Mutant: fall back to today, or to a year, when no date is chosen and this posts a child.
  testWidgets('without a date of birth nothing is sent and the field says why', (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    await tester.enterText(find.byKey(const ValueKey('p04ChildName')), 'Alex');
    await tickConsentBoxes(tester);
    expect(find.text(en.birthDateRequired), findsNothing);
    await submit(tester);
    expect(posts(api), isEmpty);
    expect(find.text(en.birthDateRequired), findsOneWidget);

    // Closing the calendar without choosing is not a choice either.
    await tester.ensureVisible(find.byKey(birthDate));
    await tester.tap(find.byKey(birthDate));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(BirthDateDialog), matching: find.text(en.cancel)));
    await tester.pumpAndSettle();
    await submit(tester);
    expect(posts(api), isEmpty);
  });

  testWidgets('the calendar refuses an adult and a future day, and a year alone is not a date', (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    // Today is 27 November 2026: a child born on 27 November 2008 turns 18 today.
    for (final (month, day) in [(DateTime(2008, 11), '27'), (DateTime(2026, 11), '28'), (DateTime(2015, 11), null)]) {
      await openBirthMonth(tester, birthDate, month);
      final dialog = find.byType(BirthDateDialog);
      if (day != null) await tester.tap(find.descendant(of: dialog, matching: find.text(day)));
      await tester.pumpAndSettle();
      // Mutant: allow every day while the years are on screen and the last row has a date nobody chose.
      final ok = tester.widget<TextButton>(find.ancestor(of: find.text('OK'), matching: find.byType(TextButton)));
      expect(ok.onPressed, isNull, reason: '$month $day');
      await tester.tap(find.descendant(of: dialog, matching: find.text(en.cancel)));
      await tester.pumpAndSettle();
      expect(tester.widget<BirthDateField>(find.byKey(birthDate)).value, isNull, reason: '$month $day');
    }
  });

  testWidgets('a new year keeps the day and month already chosen', (tester) async {
    await pumpForm(tester, FakeApiClient(standardRoutes()));
    await pickBirthDate(tester, birthDate, DateTime(2014, 6, 15));
    await openBirthMonth(tester, birthDate, DateTime(2012, 6));
    await tester.tap(find.descendant(of: find.byType(BirthDateDialog), matching: find.text('OK')));
    await tester.pumpAndSettle();
    expect(tester.widget<BirthDateField>(find.byKey(birthDate)).value, DateTime(2012, 6, 15));
  });

  // Mutant: give the empty field no line of text and it is lower than the text field.
  testWidgets('the birth date field is as high as a text field, empty and filled', (tester) async {
    for (final value in [null, DateTime(2015, 6, 15)]) {
      await tester.pumpWidget(ProviderScope(
        child: MaterialApp(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Column(children: [
              const TextField(decoration: InputDecoration(labelText: 'Name', border: OutlineInputBorder())),
              BirthDateField(value: value, onChanged: (_) {}, showHelp: false),
            ]),
          ),
        ),
      ));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(BirthDateField)).height, closeTo(tester.getSize(find.byType(TextField)).height, 1),
          reason: '$value');
    }
  });

  testWidgets('leaving the name empty validates it without posting', (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    await tester.tap(find.byKey(const ValueKey('p04ChildName')));
    await pickBirthDate(tester, birthDate, DateTime(2014, 6, 15));
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('p04ChildName'))).decoration?.errorText,
      en.onboardingChildNameRequired,
    );
    expect(posts(api), isEmpty);
  });

  // Mutant: format the date with the app's language and an Arabic phone sends Arabic digits.
  testWidgets('the first and the last allowed day are sent as plain calendar days, also in Arabic', (tester) async {
    for (final (locale, day, sent) in [
      (const Locale('en'), DateTime(2008, 11, 28), '2008-11-28'),
      (const Locale('ar'), DateTime(2026, 11, 27), '2026-11-27'),
    ]) {
      final api = FakeApiClient(standardRoutes());
      await tester.pumpWidget(const SizedBox());
      await pumpForm(tester, api, locale: locale);
      await tester.enterText(find.byKey(const ValueKey('p04ChildName')), 'Alex');
      await pickBirthDate(tester, birthDate, day);
      await tickConsentBoxes(tester);
      await submit(tester);
      expect((posts(api).single.body as Map)['birthDate'], sent);
    }
  });

  test('the allowed days move with the calendar, also from 29 February and over New Year', () {
    String range(DateTime now) => '${firstChildBirthDate(now)} ${lastChildBirthDate(now)}';
    expect(range(DateTime(2026, 12, 31, 23, 59)), '${DateTime(2009)} ${DateTime(2026, 12, 31)}');
    expect(range(DateTime(2027)), '${DateTime(2009, 1, 2)} ${DateTime(2027)}');
    expect(firstChildBirthDate(DateTime(2028, 2, 29)), DateTime(2010, 3, 2));
  });

  testWidgets('valid non-US submission sends the exact body once',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    String? createdId;
    await pumpForm(tester, api,
        region: 'EU', onCreated: (id) => createdId = id);
    await fillValid(tester);
    await tickConsentBoxes(tester);
    await submit(tester);

    expect(createdId, 'child-new');
    expect(posts(api), hasLength(1));
    expect(posts(api).single.body, {
      'displayName': 'Alex',
      'birthDate': '2014-06-15',
      // F2 (#1305): adding a child attests by guardian checkbox only; the verification methods
      // belong to the re-grant dialog, not to this screen.
      'consent': {'method': 'checkbox_attestation', 'jurisdiction': 'EU', 'childAgreed': true},
    });
  });

  testWidgets(
      '#1713: Add child, then Continue on the routine step, lands on pairing for the new child',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-new': (_) => ruleSetPayload('child-new'),
      'PATCH /v1/rules/child-new': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 27)),
      ],
      child: localizedTestApp(Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => AddChildP04Screen(
                jurisdiction: 'EU',
                pairing: (_) => const Scaffold(body: Center(child: Text('PAIRING child-new'))),
              ),
            )),
            child: const Text('DASHBOARD'),
          ),
        ),
      )),
    ));
    await tester.tap(find.text('DASHBOARD'));
    await tester.pumpAndSettle();
    await fillValid(tester);
    await tickConsentBoxes(tester);
    await submit(tester);

    // The routine step comes first, and pairing is not shown yet.
    expect(find.byType(SetupRoutineScreen), findsOneWidget);
    expect(find.text('PAIRING child-new'), findsNothing);

    final next = find.byKey(const ValueKey('setupRoutineContinue'));
    await tester.ensureVisible(next);
    await tester.pumpAndSettle();
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.text('PAIRING child-new'), findsOneWidget);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(find.byType(AddChildP04Screen), findsNothing);

    // Back from pairing is the dashboard: neither the form nor the step comes back.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(find.text('DASHBOARD'), findsOneWidget);
  });

  testWidgets(
      'privacy opens a sheet without consent, navigation, or losing the form',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    await tester.enterText(find.byKey(const ValueKey('p04ChildName')), 'Alex');
    await tester.ensureVisible(find.byKey(const ValueKey('p04CollectedLink')));
    await tester.tap(find.byKey(const ValueKey('p04CollectedLink')));
    await tester.pumpAndSettle();

    expect(find.text(en.onboardingChildPrivacy), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(posts(api), isEmpty);
    await tester.tap(find.text(en.close));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('p04ChildName')))
          .controller
          ?.text,
      'Alex',
    );
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
  });

  testWidgets(
      'closing and reopening starts empty and writes no draft preferences',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    await pumpForm(tester, api);
    await tester.enterText(find.byKey(const ValueKey('p04ChildName')), 'Alex');
    await tester.pumpWidget(const SizedBox());
    await pumpForm(tester, api);

    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('p04ChildName')))
          .controller
          ?.text,
      isEmpty,
    );
    expect(posts(api), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(
      prefs
          .getKeys()
          .where((key) => key.contains('p04') || key.contains('draft')),
      isEmpty,
    );
  });

  testWidgets('wizard uses the same P-04 form behind the flag', (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => {
            ...familyMeTwoChildren(),
            'children': <Map<String, dynamic>>[],
          },
    });
    final family =
        models.Family.fromJson({'id': 'fam-1', 'name': 'QA', 'region': 'EU'});
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        authProvider.overrideWith((ref) => _SignedInNotifier(api, family)),
        p04AddChildEnabledProvider.overrideWithValue(true),
        clockProvider.overrideWithValue(() => DateTime(2026, 11, 27)),
      ],
      child: localizedTestApp(const SetupChildScreen()),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(AddChildP04Form), findsOneWidget);
    // F2 (#1305) mutant: put the shared method picker back on this screen and this row fails — the
    // add-child attestation is the guardian checkbox, not a choice of verification method.
    expect(find.byType(DropdownButtonFormField<String>), findsNothing,
        reason: 'the add-child screen must not offer the verification-method picker');
    expect(find.byKey(birthDate), findsOneWidget);
    expect(find.byKey(const ValueKey('onboardingBirthDate')), findsNothing);
    expect(find.byKey(const ValueKey('onboardingJurisdiction')), findsNothing);
  });

  testWidgets(
      'dashboard opener uses the shared screen only when the flag is on',
      (tester) async {
    final api = FakeApiClient(standardRoutes());
    final family =
        models.Family.fromJson({'id': 'fam-1', 'name': 'QA', 'region': 'UK'});
    Future<void> pumpOpener(bool enabled) => tester.pumpWidget(ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            authProvider.overrideWith((ref) => _SignedInNotifier(api, family)),
            p04AddChildEnabledProvider.overrideWithValue(enabled),
          ],
          child: localizedTestApp(Scaffold(
            body: Consumer(
              builder: (context, ref, _) => FilledButton(
                onPressed: () => openAddChildFlow(context, ref),
                child: const Text('Open'),
              ),
            ),
          )),
        ));

    await pumpOpener(false);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(AddChildDialog), findsOneWidget);
    expect(find.byType(AddChildP04Screen), findsNothing);
    await tester.tap(find.text(en.cancel));
    await tester.pumpAndSettle();

    await pumpOpener(true);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byType(AddChildP04Screen), findsOneWidget);
    expect(find.text(en.p04AddTitle), findsOneWidget);
  });

  testWidgets('B1 the field shows its label once, and then the chosen date in words', (tester) async {
    await pumpForm(tester, FakeApiClient(standardRoutes()));
    expect(find.text(en.birthDateLabel), findsOneWidget);
    expect(find.text(en.birthDateHelp), findsOneWidget);
    await pickBirthDate(tester, birthDate, DateTime(2014, 6, 15));
    expect(find.text(en.birthDateLabel), findsOneWidget);
    expect(find.text('June 15, 2014'), findsOneWidget);
  });

  testWidgets('Arabic catalog carries the same P-04 keys and the date of birth',
      (tester) async {
    final ar = lookupAppLocalizations(const Locale('ar'));
    expect(ar.birthDateLabel, 'تاريخ الميلاد');
    expect(ar.p04WhatWeCollect, isNotEmpty);
    expect(ar.p04GuardianConfirm, isNotEmpty);
    expect(ar.p04GuardianRequired, isNotEmpty);
    expect(ar.p04AddTitle, isNotEmpty);
  });
}

class _SignedInNotifier extends AuthNotifier {
  _SignedInNotifier(FakeApiClient api, models.Family family) : super(api) {
    state = AuthState(isAuthenticated: true, family: family);
  }
}
