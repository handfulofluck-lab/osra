import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

/// #1960: a parent reads the same recorded time and the same limit on Home, on Screen time and in
/// Insights, and a figure that Home calls unavailable is never shown as fact on Screen time.
///
/// Mutants these tests were run against (each one must turn the named test red):
/// - `limitRingPercent` without the 79 cap, or without the 99 cap: "percent label".
/// - Screen time without `amountValid`, without `rulesKnown`, without `bonusHistoryKnown`: the
///   matching "Screen time:" test.
/// - The daily ring drawn at or over the limit: "the daily ring in Insights".
/// - The percent drawn at 200 % text: "left out of the ring only when text is enlarged".
/// - Screen time using `stNoLimitSet` for a rest-of-today grant: "the same family".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  final now = DateTime.utc(2026, 11, 26, 12, 30); // Thursday 16:30 in Dubai
  const today = '2026-11-26';
  const yesterday = '2026-11-25';

  Map<String, dynamic> family({
    Object? minutes = 45,
    String usageDay = today,
    bool omitMinutes = false,
  }) {
    final base = familyMeTwoChildren();
    base['family'] = {
      ...(base['family'] as Map<String, dynamic>),
      'utcOffsetMinutes': 240,
      'timezone': 'Asia/Dubai',
      'timezoneSource': 'parent',
    };
    base['children'] = [
      {
        'id': 'child-1',
        'familyId': 'fam-1',
        'displayName': 'Alex',
        'birthYear': 2013,
        if (!omitMinutes) 'screenTimeTodayMinutes': minutes,
        'screenTimeUsageDay': usageDay,
      },
    ];
    base['devices'] = [
      {
        'id': 'dev-1',
        'childId': 'child-1',
        'platform': 'android',
        'model': 'Pixel 7a',
        'osVersion': '14',
        'status': 'online',
        'batteryPct': 55,
        'lastSeen': now.toIso8601String(),
      },
    ];
    return base;
  }

  Map<String, dynamic> rules(int daily) {
    final r = ruleSetPayload('child-1');
    r['screenTime'] = {
      ...(r['screenTime'] as Map<String, dynamic>),
      'dailyLimitMinutes': daily,
      'weekendLimitMinutes': daily,
    };
    return r;
  }

  Map<String, dynamic> history(int bonus) => {
        'items': [
          if (bonus > 0)
            commandJson('grant', 'bonus_time', 'acked', now, ackedAt: now)
              ..['payload'] = {'minutes': bonus},
        ],
      };

  // The shape `GET /v1/reports/insights` returns for the same day.
  Map<String, dynamic> insights({
    required int used,
    required int limit,
    required int bonus,
    List<Map<String, dynamic>> apps = const [],
  }) {
    final base = limit <= 0 || limit >= 1440 ? limit : limit + bonus;
    final effective = base > 1440 ? 1440 : base;
    return {
      'childId': 'child-1',
      'days': 7,
      'totalAppMinutes': used,
      'avgDailyMinutes': (used / 7).round(),
      'categories': const <dynamic>[],
      'apps': const <dynamic>[],
      'trend': [
        {'day': today, 'minutes': used, 'limitMinutes': effective},
      ],
      'limitRings': {
        'daily': {
          'usedMinutes': used,
          'limitMinutes': limit,
          'bonusMinutes': bonus,
          'effectiveLimitMinutes': effective,
        },
        'apps': apps,
      },
      'timeline': const <dynamic>[],
      'summary': {
        'totalAppMinutes': used,
        'topApps': const <dynamic>[],
        'urlVisits': 0,
        'socialConcerns': 0,
        'calls': 0,
        'sms': 0,
      },
    };
  }

  Future<AppLocalizations> pump(
    WidgetTester tester,
    Widget screen, {
    Map<String, dynamic>? me,
    int limit = 120,
    int bonus = 0,
    int used = 45,
    List<Map<String, dynamic>> apps = const [],
    FakeRoute? rulesRoute,
    FakeRoute? historyRoute,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final api = FakeApiClient({
      ...standardRoutes(familyMe: me ?? family(minutes: used), alerts: const []),
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/rules/child-1': rulesRoute ?? (_) => rules(limit),
      'GET /v1/devices/dev-1/commands/history':
          historyRoute ?? (_) => history(bonus),
      'GET /v1/reports/usage': (_) => {
            'childId': 'child-1',
            'days': 1,
            'totalMinutes': used,
            'series': [
              {'day': today, 'minutes': used, 'apps': <dynamic>[]},
            ],
          },
      'GET /v1/reports/insights': (_) =>
          insights(used: used, limit: limit, bonus: bonus, apps: apps),
    });
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => now),
      ],
      child: MaterialApp(
        locale: locale,
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: screen,
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    return lookupAppLocalizations(locale);
  }

  const screenTime = ScreenTimeScreen(childId: 'child-1');
  const caveatKey = ValueKey('screenTimeCaveat');

  group('the same family on all three screens (#1960)', () {
    final cases = <String, ({int limit, int bonus, int? effective})>{
      'a 2 h limit': (limit: 120, bonus: 0, effective: 120),
      'a 2 h limit with 30 extra minutes': (limit: 120, bonus: 30, effective: 150),
      'a 2 h limit lifted for the rest of today': (limit: 120, bonus: 1440, effective: null),
      'a permanent No limit': (limit: 1440, bonus: 0, effective: null),
    };

    for (final code in const ['en', 'ar']) {
      for (final entry in cases.entries) {
        testWidgets('$code: ${entry.key}', (tester) async {
          final c = entry.value;
          final locale = Locale(code);
          final lifted = c.bonus == 1440;

          final l10n = await pump(tester, const HomeP07Screen(),
              limit: c.limit, bonus: c.bonus, locale: locale);
          final used = formatScreenMinutes(l10n, 45);
          final limit =
              c.effective == null ? null : formatScreenMinutes(l10n, c.effective!);
          expect(
            find.text(limit == null
                ? l10n.homeRecordedNoLimit(used)
                : l10n.homeRecordedOfLimit(used, limit)),
            findsOneWidget,
            reason: 'Home',
          );

          await pump(tester, screenTime,
              limit: c.limit, bonus: c.bonus, locale: locale);
          if (limit == null) {
            expect(find.text(l10n.stUsedToday(used)), findsOneWidget,
                reason: 'Screen time');
            expect(find.text(l10n.homeNoLimitToday),
                lifted ? findsOneWidget : findsNothing,
                reason: 'Screen time');
            expect(find.text(l10n.stNoLimitSet),
                lifted ? findsNothing : findsOneWidget,
                reason: 'Screen time');
          } else {
            expect(find.text(l10n.stUsedOf(used, limit)), findsOneWidget,
                reason: 'Screen time');
            expect(
                find.text(l10n.stLeftToday(
                    formatScreenMinutes(l10n, c.effective! - 45))),
                findsOneWidget,
                reason: 'Screen time');
          }
          expect(find.byKey(caveatKey), findsOneWidget);

          await pump(tester, const ReportsScreen(childId: 'child-1'),
              limit: c.limit, bonus: c.bonus, locale: locale);
          final card =
              find.byKey(const ValueKey('insightsLimitRingsSection'));
          Finder inCard(String text) =>
              find.descendant(of: card, matching: find.text(text));
          expect(inCard(l10n.insightsRingRecordedOnly(used)), findsOneWidget,
              reason: 'Insights');
          expect(
            inCard(limit != null
                ? l10n.insightsRingLimitOnly(limit)
                : lifted
                    ? l10n.homeNoLimitToday
                    : l10n.insightsNoDailyLimit),
            findsOneWidget,
            reason: 'Insights',
          );
        });
      }
    }
  });

  group('Screen time: a figure that Home calls unavailable (#1929)', () {
    final unknownAmount = <String, Map<String, dynamic>>{
      'from a usage day that has passed': family(usageDay: yesterday),
      'missing from the answer': family(omitMinutes: true),
      'that is not a number': family(minutes: 'soon'),
    };
    for (final entry in unknownAmount.entries) {
      testWidgets('Screen time: an amount ${entry.key} is not "left today"',
          (tester) async {
        final l10n = await pump(tester, screenTime, me: entry.value);
        expect(find.text(l10n.homeRecordedUnavailable), findsOneWidget);
        expect(find.text(l10n.homeLimitOnly('2 h')), findsOneWidget,
            reason: 'the limit itself is known');
        expect(find.textContaining('left today'), findsNothing);
        expect(find.textContaining('used'), findsNothing);
        expect(find.byKey(caveatKey), findsNothing,
            reason: 'there is no recorded time to qualify');

        await pump(tester, const HomeP07Screen(), me: entry.value);
        expect(find.text(l10n.homeRecordedUnavailable), findsOneWidget,
            reason: 'Home says the same');
      });
    }

    testWidgets('Screen time: extra time that failed to load hides the limit, not the amount',
        (tester) async {
      FakeRoute failed() => (_) => const FakeHttpError(503, {'error': 'unavailable'});
      final l10n = await pump(tester, screenTime, historyRoute: failed());
      expect(find.text(l10n.stUsedToday('45 min')), findsOneWidget);
      expect(find.text(l10n.homeLimitUnavailable), findsOneWidget);
      expect(find.textContaining('left today'), findsNothing,
          reason: 'extra time may have been given, so what is left is unknown');

      await pump(tester, const HomeP07Screen(), historyRoute: failed());
      expect(find.textContaining(l10n.homeLimitUnavailable), findsOneWidget,
          reason: 'Home says the same');
    });

    testWidgets('Screen time: rules that fail to refresh hide the limit, not the amount',
        (tester) async {
      var fail = false;
      final l10n = await pump(tester, screenTime,
          rulesRoute: (_) => fail
              ? const FakeHttpError(503, {'error': 'unavailable'})
              : rules(120));
      expect(find.text(l10n.stLeftToday('1 h 15 min')), findsOneWidget);

      fail = true;
      ProviderScope.containerOf(tester.element(find.byType(ScreenTimeScreen)))
          .invalidate(rulesProvider('child-1'));
      // The failed request has to come back first: nothing animates while it is under way.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.text(l10n.stUsedToday('45 min')), findsOneWidget);
      expect(find.text(l10n.homeLimitUnavailable), findsOneWidget);
      expect(find.textContaining('left today'), findsNothing);
    });

    testWidgets('Screen time: a permanent No limit needs no extra-time history',
        (tester) async {
      final l10n = await pump(tester, screenTime,
          limit: 1440,
          historyRoute: (_) =>
              const FakeHttpError(503, {'error': 'unavailable'}));
      expect(find.text(l10n.stNoLimitSet), findsOneWidget);
      expect(find.text(l10n.homeLimitUnavailable), findsNothing);
    });
  });

  group('percent label on the per-app rings (#1977)', () {
    test('percent label never enters the next colour band early', () {
      const expected = <(int, int), int>{
        (0, 0): 0,
        (0, 60): 0,
        (23, 40): 57,
        (200, 300): 67,
        (159, 200): 79,
        (239, 300): 79,
        (4, 5): 80,
        (240, 300): 80,
        (260, 300): 87,
        (299, 300): 99,
        (300, 300): 100,
        (302, 300): 101,
        (95, 60): 158,
      };
      expected.forEach((input, percent) {
        expect(limitRingPercent(input.$1, input.$2), percent,
            reason: '${input.$1} of ${input.$2}');
      });
    });

    for (final code in const ['en', 'ar']) {
      testWidgets('percent label on the tile, $code', (tester) async {
        final l10n = await pump(
          tester,
          const ReportsScreen(childId: 'child-1'),
          locale: Locale(code),
          apps: [
            for (final (i, used) in const [239, 299, 300].indexed)
              {
                'packageId': 'app.$i',
                'name': 'App $i',
                'category': 'video',
                'usedMinutes': used,
                'limitMinutes': 300,
              },
          ],
        );
        for (final (i, percent) in const [79, 99, 100].indexed) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('appLimitRing-app.$i')),
              matching: find.text(l10n.insightsSharePercent(percent)),
            ),
            findsOneWidget,
          );
        }
      });
    }

    for (final scale in const [1.0, 2.0]) {
      testWidgets('percent label is left out of the ring only when text is enlarged, x$scale',
          (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final l10n = await pump(
          tester,
          const ReportsScreen(childId: 'child-1'),
          apps: const [
            {
              'packageId': 'app.0',
              'name': 'App 0',
              'category': 'video',
              'usedMinutes': 95,
              'limitMinutes': 60,
            },
          ],
        );
        Finder inTile(String text) => find.descendant(
              of: find.byKey(const ValueKey('appLimitRing-app.0')),
              matching: find.text(text),
            );
        expect(inTile(l10n.insightsSharePercent(158)),
            scale == 1.0 ? findsOneWidget : findsNothing);
        expect(inTile(l10n.insightsRingUsedOfLimit('1 h 35 min', '1 h')),
            findsOneWidget,
            reason: 'the figures stay readable beside the ring');
      });
    }
  });

  // UI/UX review of #2122: a full neutral circle beside red app rings reads as "fine".
  group('the daily ring in Insights (#2122)', () {
    for (final (used, shown) in const [(1, true), (119, true), (120, false), (285, false)]) {
      testWidgets('$used of 120 minutes ${shown ? 'has' : 'has no'} ring',
          (tester) async {
        final l10n = await pump(
            tester, const ReportsScreen(childId: 'child-1'), used: used);
        expect(find.byKey(const ValueKey('dailyLimitRing')),
            shown ? findsOneWidget : findsNothing);
        expect(
            find.text(l10n.insightsRingRecordedOnly(
                formatScreenMinutes(l10n, used))),
            findsOneWidget);
        expect(find.text(l10n.insightsRingLimitOnly('2 h')), findsOneWidget);
      });
    }
  });
}
