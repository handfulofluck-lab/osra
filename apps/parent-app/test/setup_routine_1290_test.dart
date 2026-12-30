import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/core/session_persistence.dart';
import 'package:familyshield_parent/features/children/add_child_p04_screen.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_routine_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1290 (UI/UX Bureau 7622779068): the "Daily routine" step in add-child, its skip path and the
/// Overview card.
///
/// Mutants these rows are written to fail on:
/// - Start the step with school hours ON, or with Bedtime as stored (off) → rows 1, 2 and 4.
/// - Skip leaves the limit on, or Continue sends the skip patch → rows 2 and 3.
/// - Mark the card owed when a rule is still on → rows 2 and 5.
/// - Leave the stored daily limit on while the step is open (Back or a closed app then pairs a child with a
///   limit nobody confirmed) → rows 2, 3 and 6c.
/// - Store "nothing on" for a child that already existed → row 6d.
/// - Let a child whose first write failed reach pairing (drop the gate before pairing) → row 6e.
/// - Leave the step on a failed save, or mark the card owed → row 6.
/// - Show the card for a child that never skipped, or keep it once a rule is on → rows 8 and 9.
const _cardKey = 'setup_routine_card:child-1';
const _owedKey = 'setup_routine_owed:child-1';

class _GatedWriteStore extends SessionTokenStore {
  final writeStarted = Completer<void>();
  final releaseWrite = Completer<void>();
  var _armed = true;

  @override
  Future<bool> writePreferences(
    int generation,
    Future<void> Function() write,
  ) {
    if (!_armed) return super.writePreferences(generation, write);
    _armed = false;
    return super.writePreferences(generation, () async {
      writeStarted.complete();
      await releaseWrite.future;
      await write();
    });
  }
}

/// What the step stores first for a child just created here: nothing time-based on.
const _neutral = {
  'screenTime': {'dailyLimitMinutes': 1440, 'weekendLimitMinutes': 1440},
};

/// A new child's rules as the server stores them (`defaultRules.ts`): 3 h / 5 h limits, both windows off.
Map<String, dynamic> _rules({bool allOff = false}) {
  final p = ruleSetPayload('child-1');
  final st = Map<String, dynamic>.from(p['screenTime'] as Map);
  st['dailyLimitMinutes'] = allOff ? 1440 : 180;
  st['weekendLimitMinutes'] = allOff ? 1440 : 300;
  st['bedtimeEnabled'] = false;
  st['schoolHoursEnabled'] = false;
  p['screenTime'] = st;
  return p;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Widget _app(FakeApiClient api, Widget home, {Locale locale = const Locale('en'), bool dark = false}) => ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        darkTheme: withFrameFonts(AppTheme.dark),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        builder: (_, child) => RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
        home: home,
      ),
    );

/// The step pushed on top of a launcher page, as the dashboard's add-child path does.
class _Launcher extends StatelessWidget {
  const _Launcher({this.pickTime});
  final Future<TimeOfDay?> Function(BuildContext, TimeOfDay)? pickTime;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: TextButton(
            key: const ValueKey('open'),
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => SetupRoutineScreen(childId: 'child-1', wizard: false, pickTime: pickTime),
            )),
            child: const Text('open'),
          ),
        ),
      );
}

/// The dashboard's "Pair a device" button: the gate, then pairing (a marker page here).
class _PairLauncher extends StatelessWidget {
  const _PairLauncher();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: TextButton(
                  key: const ValueKey('pair'),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => const RoutineBeforePairing(
                      childId: 'child-1',
                      child: Scaffold(body: Center(child: Text('PAIRING'))),
                    ),
                  )),
            child: const Text('pair'),
          ),
        ),
      );
}

Future<FakeApiClient> _openStep(
  WidgetTester tester, {
  Map<String, FakeRoute> extra = const {},
  Future<TimeOfDay?> Function(BuildContext, TimeOfDay)? pickTime,
  bool owed = true,
}) async {
  // A child just created on this phone owes the step; an existing child never does.
  SharedPreferences.setMockInitialValues({if (owed) _owedKey: true});
  final api = FakeApiClient({...standardRoutes(), 'GET /v1/rules/child-1': (_) => _rules(), ...extra});
  await tester.pumpWidget(_app(api, _Launcher(pickTime: pickTime)));
  await _settle(tester);
  await tester.tap(find.byKey(const ValueKey('open')));
  await tester.pumpAndSettle();
  return api;
}

