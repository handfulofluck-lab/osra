import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/screen_time_today.dart';
import 'package:familyshield_parent/core/limit_duration.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';
import 'rules_sections.dart';

/// Issue #505 (Flip4): a child with 1440 minutes stored crashed the Edit rules screen, because `Slider`
/// throws for a value outside `[15, 600]`. The thumb is clamped; the stored value is shown and kept.
///
/// Mutants: drop the clamp in `limitSliderPosition` → every out-of-range row throws; save the clamped
/// value instead of the stored one → the "saving without touching the slider" checks go red.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<FakeApiClient> pumpWith(
    WidgetTester tester, {
    required int daily,
    required int weekend,
    bool legacyOverlap = false,
  }) async {
    final payload = ruleSetPayload('child-1');
    payload['screenTime'] = {
      ...Map<String, dynamic>.from(payload['screenTime'] as Map),
      'dailyLimitMinutes': daily,
      'weekendLimitMinutes': weekend,
      if (legacyOverlap) ...{
        'bedtimeStart': '14:00',
        'bedtimeEnd': '07:00',
        'schoolHours': {
          'start': '08:00',
          'end': '15:00',
          'days': [1, 2, 3, 4, 5],
        },
      },
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => payload,
      if (legacyOverlap)
        'PUT /v1/rules/child-1': (_) =>
            const FakeHttpError(400, {'error': 'schedule_overlap'}),
      'PATCH /v1/rules/child-1': (req) => req.body.containsKey('screenTime')
          ? const FakeHttpError(400, {'error': 'schedule_overlap'})
          : {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(const RulesEditorScreen(childId: 'child-1')),
    ));
    await tester.pumpAndSettle();
    await openRule(tester, RulesSection.limits);
    return api;
  }

  // #1557: the titles read in full words, never "1440 min".
  const words = {0: '0 minutes', 5: '5 minutes', 900: '15 hours', 1440: '24 hours'};
  for (final (daily, weekend) in [(1440, 1440), (0, 0), (5, 900)]) {
    // #1221: an unchanged form is not saved at all, which is stronger than the PATCH-without-screenTime
    // this row used to read. Mutant: enable Save whenever the rules have loaded, and `single` below
    // finds a PATCH where none is expected.
    testWidgets('the editor opens with $daily / $weekend stored, shows them, and has nothing to save', (tester) async {
      final api = await pumpWith(tester, daily: daily, weekend: weekend);
      expect(tester.takeException(), isNull, reason: 'the slider must not be handed an out-of-range value');
      // #1577: a stored 1440 is "no limit", so the card says so instead of "24 hours". Every card
      // carries a "No limit" switch label; a capped card adds one more as its title.
      final capped = (daily >= kNoLimitMinutes ? 1 : 0) + (weekend >= kNoLimitMinutes ? 1 : 0);
      expect(find.text('No limit'), findsNWidgets(2 + capped));
      String title(String kind, int m) => '$kind: ${words[m]}';
      if (daily < kNoLimitMinutes) {
        expect(find.text(title('Daily limit', daily)), findsOneWidget);
      }
      if (weekend < kNoLimitMinutes) {
        expect(find.text(title('Weekend limit', weekend)), findsOneWidget);
      }
      final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
      expect(sliders, hasLength(2));
      for (final s in sliders) {
        expect(s.value, inInclusiveRange(s.min, s.max));
      }

      expect(
        tester.widget<FilledButton>(find.byKey(const ValueKey('rules-save-button'))).onPressed,
        isNull,
        reason: 'opening the editor must not make the stored limits look edited',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    });
  }

  testWidgets('app edit saves without resubmitting a saved overlapping schedule', (tester) async {
    final api = await pumpWith(tester, daily: 120, weekend: 180, legacyOverlap: true);
    await backToRules(tester);
    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();

    final block = find.text('Block');
    final appList = find.descendant(
      of: find.byKey(const ValueKey('appsRulesList')),
      matching: find.byWidgetPredicate((widget) => widget is Scrollable && widget.axis == Axis.vertical),
    );
    await tester.scrollUntilVisible(block, 150, scrollable: appList);
    await tester.tap(block);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(api.calls('PUT', '/v1/rules/child-1'), isEmpty);
    final patch = api.calls('PATCH', '/v1/rules/child-1').single.body;
    expect(patch.keys, ['appRules', 'expectedRulesVersion']);
    expect((patch['appRules'] as List).single['action'], 'block');
    expect(find.text('Rules saved'), findsOneWidget);
  });

  test('an explicitly disabled school window retains its empty days', () {
    final screenTime = ScreenTimeRule.fromJson({
      'schoolHours': {'start': '08:00', 'end': '15:00', 'days': <int>[]},
    });
    expect(screenTime.schoolDays, isEmpty);
    expect((screenTime.toJson()['schoolHours'] as Map)['days'], isEmpty);
    expect(ScreenTimeRule.fromJson({}).schoolDays, [1, 2, 3, 4, 5]);
  });

  test('a changed school window remains intact in the patch', () {
    const beginning = RuleSet();
    final edited = beginning.copyWith(
      screenTime: const ScreenTimeRule(schoolStart: '09:00', schoolDays: [1, 3]),
    );
    expect(edited.changesFrom(beginning), {
      'screenTime': {
        'schoolHours': {'start': '09:00', 'end': '15:00', 'days': [1, 3]},
      },
    });
  });

  // #1552 (Karim, 5 Dec): on a weekend the phone uses the Weekend limit and the screen never said so.
  // The clock is injected so "today" is a weekday or a weekend day on demand, not whatever the CI box runs on.
  Future<FakeApiClient> pumpAt(
    WidgetTester tester,
    DateTime today, {
    int daily = 180,
    int weekend = 240,
    double width = 390,
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final payload = ruleSetPayload('child-1');
    payload['screenTime'] = {
      ...Map<String, dynamic>.from(payload['screenTime'] as Map),
      'dailyLimitMinutes': daily,
      'weekendLimitMinutes': weekend,
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => payload,
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => today),
      ],
      child: MediaQuery(
        data: MediaQueryData(size: Size(width, 844), textScaler: TextScaler.linear(textScale)),
        child: localizedTestApp(const RulesEditorScreen(childId: 'child-1')),
      ),
    ));
    await tester.pumpAndSettle();
    await openRule(tester, RulesSection.limits);
    return api;
  }

  testWidgets('the badge names the limit in force today — Weekend on a Saturday', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    // Saturday 6 Dec 2025; school days Mon–Fri, so the weekend limit is in force.
    await pumpAt(tester, DateTime(2025, 12, 6, 9));
    expect(
      find.text(l10n.screenTimeTodayBadge(
        l10n.weekdaySat,
        l10n.screenTimeLimitWeekend,
        formatLimitDuration(l10n, 240),
      )),
      findsOneWidget,
    );
    // Non-colour cue: the chip sits on the active card.
    expect(find.byKey(const ValueKey('screenTimeTodayChip')), findsOneWidget);
  });

  testWidgets('the badge names the Daily limit on a Monday', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await pumpAt(tester, DateTime(2025, 12, 8, 9));
    expect(
      find.text(l10n.screenTimeTodayBadge(
        l10n.weekdayMon,
        l10n.screenTimeLimitDaily,
        formatLimitDuration(l10n, 180),
      )),
      findsOneWidget,
    );
  });

  testWidgets('editing the non-today limit shows the note and the one tap, and Undo puts today back',
      (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    // Monday: Daily is in force, so the Weekend slider is the non-today one.
    await pumpAt(tester, DateTime(2025, 12, 8, 9), daily: 180, weekend: 240);

    final weekendSlider = tester.widget<Slider>(find.byType(Slider).at(1));
    weekendSlider.onChanged!(300);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('screenTimeNotTodayNoteText')), findsOneWidget);
    expect(find.byKey(const ValueKey('screenTimeAlsoChangeTodayButton')), findsOneWidget);
    // The note names the range the edited limit covers and the limit today actually uses.
    expect(find.textContaining(l10n.screenTimeLimitDaily), findsWidgets);
    // Exact note: the edited Weekend limit covers Sat–Sun, and today (Monday) uses the Daily limit.
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('screenTimeNotTodayNoteText'))).data,
      l10n.screenTimeNotTodayNote(dayRangeLabel(otherLimitDays(const [1, 2, 3, 4, 5]), l10n.weekdayShort), l10n.screenTimeLimitDaily),
    );

    await tester.tap(find.byKey(const ValueKey('screenTimeAlsoChangeTodayButton')));
    await tester.pumpAndSettle();

    // Today's Daily limit now carries the edited value, and the note is gone.
    expect(find.byKey(const ValueKey('screenTimeNotTodayNoteText')), findsNothing);
    expect(find.text(l10n.dailyLimitDuration(formatLimitDuration(l10n, 300))), findsOneWidget);

    // Undo restores what today's limit was before the tap.
    await tester.tap(find.text(l10n.undo));
    await tester.pumpAndSettle();
    expect(find.text(l10n.dailyLimitDuration(formatLimitDuration(l10n, 180))), findsOneWidget);
  });

  // #1558 Bureau send-back: at 320/200 the side-by-side columns leave the slider too narrow to drag and
  // the Arabic Weekend title wraps one word per line. One column when space is tight, the row otherwise.
  testWidgets('the limit cards stack when the text is large, and stay side by side at normal scale',
      (tester) async {
    // 320 dp at 200 % text: stacked, full width.
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpAt(tester, DateTime(2025, 12, 6, 9), textScale: 2.0);
    expect(find.byKey(const ValueKey('screenTimeLimitsStacked')), findsOneWidget);
    expect(find.byKey(const ValueKey('screenTimeLimitsRow')), findsNothing);
    final daily = tester.getRect(find.byKey(const ValueKey('screenTimeTodayChip')));
    expect(daily.width, lessThanOrEqualTo(320));

    // 390 dp at 100 %: side by side, as the Bureau's frame review approved.
    await pumpAt(tester, DateTime(2025, 12, 6, 9), width: 390, textScale: 1.0);
    expect(find.byKey(const ValueKey('screenTimeLimitsRow')), findsOneWidget);
    expect(find.byKey(const ValueKey('screenTimeLimitsStacked')), findsNothing);
  });

  // #1558 Codex review: the Undo snackbar lives in the app-level ScaffoldMessenger, so it survived a
  // route pop and its callback called setState on the disposed editor. The editor now closes its own
  // snackbar on dispose; this row walks that exact path.
  testWidgets('the Undo snackbar does not outlive the editor or fire on a disposed State', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    final payload = ruleSetPayload('child-1');
    payload['screenTime'] = {
      ...Map<String, dynamic>.from(payload['screenTime'] as Map),
      'dailyLimitMinutes': 180,
      'weekendLimitMinutes': 240,
    };
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => payload,
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime(2025, 12, 8, 9)), // Monday: Daily applies
      ],
      child: localizedTestApp(Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const RulesEditorScreen(childId: 'child-1')),
              ),
              child: const Text('open editor'),
            ),
          ),
        ),
      )),
    ));
    await tester.tap(find.text('open editor'));
    await tester.pumpAndSettle();
    await openRule(tester, RulesSection.limits);

    tester.widget<Slider>(find.byType(Slider).at(1)).onChanged!(300);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('screenTimeAlsoChangeTodayButton')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.undo), findsOneWidget, reason: 'the snackbar is up while the editor is');

    // Leave the editor with the snackbar still visible: the previous failure path. The limit edit is
    // unsaved, so leaving asks first (#1221).
    await backToRules(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('rules-discard-leave')));
    await tester.pumpAndSettle();

    expect(find.text(l10n.undo), findsNothing,
        reason: 'the snackbar must be dismissed with the editor, not left on the next screen');
    expect(tester.takeException(), isNull);
  });

  test('limitSliderPosition clamps only out-of-range values', () {
    expect(limitSliderPosition(1440), kLimitSliderMax);
    expect(limitSliderPosition(0), kLimitSliderMin);
    expect(limitSliderPosition(5), kLimitSliderMin);
    expect(limitSliderPosition(120), 120);
  });

  // #1552 (Karim, 5 Dec): on a weekend the phone uses the Weekend limit, and Karim could not see that
  // control at all. Both limits must sit side by side, both visible, on every width the app supports.
  testWidgets('Daily and Weekend limits sit side by side and are both visible', (tester) async {
    await pumpWith(tester, daily: 180, weekend: 240);
    final l10n = lookupAppLocalizations(const Locale('en'));
    final daily = find.text(l10n.dailyLimitDuration(formatLimitDuration(l10n, 180)));
    final weekend = find.text(l10n.weekendLimitDuration(formatLimitDuration(l10n, 240)));
    expect(daily, findsOneWidget);
    expect(weekend, findsOneWidget);
    final dailyRect = tester.getRect(daily);
    final weekendRect = tester.getRect(weekend);
    expect((dailyRect.center.dy - weekendRect.center.dy).abs(), lessThan(24),
        reason: 'both limits must share one row, not be stacked');
    expect(weekendRect.left, greaterThan(dailyRect.right),
        reason: 'the Weekend limit sits to the right of the Daily one');
    // The days each limit covers are written out from the family's own school-day setting.
    expect(find.text('Mon–Fri'), findsOneWidget);
    expect(find.text('Sat–Sun'), findsOneWidget);
  });

  testWidgets('the two limit cards do not overflow at 320 dp', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await pumpWith(tester, daily: 180, weekend: 240);
    expect(tester.takeException(), isNull, reason: 'side-by-side cards overflowed at 320 dp');
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l10n.dailyLimitDuration(formatLimitDuration(l10n, 180))), findsOneWidget);
    expect(find.text(l10n.weekendLimitDuration(formatLimitDuration(l10n, 240))), findsOneWidget);
  });

  testWidgets('the sliders reach a whole day (#1577)', (tester) async {
    await pumpWith(tester, daily: 120, weekend: 180);
    final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
    expect(sliders, hasLength(2));
    for (final s in sliders) {
      expect(s.max, kLimitSliderMax);
      expect(s.max, kNoLimitMinutes);
    }
  });

  testWidgets('the No limit switch round-trips 1440 and the last limited value (#1577)',
      (tester) async {
    // Mutant: always restoring a fixed default, or not remembering the pre-switch value, loses the
    // parent's setting when they flip No limit off.
    await pumpWith(tester, daily: 120, weekend: 180);
    final dailySwitch = find.byKey(const ValueKey('screenTimeNoLimit-daily'));

    await tester.tap(dailySwitch);
    await tester.pumpAndSettle();
    // Daily card title + both switch labels read "No limit": three occurrences.
    expect(find.text('No limit'), findsNWidgets(3));
    expect(tester.widget<Slider>(find.byType(Slider).first).value, kNoLimitMinutes);

    await tester.tap(dailySwitch);
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.text('No limit'), findsNWidgets(2));
    expect(find.text(l10n.dailyLimitDuration(formatLimitDuration(l10n, 120))), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider).first).value, 120);
  });

  testWidgets('the No limit switch is independent per card (#1577)', (tester) async {
    await pumpWith(tester, daily: 120, weekend: 180);
    await tester.tap(find.byKey(const ValueKey('screenTimeNoLimit-weekend')));
    await tester.pumpAndSettle();
    expect(find.text('No limit'), findsNWidgets(3));
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(find.text(l10n.dailyLimitDuration(formatLimitDuration(l10n, 120))), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider).at(1)).value, kNoLimitMinutes);
  });
}
