import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'rules_sections.dart';
import 'spoken_controls.dart';

/// The Edit rules list: every rule on one page with its current setting, one draft and one Save.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Map<String, dynamic> payload({
    int daily = 120,
    int weekend = 240,
    bool bedtime = true,
    bool school = true,
    List<int> days = const [1, 2, 3, 4, 5],
    List<String> blocked = const ['pornography', 'gambling', 'violence'],
    bool safeSearch = true,
    List<Map<String, dynamic>> appRules = const [],
    List<String> always = const [],
    List<Map<String, dynamic>> routines = const [],
  }) =>
      {
        ...ruleSetPayload('child-1'),
        'screenTime': {
          'dailyLimitMinutes': daily,
          'weekendLimitMinutes': weekend,
          'bedtimeStart': '21:00',
          'bedtimeEnd': '07:00',
          'bedtimeEnabled': bedtime,
          'schoolHoursEnabled': school,
          'schoolHours': {'start': '08:00', 'end': '15:00', 'days': days},
        },
        'webFilter': {
          'blockedCategories': blocked,
          'allowedDomains': <String>[],
          'blockedDomains': <String>[],
          'safeSearchEnforced': safeSearch,
          'youtubeRestrictedMode': 'strict',
        },
        'appRules': appRules,
        'alwaysAllowedApps': always,
        'routines': routines,
      };

  Map<String, dynamic> appRule(String id, String action) => {
        'packageId': id,
        'appName': id,
        'action': action,
        if (action == 'time_limit') 'dailyLimitMinutes': 45,
      };

  Map<String, dynamic> routine(String name, String start, String end) =>
      {'id': name, 'name': name, 'startTime': start, 'endTime': end, 'days': [1, 2]};

  Future<FakeApiClient> pump(
    WidgetTester tester,
    Map<String, dynamic> rules, {
    Locale locale = const Locale('en'),
    double width = 390,
    double textScale = 1,
    bool dark = false,
    RulesSection? initialSection,
    bool pushed = false,
    double height = 844,
    bool use24 = true,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules,
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
    });
    final screen = RulesEditorScreen(childId: 'child-1', initialSection: initialSection);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            alwaysUse24HourFormat: use24,
          ),
          child: RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
        ),
        home: pushed
            ? Builder(
                builder: (context) => TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => screen)),
                  child: const Text('open editor'),
                ),
              )
            : screen,
      ),
    ));
    if (pushed) await tester.tap(find.text('open editor'));
    await tester.pumpAndSettle();
    return api;
  }

  List<String> linesOf(WidgetTester tester, RulesSection section) => [
        for (final t in tester.widgetList<Text>(
          find.descendant(of: find.byKey(ValueKey('rulesRow-${section.name}')), matching: find.byType(Text)),
        ))
          t.data!.replaceAll(RegExp('[\u2066-\u2069]'), ''),
      ];

  final full = payload(
    appRules: [
      appRule('com.a', 'block'),
      appRule('com.b', 'time_limit'),
      appRule('com.c', 'time_limit'),
      appRule('com.d', 'allow'),
    ],
    always: ['com.e', 'com.f'],
    routines: [routine('Homework', '17:00', '19:00')],
  );

  testWidgets('every rule shows its name and its current setting', (tester) async {
    await pump(tester, full);
    expect(linesOf(tester, RulesSection.limits), ['Daily limit', 'Mon–Fri: 2 hours', 'Sat–Sun: 4 hours']);
    expect(linesOf(tester, RulesSection.bedtime), ['Bedtime', '21:00 to 07:00']);
    expect(linesOf(tester, RulesSection.schoolHours), ['School hours', 'Mon–Fri, 08:00 to 15:00']);
    expect(linesOf(tester, RulesSection.webFilter), ['Web filter', '3 categories blocked', 'SafeSearch on']);
    expect(linesOf(tester, RulesSection.apps),
        ['Apps', '1 app blocked', '2 apps with a time limit', '2 apps always allowed']);
    expect(linesOf(tester, RulesSection.routines), ['Routines', 'Homework, 17:00 to 19:00']);
  });

  testWidgets('empty and off settings say so, and "no limit" is never a 24 hour number', (tester) async {
    await pump(
      tester,
      payload(daily: 1440, bedtime: false, school: false, blocked: const [], safeSearch: false),
    );
    expect(linesOf(tester, RulesSection.limits), ['Daily limit', 'Mon–Fri: No limit', 'Sat–Sun: 4 hours']);
    expect(linesOf(tester, RulesSection.bedtime), ['Bedtime', 'Off']);
    expect(linesOf(tester, RulesSection.schoolHours), ['School hours', 'Off']);
    expect(linesOf(tester, RulesSection.webFilter), ['Web filter', 'No categories blocked', 'SafeSearch off']);
    expect(linesOf(tester, RulesSection.apps), ['Apps', 'No apps blocked or limited']);
    expect(linesOf(tester, RulesSection.routines), ['Routines', 'No routines yet']);
  });

  testWidgets('a limit that covers no day is left out, and school hours without a day say so', (tester) async {
    await pump(tester, payload(days: const []));
    expect(linesOf(tester, RulesSection.limits), ['Daily limit', 'Mon–Sun: 4 hours']);
    expect(linesOf(tester, RulesSection.schoolHours), ['School hours', 'No school days chosen']);
  });

  testWidgets('more than two routines name two and count the rest', (tester) async {
    await pump(
      tester,
      payload(routines: [
        routine('Homework', '17:00', '19:00'),
        routine('Dinner', '19:00', '20:00'),
        routine('Reading', '20:00', '20:30'),
      ]),
    );
    expect(linesOf(tester, RulesSection.routines),
        ['Routines', 'Homework, 17:00 to 19:00', 'Dinner, 19:00 to 20:00', '1 more']);
  });

  testWidgets('edits made in different rules stay in one draft and are saved together', (tester) async {
    final api = await pump(tester, full);
    await tester.tap(find.byKey(const ValueKey('bedtimeEnabledSwitch')));
    await tester.pumpAndSettle();
    expect(linesOf(tester, RulesSection.bedtime), ['Bedtime', 'Off']);

    await openRule(tester, RulesSection.limits);
    expect(find.widgetWithText(AppBar, 'Daily limit'), findsOneWidget);
    tester.widget<Slider>(find.byType(Slider).first).onChanged!(180);
    await tester.pumpAndSettle();
    await backToRules(tester);
    expect(find.byKey(const ValueKey('rules-discard-dialog')), findsNothing);
    expect(linesOf(tester, RulesSection.limits), contains('Mon–Fri: 3 hours'));
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);

    await tester.tap(find.byKey(const ValueKey('rules-save-button')));
    await tester.pumpAndSettle();
    expect(api.calls('PATCH', '/v1/rules/child-1').single.data, {
      'screenTime': {'dailyLimitMinutes': 180, 'bedtimeEnabled': false},
      'expectedRulesVersion': 1,
    });
  });

  testWidgets('school days can be changed from the Daily limit page, and both limits follow', (tester) async {
    await pump(tester, full);
    await openRule(tester, RulesSection.limits);
    await tester.scrollUntilVisible(find.byType(FilterChip).first, 100, scrollable: find.byType(Scrollable).first);
    await tester.tap(find.widgetWithText(FilterChip, 'Fri'));
    await tester.pumpAndSettle();
    await backToRules(tester);
    expect(linesOf(tester, RulesSection.limits), ['Daily limit', 'Mon–Thu: 2 hours', 'Fri–Sun: 4 hours']);
  });

  testWidgets('a rule opened by a link goes back to where the parent came from', (tester) async {
    await pump(tester, full, initialSection: RulesSection.apps, pushed: true);
    expect(find.byKey(const ValueKey('appsRulesList')), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('open editor'), findsOneWidget);
  });

  for (final (language, days, words) in const [
    ('ar', [1, 2, 3], 'من الاثنين إلى الأربعاء'),
    ('ar', [1, 3], 'الاثنين والأربعاء'),
    ('en', [1, 2, 3], 'Mon–Wed'),
    ('en', [1, 3], 'Mon, Wed'),
  ]) {
    testWidgets('a routine names its days as a range or a list ($language $days)', (tester) async {
      final homework = {...routine('Homework', '17:00', '19:00'), 'days': days};
      await pump(tester, payload(routines: [homework]),
          locale: Locale(language), initialSection: RulesSection.routines);
      final line = tester.widget<ListTile>(find.widgetWithText(ListTile, 'Homework')).subtitle! as Text;
      expect(line.data!.replaceAll(RegExp('[\u2066-\u2069]'), ''), endsWith(' · $words'));
    });
  }

  for (final (use24, from, to) in const [(false, '5:00 PM', '7:00 PM'), (true, '17:00', '19:00')]) {
    testWidgets('a routine shows its times in the phone\'s clock on every page, 24-hour phone: $use24', (tester) async {
      String plain(Finder text) => (tester.widget<Text>(text).data!)
          .replaceAll(RegExp('[\u2066-\u2069]'), '')
          .replaceAll('\u00A0', ' ');
      Finder textWith(String part) => find.byWidgetPredicate(
          (w) => w is Text && (w.data ?? '').replaceAll('\u00A0', ' ').contains(part));
      final api = await pump(tester, payload(routines: [routine('Homework', '17:00', '19:00')]), use24: use24);
      expect(linesOf(tester, RulesSection.routines).last.replaceAll('\u00A0', ' '), 'Homework, $from to $to');
      await openRule(tester, RulesSection.routines);
      expect(plain(textWith(from)), '$from to $to · Mon–Tue');
      await tester.tap(find.text('Homework'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      expect(plain(find.descendant(of: dialog, matching: textWith(from))), 'Start $from');
      expect(plain(find.descendant(of: dialog, matching: textWith(to))), 'End $to');
      // Shown in the phone's clock, saved as the server keeps it.
      await tester.tap(find.descendant(of: dialog, matching: find.text('Wed')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: dialog, matching: find.byType(FilledButton)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save').first);
      await tester.pumpAndSettle();
      final saved = (api.calls('PATCH', '/v1/rules/child-1').single.body['routines'] as List).single as Map;
      expect((saved['startTime'], saved['endTime']), ('17:00', '19:00'));
    });
  }

  testWidgets('the row and its switch are two separate, named controls', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, full);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('bedtimeEnabledSwitch'))),
      isSemantics(label: 'Bedtime', hasToggledState: true, isToggled: true, hasTapAction: true),
    );
    expect(find.bySemanticsLabel(RegExp('^Bedtime\n\u2068?21:00\u2069? to \u2068?07:00\u2069?\$')), findsOneWidget);
    semantics.dispose();
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final (width, scale, dark) in [(390.0, 1.0, false), (320.0, 2.0, true)]) {
      testWidgets('frame ${locale.languageCode} ${width.toInt()} x$scale', (tester) async {
        debugDisableShadows = false;
        try {
          await pump(tester, full, locale: locale, width: width, textScale: scale, dark: dark);
          final name = '${locale.languageCode}-${width.toInt()}';
          await maybeCaptureFrame(tester, 'rules-list-$name.png');
          for (final section in RulesSection.values) {
            await openRule(tester, section);
            expect(tester.takeException(), isNull, reason: section.name);
            if (section == RulesSection.limits) await maybeCaptureFrame(tester, 'rules-limit-$name.png');
            await backToRules(tester);
            expect(tester.takeException(), isNull, reason: 'list after ${section.name}');
          }
        } finally {
          debugDisableShadows = true;
        }
      });
    }
  }

  for (final section in [null, ...RulesSection.values]) {
    testWidgets('a screen reader can use every control: ${section?.name ?? 'the list'}', (tester) async {
      final handle = tester.ensureSemantics();
      await pump(
        tester,
        payload(
          appRules: [appRule('com.a', 'block'), appRule('com.b', 'time_limit')],
          always: ['com.c'],
          routines: [routine('Homework', '16:00', '18:00')],
        ),
        initialSection: section,
        height: 2400,
      );
      expect(unusableControls(tester, minSize: 48), isEmpty);
      if (section == RulesSection.routines) {
        expect(find.byTooltip('Remove Homework'), findsOneWidget);
        await tester.tap(find.text('Homework'));
        await tester.pumpAndSettle();
        expect(unusableControls(tester, minSize: 48), isEmpty, reason: 'the routine itself');
      }
      handle.dispose();
    });
  }
}