bool _switchOn(WidgetTester tester, String key) => tester.widget<SwitchListTile>(find.byKey(ValueKey(key))).value;

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(ValueKey(key));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('#1290 1: the step opens with the limit and bedtime on and school hours OFF', (tester) async {
    await _openStep(tester);
    expect(find.text('Daily routine'), findsOneWidget);
    expect(find.textContaining('Choose what applies to'), findsOneWidget);
    expect(find.textContaining('Alex'), findsWidgets);
    expect(_switchOn(tester, 'setupRoutineLimitSwitch'), isTrue);
    expect(_switchOn(tester, 'setupRoutineBedtimeSwitch'), isTrue);
    // Bedtime is stored off for a new child (#1172); the step offers it on and Continue makes it real.
    expect(_switchOn(tester, 'setupRoutineSchoolSwitch'), isFalse);
    expect(find.text('Daily limit: 3 hours'), findsOneWidget);
    expect(find.byKey(const ValueKey('setupRoutineBedtimeStart')), findsOneWidget);
    expect(find.byKey(const ValueKey('setupRoutineSchoolStart')), findsNothing);
    // Rule 1: the safety defaults are not on this step.
    expect(find.textContaining('SafeSearch'), findsNothing);
  });

  testWidgets('#1290 2: Continue with the defaults saves the limit and bedtime on, and owes no card', (tester) async {
    final api = await _openStep(tester);
    await _tap(tester, 'setupRoutineContinue');
    final calls = api.calls('PATCH', '/v1/rules/child-1');
    expect(calls, hasLength(2));
    expect(calls.first.data, _neutral);
    expect(calls.last.data, {
      'screenTime': {'dailyLimitMinutes': 180, 'weekendLimitMinutes': 300, 'bedtimeEnabled': true},
    });
    expect(find.byType(SetupRoutineScreen), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_cardKey), isNull);
    expect(prefs.getBool(_owedKey), isNull);
  });

  testWidgets('#1290 3: Skip for now turns all three off and owes the Overview card', (tester) async {
    final api = await _openStep(tester);
    await _tap(tester, 'setupRoutineSkip');
    // The step stored "nothing on" when it opened; Skip has nothing left to send.
    final calls = api.calls('PATCH', '/v1/rules/child-1');
    expect(calls, hasLength(1));
    expect(calls.single.data, _neutral);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_cardKey), isTrue);
  });

  testWidgets('#1290 4: school hours switched on shows Mon–Fri 08:00–15:00 and is saved on with bedtime',
      (tester) async {
    final api = await _openStep(tester);
    await _tap(tester, 'setupRoutineSchoolSwitch');
    expect(find.textContaining('8:00'), findsOneWidget);
    expect(find.textContaining('3:00'), findsOneWidget);
    expect(find.byKey(const ValueKey('setupRoutineSchoolDays')), findsOneWidget);
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('setupRoutineSchoolDay1'))).selected, isTrue);
    expect(tester.widget<FilterChip>(find.byKey(const ValueKey('setupRoutineSchoolDay6'))).selected, isFalse);
    await _tap(tester, 'setupRoutineContinue');
    expect(api.calls('PATCH', '/v1/rules/child-1').last.data, {
      'screenTime': {
        'dailyLimitMinutes': 180,
        'weekendLimitMinutes': 300,
        'bedtimeEnabled': true,
        'schoolHoursEnabled': true,
      },
    });
    expect(find.byType(SetupRoutineScreen), findsNothing);
  });

  for (final (use24, shown) in [(false, '9:00 PM'), (true, '21:00')]) {
    testWidgets('the times stand in the clock of the phone: $shown', (tester) async {
      tester.platformDispatcher.alwaysUse24HourFormatTestValue = use24;
      // The test clock is read together with the text size.
      tester.platformDispatcher.textScaleFactorTestValue = use24 ? 1.01 : 1;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      await _openStep(tester);
      final time = tester.widget<Text>(find.descendant(
        of: find.byKey(const ValueKey('setupRoutineBedtimeStart')),
        matching: find.textContaining(':00'),
      ));
      expect(time.data!.replaceAll(RegExp('[\u2066-\u2069]'), '').replaceAll('\u00A0', ' '), shown);
    });
  }

  testWidgets('#1290 5: a bedtime picked on the step and a switched-off limit are what is saved', (tester) async {
    final api = await _openStep(tester, pickTime: (_, __) async => const TimeOfDay(hour: 20, minute: 30));
    await tester.tap(find.descendant(
      of: find.byKey(const ValueKey('setupRoutineBedtimeStart')),
      matching: find.textContaining('9:00'),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('8:30'), findsOneWidget);
    await _tap(tester, 'setupRoutineLimitSwitch');
    expect(find.byKey(const ValueKey('setupRoutineLimitSummary')), findsNothing);
    await _tap(tester, 'setupRoutineContinue');
    expect(api.calls('PATCH', '/v1/rules/child-1').last.data, {
      'screenTime': {'bedtimeStart': '20:30', 'bedtimeEnabled': true},
    });
    // Bedtime is still on, so no card.
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_cardKey), isNull);
  });

  testWidgets('#1290 6: a refused save keeps the parent on the step with the error; the child stays with nothing on',
      (tester) async {
    var patches = 0;
    final api = await _openStep(tester, extra: {
      'PATCH /v1/rules/child-1': (_) => ++patches == 1 ? {'ok': true} : const FakeHttpError(500),
    });
    await _tap(tester, 'setupRoutineContinue');
    expect(find.byType(SetupRoutineScreen), findsOneWidget);
    expect(find.byKey(const ValueKey('setupRoutineError')), findsOneWidget);
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(2));
    final prefs = await SharedPreferences.getInstance();
    // "Nothing on" is stored, so the dashboard step is no longer owed; the card is.
    expect(prefs.getBool(_owedKey), isNull);
    expect(prefs.getBool(_cardKey), isTrue);
  });

  testWidgets('#1290 6b: if "nothing on" cannot be stored the step does not open; Try again retries', (tester) async {
    var fail = true;
    await _openStep(tester, extra: {
      'PATCH /v1/rules/child-1': (_) => fail ? const FakeHttpError(500) : {'ok': true},
    });
    expect(find.byKey(const ValueKey('setupRoutineContinue')), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('setupRoutineContinue')), findsOneWidget);
  });

  testWidgets('#1290 6c: leaving by Back (dashboard path) leaves nothing on and owes the card', (tester) async {
    // Codex on #1672: a child must not be pairable with a limit the parent never confirmed.
    final api = await _openStep(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(api.calls('PATCH', '/v1/rules/child-1').single.data, _neutral);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_cardKey), isTrue);
  });

  testWidgets('#1290 6e: "nothing on" fails, the parent presses Back and tries to pair: the step comes back, no pairing',
      (tester) async {
    // Codex on #1672 (7624993541): Back after a failed first write must not leave the child pairable
    // with the stored daily limit.
    SharedPreferences.setMockInitialValues({_owedKey: true});
    var fail = true;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => _rules(),
      'PATCH /v1/rules/child-1': (_) => fail ? const FakeHttpError(500) : {'ok': true},
    });
    await tester.pumpWidget(_app(api, const _PairLauncher()));
    await _settle(tester);

    // First try: the step opens, the write fails, the parent leaves by Back. Pairing is not reached.
    await tester.tap(find.byKey(const ValueKey('pair')));
    await tester.pumpAndSettle();
    expect(find.text('Try again'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(find.text('PAIRING'), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_owedKey), isTrue);

    // Second try, still failing: the same step again, still no pairing.
    await tester.tap(find.byKey(const ValueKey('pair')));
    await tester.pumpAndSettle();
    expect(find.byType(SetupRoutineScreen), findsOneWidget);
    expect(find.text('PAIRING'), findsNothing);

    // The write goes through: Back is now the same as Skip, and pairing opens with nothing on.
    fail = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(api.calls('PATCH', '/v1/rules/child-1').last.data, _neutral);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('PAIRING'), findsNothing);
    expect(prefs.getBool(_owedKey), isNull);
    await tester.tap(find.byKey(const ValueKey('pair')));
    await tester.pumpAndSettle();
    expect(find.text('PAIRING'), findsOneWidget);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(prefs.getBool(_cardKey), isTrue);
  });

  testWidgets('#1290 6g: Continue on the step shown by the pairing gate carries straight on to pairing', (tester) async {
    SharedPreferences.setMockInitialValues({_owedKey: true});
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/rules/child-1': (_) => _rules()});
    await tester.pumpWidget(_app(api, const _PairLauncher()));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('pair')));
    await tester.pumpAndSettle();
    expect(find.text('PAIRING'), findsNothing);
    await _tap(tester, 'setupRoutineContinue');
    expect(find.text('PAIRING'), findsOneWidget);
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(2));
  });

  // #1713 (Ahmed, Android Parent 1790, row P8): after "Add child" the routine step must hand over to
  // pairing for that child, not drop the parent back on the dashboard.
  Future<FakeApiClient> openAddChildHandOff(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({_owedKey: true});
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/rules/child-1': (_) => _rules()});
    await tester.pumpWidget(_app(
      api,
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              key: const ValueKey('created'),
              onPressed: () => Navigator.of(context).push(addChildRoutineThenPairingRoute(
                'child-1',
                pairing: (_) => const Scaffold(body: Center(child: Text('PAIRING'))),
              )),
              child: const Text('DASHBOARD'),
            ),
          ),
        ),
      ),
    ));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('created')));
    await tester.pumpAndSettle();
    expect(find.byType(SetupRoutineScreen), findsOneWidget);
    expect(find.text('PAIRING'), findsNothing);
    return api;
  }

  testWidgets('#1713 1: Continue on a new child\'s routine step goes straight to pairing for that child',
      (tester) async {
    final api = await openAddChildHandOff(tester);
    await _tap(tester, 'setupRoutineContinue');
    expect(find.text('PAIRING'), findsOneWidget);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(find.text('DASHBOARD'), findsNothing);
    expect(api.calls('PATCH', '/v1/rules/child-1'), hasLength(2));
    // Back from pairing lands on the dashboard, not on the routine step again.
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(find.text('DASHBOARD'), findsOneWidget);
    expect(find.byType(SetupRoutineScreen), findsNothing);
  });

  testWidgets('#1713 2: "Skip for now" also goes to pairing, with nothing on and the card owed', (tester) async {
    final api = await openAddChildHandOff(tester);
    await _tap(tester, 'setupRoutineSkip');
    expect(find.text('PAIRING'), findsOneWidget);
    expect(api.calls('PATCH', '/v1/rules/child-1').single.data, _neutral);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_cardKey), isTrue);
  });

  testWidgets('#1713 3: Back on the step returns to the dashboard without pairing', (tester) async {
    await openAddChildHandOff(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('DASHBOARD'), findsOneWidget);
    expect(find.text('PAIRING'), findsNothing);
  });

  testWidgets('#1290 6f: a child that owes nothing goes straight to pairing', (tester) async {
    final api = FakeApiClient({...standardRoutes(), 'GET /v1/rules/child-1': (_) => _rules()});
    await tester.pumpWidget(_app(api, const _PairLauncher()));
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('pair')));
    await tester.pumpAndSettle();
    expect(find.text('PAIRING'), findsOneWidget);
    expect(find.byType(SetupRoutineScreen), findsNothing);
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
  });

  testWidgets('#1290 6d: a child that already existed is not touched by opening the step', (tester) async {
    final api = await _openStep(tester, owed: false);
    expect(find.byKey(const ValueKey('setupRoutineContinue')), findsOneWidget);
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(_cardKey), isNull);
  });

  testWidgets('#1290 7: the limit summary opens its editor and Save keeps the value shown', (tester) async {
    final api = await _openStep(tester);
    await _tap(tester, 'setupRoutineLimitSummary');
    expect(find.byKey(const ValueKey('setupRoutineLimitSlider')), findsOneWidget);
    expect(find.byKey(const ValueKey('setupRoutineLimitSheetValue')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('setupRoutineLimitSheetSave')));
    await tester.pumpAndSettle();
    expect(find.text('Daily limit: 3 hours'), findsOneWidget);
    await _tap(tester, 'setupRoutineContinue');
    expect(api.calls('PATCH', '/v1/rules/child-1').last.data, {
      'screenTime': {'dailyLimitMinutes': 180, 'weekendLimitMinutes': 300, 'bedtimeEnabled': true},
    });
  });

  group('Overview card', () {
    Future<void> pumpCard(WidgetTester tester, {required bool pending, required bool allOff}) async {
      SharedPreferences.setMockInitialValues({if (pending) _cardKey: true});
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/rules/child-1': (_) => _rules(allOff: allOff),
      });
      await tester.pumpWidget(_app(
        api,
        const Scaffold(body: SetupRoutineCard(childId: 'child-1', childName: 'Alex')),
      ));
      await _settle(tester);
    }

    testWidgets('#1290 8: shown after a skip while all three are off; Dismiss removes it for good', (tester) async {
      await pumpCard(tester, pending: true, allOff: true);
      expect(find.byKey(const ValueKey('setupRoutineCard')), findsOneWidget);
      expect(find.textContaining("routine"), findsOneWidget);
      expect(find.text('No screen time limit, bedtime or school hours yet.'), findsOneWidget);
      expect(find.text('Set up'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('setupRoutineCardDismiss')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('setupRoutineCard')), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(_cardKey), isNull);
    });

    testWidgets('#1290 9: not shown once a rule is on, and never for a child that did not skip', (tester) async {
      await pumpCard(tester, pending: true, allOff: false);
      expect(find.byKey(const ValueKey('setupRoutineCard')), findsNothing);
      await tester.pumpWidget(const SizedBox());
      // Rule 4: an existing child with everything off was never asked, so it gets no card.
      await pumpCard(tester, pending: false, allOff: true);
      expect(find.byKey(const ValueKey('setupRoutineCard')), findsNothing);
    });
  });

  // Frames for the UI/UX Bureau: the step (defaults, all off, limit editor open) and the Overview card
  // after a skip, EN and AR, light and dark, at 390 and at 320 with 200% text.
  for (final state in const ['step-defaults', 'step-all-off', 'step-editor', 'overview-card']) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final dark in const [false, true]) {
        for (final narrow in const [false, true]) {
          final name = '$state-${locale.languageCode}-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
          testWidgets('#1290 frame $name', (tester) async {
            tester.view.physicalSize = narrow ? const Size(320, 1500) : const Size(390, 900);
            tester.view.devicePixelRatio = 1;
            tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
              tester.platformDispatcher.clearTextScaleFactorTestValue();
            });
            if (state == 'overview-card') {
              SharedPreferences.setMockInitialValues({_cardKey: true});
              final api = FakeApiClient({
                ...standardRoutes(),
                'GET /v1/rules/child-1': (_) => _rules(allOff: true),
              });
              await tester.pumpWidget(
                  _app(api, const ChildDetailScreen(childId: 'child-1'), locale: locale, dark: dark));
              await tester.pumpAndSettle();
              final card = find.byKey(const ValueKey('setupRoutineCard'));
              await tester.scrollUntilVisible(card, 200,
                  scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical).first);
              await tester.ensureVisible(card);
              await tester.pumpAndSettle();
              expect(card, findsOneWidget);
            } else {
              final api = FakeApiClient({...standardRoutes(), 'GET /v1/rules/child-1': (_) => _rules()});
              await tester.pumpWidget(_app(
                api,
                const SetupRoutineScreen(childId: 'child-1', wizard: false),
                locale: locale,
                dark: dark,
              ));
              await tester.pumpAndSettle();
              if (state == 'step-all-off') {
                await _tap(tester, 'setupRoutineLimitSwitch');
                await _tap(tester, 'setupRoutineBedtimeSwitch');
              } else if (state == 'step-editor') {
                await _tap(tester, 'setupRoutineLimitSummary');
                expect(find.byKey(const ValueKey('setupRoutineLimitSlider')), findsOneWidget);
              }
            }
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, '1290-$name.png');
          });
        }
      }
    }
  }

  test('stale routine writes cannot recreate card or owed state', () async {
    final store = SessionTokenStore();
    store.advanceGeneration();
    final prefs = await SharedPreferences.getInstance();
    await setSetupRoutineOwed(
      'child-a',
      true,
      tokenStore: store,
      generation: 0,
    );
    await setSetupRoutineCardPending(
      'child-a',
      true,
      tokenStore: store,
      generation: 0,
    );
    expect(prefs.getBool('setup_routine_owed:child-a'), isNull);
    expect(prefs.getBool('setup_routine_card:child-a'), isNull);
  });

  test('an in-flight routine write finishes before identity cleanup', () async {
    // Mutant: run cleanup outside the store queue, letting the gated write
    // recreate setup_routine_owed:child-a after cleanup returns.
    final store = _GatedWriteStore();
    final write = setSetupRoutineOwed(
      'child-a',
      true,
      tokenStore: store,
      generation: 0,
    );
    await store.writeStarted.future;
    final cleanup = store.serialized(clearDifferentIdentityState);
    store.releaseWrite.complete();
    await write;
    await cleanup;

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('setup_routine_owed:child-a'), isNull);
  });
}
