import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/rules/iphone_window.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// #1627: beside a locked or blocked iPhone, Home and the child's page say how many apps stay open. Mutants: the line
/// with 0 apps, without a number, while nothing is blocked, or for a Lock the iPhone hasn't confirmed; the line missing in
/// a Lock or at bedtime; school hours or a routine that don't block an iPhone counted; an overnight routine judged by the
/// wrong day.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  final en = lookupAppLocalizations(const Locale('en'));
  final noon = DateTime.utc(2026, 11, 2, 12); // a Monday
  final night = DateTime.utc(2026, 11, 2, 23);

  RuleSet rules({
    bool bedtime = false,
    bool? school,
    bool? routine,
    List<int> days = const [1],
    String start = '11:00',
    String end = '13:00',
  }) {
    final json = ruleSetPayload('child-1');
    json['screenTime'] = {
      ...json['screenTime'] as Map,
      'bedtimeEnabled': bedtime,
      'schoolHoursEnabled': school != null,
      'schoolHoursOnIphone': school ?? false,
    };
    json['routines'] = [
      {
        ...(json['routines'] as List).first as Map,
        'days': days,
        'startTime': start,
        'endTime': end,
        'allowedApps': <String>[],
        'blocksIphone': routine,
      },
    ];
    return RuleSet.fromJson(json);
  }

  test('what blocks an iPhone now', () {
    expect(iphoneBlockedByRules(rules(), noon), isFalse);
    expect(iphoneBlockedByRules(rules(bedtime: true), noon), isFalse);
    expect(iphoneBlockedByRules(rules(bedtime: true), night), isTrue);
    expect(iphoneBlockedByRules(rules(school: false), noon), isFalse);
    expect(iphoneBlockedByRules(rules(school: true), noon), isTrue);
    expect(iphoneBlockedByRules(rules(routine: false), noon), isFalse);
    expect(iphoneBlockedByRules(rules(routine: true), noon), isTrue);
    expect(iphoneBlockedByRules(rules(routine: true, days: [2]), noon), isFalse);
    // Sunday 22:00 to Monday 13:00 is still Sunday's.
    expect(iphoneBlockedByRules(rules(routine: true, days: [7], start: '22:00'), noon), isTrue);
    expect(iphoneBlockedByRules(rules(routine: true, days: [1], start: '22:00'), noon), isFalse);
  });

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    int? apps = 3,
    String? lock,
    DateTime? now,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 3000),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final me = familyMeTwoChildren(alexPlatform: 'ios', alexModel: 'iPhone 13');
    me['family'] = {...me['family'] as Map, 'utcOffsetMinutes': 0};
    final phone = <String, dynamic>{...(me['devices'] as List).cast<Map>().firstWhere((d) => d['childId'] == 'child-1')};
    phone['setup'] = {
      'reportedAt': '2026-11-02T06:00:00.000Z',
      'stale': false,
      'features': {'lock_screen': 'ready', 'pause_internet': 'ready'},
      'missing': <String>[],
      if (apps != null) 'alwaysOpen': {'apps': apps, 'changedAt': '2026-11-01T14:00:00.000Z'},
    };
    me['devices'] = [phone];
    final ruleJson = {...ruleSetPayload('child-1'), 'routines': <dynamic>[]};
    ruleJson['screenTime'] = {...ruleJson['screenTime'] as Map, 'bedtimeEnabled': true, 'schoolHoursEnabled': false};
    final api = FakeApiClient({
      ...standardRoutes(familyMe: me),
      'GET /v1/rules/child-1': (_) => ruleJson,
      'GET /v1/devices/${phone['id']}/commands/history': (_) => {
            'items': [
              if (lock != null)
                {'id': 'c1', 'type': 'lock', 'status': lock, 'createdAt': '2026-11-02T11:00:00.000Z'},
            ],
          },
    });
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api), clockProvider.overrideWithValue(() => now ?? noon)],
      child: MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: withFrameFonts(AppTheme.light),
        builder: (_, body) => RepaintBoundary(key: const ValueKey('frameRoot'), child: body),
        home: screen,
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

  final line = find.byWidgetPredicate((w) => w is Text && '${w.key}'.contains('alwaysOpenNow-'));
  final screens = <String, Widget Function()>{
    'home': () => const HomeP07Screen(),
    'child': () => const ChildDetailScreen(childId: 'child-1'),
  };

  for (final MapEntry(key: name, value: screen) in screens.entries) {
    testWidgets('$name: a confirmed Lock and bedtime say what stays open', (tester) async {
      await pump(tester, screen(), lock: 'acked');
      expect(tester.widget<Text>(line).data, '3 apps you chose stay open');
      final above = find.text(name == 'home' ? en.homeStatePaused : en.scopeThisDevice);
      expect(tester.getTopLeft(line).dx, tester.getTopLeft(above).dx, reason: 'starts where its neighbours start');
      await pump(tester, screen(), lock: 'acked', apps: 1);
      expect(tester.widget<Text>(line).data, en.alwaysOpenNow(1));
      await pump(tester, screen(), now: night);
      expect(line, findsOneWidget);
    });
    testWidgets('$name: otherwise nothing', (tester) async {
      await pump(tester, screen());
      expect(line, findsNothing, reason: 'nothing is blocked');
      await pump(tester, screen(), lock: 'pending');
      expect(line, findsNothing, reason: 'the iPhone has not confirmed');
      await pump(tester, screen(), lock: 'acked', apps: 0);
      expect(line, findsNothing, reason: 'no app');
      await pump(tester, screen(), lock: 'acked', apps: null);
      expect(line, findsNothing, reason: 'no number');
    });
    for (final locale in AppLocalizations.supportedLocales) {
      for (final large in [false, true]) {
        testWidgets('frame: $name-${locale.languageCode}${large ? '-large' : ''}', (tester) async {
          for (final apps in [1, 3]) {
            await pump(tester, screen(),
                lock: 'acked', apps: apps, locale: locale, size: const Size(320, 3000), textScale: large ? 2 : 1);
            expect(tester.takeException(), isNull);
            expect(line, findsOneWidget);
            await maybeCaptureFrame(
                tester, 'now-$name-${locale.languageCode}-$apps${large ? '-large' : ''}.png');
          }
        });
      }
    }
  }
}
