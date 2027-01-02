import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #442: a phone that doesn't send its screen time is not a phone that was used for 0 minutes. Home, Screen time
/// and Insights say so with the words of the #2144 notice, and a total that misses one phone says which.
///
/// Mutants these tests were run against:
/// - `noDeviceSendsMinutes` always false: "one phone, off".
/// - `noDeviceSendsMinutes` with `any` instead of `every`: "two phones, one off".
/// - `noDeviceSendsMinutes` true for a single device only: "two phones, both off".
/// - an iPhone counted as a sender: "an iPhone beside it".
/// - the "used before it was off" part of `nothingSent` dropped: "minutes sent before".
/// - the missing-phone line dropped from Home, or the notice from Insights: "two phones, one off".
/// - the spoken parts joined with a space only, or one key for every missing phone: "three phones, two off".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  final now = DateTime.utc(2026, 11, 26, 12, 30);
  const today = '2026-11-26';
  const notice = ValueKey('appInfoOff');

  Map<String, dynamic> device(String id, String name, {bool? sends, String platform = 'android', String? screenTime}) => {
        'id': id,
        'childId': 'child-1',
        'platform': platform,
        'model': name,
        'osVersion': '14',
        'status': 'online',
        'batteryPct': 55,
        'lastSeen': now.toIso8601String(),
        if (sends != null) 'appInfoShared': sends,
        if (screenTime != null)
          'setup': {
            'reportedAt': now.toIso8601String(),
            'features': {'screen_time': screenTime},
          },
      };

  Map<String, dynamic> family(int minutes, List<Map<String, dynamic>> devices) {
    final base = familyMeTwoChildren();
    base['family'] = {
      ...(base['family'] as Map<String, dynamic>),
      'utcOffsetMinutes': 240,
      'timezone': 'Asia/Dubai',
      'timezoneSource': 'parent',
    };
    base['children'] = [
      {
        ...((base['children'] as List).first as Map<String, dynamic>),
        'screenTimeTodayMinutes': minutes,
        'screenTimeUsageDay': today,
      },
    ];
    base['devices'] = devices;
    return base;
  }

  Map<String, dynamic> insights(int minutes) => {
        'childId': 'child-1',
        'days': 7,
        'totalAppMinutes': minutes,
        'avgDailyMinutes': (minutes / 7).round(),
        'categories': const <dynamic>[],
        'apps': const <dynamic>[],
        'trend': [
          {'day': '2026-11-25', 'minutes': 0, 'limitMinutes': 120},
          {'day': today, 'minutes': minutes, 'limitMinutes': 120},
        ],
        'limitRings': {
          'daily': {
            'usedMinutes': minutes,
            'limitMinutes': 120,
            'bonusMinutes': 0,
            'effectiveLimitMinutes': 120,
          },
          'apps': const <dynamic>[],
        },
        // Something else happened, so the page is not the empty one.
        'timeline': [
          {
            'id': 'call-1',
            'ts': now.toIso8601String(),
            'kind': 'call',
            'category': 'communication',
            'title': 'call',
            'minutes': 4,
            'blocked': false,
            'severity': null,
          },
        ],
        'summary': {
          'totalAppMinutes': minutes,
          'topApps': const <dynamic>[],
          'urlVisits': 0,
          'socialConcerns': 0,
          'calls': 1,
          'sms': 0,
        },
      };

  Future<AppLocalizations> pump(
    WidgetTester tester,
    Widget screen, {
    required int minutes,
    required List<Map<String, dynamic>> devices,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 2400),
    double textScale = 1,
    bool dark = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final rules = ruleSetPayload('child-1');
    rules['screenTime'] = {
      ...(rules['screenTime'] as Map<String, dynamic>),
      'dailyLimitMinutes': 120,
      'weekendLimitMinutes': 120,
    };
    final api = FakeApiClient({
      ...standardRoutes(familyMe: family(minutes, devices), alerts: const []),
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/rules/child-1': (_) => rules,
      for (final d in devices)
        'GET /v1/devices/${d['id']}/commands/history': (_) => {'items': <dynamic>[]},
      'GET /v1/reports/usage': (_) =>
          {'childId': 'child-1', 'days': 1, 'totalMinutes': minutes, 'series': <dynamic>[]},
      'GET /v1/reports/insights': (_) => insights(minutes),
    });
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => now),
      ],
      child: localizedTestApp(
        RepaintBoundary(key: const ValueKey('frameRoot'), child: screen),
        locale: locale,
        theme: withFrameFonts(AppTheme.light),
        darkTheme: withFrameFonts(AppTheme.dark),
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      ),
    ));
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    return lookupAppLocalizations(locale);
  }

  const home = HomeP07Screen();
  const screenTime = ScreenTimeScreen(childId: 'child-1');
  const reports = ReportsScreen(childId: 'child-1');

  // No screen may read a missing report as "nothing used".
  void expectNoZero(WidgetTester tester, String reason) {
    expect(find.textContaining(RegExp(r'(^|\D)0 min')), findsNothing, reason: reason);
    expect(find.textContaining('left today'), findsNothing, reason: reason);
  }

  final off = [device('dev-1', 'Pixel 7a', sends: false)];

  Future<void> expectUnknownEverywhere(
      WidgetTester tester, List<Map<String, dynamic>> devices) async {
    final l10n = await pump(tester, home, minutes: 0, devices: devices);
    expect(find.text(l10n.appInfoOffTitle), findsOneWidget);
    expect(find.text(l10n.homeLimitOnly('2 h')), findsOneWidget);
    expectNoZero(tester, 'Home');

    await pump(tester, screenTime, minutes: 0, devices: devices);
    expect(find.byKey(notice), findsOneWidget);
    expect(find.text(l10n.homeLimitOnly('2 h')), findsOneWidget);
    expectNoZero(tester, 'Screen time');

    await pump(tester, reports, minutes: 0, devices: devices);
    expect(find.byKey(notice), findsOneWidget);
    expect(find.text(l10n.insightsRingLimitOnly('2 h')), findsOneWidget);
    expect(find.text(l10n.insightsRecordedScreenTime), findsNothing);
    expectNoZero(tester, 'Insights');
  }

  testWidgets('one phone, off: no page shows a zero', (tester) async {
    await expectUnknownEverywhere(tester, off);
  });

  testWidgets('two phones, both off: one general notice and no zero', (tester) async {
    await expectUnknownEverywhere(tester, [
      ...off,
      device('dev-2', 'Galaxy Tab', sends: false),
    ]);
    // Nothing is missing from a total when there is no total, so Home adds no line per phone.
    await pump(tester, home, minutes: 0, devices: [
      ...off,
      device('dev-2', 'Galaxy Tab', sends: false),
    ]);
    expect(find.textContaining('Galaxy Tab'), findsNothing);
  });

  testWidgets('an iPhone beside it sends no minutes either', (tester) async {
    await expectUnknownEverywhere(tester, [
      ...off,
      device('dev-2', 'iPhone 13', platform: 'ios'),
    ]);
  });

  testWidgets('three phones, two off: a screen reader pauses before each missing phone', (tester) async {
    final l10n = await pump(tester, home, minutes: 45, devices: [
      device('dev-1', 'Pixel 7a', sends: true),
      device('dev-2', 'Galaxy Tab', sends: false),
      device('dev-3', 'Redmi 12', sends: false),
    ]);
    final spoken = tester.getSemantics(find.byKey(const ValueKey('homeTimeBlock-child-1'))).label;
    expect(spoken, matches(RegExp(r'[^.]\. \W*Galaxy Tab')));
    expect(spoken, matches(RegExp('${l10n.appInfoOffTitle}\\. \\W*Redmi 12')));
    expect(spoken, isNot(contains('..')));
  });

  testWidgets('two phones, one off: the other one\'s minutes show, and the missing phone is named',
      (tester) async {
    for (final minutes in const [0, 45]) {
      final devices = [
        device('dev-1', 'Pixel 7a', sends: true),
        device('dev-2', 'Galaxy Tab', sends: false),
      ];
      final l10n = await pump(tester, home, minutes: minutes, devices: devices);
      expect(find.text(l10n.homeRecordedOfLimit('$minutes min', '2 h')), findsOneWidget);
      final missing = find.byKey(const ValueKey('homeTimeMissingPhone-child-1-0'));
      expect(missing, findsOneWidget);
      expect(tester.widget<Text>(missing).data, contains('Galaxy Tab'));
      expect(tester.widget<Text>(missing).data, contains(l10n.appInfoOffTitle));
      final spoken = tester.getSemantics(find.byKey(const ValueKey('homeTimeBlock-child-1'))).label;
      expect(spoken, matches(RegExp(r'[^.]\. \W*Galaxy Tab')), reason: 'the name starts its own sentence');

      await pump(tester, reports, minutes: minutes, devices: devices);
      expect(find.text(l10n.insightsRingRecordedOnly('$minutes min')), findsOneWidget);
      expect(
          find.descendant(of: find.byKey(notice), matching: find.textContaining('Galaxy Tab')),
          findsOneWidget);
      expect(
          find.descendant(of: find.byKey(notice), matching: find.textContaining('Pixel 7a')),
          findsNothing);
    }
  });

  testWidgets('minutes sent before the phone was off stay, with the line beside them', (tester) async {
    final l10n = await pump(tester, home, minutes: 45, devices: off);
    expect(find.text(l10n.homeRecordedOfLimit('45 min', '2 h')), findsOneWidget);
    expect(find.text(l10n.appInfoOffTitle), findsOneWidget);

    await pump(tester, screenTime, minutes: 45, devices: off);
    expect(find.text('45 min used of 2 h'), findsOneWidget);

    await pump(tester, reports, minutes: 45, devices: off);
    expect(find.text(l10n.insightsRingRecordedOnly('45 min')), findsOneWidget);
    expect(find.byKey(notice), findsOneWidget);
  });

  testWidgets('a phone that sends, or never said, keeps its zero', (tester) async {
    for (final sends in const [true, null]) {
      final devices = [device('dev-1', 'Pixel 7a', sends: sends)];
      final l10n = await pump(tester, home, minutes: 0, devices: devices);
      expect(find.text(l10n.homeRecordedOfLimit('0 min', '2 h')), findsOneWidget);
      expect(find.text(l10n.appInfoOffTitle), findsNothing);

      await pump(tester, reports, minutes: 0, devices: devices);
      expect(find.byKey(notice), findsNothing);
      expect(find.text(l10n.insightsRingRecordedOnly('0 min')), findsOneWidget);
    }
  });

  // #628. Mutants: `zeroMinutesUnproven` always false; only `unavailable` counted as unsure; a Mac that never
  // reported taken as working.
  testWidgets('a Mac whose screen time does not fully work: no page shows a zero', (tester) async {
    for (final state in const ['unavailable', 'degraded', null]) {
      final devices = [
        device('dev-1', 'MacBook Air', platform: 'macos', screenTime: state),
        device('dev-2', 'iPhone 13', platform: 'ios'),
      ];
      final l10n = await pump(tester, home, minutes: 0, devices: devices);
      expect(find.text(l10n.homeRecordedUnavailable), findsOneWidget, reason: '$state');
      expect(find.text(l10n.appInfoOffTitle), findsNothing);
      expectNoZero(tester, 'Home, $state');

      await pump(tester, screenTime, minutes: 0, devices: devices);
      expect(find.text(l10n.homeRecordedUnavailable), findsOneWidget, reason: '$state');
      expectNoZero(tester, 'Screen time, $state');

      await pump(tester, reports, minutes: 0, devices: devices);
      expect(find.text(l10n.homeRecordedUnavailable), findsOneWidget, reason: '$state');
      expectNoZero(tester, 'Insights, $state');
    }
  });

  // Mutant: only an iPhone left out, so that a Windows PC beside the Mac proves the zero.
  testWidgets('a Windows PC beside such a Mac does not prove a zero', (tester) async {
    final devices = [
      device('dev-1', 'MacBook Air', platform: 'macos', screenTime: 'degraded'),
      device('dev-2', 'Family PC', platform: 'windows'),
    ];
    for (final (name, page) in const [('Home', home), ('Screen time', screenTime), ('Insights', reports)]) {
      final l10n = await pump(tester, page, minutes: 0, devices: devices);
      expect(find.text(l10n.homeRecordedUnavailable), findsOneWidget, reason: name);
      expectNoZero(tester, name);
    }
  });

  // Mutants: minutes that arrived hidden too; a working Mac or a phone beside it robbed of its true zero.
  testWidgets('minutes from such a Mac show, and a true zero stays', (tester) async {
    final unsure = device('dev-1', 'MacBook Air', platform: 'macos', screenTime: 'degraded');
    final l10n = await pump(tester, home, minutes: 45, devices: [unsure]);
    expect(find.text(l10n.homeRecordedOfLimit('45 min', '2 h')), findsOneWidget);
    await pump(tester, reports, minutes: 45, devices: [unsure]);
    expect(find.text(l10n.insightsRingRecordedOnly('45 min')), findsOneWidget);
    expect(find.text(l10n.homeRecordedUnavailable), findsNothing);

    for (final devices in [
      [device('dev-1', 'MacBook Air', platform: 'macos', screenTime: 'ready')],
      [unsure, device('dev-2', 'Pixel 7a', sends: true)],
      [unsure, device('dev-2', 'Pixel 7a', sends: true), device('dev-3', 'Family PC', platform: 'windows')],
      [device('dev-1', 'Family PC', platform: 'windows')],
    ]) {
      await pump(tester, home, minutes: 0, devices: devices);
      expect(find.text(l10n.homeRecordedOfLimit('0 min', '2 h')), findsOneWidget);
    }
  });

  for (final code in const ['en', 'ar']) {
    for (final (page, screen) in const [('home', home), ('screen-time', screenTime), ('insights', reports)]) {
      testWidgets('frame: 628-mac-$page-$code', (tester) async {
        await pump(
          tester,
          screen,
          minutes: 0,
          devices: [device('dev-1', 'MacBook Air', platform: 'macos', screenTime: 'unavailable')],
          locale: Locale(code),
          size: const Size(390, 1000),
          dark: code == 'ar',
        );
        await maybeCaptureFrame(tester, '628-mac-$page-$code.png');
      });
    }
  }

  for (final code in const ['en', 'ar']) {
    for (final narrow in const [false, true]) {
      for (final state in const ['off', 'one-off']) {
        for (final (page, screen) in const [('home', home), ('screen-time', screenTime), ('insights', reports)]) {
          final dark = code == 'ar';
          final name = '442-$state-$page-$code-${narrow ? '320-200' : '390'}';
          testWidgets('frame: $name', (tester) async {
            await pump(
              tester,
              screen,
              minutes: state == 'off' ? 0 : 45,
              devices: state == 'off'
                  ? off
                  : [
                      device('dev-1', 'Pixel 7a', sends: true),
                      device('dev-2', 'Galaxy Tab', sends: false),
                    ],
              locale: Locale(code),
              size: Size(narrow ? 320 : 390, narrow ? 1900 : 1000),
              textScale: narrow ? 2 : 1,
              dark: dark,
            );
            await maybeCaptureFrame(tester, '$name.png');
          });
        }
      }
    }
  }
}
