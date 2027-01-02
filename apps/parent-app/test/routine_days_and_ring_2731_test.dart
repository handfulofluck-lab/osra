import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/features/rules/rules_overview_list.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #2731: a routine can't be saved without a name or a day, and an old one without a day says that it
/// doesn't run. #2732: the whole circle of today's screen time is visible on the card.
///
/// With `OSRA_FRAME_DIR` set the same rows also write the pictures for the Bureaus.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> routine(List<int> days) => {
        'id': 'r1',
        'name': 'Homework',
        'startTime': '17:00',
        'endTime': '19:00',
        'days': days,
        'blockedApps': ['com.game'],
        'allowedApps': <String>[],
      };

  Future<FakeApiClient> pump(
    WidgetTester tester,
    Widget screen, {
    Map<String, dynamic>? rules,
    Map<String, dynamic>? family,
    String language = 'en',
    bool dark = false,
    double width = 390,
    double height = 844,
    double text = 1,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(familyMe: family),
      'GET /v1/rules/child-1': (_) => rules ?? ruleSetPayload('child-1'),
      'PATCH /v1/rules/child-1': (_) => {'ok': true},
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': const []},
    });
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => DateTime.utc(2026, 12, 11, 12)),
      ],
      child: MaterialApp(
        locale: Locale(language),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text), alwaysUse24HourFormat: true),
          child: RepaintBoundary(key: const ValueKey('frameRoot'), child: child),
        ),
        home: screen,
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  const editor = RulesEditorScreen(childId: 'child-1', initialSection: RulesSection.routines);

  AppLocalizations words(WidgetTester tester) => AppLocalizations.of(tester.element(find.byType(Scaffold).first));

  Finder inDialog(Finder f) => find.descendant(of: find.byType(AlertDialog), matching: f);

  Future<void> openNew(WidgetTester tester) async {
    await tester.tap(find.text(words(tester).addRoutine));
    await tester.pumpAndSettle();
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(inDialog(find.text(words(tester).save)));
    await tester.pumpAndSettle();
  }

  testWidgets('a routine without a day stays in the window and says what is missing', (tester) async {
    await pump(tester, editor);
    final l10n = words(tester);
    await openNew(tester);
    expect(find.text(l10n.routineDaysRequired), findsNothing, reason: 'nothing is red before Save');
    expect(find.text(l10n.routineNameRequired), findsNothing);

    await tester.enterText(inDialog(find.byType(TextField)), 'Homework');
    await save(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(l10n.routineDaysRequired), findsOneWidget);
    expect(find.text(l10n.routineNameRequired), findsNothing);

    await tester.tap(inDialog(find.text(l10n.weekdayShort(6))));
    await tester.pumpAndSettle();
    expect(find.text(l10n.routineDaysRequired), findsNothing, reason: 'gone as soon as a day is chosen');
    await save(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.textContaining(l10n.weekdayShort(6)), findsOneWidget);
    expect(find.textContaining(l10n.routineNoDays), findsNothing);
  });

  testWidgets('a routine without a name says so, and only blanks are no name', (tester) async {
    await pump(tester, editor);
    final l10n = words(tester);
    await openNew(tester);
    await tester.tap(inDialog(find.text(l10n.weekdayShort(1))));
    await tester.enterText(inDialog(find.byType(TextField)), '   ');
    await save(tester);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text(l10n.routineNameRequired), findsOneWidget);
    expect(find.text(l10n.routineDaysRequired), findsNothing);
    await tester.enterText(inDialog(find.byType(TextField)), 'Homework');
    await tester.pumpAndSettle();
    expect(find.text(l10n.routineNameRequired), findsNothing);
    await save(tester);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('an old routine without a day says that it does not run, and can be repaired', (tester) async {
    await pump(tester, editor, rules: {...ruleSetPayload('child-1'), 'routines': [routine(const [])]});
    final l10n = words(tester);
    expect(find.textContaining(l10n.routineNoDays), findsOneWidget);
    // Grey like every other line, a parent would believe that the routine protects the child.
    final line = tester.widget<Text>(find.textContaining(l10n.routineNoDays)).textSpan! as TextSpan;
    expect((line.children!.single as TextSpan).text, l10n.routineNoDays);
    expect((line.children!.single as TextSpan).style?.color, tester.element(find.byType(ListView).last).tokens.warn);
    await tester.tap(find.text('Homework'));
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.text(l10n.weekdayShort(5))));
    await tester.pumpAndSettle();
    await save(tester);
    expect(find.textContaining(l10n.routineNoDays), findsNothing);
    expect(find.textContaining(l10n.weekdayShort(5)), findsOneWidget);
  });

  testWidgets('the repaired routine is sent with "Save" on the page, and stands there when it is opened again', (tester) async {
    final stored = {...ruleSetPayload('child-1'), 'routines': [routine(const [])]};
    final api = await pump(tester, editor, rules: stored);
    final l10n = words(tester);
    await tester.tap(find.text('Homework'));
    await tester.pumpAndSettle();
    await tester.tap(inDialog(find.text(l10n.weekdayShort(5))));
    await tester.pumpAndSettle();
    await save(tester);
    expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    await tester.tap(find.text(l10n.save));
    await tester.pumpAndSettle();
    final sent = (api.calls('PATCH', '/v1/rules/child-1').single.data as Map)['routines'] as List;
    expect(sent.single, containsPair('days', [5]));

    await pump(tester, editor, rules: {...stored, 'routines': sent});
    expect(find.textContaining(l10n.routineNoDays), findsNothing);
    expect(find.textContaining(l10n.weekdayShort(5)), findsOneWidget);
  });

  testWidgets('the list of all rules says it too, instead of the times', (tester) async {
    for (final days in const [<int>[], [6]]) {
      await pump(
        tester,
        const RulesEditorScreen(childId: 'child-1'),
        rules: {...ruleSetPayload('child-1'), 'routines': [routine(days)]},
        height: 2000,
      );
      final row = find.byKey(const ValueKey('rulesRow-routines'));
      final l10n = words(tester);
      expect(find.descendant(of: row, matching: find.textContaining(l10n.routineNoDays)),
          days.isEmpty ? findsOneWidget : findsNothing);
      expect(find.descendant(of: row, matching: find.textContaining('17:00')),
          days.isEmpty ? findsNothing : findsOneWidget);
    }
  });

  Map<String, dynamic> usedToday(int minutes) {
    final me = familyMeTwoChildren();
    me['children'] = [
      for (final child in me['children'] as List) {...(child as Map<String, dynamic>), 'screenTimeTodayMinutes': minutes},
    ];
    return me;
  }

  Map<String, dynamic> limit(int minutes) {
    final r = ruleSetPayload('child-1');
    r['screenTime'] = {
      ...(r['screenTime'] as Map<String, dynamic>),
      'dailyLimitMinutes': minutes,
      'weekendLimitMinutes': minutes,
    };
    return r;
  }

  double contrast(Color a, Color b) {
    final x = a.computeLuminance(), y = b.computeLuminance();
    return ((x > y ? x : y) + 0.05) / ((x > y ? y : x) + 0.05);
  }

  for (final dark in const [false, true]) {
    testWidgets('the whole circle stands out from the card, ${dark ? 'dark' : 'light'}', (tester) async {
      for (final used in const [0, 1, 50, 100, 130]) {
        await pump(tester, const ScreenTimeScreen(childId: 'child-1'),
            rules: limit(100), family: usedToday(used), dark: dark, height: 1600);
        final track = tester.widget<CircularProgressIndicator>(find.byKey(const ValueKey('screenTimeRingTrack')));
        final context = tester.element(find.byKey(const ValueKey('screenTimeRing')));
        final theme = Theme.of(context);
        final card = tester
            .widget<Material>(find
                .descendant(of: find.byKey(const ValueKey('screenTimeToday')), matching: find.byType(Material))
                .first)
            .color!;
        expect(track.value, 1);
        expect(contrast(Color.alphaBlend(track.color!, card), card), greaterThanOrEqualTo(3));
        final usedPart = find.byKey(const ValueKey('screenTimeRingUsed'));
        if (used == 0) {
          expect(usedPart, findsNothing, reason: 'a round end at 0 minutes would show a dot');
          continue;
        }
        final part = tester.widget<CircularProgressIndicator>(usedPart);
        expect(part.value, closeTo((used / 100).clamp(0, 1), 0.001));
        expect(part.strokeCap, StrokeCap.round);
        expect(part.strokeWidth, greaterThan(track.strokeWidth!));
        expect(part.color, used > 100 ? theme.colorScheme.error : theme.colorScheme.primary);
        expect(contrast(part.color!, card), greaterThanOrEqualTo(3));
      }
    });
  }

  for (final language in const ['en', 'ar']) {
    for (final dark in const [false, true]) {
      for (final narrow in const [false, true]) {
        final name = '$language-${dark ? 'dark' : 'light'}-${narrow ? '320-200' : '390'}';
        testWidgets('frames $name', (tester) async {
          final width = narrow ? 320.0 : 390.0;
          final text = narrow ? 2.0 : 1.0;
          await pump(tester, editor, language: language, dark: dark, width: width, text: text);
          await tester.scrollUntilVisible(find.text(words(tester).addRoutine), 200,
              scrollable: find.byType(Scrollable).last);
          await openNew(tester);
          await save(tester);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'routine-missing-$name.png');

          await pump(tester, editor,
              rules: {...ruleSetPayload('child-1'), 'routines': [routine(const []), {...routine(const [6]), 'id': 'r2'}]},
              language: language, dark: dark, width: width, text: text);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'routine-old-$name.png');

          for (final used in const [1, 50, 100, 130]) {
            await pump(tester, const ScreenTimeScreen(childId: 'child-1'),
                rules: limit(100), family: usedToday(used), language: language, dark: dark, width: width, text: text);
            expect(tester.takeException(), isNull);
            await maybeCaptureFrame(tester, 'ring-$used-$name.png');
          }
        });
      }
    }
  }
}
