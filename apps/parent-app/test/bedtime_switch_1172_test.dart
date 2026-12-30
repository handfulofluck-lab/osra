import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/limit_duration.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/rules/active_window.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';
import 'rules_sections.dart';

/// #1172: Bedtime and School hours have off switches, a new child starts with both off, and turning one on
/// saves only that. UI/UX Bureau (8 Dec): a new child keeps Mon–Fri as its school days, so the limits editor
/// (#1552) still shows the Daily limit as today's on a weekday; only the routines start switched off.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('B1 bedtimeEnabled parses, defaults to on, and round-trips', () {
    expect(ScreenTimeRule.fromJson(const {}).bedtimeEnabled, isTrue);
    expect(ScreenTimeRule.fromJson(const {'bedtimeEnabled': false}).bedtimeEnabled, isFalse);
    expect(const ScreenTimeRule(bedtimeEnabled: false).toJson()['bedtimeEnabled'], isFalse);
  });

  Map<String, dynamic> rules({required bool bedtimeOn}) {
    final r = ruleSetPayload('child-1');
    r['screenTime'] = {...(r['screenTime'] as Map<String, dynamic>), 'bedtimeEnabled': bedtimeOn};
    return r;
  }

  Future<FakeApiClient> pump(WidgetTester tester, {required bool bedtimeOn, bool use24Hour = true}) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(bedtimeOn: bedtimeOn),
    });
    // #1613: the time rows follow the phone's 24/12-hour clock. Wrap the screen inside the localized app so
    // MediaQuery carries the clock setting for this pump (the same pattern as time_entry_digits_771_test).
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: localizedTestApp(Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: use24Hour),
          child: const RulesEditorScreen(childId: 'child-1'),
        ),
      )),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('B2 Bedtime off hides its times; turning it on shows them and saves only the switch', (tester) async {
    final api = await pump(tester, bedtimeOn: false);

    final sw = find.byKey(const ValueKey('bedtimeEnabledSwitch'));
    expect(sw, findsOneWidget);
    expect(tester.widget<Switch>(sw).value, isFalse);
    expect(find.textContaining('21:00'), findsNothing);

    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(sw).value, isTrue);
    expect(find.textContaining('21:00'), findsOneWidget);

    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    final patch = api.calls('PATCH', '/v1/rules/child-1');
    expect(patch, hasLength(1));
    expect(patch.single.data, {
      'screenTime': {'bedtimeEnabled': true},
      'expectedRulesVersion': 1,
    });
  });

  testWidgets('B3 an existing child with Bedtime on keeps its times visible', (tester) async {
    await pump(tester, bedtimeOn: true);

    expect(tester.widget<Switch>(find.byKey(const ValueKey('bedtimeEnabledSwitch'))).value, isTrue);
    expect(find.textContaining('21:00'), findsOneWidget);
  });

  test('S1 schoolHoursEnabled parses, defaults to on, and round-trips; the days are kept either way', () {
    expect(ScreenTimeRule.fromJson(const {}).schoolHoursEnabled, isTrue);
    final off = ScreenTimeRule.fromJson(const {
      'schoolHoursEnabled': false,
      'schoolHours': {'start': '08:00', 'end': '15:00', 'days': [1, 2, 3, 4, 5]},
    });
    expect(off.schoolHoursEnabled, isFalse);
    expect(off.schoolDays, [1, 2, 3, 4, 5]);
    expect(off.toJson()['schoolHoursEnabled'], isFalse);
    expect((off.toJson()['schoolHours'] as Map)['days'], [1, 2, 3, 4, 5]);
  });

  /// What the API now gives a parent for a brand-new child (`DEFAULT_RULESET`): both routines off, Mon–Fri
  /// school days, 180 / 300 minute limits.
  Map<String, dynamic> newChildRules() {
    final r = ruleSetPayload('child-1');
    r['screenTime'] = {
      'dailyLimitMinutes': 180,
      'weekendLimitMinutes': 300,
      'bedtimeStart': '21:00',
      'bedtimeEnd': '07:00',
      'bedtimeEnabled': false,
      'schoolHoursEnabled': false,
      'schoolHours': {'start': '08:00', 'end': '15:00', 'days': [1, 2, 3, 4, 5]},
    };
    return r;
  }

  Future<FakeApiClient> pumpNewChild(WidgetTester tester, DateTime today) async {
    tester.view.physicalSize = const Size(1080, 6000);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => newChildRules(),
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => today),
      ],
      child: localizedTestApp(Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: const RulesEditorScreen(childId: 'child-1'),
        ),
      )),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  testWidgets('S2 a new child on a weekday: the Daily limit is today\'s, Mon–Fri stay selected, both routines off',
      (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    // Monday 8 Dec 2025.
    await pumpNewChild(tester, DateTime(2025, 12, 8, 9));
    await openRule(tester, RulesSection.limits);

    expect(
      find.text(l10n.screenTimeTodayBadge(l10n.weekdayMon, l10n.screenTimeLimitDaily, formatLimitDuration(l10n, 180))),
      findsOneWidget,
    );
    // The Weekend limit does not claim the whole week.
    expect(
      find.text(l10n.screenTimeTodayBadge(l10n.weekdayMon, l10n.screenTimeLimitWeekend, formatLimitDuration(l10n, 300))),
      findsNothing,
    );
    final chips = tester.widgetList<FilterChip>(find.byType(FilterChip)).toList();
    expect([for (var i = 0; i < 7; i++) chips[i].selected], [true, true, true, true, true, false, false]);

    await backToRules(tester);

    expect(tester.widget<Switch>(find.byKey(const ValueKey('bedtimeEnabledSwitch'))).value, isFalse);
    expect(tester.widget<Switch>(find.byKey(const ValueKey('schoolHoursEnabledSwitch'))).value, isFalse);
    // Neither routine's times are offered while it is off.
    expect(find.textContaining('21:00'), findsNothing);
    expect(find.textContaining('08:00'), findsNothing);
  });

  testWidgets('S3 a new child on a Saturday: the Weekend limit is today\'s', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await pumpNewChild(tester, DateTime(2025, 12, 6, 9));
    await openRule(tester, RulesSection.limits);
    expect(
      find.text(l10n.screenTimeTodayBadge(l10n.weekdaySat, l10n.screenTimeLimitWeekend, formatLimitDuration(l10n, 300))),
      findsOneWidget,
    );
  });

  testWidgets('S4 turning School hours on shows its times and saves only the switch', (tester) async {
    final api = await pumpNewChild(tester, DateTime(2025, 12, 8, 9));

    final sw = find.byKey(const ValueKey('schoolHoursEnabledSwitch'));
    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(sw).value, isTrue);
    expect(find.textContaining('08:00'), findsOneWidget);
    expect(find.textContaining('15:00'), findsOneWidget);
    // Bedtime is left as it was.
    expect(tester.widget<Switch>(find.byKey(const ValueKey('bedtimeEnabledSwitch'))).value, isFalse);

    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    final patch = api.calls('PATCH', '/v1/rules/child-1');
    expect(patch, hasLength(1));
    expect(patch.single.data, {
      'screenTime': {'schoolHoursEnabled': true},
      'expectedRulesVersion': 1,
    });
  });

  testWidgets('S5 editing a limit keeps both switches off in the draft', (tester) async {
    final api = await pumpNewChild(tester, DateTime(2025, 12, 8, 9));
    await openRule(tester, RulesSection.limits);
    tester.widget<Slider>(find.byType(Slider).first).onChanged!(120);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save').first);
    await tester.pumpAndSettle();
    final screenTime = api.calls('PATCH', '/v1/rules/child-1').single.body['screenTime'] as Map;
    expect(screenTime['dailyLimitMinutes'], 120);
    expect(screenTime.containsKey('schoolHoursEnabled'), isFalse);
    expect(screenTime.containsKey('bedtimeEnabled'), isFalse);
  });

  testWidgets('B5 the time rows follow the device 12/24-hour clock, on and off', (tester) async {
    // #1613: the tile shows the time in the phone's clock, so the same rules read differently on a
    // 24-hour phone (21:00) and a 12-hour one (9:00 PM, never broken before PM). Hidden while Bedtime is off on both.
    await pump(tester, bedtimeOn: true, use24Hour: true);
    expect(find.textContaining('21:00'), findsOneWidget);
    expect(find.textContaining('9:00\u00A0PM'), findsNothing);

    await pump(tester, bedtimeOn: false, use24Hour: false);
    expect(find.textContaining('9:00\u00A0PM'), findsNothing);
    expect(find.textContaining('21:00'), findsNothing);

    await pump(tester, bedtimeOn: true, use24Hour: false);
    expect(find.textContaining('9:00\u00A0PM'), findsOneWidget);
    expect(find.textContaining('21:00'), findsNothing);
  });

  group('S6 a routine that is off holds nothing shut and is not named', () {
    final newChild = RuleSet.fromJson(newChildRules());
    final mondayAt10 = DateTime(2026, 11, 9, 10);
    final mondayAt22 = DateTime(2026, 11, 9, 22);

    test('activeWindowFor', () {
      expect(activeWindowFor(packageId: 'com.example.meet', rules: newChild, now: mondayAt10), isNull);
      expect(activeWindowFor(packageId: 'com.example.meet', rules: newChild, now: mondayAt22), isNull);
      // The same rules with both routines on name them, as before.
      final on = newChild.copyWith(
        screenTime: const ScreenTimeRule(dailyLimitMinutes: 180, weekendLimitMinutes: 300),
      );
      expect(activeWindowFor(packageId: 'com.example.meet', rules: on, now: mondayAt10)?.kind, WindowKind.school);
      expect(activeWindowFor(packageId: 'com.example.meet', rules: on, now: mondayAt22)?.kind, WindowKind.bedtime);
    });

    test('the home tile state', () {
      final l10n = lookupAppLocalizations(const Locale('en'));
      String label(DateTime now) => resolveHomeChildStateLabel(
            l10n: l10n,
            pausedOrLocked: false,
            rules: newChild,
            now: now,
            utcOffsetMinutes: null,
          );
      expect(label(mondayAt10), l10n.homeStateFreeTime);
      expect(label(mondayAt22), l10n.homeStateFreeTime);
    });
  });
}
