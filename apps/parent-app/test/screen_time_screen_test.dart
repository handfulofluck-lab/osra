import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'spoken_controls.dart';

/// P-10 Screen time. The ring has to show the limit the child's phone applies today (school days vs
/// Saturday/Sunday, `RuleEngine.kt`), and the steppers have to write only the limit they change.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final en = lookupAppLocalizations(const Locale('en'));

  // 2026-11-26 is a Thursday, 2026-11-28 a Saturday.
  final thursday = DateTime(2026, 11, 26, 10);
  final saturday = DateTime(2026, 11, 28, 10);

  Map<String, dynamic> rules({int daily = 120, int weekend = 240, List<String> always = const []}) {
    final r = ruleSetPayload('child-1', alwaysAllowedApps: always);
    r['screenTime'] = {...(r['screenTime'] as Map<String, dynamic>), 'dailyLimitMinutes': daily, 'weekendLimitMinutes': weekend};
    return r;
  }

  Map<String, dynamic> usage(List<Map<String, dynamic>> apps) => {
        'childId': 'child-1',
        'days': 1,
        'totalMinutes': apps.fold<int>(0, (n, a) => n + (a['minutes'] as int)),
        'series': [
          {'day': '2026-11-26', 'minutes': apps.fold<int>(0, (n, a) => n + (a['minutes'] as int)), 'apps': apps},
        ],
      };

  FakeApiClient api({
    Map<String, dynamic>? ruleSet,
    Map<String, dynamic>? me,
    Map<String, dynamic>? usageBody,
    FakeRoute? patch,
  }) =>
      FakeApiClient({
        ...standardRoutes(familyMe: me),
        'GET /v1/rules/child-1': (_) => ruleSet ?? rules(),
        if (patch != null) 'PATCH /v1/rules/child-1': patch,
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'POST /v1/controls/children/child-1/bonus': (_) => {'ok': true},
        'GET /v1/reports/usage': (_) => usageBody ?? usage(const []),
      });

  Future<void> pump(
    WidgetTester tester,
    FakeApiClient client, {
    DateTime? now,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 3000),
    double textScale = 1,
    bool dark = false,
  }) async {
    tester.view.physicalSize = size * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(client),
        clockProvider.overrideWithValue(() => now ?? thursday),
      ],
      child: MaterialApp(
        locale: locale,
        theme: dark ? AppTheme.dark : AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, inner) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
          child: inner!,
        ),
        home: const ScreenTimeScreen(childId: 'child-1'),
      ),
    ));
    await tester.pumpAndSettle();
  }

  // #442. Mutant: drop the notice from `_rulesSection` -> the first expectation fails.
  testWidgets('a phone that sends no screen time says so above the minutes', (tester) async {
    await pump(tester, api(me: familyMeTwoChildren(alexAppInfoShared: false)));
    expect(find.byKey(const ValueKey('appInfoOff')), findsOneWidget);
    await pump(tester, api(me: familyMeTwoChildren(alexAppInfoShared: true)));
    expect(find.byKey(const ValueKey('appInfoOff')), findsNothing);
  });

  // #442. Mutant: leave the names out of `forDevices` -> the first expectation fails.
  testWidgets('with two devices the notice names the one that is off', (tester) async {
    final me = familyMeMixedDevices();
    final devices = (me['devices'] as List).cast<Map<String, dynamic>>();
    devices.firstWhere((d) => d['id'] == 'dev-3')['appInfoShared'] = false;
    await pump(tester, api(me: me));
    final notice = find.byKey(const ValueKey('appInfoOff'));
    expect(find.descendant(of: notice, matching: find.textContaining('Galaxy Tab')), findsOneWidget);
    expect(find.descendant(of: notice, matching: find.textContaining('iPhone 13')), findsNothing);
  });

  testWidgets('S1 a school day uses the school-day limit', (tester) async {
    await pump(tester, api());

    // Alex has used 45 min (familyMeTwoChildren) of a 2 h school-day limit.
    expect(find.text('1 h 15 min left today'), findsOneWidget);
    expect(find.text('45 min used of 2 h'), findsOneWidget);
    expect(find.byKey(const ValueKey('screenTimeValue-schoolDays')), findsOneWidget);
    expect(find.text('2 h'), findsOneWidget);
    expect(find.text('4 h'), findsOneWidget);
  });

  testWidgets('S2 Saturday uses the weekend limit, like the child phone', (tester) async {
    await pump(tester, api(), now: saturday);

    expect(find.text('3 h 15 min left today'), findsOneWidget);
    expect(find.text('45 min used of 4 h'), findsOneWidget);
  });

  testWidgets('S3 a stepper writes only its own limit, in 15-minute steps', (tester) async {
    final client = api();
    await pump(tester, client);

    await tester.tap(find.byKey(const ValueKey('screenTimeMore-schoolDays')));
    await tester.pumpAndSettle();

    final patches = client.calls('PATCH', '/v1/rules/child-1');
    expect(patches, hasLength(1));
    expect(patches.single.data, {
      'screenTime': {'dailyLimitMinutes': 135},
    });
    expect(find.text('Saved. The phone picks it up when it next checks in.'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('screenTimeLess-weekend')));
    await tester.pumpAndSettle();
    expect(client.calls('PATCH', '/v1/rules/child-1').last.data, {
      'screenTime': {'weekendLimitMinutes': 225},
    });
  });

  testWidgets('S4 no school-day limit means no limit at all, and the weekend waits for one', (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 0)));

    expect(find.text('45 min used today'), findsOneWidget);
    expect(find.text('No daily limit is set'), findsOneWidget);
    // #1677 (Claude 23:01): the "weekend waits for a school-day limit" sentence is gone. A weekend
    // stored at 0 still means "same as school days", so it inherits the school-day state here; the two
    // limits are independent the moment the parent sets one.
    expect(find.textContaining('Set a school-day limit'), findsNothing);
    // The fixture's weekend is its own 4 h, so its stepper works while school days have no limit
    // (lead's required item 1). Only a weekend stored at 0 inherits No limit and is greyed.
    final less = tester.widget<IconButton>(find.byKey(const ValueKey('screenTimeLess-weekend')));
    expect(less.onPressed, isNotNull, reason: 'the weekend has its own limit, so it steps');

    await pump(tester, api(ruleSet: rules(daily: 0, weekend: 0)));
    final inherited = tester.widget<IconButton>(find.byKey(const ValueKey('screenTimeLess-weekend')));
    expect(inherited.onPressed, isNull, reason: 'inherited No limit, so the stepper is greyed');
  });

  testWidgets('S5 a weekend left at 0 reads as the school-day limit', (tester) async {
    await pump(tester, api(ruleSet: rules(weekend: 0)), now: saturday);

    expect(find.text('1 h 15 min left today'), findsOneWidget);
    expect(find.textContaining('Same as school days'), findsOneWidget);
  });

  testWidgets('S6 over the limit says by how much', (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 30)));

    expect(find.text('15 min over today\'s limit'), findsOneWidget);
  });

  testWidgets('S7 extra time posts the bonus for today', (tester) async {
    final client = api();
    await pump(tester, client);

    await tester.tap(find.byKey(const ValueKey('screenTimeAdd30')));
    await tester.pumpAndSettle();

    final posts = client.calls('POST', '/v1/controls/children/child-1/bonus');
    expect(posts, hasLength(1));
    expect(posts.single.data, {'minutes': 30});
  });

  testWidgets('S8 where the time went names apps, never package ids', (tester) async {
    await pump(
      tester,
      api(usageBody: usage([
        {'app': 'com.example.video', 'minutes': 12},
        {'app': 'com.example.game', 'minutes': 30},
      ])),
    );

    expect(find.textContaining('Game'), findsOneWidget);
    expect(find.textContaining('Video'), findsOneWidget);
    expect(find.textContaining('com.example'), findsNothing);
    final gameY = tester.getTopLeft(find.textContaining('Game')).dy;
    final videoY = tester.getTopLeft(find.textContaining('Video')).dy;
    expect(gameY, lessThan(videoY));
  });

  testWidgets('S9 no use yet says so', (tester) async {
    await pump(tester, api());

    expect(find.text('No app use reported yet today'), findsOneWidget);
  });

  testWidgets('S10 an iPhone child without Screen Time ready keeps the "Not yet available" line', (tester) async {
    await pump(tester, api(me: familyMeTwoChildren(alexPlatform: 'ios')));

    final note = find.byKey(const ValueKey('screenTimeIphoneNote'));
    expect(note, findsOneWidget);
    expect(find.descendant(of: note, matching: find.text(en.stIphoneNotYet)), findsOneWidget);
  });

  // Mutant: keeping `stIphoneNotYet` unconditionally for every iPhone fails this test.
  testWidgets('S10b an iPhone child with Screen Time ready drops the Android-only daily-limits note', (tester) async {
    final me = familyMeTwoChildren(alexPlatform: 'ios');
    final devices = List<Map<String, dynamic>>.from(
      (me['devices'] as List).map((d) => Map<String, dynamic>.from(d as Map)),
    );
    devices[0] = {
      ...devices[0],
      'setup': {
        'reportedAt': thursday.toIso8601String(),
        'stale': false,
        'features': {'screen_time': 'ready'},
        'missing': <String>[],
      },
    };
    me['devices'] = devices;

    await pump(tester, api(me: me));

    final note = find.byKey(const ValueKey('screenTimeIphoneNote'));
    expect(note, findsOneWidget);
    expect(find.descendant(of: note, matching: find.text(en.stIphoneNotYet)), findsNothing);
    expect(
      find.descendant(
        of: note,
        matching: find.textContaining("open Settings > Screen Time on"),
      ),
      findsOneWidget,
    );
    expect(find.descendant(of: note, matching: find.text(en.commandRefusedLockScreenIos)), findsNothing);
  });

  // Mutant: using `every` instead of `any` keeps the false Android-only claim when one of two iPhones is ready.
  testWidgets('S10c two iPhones (one ready, one awaiting setup) avoid Android-only claim and show Screen Time permission hint', (tester) async {
    final me = familyMeTwoChildren(alexPlatform: 'ios');
    final devices = List<Map<String, dynamic>>.from(
      (me['devices'] as List).map((d) => Map<String, dynamic>.from(d as Map)),
    );
    devices[0] = {
      ...devices[0],
      'setup': {
        'reportedAt': thursday.toIso8601String(),
        'stale': false,
        'features': {'screen_time': 'ready'},
        'missing': <String>[],
      },
    };
    devices.add({
      'id': 'dev-1b',
      'childId': 'child-1',
      'platform': 'ios',
      'model': 'iPhone 13',
      'osVersion': '18.2',
      'status': 'online',
      'batteryPct': 80,
      'lastSeen': thursday.toIso8601String(),
      'setup': {
        'reportedAt': thursday.toIso8601String(),
        'stale': false,
        'features': {'screen_time': 'unavailable'},
        'missing': <String>['screen_time'],
      },
    });
    me['devices'] = devices;

    await pump(tester, api(me: me));

    final note = find.byKey(const ValueKey('screenTimeIphoneNote'));
    expect(note, findsOneWidget);
    expect(find.descendant(of: note, matching: find.text(en.stIphoneNotYet)), findsNothing);
    expect(
      find.descendant(of: note, matching: find.textContaining("open Settings > Screen Time on")),
      findsOneWidget,
    );
    expect(
      find.descendant(of: note, matching: find.text(en.commandRefusedLockScreenIos)),
      findsOneWidget,
    );
  });

  // Mutant: showing `stIphoneNotYet` when Screen Time permission is `unavailable` falsely claims Android-only.
  testWidgets('S10d single iPhone with screen_time unavailable shows permission hint instead of Android-only claim', (tester) async {
    final me = familyMeTwoChildren(alexPlatform: 'ios');
    final devices = List<Map<String, dynamic>>.from(
      (me['devices'] as List).map((d) => Map<String, dynamic>.from(d as Map)),
    );
    devices[0] = {
      ...devices[0],
      'setup': {
        'reportedAt': thursday.toIso8601String(),
        'stale': false,
        'features': {'screen_time': 'unavailable'},
        'missing': <String>['screen_time'],
      },
    };
    me['devices'] = devices;

    await pump(tester, api(me: me));

    final note = find.byKey(const ValueKey('screenTimeIphoneNote'));
    expect(note, findsOneWidget);
    expect(find.descendant(of: note, matching: find.text(en.stIphoneNotYet)), findsNothing);
    expect(
      find.descendant(of: note, matching: find.textContaining("open Settings > Screen Time on")),
      findsOneWidget,
    );
    expect(
      find.descendant(of: note, matching: find.text(en.commandRefusedLockScreenIos)),
      findsOneWidget,
    );
  });

  // Mutants: (1) replacing `any` with `every` on `anyIphoneLimitsReady` restores `stIphoneNotYet` here
  // because neither phone reports `unavailable`; (2) gating the permission hint on `!ready` instead of
  // explicit `unavailable` shows `commandRefusedLockScreenIos` when no phone reported it missing.
  testWidgets('S10e two iPhones (one ready, one unreported) drop Android-only claim without asking for missing permission', (tester) async {
    final me = familyMeTwoChildren(alexPlatform: 'ios');
    final devices = List<Map<String, dynamic>>.from(
      (me['devices'] as List).map((d) => Map<String, dynamic>.from(d as Map)),
    );
    devices[0] = {
      ...devices[0],
      'setup': {
        'reportedAt': thursday.toIso8601String(),
        'stale': false,
        'features': {'screen_time': 'ready'},
        'missing': <String>[],
      },
    };
    devices.add({
      'id': 'dev-1c',
      'childId': 'child-1',
      'platform': 'ios',
      'model': 'iPhone 12',
      'osVersion': '17.6',
      'status': 'online',
      'batteryPct': 75,
      'lastSeen': thursday.toIso8601String(),
    });
    me['devices'] = devices;

    await pump(tester, api(me: me));

    final note = find.byKey(const ValueKey('screenTimeIphoneNote'));
    expect(note, findsOneWidget);
    expect(find.descendant(of: note, matching: find.text(en.stIphoneNotYet)), findsNothing);
    expect(
      find.descendant(of: note, matching: find.textContaining("open Settings > Screen Time on")),
      findsOneWidget,
    );
    expect(
      find.descendant(of: note, matching: find.text(en.commandRefusedLockScreenIos)),
      findsNothing,
    );
  });

  testWidgets('S11 never counted links to the always-allowed apps', (tester) async {
    await pump(tester, api(ruleSet: rules(always: ['com.example.reader', 'com.example.game'])));

    expect(find.text('2 apps are always allowed'), findsOneWidget);
  });

  testWidgets('S12 switching child chips shows that child', (tester) async {
    final client = api();
    await pump(tester, client);
    await tester.tap(find.byKey(const ValueKey('screenTimeChild-child-2')));
    await tester.pumpAndSettle();

    expect(client.calls('GET', '/v1/rules/child-2'), isNotEmpty);
    // Sam has used 10 min of the fixture's 2 h school-day limit.
    expect(find.text('1 h 50 min left today'), findsOneWidget);
  });

  testWidgets('S13 Arabic reads right to left with Arabic plurals', (tester) async {
    await pump(tester, api(), locale: const Locale('ar'));

    expect(find.textContaining('المتبقي اليوم'), findsOneWidget);
    expect(find.text('أيام الدراسة'), findsOneWidget);
    final dir = Directionality.of(tester.element(find.byKey(const ValueKey('screenTimeToday'))));
    expect(dir, TextDirection.rtl);
  });

  for (final dark in [false, true]) {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets('S14 320 px at 200% text fits (${locale.languageCode}, ${dark ? 'dark' : 'light'})', (tester) async {
        await pump(tester, api(me: familyMeTwoChildren(alexPlatform: 'ios')),
            locale: locale, size: const Size(320, 4000), textScale: 2, dark: dark);

        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('screenTimeMore-weekend')), findsOneWidget);
        final button = tester.getSize(find.byKey(const ValueKey('screenTimeMore-weekend')));
        expect(button.width, greaterThanOrEqualTo(48));
        expect(button.height, greaterThanOrEqualTo(48));
      });
    }
  }

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('S31 at 320 px and 200% text "View" sits under the words and no title breaks mid-word (${locale.languageCode})',
        (tester) async {
      final l10n = lookupAppLocalizations(locale);
      await pump(tester, api(), locale: locale, size: const Size(320, 4000), textScale: 2);
      expect(tester.takeException(), isNull);

      final tile = find.byKey(const ValueKey('screenTimeNeverCounted'));
      final title = find.descendant(of: tile, matching: find.text(l10n.stNeverCounted));
      final detail = find.descendant(of: tile, matching: find.text(l10n.stNeverCountedNone));
      final view = find.byKey(const ValueKey('screenTimeNeverCountedView'));
      expect(tester.getTopLeft(view).dy, greaterThanOrEqualTo(tester.getBottomLeft(detail).dy),
          reason: '"View" is on its own line under the text');

      // Every word of the title fits the line it is given, so none is cut in the middle.
      for (final finder in [title, detail]) {
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        for (final word in paragraph.text.toPlainText().split(' ')) {
          final painter = TextPainter(
            text: TextSpan(text: word, style: paragraph.text.style),
            textDirection: paragraph.textDirection,
            textScaler: paragraph.textScaler,
          )..layout();
          expect(painter.width, lessThanOrEqualTo(paragraph.size.width),
              reason: '"$word" must fit on one line');
          painter.dispose();
        }
      }
    });
  }

  testWidgets('S32 at normal text size "View" stays beside the words', (tester) async {
    await pump(tester, api());
    final tile = find.byKey(const ValueKey('screenTimeNeverCounted'));
    final title = find.descendant(of: tile, matching: find.text(en.stNeverCounted));
    final view = find.byKey(const ValueKey('screenTimeNeverCountedView'));
    expect(tester.getTopLeft(view).dy, lessThan(tester.getBottomLeft(title).dy));
    expect(tester.getTopLeft(view).dx, greaterThan(tester.getTopRight(title).dx));
  });

  // #1677 findings 1-3: the model main actually uses since #1577, and the controls Karim decided on
  // 6 Dec. These are the rows the reviewer asked for by name.
  testWidgets('S13 a stored 1440 reads as No limit on both rows and in the ring', (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 1440, weekend: 1440)));
    for (final row in const ['schoolDays', 'weekend']) {
      final value = tester.widget<Text>(find.byKey(ValueKey('screenTimeValue-$row')));
      expect(value.data, en.stNoLimit, reason: '$row must read No limit, not 24 h');
    }
    expect(find.text(en.stNoLimitSet), findsOneWidget);
    expect(find.text(en.stLeftToday(formatScreenMinutes(en, 1440))), findsNothing);
  });

  testWidgets('S16b Less and More move exactly one step and never jump the boundary', (tester) async {
    // The fake has to behave like the server, or the second tap starts from a stale value and the
    // assertion tests the harness rather than the screen.
    var daily = 180;
    final patches = <int>[];
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: daily, weekend: 240),
      'PATCH /v1/rules/child-1': (req) {
        final st = (req.body['screenTime'] as Map)['dailyLimitMinutes'] as int?;
        if (st != null) {
          patches.add(st);
          daily = st;
        }
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    await tester.tap(find.byKey(const ValueKey('screenTimeMore-schoolDays')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('screenTimeLess-schoolDays')));
    await tester.pumpAndSettle();
    expect(patches, [195, 180], reason: 'one step each way, no clamp surprise');
  });

  testWidgets('S16c a stored 900 is shown and kept when nothing is tapped', (tester) async {
    var patched = false;
    await pump(tester, api(ruleSet: rules(daily: 900, weekend: 900), patch: (_) {
      patched = true;
      return {'ok': true};
    }));
    expect(find.text(formatScreenMinutes(en, 900)), findsNWidgets(2));
    expect(patched, isFalse);
  });

  testWidgets('S16d the No limit switch saves 1440 and restores the last limited value', (tester) async {
    var daily = 240;
    final patches = <int>[];
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: daily, weekend: 240),
      'PATCH /v1/rules/child-1': (req) {
        final st = (req.body['screenTime'] as Map)['dailyLimitMinutes'] as int?;
        if (st != null) {
          patches.add(st);
          daily = st;
        }
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    await tester.tap(find.byKey(const ValueKey('screenTimeNoLimit-schoolDays')));
    await tester.pumpAndSettle();
    expect(patches.last, 1440, reason: 'the switch is the way to unlimited, not Less');
    await tester.tap(find.byKey(const ValueKey('screenTimeNoLimit-schoolDays')));
    await tester.pumpAndSettle();
    expect(patches.last, 240, reason: 'switching off restores what the parent had, not a default');
  });

  testWidgets('S16e the extra-time buttons are the home card choices', (tester) async {
    await pump(tester, api());
    for (final m in const [15, 30, 60, 120]) {
      expect(find.byKey(ValueKey('screenTimeAdd$m')), findsOneWidget, reason: '+$m must be offered');
    }
  });

  // #1677 round 2 (Claude 23:01): the fifth "Rest of today" choice, and the weekend limit that no
  // longer hides behind the school-day one.
  testWidgets('S18 school days No limit leaves the weekend row independent at 2 h with its switch off',
      (tester) async {
    var daily = 1440;
    var weekend = 120;
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: daily, weekend: weekend),
      'PATCH /v1/rules/child-1': (req) {
        final st = req.body['screenTime'] as Map;
        daily = (st['dailyLimitMinutes'] as int?) ?? daily;
        weekend = (st['weekendLimitMinutes'] as int?) ?? weekend;
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    final weekendValue = tester.widget<Text>(find.byKey(const ValueKey('screenTimeValue-weekend')));
    expect(weekendValue.data, formatScreenMinutes(en, 120),
        reason: 'weekend 120 must read 2 h even while school days are No limit');
    final sw = tester.widget<Switch>(find.byKey(const ValueKey('screenTimeNoLimit-weekend')));
    expect(sw.value, isFalse, reason: 'the weekend switch is its own, so it reads off at 120');
    expect(find.textContaining('Set a school-day limit'), findsNothing,
        reason: 'the "set a school-day limit first" sentence is gone; the rows are independent');

    // The weekend row steps on its own while school days stay at No limit.
    await tester.tap(find.byKey(const ValueKey('screenTimeMore-weekend')));
    await tester.pumpAndSettle();
    expect(client.calls('PATCH', '/v1/rules/child-1').last.data, {
      'screenTime': {'weekendLimitMinutes': 135},
    });
    await tester.tap(find.byKey(const ValueKey('screenTimeLess-weekend')));
    await tester.pumpAndSettle();
    expect(client.calls('PATCH', '/v1/rules/child-1').last.data, {
      'screenTime': {'weekendLimitMinutes': 120},
    });
    expect(daily, 1440, reason: 'stepping the weekend never writes the school-day limit');
    expect(tester.widget<Text>(find.byKey(const ValueKey('screenTimeValue-schoolDays'))).data,
        en.stNoLimit);
  });

  testWidgets('S27 More stops at 23 h 45 min: 24 h is No limit and belongs to the switch',
      (tester) async {
    var daily = 1410;
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: daily, weekend: 1425),
      'PATCH /v1/rules/child-1': (req) {
        daily = ((req.body['screenTime'] as Map)['dailyLimitMinutes'] as int?) ?? daily;
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    IconButton more(String row) =>
        tester.widget<IconButton>(find.byKey(ValueKey('screenTimeMore-$row')));
    expect(more('weekend').onPressed, isNull, reason: 'a stored 23 h 45 min cannot go up');

    await tester.tap(find.byKey(const ValueKey('screenTimeMore-schoolDays')));
    await tester.pumpAndSettle();
    expect(daily, 1425);
    expect(tester.widget<Text>(find.byKey(const ValueKey('screenTimeValue-schoolDays'))).data,
        formatScreenMinutes(en, 1425));
    expect(more('schoolDays').onPressed, isNull, reason: 'More never reaches 1440');
    await tester.tap(find.byKey(const ValueKey('screenTimeMore-schoolDays')), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(client.calls('PATCH', '/v1/rules/child-1'), hasLength(1));
  });

  testWidgets('S28 Less is disabled at 15 min', (tester) async {
    var daily = 30;
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: daily, weekend: 15),
      'PATCH /v1/rules/child-1': (req) {
        daily = ((req.body['screenTime'] as Map)['dailyLimitMinutes'] as int?) ?? daily;
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    IconButton less(String row) =>
        tester.widget<IconButton>(find.byKey(ValueKey('screenTimeLess-$row')));
    expect(less('weekend').onPressed, isNull, reason: 'a stored 15 min cannot go down');

    await tester.tap(find.byKey(const ValueKey('screenTimeLess-schoolDays')));
    await tester.pumpAndSettle();
    expect(daily, 15);
    expect(less('schoolDays').onPressed, isNull, reason: 'Less never goes below one step');
    expect(tester.widget<IconButton>(find.byKey(const ValueKey('screenTimeMore-schoolDays'))).onPressed,
        isNotNull);
  });

  testWidgets('S29 no limit today hides the four add-time buttons and keeps Pause internet',
      (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 1440, weekend: 120)));
    for (final m in const [15, 30, 60, 120]) {
      expect(find.byKey(ValueKey('screenTimeAdd$m')), findsNothing,
          reason: '+$m means nothing on top of no limit');
    }
    expect(find.byKey(const ValueKey('screenTimeRestOfToday')), findsNothing);
    expect(find.text(en.stAddTimeHeader), findsNothing, reason: 'no empty "Add time" card');
    expect(find.byKey(const ValueKey('screenTimePause')), findsOneWidget);
    expect(find.text(en.commandPauseInternet), findsOneWidget);
  });

  testWidgets('S29b Pause internet stands outside the "Add time" card', (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 120, weekend: 120)));
    expect(find.text(en.stAddTimeHeader), findsOneWidget);
    final pause = find.byKey(const ValueKey('screenTimePause'));
    expect(pause, findsOneWidget);
    expect(find.ancestor(of: pause, matching: find.byType(Card)), findsNothing);
  });

  testWidgets('S29c a screen reader can use every control', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, api(ruleSet: rules(daily: 120, weekend: 120)));
    expect(unusableControls(tester), isEmpty);
    handle.dispose();
  });

  testWidgets('S30 the ring is drawn only when today has a limit', (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 1440, weekend: 120)));
    expect(find.byKey(const ValueKey('screenTimeRing')), findsNothing,
        reason: 'no blank block above the used-today line');
    final card = find.byKey(const ValueKey('screenTimeToday'));
    expect(find.descendant(of: card, matching: find.byType(CircularProgressIndicator)), findsNothing);
    expect(find.text(en.stUsedToday(formatScreenMinutes(en, 45))), findsOneWidget);
    final noLimitHeight = tester.getSize(card).height;

    await pump(tester, api());
    expect(find.byKey(const ValueKey('screenTimeRing')), findsOneWidget);
    expect(tester.getSize(find.byKey(const ValueKey('screenTimeToday'))).height,
        greaterThan(noLimitHeight + 112));
  });

  testWidgets('S19 Rest of today is offered while today still has a limit',
      (tester) async {
    await pump(tester, api(ruleSet: rules(daily: 120, weekend: 240)));
    expect(find.byKey(const ValueKey('screenTimeRestOfToday')), findsOneWidget);
  });

  testWidgets('S20 Rest of today is a 1440 bonus after the undo window, and Undo cancels it',
      (tester) async {
    var posted = 0;
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: 120, weekend: 240),
      'POST /v1/controls/children/child-1/bonus': (_) {
        posted += 1;
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    await tester.tap(find.byKey(const ValueKey('screenTimeRestOfToday')));
    await tester.pump();
    expect(posted, 0, reason: 'held behind Undo, nothing sent yet');
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(posted, 1, reason: 'the grant goes after the undo window');
  });

  // #1677 (Bureau 23:40, required 2): the ring and the fifth button read today's acked bonuses through
  // the home card's calculation, so the two screens cannot disagree.
  FakeApiClient withGrants({required List<Map<String, dynamic>> grants, required int daily}) {
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: daily, weekend: 240),
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': grants},
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    return client;
  }

  Map<String, dynamic> grant({required int minutes, required DateTime ackedAt}) => {
        'id': 'cmd-${minutes}-${ackedAt.millisecondsSinceEpoch}',
        'type': 'bonus_time',
        'status': 'acked',
        'payload': {'minutes': minutes},
        'createdAt': ackedAt.toIso8601String(),
        'ackedAt': ackedAt.toIso8601String(),
      };

  // #1960: the wording is the home card's and Insights' "No limit today". "No daily limit is set" was
  // untrue here: 2 h is set and applies again tomorrow.
  testWidgets('S21 an acked 1440 grant today reads as No limit today and removes the fifth button',
      (tester) async {
    await pump(tester, withGrants(
      daily: 120,
      grants: [grant(minutes: 1440, ackedAt: DateTime.utc(2026, 11, 26, 9))],
    ));
    expect(find.text(en.homeNoLimitToday), findsOneWidget,
        reason: 'a 1440 grant today is No limit today, not 24 h');
    expect(find.text(en.stNoLimitSet), findsNothing,
        reason: 'the 2 h limit is still set and is back tomorrow');
    expect(find.byKey(const ValueKey('screenTimeRestOfToday')), findsNothing,
        reason: 'nothing left to remove');
  });

  testWidgets('S22 an acked +30 today raises the limit the ring shows by 30 minutes', (tester) async {
    await pump(tester, withGrants(
      daily: 120,
      grants: [grant(minutes: 30, ackedAt: DateTime.utc(2026, 11, 26, 9))],
    ));
    expect(find.textContaining('2 h 30 min'), findsWidgets,
        reason: '120 stored + 30 granted must read 2 h 30 min, as the home card does');
    expect(find.byKey(const ValueKey('screenTimeRestOfToday')), findsOneWidget);
  });

  testWidgets('S23 a grant from yesterday changes nothing today', (tester) async {
    await pump(tester, withGrants(
      daily: 120,
      grants: [grant(minutes: 1440, ackedAt: DateTime.utc(2026, 11, 25, 9))],
    ));
    expect(find.text(en.homeNoLimitToday), findsNothing,
        reason: 'yesterday\'s grant must not leak into today');
    expect(find.text('45 min used of 2 h'), findsOneWidget);
    expect(find.byKey(const ValueKey('screenTimeRestOfToday')), findsOneWidget);
  });

  // #1677 (Bureau 23:50): a failed grant must not read as a granted one, and a successful
  // rest-of-today must never show "+1440".
  testWidgets('S24 a failed Rest of today shows the error and never the granted line', (tester) async {
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: 120, weekend: 240),
      'POST /v1/controls/children/child-1/bonus':
          (_) => const FakeHttpError(503, {'error': 'unavailable'}),
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    await tester.tap(find.byKey(const ValueKey('screenTimeRestOfToday')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text(en.homeBonusRestOfTodayGranted), findsNothing,
        reason: 'nothing was granted, so the granted line must not appear');
  });

  testWidgets('S25 a successful Rest of today shows the granted line and never "+1440"',
      (tester) async {
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: 120, weekend: 240),
      'POST /v1/controls/children/child-1/bonus': (_) => {'ok': true},
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    await tester.tap(find.byKey(const ValueKey('screenTimeRestOfToday')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text(en.homeBonusRestOfTodayGranted), findsOneWidget);
    expect(find.textContaining('1440'), findsNothing,
        reason: 'a parent must never read the raw bonus minutes');
  });

  // #1677 (Bureau 23:50 item 2): after a grant the ring must move without leaving the screen, which
  // only works if deviceCommandHistoryProvider is invalidated — it is where the summary reads grants.
  testWidgets('S26 the ring moves after a grant is acknowledged, without leaving the screen',
      (tester) async {
    final grants = <Map<String, dynamic>>[];
    final client = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/rules/child-1': (_) => rules(daily: 120, weekend: 240),
      'GET /v1/devices/dev-1/commands/history': (_) => {'items': [...grants]},
      'POST /v1/controls/children/child-1/bonus': (_) {
        grants.add(grant(minutes: 30, ackedAt: DateTime.utc(2026, 11, 26, 9)));
        return {'ok': true};
      },
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/reports/usage': (_) => usage(const []),
    });
    await pump(tester, client);
    expect(find.textContaining('2 h 30 min'), findsNothing,
        reason: 'nothing granted yet');
    await tester.tap(find.byKey(const ValueKey('screenTimeAdd30')));
    await tester.pumpAndSettle();
    expect(find.textContaining('2 h 30 min'), findsWidgets,
        reason: 'the +30 is acknowledged, so the ring must already show it');
  });
}
