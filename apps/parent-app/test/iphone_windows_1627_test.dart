import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/onboarding/setup_routine_screen.dart';
import 'package:familyshield_parent/features/rules/iphone_window.dart';
import 'package:familyshield_parent/features/rules/rules_editor_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #1627: school hours and routines block an iPhone only after the parent's yes. Mutants: the switch on by itself for
/// rules saved earlier; the switch missing for an iPhone or shown for a child with only Android; a time iOS refuses
/// sent anyway; the answer lost when something else in the routine changes.
/// No word of [sentence] runs over the end of a line.
void expectNoBrokenWord(WidgetTester tester, String sentence) {
  final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(sentence).last, matching: find.byType(RichText)));
  for (final word in RegExp(r'\S+').allMatches(sentence)) {
    final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: word.start, extentOffset: word.end));
    final middles = [for (final b in boxes) (b.top + b.bottom) / 2]..sort();
    expect(middles.last - middles.first, lessThan(10), reason: 'broken: ${word[0]}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final en = lookupAppLocalizations(const Locale('en'));
  const school = ValueKey('schoolHoursEnabledSwitch');
  const schoolIphone = ValueKey('schoolHoursIphoneSwitch');
  const setupIphone = ValueKey('setupRoutineSchoolIphoneSwitch');
  const routineIphone = ValueKey('routineIphoneSwitch');

  Map<String, dynamic> noDevices() => {...familyMeTwoChildren(), 'devices': <dynamic>[]};

  final families = <String, Map<String, dynamic> Function()>{
    'iphone': () => familyMeTwoChildren(alexPlatform: 'ios', alexModel: 'iPhone 13'),
    'both': familyMeMixedDevices,
    'android': familyMeTwoChildren,
    'none': noDevices,
  };

  Future<FakeApiClient> pump(
    WidgetTester tester,
    String family, {
    Widget screen = const RulesEditorScreen(childId: 'child-1'),
    Map<String, dynamic> screenTime = const {},
    Map<String, dynamic> routine = const {},
    Locale locale = const Locale('en'),
    Size size = const Size(390, 4000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final rules = ruleSetPayload('child-1');
    rules['screenTime'] = {...rules['screenTime'] as Map, 'schoolHoursEnabled': true, ...screenTime};
    rules['routines'] = [
      {...(rules['routines'] as List).first as Map, ...routine},
    ];
    final api = FakeApiClient({
      ...standardRoutes(familyMe: families[family]!()),
      'GET /v1/rules/child-1': (_) => rules,
    });
    final rtl = const ['ar', 'ur'].contains(locale.languageCode);
    await tester.pumpWidget(RepaintBoundary(
      key: const ValueKey('frameRoot'),
      child: ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: localizedTestApp(
          screen,
          locale: locale,
          textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
          theme: withFrameFonts(AppTheme.light),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  bool isOn(WidgetTester tester, Key key) => tester
      .widget<SwitchListTile>(find.descendant(
          of: find.byKey(key), matching: find.byType(SwitchListTile), matchRoot: true))
      .value;

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> openRoutines(WidgetTester tester, AppLocalizations l10n) =>
      tap(tester, find.descendant(of: find.byType(TabBar), matching: find.text(l10n.tabRoutines)));

  Future<void> saveDialog(WidgetTester tester) =>
      tap(tester, find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));

  Map<dynamic, dynamic> sent(FakeApiClient api) => api.calls('PATCH', '/v1/rules/child-1').single.data as Map;

  test('iOS takes no window shorter than 15 minutes', () {
    TimeOfDay t(int h, int m) => TimeOfDay(hour: h, minute: m);
    expect(iphoneWindowTooShort(t(8, 0), t(8, 14)), isTrue);
    expect(iphoneWindowTooShort(t(8, 0), t(8, 15)), isFalse);
    expect(iphoneWindowTooShort(t(8, 0), t(8, 0)), isTrue);
    expect(iphoneWindowTooShort(t(23, 55), t(0, 5)), isTrue);
    expect(iphoneWindowTooShort(t(22, 0), t(2, 0)), isFalse);
  });

  test('the home tile names only what holds the child\'s iPhone', () {
    RuleSet rules({bool school = false, bool? routine}) {
      final json = ruleSetPayload('child-1');
      json['screenTime'] = {...json['screenTime'] as Map, 'schoolHoursEnabled': true, 'schoolHoursOnIphone': school};
      json['routines'] = [
        {...(json['routines'] as List).first as Map, 'blocksIphone': routine},
      ];
      return RuleSet.fromJson(json);
    }

    String label(RuleSet rules, int hour, {bool iphoneOnly = true}) => resolveHomeChildStateLabel(
          l10n: en,
          pausedOrLocked: false,
          rules: rules,
          now: DateTime.utc(2026, 11, 2, hour), // a Monday
          utcOffsetMinutes: 0,
          iphoneOnly: iphoneOnly,
        );

    expect(label(rules(), 10), en.homeStateFreeTime);
    expect(label(rules(school: true), 10), en.homeStateAtSchool);
    expect(label(rules(), 10, iphoneOnly: false), en.homeStateAtSchool);
    expect(label(rules(), 18), en.homeStateFreeTime);
    expect(label(rules(routine: true), 18), en.homeStateHomework);
    expect(label(rules(), 18, iphoneOnly: false), en.homeStateHomework);
  });

  group('school hours', () {
    testWidgets('already on: the iPhone switch is off until the parent turns it on', (tester) async {
      final api = await pump(tester, 'iphone');
      expect(isOn(tester, schoolIphone), isFalse);
      expect(find.text(en.schoolHoursIphoneOff), findsOneWidget);

      await tap(tester, find.byKey(schoolIphone));
      expect(find.text(en.schoolHoursIphoneOn), findsOneWidget);
      await tap(tester, find.text(en.save));
      expect(sent(api), {
        'screenTime': {'schoolHoursOnIphone': true},
      });
    });

    testWidgets('turned on now: the iPhone switch comes on with it, and goes with it', (tester) async {
      final api = await pump(tester, 'both', screenTime: {'schoolHoursEnabled': false});
      expect(find.byKey(schoolIphone), findsNothing);
      await tap(tester, find.byKey(school));
      expect(isOn(tester, schoolIphone), isTrue);
      await tap(tester, find.text(en.save));
      expect(sent(api), {
        'screenTime': {'schoolHoursEnabled': true, 'schoolHoursOnIphone': true},
      });
    });

    testWidgets('only Android: no switch and no yes', (tester) async {
      final api = await pump(tester, 'android', screenTime: {'schoolHoursEnabled': false});
      await tap(tester, find.byKey(school));
      expect(find.byKey(schoolIphone), findsNothing);
      await tap(tester, find.text(en.save));
      expect(sent(api), {
        'screenTime': {'schoolHoursEnabled': true},
      });
    });

    testWidgets('a time that iOS refuses is not saved', (tester) async {
      final api = await pump(tester, 'iphone', screenTime: {
        'schoolHours': {'start': '08:00', 'end': '08:10', 'days': [1]},
      });
      await tap(tester, find.byKey(schoolIphone));
      await tap(tester, find.text(en.save));
      expect(find.text(en.iphoneWindowTooShort), findsNWidgets(2), reason: 'under the switch and above Save');
      expect(api.calls('PATCH', '/v1/rules/child-1'), isEmpty);
    });

    testWidgets('setup, before a phone is paired: the parent sees and decides it', (tester) async {
      final api = await pump(tester, 'none', screen: const SetupRoutineScreen(childId: 'child-1', wizard: false));
      expect(find.byKey(setupIphone), findsNothing);
      await tap(tester, find.byKey(const ValueKey('setupRoutineSchoolSwitch')));
      expect(isOn(tester, setupIphone), isTrue);
      expect(find.text(en.schoolHoursIphoneOn), findsOneWidget);
      await tap(tester, find.byKey(const ValueKey('setupRoutineContinue')));
      expect((sent(api)['screenTime'] as Map)['schoolHoursOnIphone'], isTrue);
    });
  });

  group('routines', () {
    testWidgets('a new one for a child with only an iPhone blocks it, and offers no app lists', (tester) async {
      final api = await pump(tester, 'iphone');
      await openRoutines(tester, en);
      await tap(tester, find.text(en.addRoutine));
      expect(isOn(tester, routineIphone), isTrue);
      expect(find.text(en.routineIphoneOn), findsOneWidget);
      expect(find.byKey(const ValueKey('routineBlocked-pick')), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Reading');
      await saveDialog(tester);
      await tap(tester, find.text(en.save));
      expect(((sent(api)['routines'] as List).last as Map)['blocksIphone'], isTrue);
    });

    testWidgets('a new one beside an Android device leaves the iPhone alone until asked', (tester) async {
      await pump(tester, 'both');
      await openRoutines(tester, en);
      await tap(tester, find.text(en.addRoutine));
      expect(isOn(tester, routineIphone), isFalse);
      expect(find.text(en.routineIphoneOff), findsOneWidget);
      expect(find.byKey(const ValueKey('routineBlocked-pick')), findsOneWidget);
    });

    testWidgets('a saved one shows what it does today, and keeps its apps', (tester) async {
      final api = await pump(tester, 'iphone');
      await openRoutines(tester, en);
      await tap(tester, find.text('Homework'));
      expect(isOn(tester, routineIphone), isFalse);
      await tap(tester, find.byKey(routineIphone));
      await saveDialog(tester);
      await tap(tester, find.text(en.save));
      final routine = (sent(api)['routines'] as List).single as Map;
      expect(routine['blocksIphone'], isTrue);
      expect(routine['blockedApps'], ['com.example.game']);
    });

    testWidgets('a saved one with an always-allowed app blocks everything already', (tester) async {
      await pump(tester, 'both', routine: {'blockedApps': <String>[], 'allowedApps': ['com.example.reader']});
      await openRoutines(tester, en);
      await tap(tester, find.text('Homework'));
      expect(isOn(tester, routineIphone), isTrue);
    });

    testWidgets('only Android: no switch, and a saved answer stays', (tester) async {
      final api = await pump(tester, 'android', routine: {'blocksIphone': true});
      await openRoutines(tester, en);
      await tap(tester, find.text('Homework'));
      expect(find.byKey(routineIphone), findsNothing);
      await tester.enterText(find.byType(TextField).first, 'Study');
      await saveDialog(tester);
      await tap(tester, find.text(en.save));
      expect(((sent(api)['routines'] as List).single as Map)['blocksIphone'], isTrue);
    });

    testWidgets('a time that iOS refuses is not saved', (tester) async {
      await pump(tester, 'iphone', routine: {'endTime': '17:10', 'blocksIphone': true});
      await openRoutines(tester, en);
      await tap(tester, find.text('Homework'));
      expect(find.text(en.iphoneWindowTooShort), findsOneWidget);
      await saveDialog(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
    });
  });

  for (final locale in AppLocalizations.supportedLocales) {
    final code = locale.languageCode;
    final l10n = lookupAppLocalizations(locale);
    testWidgets('frame: rules-$code at 320 px and 200 % text', (tester) async {
      await pump(tester, 'iphone', locale: locale, size: const Size(320, 3600), textScale: 2);
      expect(find.text(l10n.schoolHoursIphoneOff), findsOneWidget);
      await maybeCaptureFrame(tester, 'win-$code-school-off.png');
      await tap(tester, find.byKey(schoolIphone));
      expect(tester.takeException(), isNull);
      expectNoBrokenWord(tester, l10n.schoolHoursIphoneOn);
      await maybeCaptureFrame(tester, 'win-$code-school-on.png');
      await openRoutines(tester, l10n);
      await tap(tester, find.text(l10n.addRoutine));
      expect(tester.takeException(), isNull);
      expectNoBrokenWord(tester, l10n.routineIphoneOn);
      await maybeCaptureFrame(tester, 'win-$code-routine.png');
    });
    testWidgets('frame: setup-$code at 320 px and 200 % text', (tester) async {
      await pump(tester, 'none',
          screen: const SetupRoutineScreen(childId: 'child-1', wizard: false),
          locale: locale,
          size: const Size(320, 3200),
          textScale: 2);
      await tap(tester, find.byKey(const ValueKey('setupRoutineSchoolSwitch')));
      expect(tester.takeException(), isNull);
      expectNoBrokenWord(tester, l10n.schoolHoursIphoneOn);
      await maybeCaptureFrame(tester, 'win-$code-setup.png');
    });
  }
}
