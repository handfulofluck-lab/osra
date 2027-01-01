import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/rules/screen_time_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/family/family_screen.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/settings/settings_screen.dart'
    show p22SettingsEnabledProvider;
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/controls_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/providers/pairing_session_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> paths) async {
    final loader = FontLoader(family);
    var count = 0;
    for (final p in paths) {
      final f = File(p);
      if (f.existsSync()) {
        loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
        count++;
      }
    }
    if (count > 0) await loader.load();
  }

  final sdk = Platform.environment['FLUTTER_ROOT'] ?? 'C:/KARIM/tools/flutter';
  await load('Roboto', [
    'test/fonts/roboto-regular.ttf',
    'test/fonts/roboto-medium.ttf',
    'test/fonts/roboto-bold.ttf',
  ]);
  await load('NotoNaskhArabic', [
    '$sdk/engine/src/flutter/txt/third_party/fonts/NotoNaskhArabic-Regular.ttf',
  ]);
  await load('MaterialIcons', [
    '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _loadFonts();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  final weekdayNow = DateTime.utc(2026, 11, 26, 12, 30); // Thursday 16:30 UAE
  const frameBoundaryKey = ValueKey('p07FrameRepaintBoundary');

  List<Object> drainExceptions(WidgetTester tester) {
    final exceptions = <Object>[];
    while (true) {
      final e = tester.takeException();
      if (e == null) return exceptions;
      exceptions.add(e);
    }
  }

  Future<void> flushHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Finder homeVerticalScrollable() => find.descendant(
        of: find.byKey(const ValueKey('p07HomeList')),
        matching: find.byType(Scrollable),
      );

  Map<String, FakeRoute> p07Routes({
    Map<String, dynamic>? familyMe,
    List<Map<String, dynamic>>? alerts,
  }) {
    final items = alerts ?? const <Map<String, dynamic>>[];
    return {
      ...standardRoutes(familyMe: familyMe, alerts: items, unacked: items.length),
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
      'GET /v1/alerts': (req) {
        if (req.query['ack'] == 'false') {
          final unackedItems =
              items.where((a) => a['acknowledged'] != true).toList();
          return {
            'items': unackedItems,
            'total': unackedItems.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': unackedItems.length, 'page': 1, 'limit': 50},
          };
        }
        return {
          'items': items,
          'total': items.length,
          'page': 1,
          'limit': 50,
        };
      },
    };
  }

  Widget buildP07App({
    required FakeApiClient api,
    Locale locale = const Locale('en'),
    ThemeMode themeMode = ThemeMode.light,
    double textScale = 1.0,
    Size size = const Size(390, 844),
    Widget? initialScreen,
    bool p07Enabled = true,
    bool p22Enabled = false,
    Duration bonusHold = const Duration(seconds: 5),
    DateTime? now,
    ActivePairingSession? activePairing,
  }) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => initialScreen ?? const DashboardScreen(),
          routes: [
            GoRoute(
              path: 'alerts',
              builder: (_, __) => const AlertsScreen(),
              routes: [
                GoRoute(
                  path: ':id',
                  builder: (_, s) => AlertDetailScreen(
                    alertId: s.pathParameters['id']!,
                    initialAlert: s.extra is Alert ? s.extra as Alert : null,
                  ),
                ),
              ],
            ),
          ],
        ),
        GoRoute(
          path: '/child/:id',
          builder: (_, s) =>
              ChildDetailScreen(childId: s.pathParameters['id']!),
          routes: [
            GoRoute(
              path: 'commands',
              builder: (_, s) => Scaffold(
                key: ValueKey('commands-${s.pathParameters['id']}'),
              ),
            ),
          ],
        ),
      ],
    );

    return ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p07HomeEnabledProvider.overrideWithValue(p07Enabled),
        if (p22Enabled) p22SettingsEnabledProvider.overrideWithValue(true),
        p07BonusHoldDurationProvider.overrideWithValue(bonusHold),
        clockProvider.overrideWithValue(() => now ?? weekdayNow),
        if (activePairing != null)
          activePairingSessionProvider.overrideWith((_) => activePairing),
        placemarkLookupProvider.overrideWithValue(
          (lat, lng, loc) async => [
            Placemark(
              subLocality: loc.languageCode == 'ar' ? 'البرشاء' : 'Al Barsha',
              locality: loc.languageCode == 'ar' ? 'دبي' : 'Dubai',
            ),
          ],
        ),
      ],
      child: RepaintBoundary(
        key: frameBoundaryKey,
        child: MaterialApp.router(
          debugShowCheckedModeBanner: false,
          locale: locale,
          theme: AppTheme.light.copyWith(
            textTheme: AppTheme.light.textTheme.apply(
              fontFamily: 'Roboto',
              fontFamilyFallback: const ['NotoNaskhArabic'],
            ),
          ),
          darkTheme: AppTheme.dark.copyWith(
            textTheme: AppTheme.dark.textTheme.apply(
              fontFamily: 'Roboto',
              fontFamilyFallback: const ['NotoNaskhArabic'],
            ),
          ),
          themeMode: themeMode,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              size: size,
              textScaler: TextScaler.linear(textScale),
            ),
            child: Directionality(
              textDirection: const ['ar', 'ur'].contains(locale.languageCode)
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              child: child!,
            ),
          ),
        ),
      ),
    );
  }

  group('G5 time-left formula & honest state words', () {
    for (final offsetHours in [3, 8]) {
      test('drops a stale usage total across family midnight at UTC+$offsetHours', () {
        final midnight = DateTime.utc(2026, 12, 12)
            .subtract(Duration(hours: offsetHours));
        const rules = RuleSet(
          screenTime: ScreenTimeRule(
            dailyLimitMinutes: 60,
            weekendLimitMinutes: 90,
            schoolDays: [1, 2, 3, 4, 6],
          ),
        );
        HomeTimeSummary summary(int minutes, String day, DateTime now) =>
            computeHomeTimeSummary(
              usedMinutes: minutes,
              usageDay: day,
              rules: rules,
              now: now,
              utcOffsetMinutes: offsetHours * 60,
              primaryDeviceHistory: const [],
            );

        // Mutants: keep the stale 40 minutes at midnight, use UTC, or treat
        // Saturday as a weekend even when this family lists it as a school day.
        final justBefore = midnight.subtract(const Duration(minutes: 1));
        expect(summary(40, '2026-12-11', justBefore).remainingMinutes, 50);
        expect(summary(40, '2026-12-11', midnight).remainingMinutes, 60);
        expect(summary(5, '2026-12-12', midnight).remainingMinutes, 55);
      });
    }

    /// Mutant: read `ruleSet.bonusMinutesToday` (which never resets on the server)
    /// and `effectiveLimitMinutes` jumps from 120 to 210 on a day with 0 acked grants.
    test('ignores stale ruleSet.bonusMinutesToday and counts only today acked bonus_time commands', () {
      final rules = RuleSet.fromJson({
        'bonusMinutesToday': 90,
        'screenTime': {'dailyLimitMinutes': 120, 'weekendLimitMinutes': 180},
      });
      final summaryWithoutAck = computeHomeTimeSummary(
        usedMinutes: 45,
        rules: rules,
        now: weekdayNow,
        utcOffsetMinutes: 240,
        primaryDeviceHistory: [
          DeviceCommand(
            id: 'cmd-pending',
            deviceId: 'dev-1',
            type: 'bonus_time',
            status: 'pending',
            payload: const {'minutes': 30},
            createdAt: weekdayNow,
          ),
          DeviceCommand(
            id: 'cmd-yesterday',
            deviceId: 'dev-1',
            type: 'bonus_time',
            status: 'acked',
            payload: const {'minutes': 30},
            ackedAt: weekdayNow.subtract(const Duration(days: 1)),
          ),
        ],
      );
      expect(summaryWithoutAck.effectiveLimitMinutes, 120);
      expect(summaryWithoutAck.remainingMinutes, 75);

      final summaryWithTodayAck = computeHomeTimeSummary(
        usedMinutes: 45,
        rules: rules,
        now: weekdayNow,
        utcOffsetMinutes: 240,
        primaryDeviceHistory: [
          DeviceCommand(
            id: 'cmd-today-acked',
            deviceId: 'dev-1',
            type: 'bonus_time',
            status: 'acked',
            payload: const {'minutes': 15},
            ackedAt: weekdayNow.subtract(const Duration(minutes: 10)),
          ),
        ],
      );
      expect(summaryWithTodayAck.effectiveLimitMinutes, 135);
      expect(summaryWithTodayAck.remainingMinutes, 90);
    });

    /// Mutant: use `dailyLimitMinutes` on Saturday/Sunday and `effectiveLimitMinutes`
    /// returns 120 instead of 180.
    test('uses weekendLimitMinutes on Saturday and Sunday when positive', () {
      const rules = RuleSet(
        screenTime:
            ScreenTimeRule(dailyLimitMinutes: 120, weekendLimitMinutes: 180),
      );
      final saturdayUtc = DateTime.utc(2026, 11, 28, 10, 0); // Saturday
      final sat = computeHomeTimeSummary(
        usedMinutes: 60,
        rules: rules,
        now: saturdayUtc,
        utcOffsetMinutes: 240,
        primaryDeviceHistory: const [],
      );
      expect(sat.effectiveLimitMinutes, 180);
      expect(sat.remainingMinutes, 120);
    });

    /// Mutant: fall back to `ruleSet.bonusMinutesToday` when a same-day grant ages
    /// out of `primaryDeviceHistory`, inflating `effectiveLimitMinutes` from stale
    /// cross-day server state instead of conservatively clamping `remainingMinutes` at 0.
    test('conservatively drops a grant that aged out of the bounded history window and clamps remaining at 0', () {
      final rules = RuleSet.fromJson({
        'bonusMinutesToday': 60,
        'screenTime': {'dailyLimitMinutes': 120, 'weekendLimitMinutes': 180},
      });
      final boundedWindow = List<DeviceCommand>.generate(
        100,
        (i) => DeviceCommand(
          id: 'cmd-newer-$i',
          deviceId: 'dev-1',
          type: 'locate_now',
          status: 'acked',
          ackedAt: weekdayNow.subtract(Duration(seconds: i)),
        ),
      );
      final agedOut = computeHomeTimeSummary(
        usedMinutes: 130,
        rules: rules,
        now: weekdayNow,
        utcOffsetMinutes: 240,
        primaryDeviceHistory: boundedWindow,
      );
      expect(agedOut.effectiveLimitMinutes, 120);
      expect(agedOut.remainingMinutes, 0);
      expect(agedOut.progress, 1.0);
    });
  });

  group('No-limit delivery and Arabic extra-time layout', () {
    for (final reason in ['rule', 'grant']) {
      testWidgets('1584 leaves out the countdown for a 1440-minute $reason', (tester) async {
        final rules = ruleSetPayload('child-1');
        if (reason == 'rule') {
          (rules['screenTime'] as Map<String, dynamic>)['dailyLimitMinutes'] = 1440;
        }
        final grant = commandJson(
          'rest-of-today', 'bonus_time', 'acked', weekdayNow,
          ackedAt: weekdayNow,
        )..['payload'] = {'minutes': 1440};
        final api = FakeApiClient({
          ...p07Routes(),
          'GET /v1/rules/child-1': (_) => rules,
          'GET /v1/devices/dev-1/commands/history': (_) => {
            'items': [if (reason == 'grant') grant],
          },
        });
        await tester.pumpWidget(buildP07App(api: api));
        await flushHttp(tester);
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
        expect(find.byKey(const ValueKey('homeTimeLeft-child-1')), findsNothing);
      });
    }

    testWidgets('1584 keeps the Arabic two-hour label on one line at 390px', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(buildP07App(api: FakeApiClient(p07Routes()), locale: const Locale('ar')));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      final action = find.byKey(const ValueKey('homeActionPlus120-child-1'));
      await tester.scrollUntilVisible(action, 120, scrollable: homeVerticalScrollable());
      final label = find.descendant(of: action, matching: find.text('+ساعتان'));
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      final boxes = paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 7),
        boxHeightStyle: ui.BoxHeightStyle.max,
      );
      expect(boxes.map((box) => box.top.round()).toSet(), hasLength(1));
    });
  });

  group('Feature switch & excluded anti-patterns', () {
    /// Mutant: drop the `p07HomeEnabledProvider` check in `DashboardScreen.build`
    /// and the fallback renders `HomeP07Screen` even when the switch is false.
    testWidgets('switch off renders legacy DashboardScreen; switch on renders HomeP07Screen without wellbeing or swipe', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'GET /v1/reports/wellbeing/child-1': (_) => {
              'childId': 'child-1',
              'score': 85,
              'components': {'screenTime': 90, 'social': 80, 'safety': 85},
            },
        'GET /v1/reports/wellbeing/child-2': (_) => {
              'childId': 'child-2',
              'score': 92,
              'components': {'screenTime': 92, 'social': 92, 'safety': 92},
            },
      });

      await tester.pumpWidget(buildP07App(api: api, p07Enabled: false));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(find.byType(HomeP07Screen), findsNothing);
      expect(find.byKey(const ValueKey('dashboardCardsList')), findsOneWidget);

      await tester.pumpWidget(buildP07App(api: api, p07Enabled: true));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(find.byType(HomeP07Screen), findsOneWidget);
      expect(find.textContaining('Wellbeing'), findsNothing);
      expect(find.byType(PageView), findsNothing);
      expect(find.textContaining('Ask OSRA'), findsNothing);
    });
  });

  group('Child filter chips, Needs you (A9, A10, requests, safety alerts), and 4 tabs', () {
    /// Mutant: default `_selectedChildId` to the first child instead of `null` (`All`)
    /// and Sam's card disappears on initial open.
    testWidgets('All chip is default and tapping a child chip filters to that child only', (tester) async {
      final api = FakeApiClient(p07Routes());
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeChildCard-child-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeChildCard-child-2')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('homeFilterChip-child-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('homeChildCard-child-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeChildCard-child-2')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('homeFilterChip-all')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('homeChildCard-child-2')), findsOneWidget);
    });

    /// #1812 (UI/UX Bureau 7659133682): when a child chip is selected, the Material check mark
    /// replaces the avatar in the same slot so the initial is never covered.
    /// Mutant: pass `avatar: CircleAvatar(...)` unconditionally even when `selected == true`
    /// -> the `selectedChip.avatar, isNull` and `CircleAvatar` assertions fail immediately.
    testWidgets('#1812: selected child filter chip replaces avatar with check mark while unselected chips keep avatar', (tester) async {
      final api = FakeApiClient(p07Routes());
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final child1Finder = find.byKey(const ValueKey('homeFilterChip-child-1'));
      final child2Finder = find.byKey(const ValueKey('homeFilterChip-child-2'));

      // Initially "All" is selected: both child chips are unselected and show their avatar initials.
      expect(find.descendant(of: child1Finder, matching: find.byType(CircleAvatar)), findsOneWidget);
      expect(find.descendant(of: child2Finder, matching: find.byType(CircleAvatar)), findsOneWidget);

      // Select child-1: its avatar is replaced by the check mark; child-2 keeps its avatar.
      await tester.tap(child1Finder);
      await tester.pumpAndSettle();
      final selectedChip = tester.widget<ChoiceChip>(child1Finder);
      final unselectedChip = tester.widget<ChoiceChip>(child2Finder);
      expect(selectedChip.selected, isTrue);
      expect(selectedChip.showCheckmark, isTrue);
      expect(selectedChip.avatar, isNull);
      expect(find.descendant(of: child1Finder, matching: find.byType(CircleAvatar)), findsNothing);
      expect(unselectedChip.selected, isFalse);
      expect(unselectedChip.avatar, isNotNull);
      expect(find.descendant(of: child2Finder, matching: find.byType(CircleAvatar)), findsOneWidget);

      // Returning to "All" restores child-1's avatar.
      await tester.tap(find.byKey(const ValueKey('homeFilterChip-all')));
      await tester.pumpAndSettle();
      expect(find.descendant(of: child1Finder, matching: find.byType(CircleAvatar)), findsOneWidget);
    });

    /// Mutant: ack the safety alert on tapping `Review` instead of navigating to `/alerts/:id`
    /// and `POST /v1/alerts/:id/ack` fires without parent review.
    testWidgets('Needs you renders A9 MFA reset, A10 pairing claim, requests (no note, no 1h), and Review navigation', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(
          alerts: [
            {
              'id': 'req-time-1',
              'childId': 'child-1',
              'deviceId': 'dev-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'Time request',
              'body': 'Body',
              'metadata': {
                'requestType': 'time',
                'reason': 'daily_limit',
                'minutes': '30',
                'packageId': 'com.mojang.minecraftpe',
                'note': 'please dad',
              },
              'createdAt': weekdayNow.toIso8601String(),
              'acknowledged': false,
            },
            {
              'id': 'req-app-1',
              'childId': 'child-1',
              'severity': 'info',
              'category': 'app_blocked',
              'title': 'App request',
              'body': 'Body',
              'metadata': {
                'requestType': 'access',
                'packageId': 'com.roblox.client',
                'appName': 'Roblox',
              },
              'createdAt': weekdayNow.toIso8601String(),
              'acknowledged': false,
            },
            {
              'id': 'urgent-1',
              'childId': 'child-2',
              'severity': 'critical',
              'category': 'sos',
              'title': 'SOS pressed',
              'body': 'SOS body',
              'createdAt': weekdayNow.toIso8601String(),
              'acknowledged': false,
            },
          ],
        ),
        'GET /v1/auth/mfa/reset/pending': (_) => {
              'requests': [
                {
                  'requestId': 'rst-1',
                  'requesterName': 'Fatima',
                  'requesterRole': 'co-parent',
                  'state': 'witness_pending',
                  'windowEndsAt': weekdayNow
                      .add(const Duration(minutes: 10))
                      .toIso8601String(),
                },
              ],
            },
        'GET /v1/devices/pair/482916/claim': (_) => {
              'status': 'pending',
              'claimId': 'claim-1',
              'platform': 'android',
              'model': 'Galaxy A54',
              'osVersion': '14',
            },
        'POST /v1/devices/pair/claims/claim-1/approve': (_) => {'ok': true},
        'POST /v1/alerts/req-time-1/ack': (_) => {'ok': true},
        'POST /v1/alerts/req-app-1/ack': (_) => {'ok': true},
      });

      await tester.pumpWidget(
        buildP07App(
          api: api,
          activePairing: ActivePairingSession(
            code: '482916',
            childId: 'child-1',
            expiresAt: weekdayNow.add(const Duration(minutes: 5)),
          ),
        ),
      );
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeNeedsYouSection')), findsOneWidget);
      expect(find.byKey(const ValueKey('mfaResetPendingBanner')), findsOneWidget);
      expect(find.byKey(const ValueKey('homePairingClaimBanner')), findsOneWidget);

      // Karim 17:02 & 17:04 + P-20 (#1200): whole-day screen time wording, zero child note, zero "Allow 1 hour".
      expect(find.textContaining('asked for 30 more minutes today'), findsOneWidget);
      expect(find.textContaining('please dad'), findsNothing);
      expect(find.textContaining('Allow 1 hour'), findsNothing);
      expect(find.byKey(const ValueKey('homeReqAllow-req-app-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeReqKeepBlocked-req-app-1')), findsOneWidget);

      // Approve A10 pairing claim right from Home.
      await tester.tap(find.byKey(const ValueKey('homePairClaimAllow')));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/devices/pair/claims/claim-1/approve'), hasLength(1));

      // Safety alert Review navigates to detail and NEVER auto-acks.
      final reviewBtn = find.byKey(const ValueKey('homeSafetyAlertsReviewButton'));
      await tester.scrollUntilVisible(
        reviewBtn,
        120,
        scrollable: homeVerticalScrollable(),
      );
      await tester.pumpAndSettle();
      await tester.tap(reviewBtn);
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDetailScreen), findsOneWidget);
      expect(api.calls('POST', '/v1/alerts/urgent-1/ack'), isEmpty);
    });

    // Mutant: Home only looks at server acknowledgement, so all 13 alerts
    // still appear to need review after a local mark-read.
    testWidgets('local read marks clear the Home safety count without acknowledging alerts',
        (tester) async {
      final alerts = List.generate(13, (i) => <String, dynamic>{
            'id': 'safety-$i',
            'childId': 'child-1',
            'severity': 'warning',
            'category': 'tamper',
            'title': 'Safety alert',
            'createdAt': weekdayNow.toIso8601String(),
            'acknowledged': false,
            'attemptCount': 1,
          });
      final api = FakeApiClient(p07Routes(alerts: alerts));
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('homeSafetyAlertsCard'));
      await tester.scrollUntilVisible(card, 120, scrollable: homeVerticalScrollable());
      expect(find.text('13 safety alerts to review'), findsOneWidget);
      final container = ProviderScope.containerOf(tester.element(card));
      final marks = container.read(alertsBulkProvider.notifier);
      await marks.markRead(alerts.map(Alert.fromJson));
      await tester.pumpAndSettle();
      expect(card, findsNothing);
      expect(api.calls('POST', '/v1/alerts/safety-0/ack'), isEmpty);
    });

    // #1433 mutant: drop the `accessRequestResolution == null` check from the Home request-card
    // predicate and the answered request reappears as a card a parent can answer again.
    testWidgets('#1433 an answered access request is not a Home request card', (tester) async {
      Map<String, dynamic> request(String id, {Map<String, dynamic>? resolution}) => {
            'id': id,
            'childId': 'child-1',
            'deviceId': 'dev-1',
            'severity': 'warning',
            'category': 'app_blocked',
            'title': 'Access requested',
            'body': 'Child requested access to com.example.security',
            'metadata': {
              'packageId': 'com.example.security',
              'appName': 'Metadata Security',
              'requestType': 'access',
            },
            'createdAt': weekdayNow.toIso8601String(),
            'acknowledged': false,
            if (resolution != null) 'accessRequestResolution': resolution,
          };

      final api = FakeApiClient(p07Routes(alerts: [
        request('answered', resolution: {
          'action': 'kept_blocked',
          'actorName': 'Parent One',
          'actorParentId': 'parent-1',
          'resolvedAt': weekdayNow.toIso8601String(),
        }),
        request('open'),
      ]));
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final openCard = find.byKey(const ValueKey('homeRequestCard-open'));
      await tester.scrollUntilVisible(openCard, 120, scrollable: homeVerticalScrollable());
      expect(openCard, findsOneWidget);
      expect(find.byKey(const ValueKey('homeRequestCard-answered')), findsNothing);
    });

    /// Mutant: read `GET /v1/devices/pair/:code/claim` only once on mount without
    /// scheduling a waiting poll, and `homePairingClaimBanner` remains absent
    /// after the child claims the code while Home is already open.
    testWidgets('A10 live arrival: pairing claim starting as waiting advances to pending on Home without manual refresh', (tester) async {
      var claimState = <String, dynamic>{'status': 'waiting'};
      final api = FakeApiClient({
        ...p07Routes(),
        'GET /v1/devices/pair/482916/claim': (_) => claimState,
      });

      await tester.pumpWidget(
        buildP07App(
          api: api,
          activePairing: ActivePairingSession(
            code: '482916',
            childId: 'child-1',
            expiresAt: weekdayNow.add(const Duration(minutes: 5)),
          ),
        ),
      );
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homePairingClaimBanner')), findsNothing);

      claimState = <String, dynamic>{
        'status': 'pending',
        'claimId': 'claim-live-1',
        'platform': 'android',
        'model': 'Pixel 8a',
        'osVersion': '15',
      };

      await tester.pump(const Duration(seconds: 2));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homePairingClaimBanner')), findsOneWidget);
      expect(find.textContaining('Pixel 8a'), findsOneWidget);
    });

    /// Mutant: call `POST /v1/controls/children/:id/bonus` + `POST /v1/alerts/:id/ack`
    /// from Home instead of `POST /v1/alerts/:id/time-decision`, or drop the card on
    /// `unacknowledgedAlertsProvider` refresh before showing a 409 winning caregiver receipt.
    testWidgets('G4 + P-20 on Home: +15, +30, Not today use POST /v1/alerts/:id/time-decision and 409 displays winning caregiver receipt', (tester) async {
      var timeResolvedOnServer = false;
      final alertsList = <Map<String, dynamic>>[
        {
          'id': 'req-decide-1',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '15',
          },
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
        },
      ];

      final api = FakeApiClient({
        ...p07Routes(alerts: alertsList),
        'GET /v1/alerts': (req) {
          final visible = req.query['ack'] == 'false' && timeResolvedOnServer
              ? const <Map<String, dynamic>>[]
              : alertsList;
          return {
            'items': visible,
            'total': visible.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': visible.length, 'page': 1, 'limit': 50},
          };
        },
        'POST /v1/alerts/req-decide-1/time-decision': (_) {
          timeResolvedOnServer = true;
          return const FakeHttpError(409, {
            'error': 'time_request_already_resolved',
            'resolution': {
              'action': 'grant',
              'minutes': 30,
              'actorName': 'Sarah',
              'resolvedAt': '2026-11-26T12:28:00Z',
            },
          });
        },
      });

      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('time-request-grant-15')), findsOneWidget);
      expect(find.byKey(const ValueKey('time-request-grant-30')), findsOneWidget);
      expect(find.byKey(const ValueKey('time-request-decline')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('time-request-grant-15')));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final decisionCalls = api.calls('POST', '/v1/alerts/req-decide-1/time-decision');
      expect(decisionCalls, hasLength(1));
      expect(decisionCalls.single.body, {'action': 'grant', 'minutes': 15});
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), isEmpty);
      expect(api.calls('POST', '/v1/alerts/req-decide-1/ack'), isEmpty);

      expect(find.byKey(const ValueKey('time-request-receipt')), findsOneWidget);
      expect(find.textContaining('Sarah'), findsOneWidget);
      expect(find.textContaining('already gave 30 minutes today'), findsOneWidget);
      expect(find.byKey(const ValueKey('time-request-grant-15')), findsNothing);
      // Karim 6 Dec: the answered card leaves Home; the receipt is the confirmation snackbar.
      expect(find.byKey(const ValueKey('homeRequestCard-req-decide-1')), findsNothing);
      expect(find.byKey(const ValueKey('homeTimeRequestAnsweredSnack-req-decide-1')),
          findsOneWidget);
    });

    /// Karim 6 Dec 2026: "it should disappear from home once approved and it stays in the logs".
    /// Mutant: keep answered time requests on Home (the old `_resolvedTimeRequests` map, or drop the
    /// `timeRequestResolution == null` filter) and `homeRequestCard-answered-time` / `-tapped` show.
    testWidgets('answered extra-time requests leave Home; the open one stays', (tester) async {
      Map<String, dynamic> timeRequest(String id, {Map<String, dynamic>? resolution}) => {
            'id': id,
            'childId': 'child-1',
            'deviceId': 'dev-1',
            'severity': 'info',
            'category': 'app_blocked',
            'title': 'Time request',
            'body': 'Body',
            'metadata': {
              'requestType': 'time',
              'reason': 'daily_limit',
              'minutes': '15',
            },
            'createdAt': weekdayNow.toIso8601String(),
            'acknowledged': false,
            if (resolution != null) 'timeRequestResolution': resolution,
          };

      var tappedResolved = false;
      final alertsList = <Map<String, dynamic>>[
        // Answered elsewhere but still in an unacknowledged list (stale or re-stamped row).
        timeRequest('answered-time', resolution: {
          'action': 'grant',
          'minutes': 15,
          'actorName': 'Sarah',
          'resolvedAt': weekdayNow.toIso8601String(),
        }),
        timeRequest('tapped'),
        timeRequest('open'),
      ];
      final api = FakeApiClient({
        ...p07Routes(alerts: alertsList),
        'GET /v1/alerts': (req) {
          // The server is slow to drop the answered row: Home must hide it anyway.
          final visible = alertsList;
          return {
            'items': visible,
            'total': visible.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': visible.length, 'page': 1, 'limit': 50},
          };
        },
        'POST /v1/alerts/tapped/time-decision': (_) {
          tappedResolved = true;
          return {
            'resolution': {
              'action': 'grant',
              'minutes': 15,
              'actorName': 'Parent One',
              'resolvedAt': weekdayNow.toIso8601String(),
            },
          };
        },
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeRequestCard-answered-time')), findsNothing);
      final tappedCard = find.byKey(const ValueKey('homeRequestCard-tapped'));
      await tester.scrollUntilVisible(tappedCard, 120, scrollable: homeVerticalScrollable());
      expect(tappedCard, findsOneWidget);

      await tester.tap(find.descendant(
        of: tappedCard,
        matching: find.byKey(const ValueKey('time-request-grant-15')),
      ));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(tappedResolved, isTrue);
      expect(find.byKey(const ValueKey('homeRequestCard-tapped')), findsNothing);
      expect(find.byKey(const ValueKey('homeTimeRequestAnsweredSnack-tapped')), findsOneWidget);
      // UI/UX Bureau (#1573): own tap reads as plain past tense, not "You already gave".
      final tappedSnack =
          find.byKey(const ValueKey('homeTimeRequestAnsweredSnack-tapped'));
      expect(find.descendant(of: tappedSnack, matching: find.textContaining('Gave ')),
          findsOneWidget);
      expect(
          find.descendant(of: tappedSnack, matching: find.textContaining('15 more minutes')),
          findsOneWidget);
      expect(find.textContaining('already'), findsNothing);
      expect(find.byKey(const ValueKey('homeRequestCard-open')), findsOneWidget);
    });

    /// Kimi-Mac (#1573 review): "Not today" is an answer too, whoever gave it.
    /// Mutants: hide only granted requests (filter on `grantedMinutes != null`) and
    /// `homeRequestCard-declined-elsewhere` (declined by another caregiver, no tap here) stays on Home;
    /// drop `answeredRequestIds` and `homeRequestCard-declined` (tapped here, list not yet refetched) stays.
    testWidgets('a declined extra-time request leaves Home too', (tester) async {
      final alertsList = <Map<String, dynamic>>[
        {
          'id': 'declined-elsewhere',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '15',
          },
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
          'timeRequestResolution': {
            'action': 'decline',
            'minutes': null,
            'actorName': 'Sarah',
            'resolvedAt': weekdayNow.toIso8601String(),
          },
        },
        {
          'id': 'declined',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '15',
          },
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
        },
      ];
      final api = FakeApiClient({
        ...p07Routes(alerts: alertsList),
        'POST /v1/alerts/declined/time-decision': (_) => {
              'resolution': {
                'action': 'decline',
                'minutes': null,
                'actorName': 'Parent One',
                'resolvedAt': weekdayNow.toIso8601String(),
              },
            },
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeRequestCard-declined-elsewhere')), findsNothing);
      final card = find.byKey(const ValueKey('homeRequestCard-declined'));
      await tester.scrollUntilVisible(card, 120, scrollable: homeVerticalScrollable());
      await tester.tap(find.descendant(
        of: card,
        matching: find.byKey(const ValueKey('time-request-decline')),
      ));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/alerts/declined/time-decision').single.body,
          {'action': 'decline'});
      expect(find.byKey(const ValueKey('homeRequestCard-declined')), findsNothing);
      expect(find.byKey(const ValueKey('homeTimeRequestAnsweredSnack-declined')), findsOneWidget);
      final declinedSnack =
          find.byKey(const ValueKey('homeTimeRequestAnsweredSnack-declined'));
      expect(
          find.descendant(of: declinedSnack, matching: find.textContaining("Declined ")),
          findsOneWidget);
      expect(
          find.descendant(of: declinedSnack, matching: find.textContaining("'s request")),
          findsOneWidget);
    });

    /// #1602: prior-day unresolved extra-time requests leave Home once server marks
    /// `timeRequestExpired: true` (including cross-timezone family-day boundary), while
    /// current-day pending requests stay actionable and a midnight-crossing 409 removes the card.
    testWidgets(
        'expired prior-day extra-time requests leave Home while current-day pending stays',
        (tester) async {
      final alertsList = <Map<String, dynamic>>[
        {
          'id': 'dec6-expired',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '30',
          },
          'createdAt': '2026-12-06T12:00:00Z',
          'acknowledged': false,
          'timeRequestDay': '2026-12-06',
          'timeRequestExpired': true,
        },
        {
          'id': 'tz-boundary-expired',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '15',
          },
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
          'timeRequestDay': '2026-12-07',
          'timeRequestExpired': true,
        },
        {
          'id': 'dec6-hour-expired',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '60',
          },
          'createdAt': '2026-12-06T12:00:00Z',
          'acknowledged': false,
          'timeRequestDay': '2026-12-06',
          'timeRequestExpired': true,
        },
        {
          'id': 'today-open',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '60',
          },
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
          'timeRequestDay': '2026-12-08',
          'timeRequestExpired': false,
        },
        {
          'id': 'stale-midnight',
          'childId': 'child-1',
          'deviceId': 'dev-1',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {
            'requestType': 'time',
            'reason': 'daily_limit',
            'minutes': '15',
          },
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
          'timeRequestDay': '2026-12-07',
          'timeRequestExpired': false,
        },
      ];
      final api = FakeApiClient({
        ...p07Routes(alerts: alertsList),
        'POST /v1/alerts/stale-midnight/time-decision': (_) =>
            const FakeHttpError(409, {
              'error': 'time_request_expired',
              'timeRequestDay': '2026-12-07',
              'timeRequestExpired': true,
            }),
      });

      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeRequestCard-dec6-expired')), findsNothing);
      expect(find.byKey(const ValueKey('homeRequestCard-dec6-hour-expired')), findsNothing);
      expect(find.byKey(const ValueKey('homeRequestCard-tz-boundary-expired')), findsNothing);
      final openCard = find.byKey(const ValueKey('homeRequestCard-today-open'));
      expect(openCard, findsOneWidget);
      expect(
          find.descendant(
              of: openCard,
              matching: find.byKey(const ValueKey('time-request-grant-60'))),
          findsOneWidget);

      final staleCard = find.byKey(const ValueKey('homeRequestCard-stale-midnight'));
      await tester.scrollUntilVisible(staleCard, 120, scrollable: homeVerticalScrollable());
      expect(staleCard, findsOneWidget);

      await tester.tap(find.descendant(
        of: staleCard,
        matching: find.byKey(const ValueKey('time-request-grant-15')),
      ));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeRequestCard-stale-midnight')), findsNothing);
      expect(find.byKey(const ValueKey('homeTimeRequestAnsweredSnack-stale-midnight')),
          findsOneWidget);
      expect(find.textContaining('Expired — this request was for '), findsOneWidget);
      expect(find.byKey(const ValueKey('homeRequestCard-today-open')), findsOneWidget);
    });

    /// Mutant: omit `FamilyScreen` or settings items on tabs 2 and 3 (A21, A22, A29)
    /// and invited members / MFA / digests become unreachable from P-07.
    testWidgets('4-tab bar switches cleanly between Home, Alerts, Family, and Settings', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'GET /v1/family/invites': (_) => {'items': <dynamic>[]},
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('p07Tab-family')));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(find.byType(FamilyScreen), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('p07Tab-settings')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('homeSettingsAppearance')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeSettingsDigests')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeSettingsMfa')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeSettingsDeleteAccount')), findsOneWidget);
      // UI/UX Bureau, 17:29: "Privacy and data" is the only entry the P-07 home would otherwise strand, since
      // its other way in is the dashboard menu this screen replaces. It shows in both switch states.
      expect(find.byKey(const ValueKey('homeSettingsPrivacy')), findsOneWidget);
    });

    // U103 (#650, UI/UX 7219547601): with P-22 on, the P-07 Settings tab renders P-22's grouped list
    // directly instead of a "Settings -> Settings" hop, while keeping Privacy and data and Sign out reachable.
    // Mutant: reverting `_HomeSettingsTab` to the single `homeSettingsP22` row or omitting
    // `includePrivacyRow: true` fails `settingsList` / `homeSettingsP22` / `homeSettingsPrivacy` assertions.
    testWidgets('U103: with P-22 on, the settings tab renders P-22 grouped list inline with Privacy and Sign out', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'GET /v1/family/invites': (_) => {'items': <dynamic>[]},
      });
      await tester.pumpWidget(buildP07App(api: api, p22Enabled: true));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('p07Tab-settings')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeSettingsP22')), findsNothing,
          reason: 'no Settings -> Settings extra tap');
      expect(find.byKey(const ValueKey('homeSettingsP22Body')), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsList')), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsRow-language')), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsRow-appearance')), findsOneWidget);
      expect(find.byKey(const ValueKey('settingsRow-twoStep')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeSettingsAppearance')), findsNothing);

      final settingsScrollable = find.descendant(
        of: find.byKey(const ValueKey('settingsList')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settingsRow-signOut')),
        120,
        scrollable: settingsScrollable,
      );
      expect(find.byKey(const ValueKey('settingsRow-signOut')), findsOneWidget,
          reason: 'Sign out remains reachable in Account group');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('homeSettingsPrivacy')),
        120,
        scrollable: settingsScrollable,
      );
      expect(find.byKey(const ValueKey('homeSettingsPrivacy')), findsOneWidget,
          reason: 'Privacy and data survives inline P-22 embedding');
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('settingsRow-deleteAccount')),
        120,
        scrollable: settingsScrollable,
      );
      expect(find.byKey(const ValueKey('settingsRow-deleteAccount')), findsOneWidget);
    });
  });

  group('G4 bonus hold-to-Undo, Karim Pause internet + Lock model, and G6 iPhone', () {
    /// Mutant: send `POST /v1/controls/children/:id/bonus` immediately on tap
    /// instead of holding, and tapping Undo still leaves a server bonus call recorded.
    testWidgets('G4: +15 min holds for 5s, Undo cancels locally with 0 POSTs, elapsed sends 1 POST', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'POST /v1/controls/children/child-1/bonus': (_) => ruleSetPayload('child-1'),
      });
      await tester.pumpWidget(buildP07App(api: api, bonusHold: const Duration(seconds: 5)));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final plus15 = find.byKey(const ValueKey('homeActionPlus15-child-1'));
      await tester.scrollUntilVisible(
        plus15,
        120,
        scrollable: homeVerticalScrollable(),
      );
      await tester.pumpAndSettle();
      await tester.tap(plus15);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), isEmpty);
      await tester.tap(find.widgetWithText(SnackBarAction, 'Undo'));
      await tester.pump(const Duration(seconds: 6));
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), isEmpty);

      // Second tap without Undo -> sends after 5s hold.
      await tester.tap(plus15);
      await tester.pump(const Duration(seconds: 5));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), hasLength(1));
      expect(find.byKey(const ValueKey('homeSentToPhone-child-1')), findsOneWidget);
    });

    /// #1577: the bigger extras. Mutant: wiring +1 h to 15 min (the labels are built from the
    /// duration formatter, so a wrong constant would still look plausible on screen).
    testWidgets('G4b: +1 h and +2 h grant 60 and 120 minutes', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'POST /v1/controls/children/child-1/bonus': (_) => ruleSetPayload('child-1'),
      });
      await tester.pumpWidget(buildP07App(api: api, bonusHold: Duration.zero));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final plus60 = find.byKey(const ValueKey('homeActionPlus60-child-1'));
      await tester.scrollUntilVisible(plus60, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(plus60);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus').single.body,
          {'minutes': 60});

      final plus120 = find.byKey(const ValueKey('homeActionPlus120-child-1'));
      await tester.scrollUntilVisible(plus120, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(plus120);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus').last.body,
          {'minutes': 120});
    });

    // Mutant: refresh only familyProvider, or treat a pending resume as already restored.
    testWidgets('pull-to-refresh reads fresh internet receipts and keeps excluded devices distinct', (tester) async {
      var resumed = false;
      const endpoint = '/v1/controls/children/child-1/status';
      final api = FakeApiClient({
        ...p07Routes(familyMe: familyMeMixedDevices()),
        'GET $endpoint': (_) => {
          'paused': !resumed,
          'internetRequest': {
            'action': resumed ? 'resume' : 'pause',
            'devices': [
              {'deviceId': 'dev-1', 'commandId': 'one', 'status': 'acked'},
              {'deviceId': 'dev-3', 'commandId': resumed ? 'two' : null, 'status': 'unknown'},
              {'deviceId': 'old', 'commandId': 'old', 'status': 'unknown'},
            ],
          },
        },
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining('not included'), findsOneWidget);
      expect(find.textContaining('Galaxy Tab'), findsWidgets);
      expect(find.text('Confirmed on 1 of 2 devices'), findsOneWidget);
      expect(api.calls('GET', endpoint), hasLength(1));
      resumed = true;
      await tester.fling(find.byKey(const ValueKey('p07HomeList')), const Offset(0, 470), 1200);
      await tester.pumpAndSettle();
      await flushHttp(tester);
      expect(api.calls('GET', endpoint), hasLength(2));
      expect(find.textContaining('not included'), findsNothing);
      expect(find.textContaining('has not confirmed'), findsOneWidget);
      expect(find.text('Confirmed on 1 of 2 devices'), findsOneWidget);
      expect(find.text('Internet resumed'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // Displaying the requested pause Boolean as an outcome would fail the waiting and partial rows.
    testWidgets('child-wide internet receipt follows device acknowledgements on Home', (tester) async {
      var action = 'pause';
      var statuses = ['delivered', 'pending'];
      final api = FakeApiClient({
        ...p07Routes(familyMe: familyMeMixedDevices()),
        'GET /v1/controls/children/child-1/status': (_) => {
          'paused': action == 'pause',
          'internetRequest': {
            'action': action,
            'devices': [
              for (final (i, status) in statuses.indexed)
                {'deviceId': 'dev-${1 + 2 * i}', 'commandId': 'cmd-$i', 'status': status},
            ],
          },
        },
      });
      await tester.pumpWidget(buildP07App(
        api: api, size: const Size(320, 640), textScale: 2,
      ));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final receipt = find.byKey(const ValueKey('homeInternetReceipt-child-1'));
      expect(tester.widget<Text>(receipt).data, 'Pausing internet…');
      expect(find.text('Internet paused'), findsNothing);
      final container = ProviderScope.containerOf(tester.element(receipt), listen: false);
      // A same-state refresh must retain the live node, not announce a new one.
      final statusNode = tester.getSemantics(receipt).id;
      container.invalidate(childInternetStatusProvider('child-1'));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(tester.getSemantics(receipt).id, statusNode);
      expect(tester.widget<Text>(receipt).data, 'Pausing internet…');
      statuses = ['acked', 'acked'];
      container.invalidate(childInternetStatusProvider('child-1'));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(receipt).data, 'Internet paused');

      action = 'resume';
      statuses = ['acked', 'expired'];
      container.invalidate(childInternetStatusProvider('child-1'));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(receipt).data, 'Resumed on some devices');
      final delivery = find.text('Command delivery');
      await tester.scrollUntilVisible(delivery, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(delivery);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('commands-child-1')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    /// Mutant: wire child-card Lock to pause or omit Undo unlock, and device
    /// command calls fail to record `lock` followed by `unlock`.
    testWidgets('Pause internet + Undo and child-wide Lock + Undo dispatch real API calls', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'POST /v1/controls/children/child-1/pause': (_) =>
            {'childId': 'child-1', 'paused': true},
        'POST /v1/controls/children/child-1/resume': (_) =>
            {'childId': 'child-1', 'paused': false},
        'POST /v1/devices/dev-1/command': (req) => {
              'id': 'cmd-1',
              'status': 'pending',
              'command': req.body['command'],
            },
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final pauseBtn =
          find.byKey(const ValueKey('homeActionPauseInternet-child-1'));
      await tester.scrollUntilVisible(
        pauseBtn,
        120,
        scrollable: homeVerticalScrollable(),
      );
      await tester.pumpAndSettle();
      await tester.tap(pauseBtn);
      await flushHttp(tester);
      await tester.pump();
      expect(api.calls('POST', '/v1/controls/children/child-1/pause'), hasLength(1));

      await tester.tap(find.text('Undo').last);
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/controls/children/child-1/resume'), hasLength(1));

      final lockBtn = find.byKey(const ValueKey('homeActionLock-child-1'));
      await tester.scrollUntilVisible(
        lockBtn,
        120,
        scrollable: homeVerticalScrollable(),
      );
      await tester.pumpAndSettle();
      await tester.tap(lockBtn);
      await flushHttp(tester);
      await tester.pump();
      final lockCalls = api.calls('POST', '/v1/devices/dev-1/command');
      expect(lockCalls, hasLength(1));
      expect(lockCalls.first.body['command'], 'lock');

      await tester.tap(find.text('Undo').last);
      await flushHttp(tester);
      await tester.pumpAndSettle();
      final allCalls = api.calls('POST', '/v1/devices/dev-1/command');
      expect(allCalls, hasLength(2));
      expect(allCalls.last.body['command'], 'unlock');
    });

    /// Mutant: enable bonus/pause/lock POSTs for an iPhone-only child and unsupported
    /// API calls are sent instead of showing `Not yet available on iPhone`.
    /// #1787 device row (Codex, Parent 60 + Kids 61): the Home card took its iPhone-only branch and showed
    /// "Not yet available on iPhone" before it reached the grant controls. Mutant: put that branch back and the
    /// first row finds no buttons.
    for (final screenTime in ['ready', 'unavailable']) {
      testWidgets('#1787: an iPhone-only child\'s time request on Home with Screen Time $screenTime', (tester) async {
        final request = <String, dynamic>{
          'id': 'req-ios-1',
          'childId': 'child-ios',
          'deviceId': 'dev-ios',
          'severity': 'info',
          'category': 'app_blocked',
          'title': 'Time request',
          'body': 'Body',
          'metadata': {'requestType': 'time', 'reason': 'daily_limit', 'minutes': 15},
          'createdAt': weekdayNow.toIso8601String(),
          'acknowledged': false,
        };
        final api = FakeApiClient({
          ...p07Routes(
            alerts: [request],
            familyMe: {
              ...familyMeTwoChildren(),
              'children': [
                {
                  'id': 'child-ios',
                  'familyId': 'fam-1',
                  'displayName': 'Maya',
                  'birthDate': '2014-06-15',
                  'screenTimeTodayMinutes': 60,
                },
              ],
              'devices': [
                {
                  'id': 'dev-ios',
                  'childId': 'child-ios',
                  'platform': 'ios',
                  'model': 'iPhone 14',
                  'osVersion': '17.4',
                  'status': 'online',
                  'batteryPct': 88,
                  'lastSeen': weekdayNow.toIso8601String(),
                  'setup': {
                    'reportedAt': weekdayNow.toIso8601String(),
                    'features': {'screen_time': screenTime},
                  },
                },
              ],
            },
          ),
          'GET /v1/rules/child-ios': (_) => ruleSetPayload('child-ios'),
          'GET /v1/controls/children/child-ios/status': (_) => {'paused': false},
          'GET /v1/devices/dev-ios/commands/history': (_) => {'items': <dynamic>[]},
          'GET /v1/location/child-ios/latest': (_) => {'latest': null},
        });

        await tester.pumpWidget(buildP07App(api: api));
        await flushHttp(tester);
        await tester.pumpAndSettle();

        final card = find.byKey(const ValueKey('homeTimeRequestActions-req-ios-1'));
        expect(card, findsOneWidget, reason: 'the Home card always hands a time request to TimeRequestActions');
        final grant = find.descendant(of: card, matching: find.byKey(const ValueKey('time-request-grant-15')));
        if (screenTime == 'ready') {
          expect(grant, findsOneWidget);
          expect(find.descendant(of: card, matching: find.byKey(const ValueKey('time-request-decline'))),
              findsOneWidget);
          expect(find.descendant(of: card, matching: find.text('Not yet available on iPhone')), findsNothing);
        } else {
          expect(grant, findsNothing);
          expect(find.descendant(of: card, matching: find.text('Not available')), findsOneWidget);
        }
      });
    }

    testWidgets('G6: iPhone-only child shows Not yet available on iPhone and sends 0 unsupported commands', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(
          familyMe: {
            ...familyMeTwoChildren(),
            'children': [
              {
                'id': 'child-ios',
                'familyId': 'fam-1',
                'displayName': 'Maya',
                'birthDate': '2014-06-15',
                'screenTimeTodayMinutes': 0,
              },
            ],
            'devices': [
              {
                'id': 'dev-ios',
                'childId': 'child-ios',
                'platform': 'ios',
                'model': 'iPhone 14',
                'osVersion': '17.4',
                'status': 'online',
                'batteryPct': 88,
                'lastSeen': weekdayNow.toIso8601String(),
              },
            ],
          },
        ),
        'GET /v1/rules/child-ios': (_) => ruleSetPayload('child-ios'),
        'GET /v1/controls/children/child-ios/status': (_) => {'paused': false},
        'GET /v1/devices/dev-ios/commands/history': (_) => {'items': <dynamic>[]},
        'GET /v1/location/child-ios/latest': (_) => {'latest': null},
      });

      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeIosTimeNotYet-child-ios')), findsOneWidget);
      expect(find.byKey(const ValueKey('homeIosControlsNotYet-child-ios')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('homeIosControlsNotYet-child-ios')),
          matching: find.text('Not yet available on iPhone'),
        ),
        findsOneWidget,
        reason: 'U104: with Lock and Pause not ready, the generic line stays',
      );
      expect(find.byKey(const ValueKey('homeIosAutoLiftNote-child-ios')), findsNothing,
          reason: 'no live Lock or Pause, so no auto-lift line');

      await tester.tap(find.byKey(const ValueKey('homeActionPauseInternet-child-ios')));
      await tester.pump();
      expect(api.calls('POST', '/v1/controls/children/child-ios/pause'), isEmpty);
    });

    /// #1089: once the iPhone's own report says `lock_screen` / `pause_internet` are `ready` (the Screen Time
    /// shield build), Lock and Pause internet are live for an iPhone-only child; bonus time still is not.
    /// Mutants: keep fading every button for `iosOnly` (Lock row red); send Lock only to non-iOS devices
    /// (POST count red); light the buttons from the platform alone, without the report (G6 above red).
    testWidgets('G6b: iPhone that reports Screen Time controls ready gets live Lock and Pause internet', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(
          familyMe: {
            ...familyMeTwoChildren(),
            'children': [
              {
                'id': 'child-ios',
                'familyId': 'fam-1',
                'displayName': 'Maya',
                'birthDate': '2014-06-15',
                'screenTimeTodayMinutes': 0,
              },
            ],
            'devices': [
              {
                'id': 'dev-ios',
                'childId': 'child-ios',
                'platform': 'ios',
                'model': 'iPhone 14',
                'osVersion': '17.4',
                'status': 'online',
                'batteryPct': 88,
                'lastSeen': weekdayNow.toIso8601String(),
                'setup': {
                  'reportedAt': weekdayNow.toIso8601String(),
                  'stale': false,
                  'features': {
                    'lock_screen': 'ready',
                    'pause_screen': 'ready',
                    'pause_internet': 'ready',
                  },
                  'missing': <String>[],
                },
              },
            ],
          },
        ),
        'GET /v1/rules/child-ios': (_) => ruleSetPayload('child-ios'),
        'GET /v1/controls/children/child-ios/status': (_) => {'paused': false},
        'GET /v1/devices/dev-ios/commands/history': (_) => {'items': <dynamic>[]},
        'GET /v1/location/child-ios/latest': (_) => {'latest': null},
        'POST /v1/controls/children/child-ios/pause': (_) =>
            {'childId': 'child-ios', 'paused': true},
        'POST /v1/devices/dev-ios/command': (req) => {
              'id': 'cmd-ios-1',
              'status': 'pending',
              'command': req.body['command'],
            },
      });

      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      // U104: the banner stays, as the visible reason for the still-faded bonus buttons.
      expect(find.byKey(const ValueKey('homeIosControlsNotYet-child-ios')), findsOneWidget);
      // U104: with Lock and Pause internet ready, the banner names only extra time.
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('homeIosControlsNotYet-child-ios')),
          matching: find.text("Extra time isn't available on iPhone yet."),
        ),
        findsOneWidget,
      );
      // #1275: the 24-hour auto-lift line shows while Lock or Pause is live on the iPhone.
      expect(find.byKey(const ValueKey('homeIosAutoLiftNote-child-ios')), findsOneWidget);

      final lockBtn = find.byKey(const ValueKey('homeActionLock-child-ios'));
      await tester.scrollUntilVisible(lockBtn, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(lockBtn);
      await flushHttp(tester);
      await tester.pump();
      final lockCalls = api.calls('POST', '/v1/devices/dev-ios/command');
      expect(lockCalls, hasLength(1));
      expect(lockCalls.first.body['command'], 'lock');

      // Undo reaches the iPhone too: `unlock` is no longer refused for child-ios (#1275).
      await tester.tap(find.text('Undo').last);
      await flushHttp(tester);
      await tester.pumpAndSettle();
      final allLockCalls = api.calls('POST', '/v1/devices/dev-ios/command');
      expect(allLockCalls, hasLength(2));
      expect(allLockCalls.last.body['command'], 'unlock');
      ScaffoldMessenger.of(tester.element(lockBtn)).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      final pauseBtn = find.byKey(const ValueKey('homeActionPauseInternet-child-ios'));
      await tester.scrollUntilVisible(pauseBtn, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(pauseBtn);
      await flushHttp(tester);
      await tester.pump();
      expect(api.calls('POST', '/v1/controls/children/child-ios/pause'), hasLength(1));
      ScaffoldMessenger.of(tester.element(pauseBtn)).hideCurrentSnackBar();
      await tester.pumpAndSettle();

      // Bonus time stays faded while `screen_time` is not reported `ready`.
      final plus15 = find.byKey(const ValueKey('homeActionPlus15-child-ios'));
      await tester.scrollUntilVisible(plus15, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(plus15);
      await tester.pump(const Duration(seconds: 10));
      expect(api.calls('POST', '/v1/controls/children/child-ios/bonus'), isEmpty);
    });

    /// Extra time on Home opens for an iPhone-only child once the iPhone reports `screen_time: ready`.
    /// Mutant: keeping `const iosBonusReady = false` leaves the banner visible and drops the POST.
    testWidgets('G6c: iPhone that reports screen_time ready hides the controls banner and sends +15 bonus', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(
          familyMe: {
            ...familyMeTwoChildren(),
            'children': [
              {
                'id': 'child-ios',
                'familyId': 'fam-1',
                'displayName': 'Maya',
                'birthDate': '2014-06-15',
                'screenTimeTodayMinutes': 0,
              },
            ],
            'devices': [
              {
                'id': 'dev-ios',
                'childId': 'child-ios',
                'platform': 'ios',
                'model': 'iPhone 14',
                'osVersion': '17.4',
                'status': 'online',
                'batteryPct': 88,
                'lastSeen': weekdayNow.toIso8601String(),
                'setup': {
                  'reportedAt': weekdayNow.toIso8601String(),
                  'stale': false,
                  'features': {
                    'lock_screen': 'ready',
                    'pause_screen': 'ready',
                    'pause_internet': 'ready',
                    'screen_time': 'ready',
                  },
                  'missing': <String>[],
                },
              },
            ],
          },
        ),
        'GET /v1/rules/child-ios': (_) => ruleSetPayload('child-ios'),
        'GET /v1/controls/children/child-ios/status': (_) => {'paused': false},
        'GET /v1/devices/dev-ios/commands/history': (_) => {'items': <dynamic>[]},
        'GET /v1/location/child-ios/latest': (_) => {'latest': null},
        'POST /v1/controls/children/child-ios/bonus': (_) => ruleSetPayload('child-ios'),
      });

      await tester.pumpWidget(buildP07App(api: api, bonusHold: Duration.zero));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeIosControlsNotYet-child-ios')), findsNothing);

      final plus15 = find.byKey(const ValueKey('homeActionPlus15-child-ios'));
      await tester.scrollUntilVisible(plus15, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      await tester.tap(plus15);
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(
        api.calls('POST', '/v1/controls/children/child-ios/bonus').single.body,
        {'minutes': 15},
      );
    });

    test('deviceRunsControl: Android always; iPhone only on its own ready report', () {
      Device dev(String platform, [Map<String, String>? features]) => Device.fromJson({
            'id': 'd',
            'childId': 'c',
            'platform': platform,
            'model': 'm',
            'osVersion': '1',
            'status': 'online',
            if (features != null)
              'setup': {
                'reportedAt': '2026-11-27T15:00:00.000Z',
                'stale': false,
                'features': features,
                'missing': <String>[],
              },
          });
      expect(deviceRunsControl(dev('android'), 'lock_screen'), isTrue);
      expect(deviceRunsControl(dev('ios'), 'lock_screen'), isFalse);
      expect(deviceRunsControl(dev('ios', {'lock_screen': 'not_supported'}), 'lock_screen'), isFalse);
      expect(deviceRunsControl(dev('ios', {'lock_screen': 'unavailable'}), 'lock_screen'), isFalse);
      expect(deviceRunsControl(dev('ios', {'lock_screen': 'ready'}), 'lock_screen'), isTrue);
      expect(deviceRunsControl(dev('IOS', {'pause_internet': 'ready'}), 'lock_screen'), isFalse);
    });
  });

  Future<void> saveReceiptFrame(WidgetTester tester, String label) async {
    final dir = Platform.environment['OSRA_RECEIPT_FRAMES_DIR'];
    if (dir == null || dir.isEmpty) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(find.byKey(frameBoundaryKey));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      Directory(dir).createSync(recursive: true);
      File('$dir/$label.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  // Mutants: announce each device as a separate live update, allow retry
  // before a pending resume settles, or hide excluded devices from the count.
  for (final lang in ['en', 'ar']) {
    for (final scenario in ['confirmed', 'waiting', 'unconfirmed', 'mixed', 'legacy', 'screenTime']) {
      final legacy = scenario == 'legacy';
      final screenTime = scenario == 'screenTime';
      final scale = lang == 'ar' || legacy || screenTime ? 2.0 : 1.0;
      final label = 'receipt_${scenario}_${lang}_light_${(scale * 100).round()}';
      testWidgets('internet receipt layout $label', (tester) async {
        final size = scale == 1 ? const Size(390, 844) : const Size(320, 800);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final family = familyMeMixedDevices();
        if (scenario == 'mixed') {
          (family['devices'] as List).add({
            ...(family['devices'] as List)[1] as Map<String, dynamic>,
            'id': 'dev-4', 'model': 'Pixel 8',
          });
        }
        final statuses = switch (scenario) {
          'confirmed' => ['acked', 'acked'],
          'waiting' => ['pending', 'delivered'],
          'unconfirmed' => ['unconfirmed', 'failed'],
          'mixed' => ['acked', 'pending', 'unknown'],
          _ => ['acked', 'expired'],
        };
        final api = FakeApiClient({
          ...p07Routes(familyMe: family),
          'GET /v1/controls/children/child-1/status': (_) => {
            'paused': scenario != 'waiting',
            'internetRequest': {
              'id': 'req-1',
              'action': scenario == 'waiting' ? 'resume' : 'pause',
              'devices': [
                for (final (index, status) in statuses.indexed)
                  {
                    'deviceId': ['dev-1', 'dev-3', 'dev-4'][index],
                    'commandId': status == 'unknown' ? null : 'cmd-$index',
                    'status': status,
                  },
              ],
            },
          },
        });
        await tester.pumpWidget(buildP07App(
          api: api, size: size, locale: Locale(lang), textScale: scale,
          p07Enabled: !legacy,
          initialScreen: screenTime ? const ScreenTimeScreen(childId: 'child-1') : null,
        ));
        await flushHttp(tester);
        await tester.pumpAndSettle();
        final scroll = legacy || screenTime ? find.byType(Scrollable).first : homeVerticalScrollable();
        final anchor = screenTime
            ? find.byKey(const ValueKey('screenTimePause'))
            : legacy ? find.byType(InternetPill).first : find.byKey(const ValueKey('homeInternetReceipt-child-1'));
        await tester.scrollUntilVisible(anchor, 100, scrollable: scroll);
        await Scrollable.ensureVisible(tester.element(anchor), alignment: 0.2);
        await tester.pumpAndSettle();
        final strings = AppLocalizations.of(tester.element(anchor));
        if (screenTime) {
          expect(find.descendant(of: anchor, matching: find.text(strings.commandResumeInternet)), findsOneWidget);
        } else {
          final title = switch (scenario) {
            'confirmed' => strings.internetPauseConfirmed,
            'waiting' => strings.internetResuming,
            'unconfirmed' => strings.internetPauseUnconfirmed,
            _ => strings.internetPausePartial,
          };
          expect(find.text(title), findsOneWidget);
          final live = find.ancestor(of: find.text(title), matching: find.byWidgetPredicate(
            (widget) => widget is Semantics && widget.properties.liveRegion == true,
          ));
          expect(live, findsOneWidget);
          expect(find.descendant(of: live, matching: find.byType(Text)), findsOneWidget);
          final tablet = firstStrongIsolate('Galaxy Tab');
          final retry = find.byKey(const ValueKey('retryInternet-child-1'));
          if (scenario == 'confirmed' || scenario == 'waiting') {
            expect(retry, findsNothing);
            expect(find.text(scenario == 'confirmed' ? strings.internetConfirmAll : strings.internetWaitingOn(tablet)), findsOneWidget);
          } else {
            expect(tester.getSize(retry).height, greaterThanOrEqualTo(48));
            final delivery = find.widgetWithText(TextButton, strings.commandDeliveryTitle);
            expect(tester.getSize(delivery).height, greaterThanOrEqualTo(48));
            if (scenario == 'mixed') {
              expect(find.text(strings.internetConfirmCount(1, 3)), findsOneWidget);
              expect(find.text(strings.internetWaitingOn(tablet)), findsOneWidget);
              expect(find.text(strings.internetExcluded(firstStrongIsolate('Pixel 8'))), findsOneWidget);
            } else {
              expect(find.text(strings.internetNotConfirmed(tablet)), findsOneWidget);
            }
          }
        }
        expect(drainExceptions(tester), isEmpty, reason: label);
        await saveReceiptFrame(tester, label);
      });
    }
  }

  // Mutant: fixed-height receipt rows or a non-wrapping retry action clip
  // a translated child-wide action before the parent can reach it.
  for (final lang in ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      for (final scale in [2.0, if (lang == 'en' || lang == 'ar') 1.0]) {
        for (final action in ['pause', 'resume']) {
          final label = 'receipt_${action}_${lang}_${mode.name}_${(scale * 100).round()}';
          testWidgets('internet receipt layout $label', (tester) async {
            final size = scale == 1 ? const Size(390, 844) : const Size(320, 568);
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            final api = FakeApiClient({
              ...p07Routes(familyMe: familyMeMixedDevices()),
              'GET /v1/controls/children/child-1/status': (_) => {
                'paused': action == 'pause',
                'internetRequest': {
                  'id': '$action-1',
                  'action': action,
                  'devices': [
                    {'deviceId': 'dev-1', 'commandId': 'one', 'status': 'acked'},
                    {'deviceId': 'dev-3', 'commandId': null, 'status': 'unknown'},
                  ],
                },
              },
            });
            await tester.pumpWidget(buildP07App(
              api: api, size: size, locale: Locale(lang), themeMode: mode, textScale: scale,
            ));
            await flushHttp(tester);
            await tester.pumpAndSettle();
            final retry = find.byKey(const ValueKey('retryInternet-child-1'));
            await tester.scrollUntilVisible(retry, 100, scrollable: homeVerticalScrollable());
            await Scrollable.ensureVisible(tester.element(retry), alignment: 0.65);
            await tester.pumpAndSettle();
            expect(retry.hitTestable(), findsOneWidget);
            expect(drainExceptions(tester), isEmpty, reason: label);
            expect(tester.getSize(retry).height, greaterThanOrEqualTo(48));
            // Mutant: ordinary spaces inside the count strand the two
            // digits on different lines in French and Malay at 200%.
            final strings = AppLocalizations.of(tester.element(retry));
            final line = strings.internetConfirmCount(1, 2);
            final count = tester.renderObject<RenderParagraph>(find.text(line));
            double digitMidpoint(String digit) {
              final offset = line.indexOf(digit);
              expect(offset, isNonNegative);
              final box = count.getBoxesForSelection(
                TextSelection(baseOffset: offset, extentOffset: offset + 1),
              ).single;
              return (box.top + box.bottom) / 2;
            }
            expect(digitMidpoint('1'), closeTo(digitMidpoint('2'), 1), reason: label);
            await saveReceiptFrame(tester, label);
          });
        }
      }
    }
  }

  group('P-07 + P-07-RTL layout & Arabic Bureau compliance matrix', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final (size, scale) in const [
          (Size(390, 844), 1.0),
          (Size(320, 568), 2.0),
        ]) {
          final label =
              '${locale.languageCode} | ${mode.name} | ${size.width.toInt()}x${size.height.toInt()} | ${scale}x';

          /// Mutant: use fixed 1-row action buttons or omit RTL/Western digits
          /// and 320px at 2.0x overflows or fails Arabic Bureau checks.
          testWidgets('renders cleanly without overflow or ArabicIndic digits [$label]', (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
            });

            final baseFamily = familyMeTwoChildren(
              alexName: locale.languageCode == 'ar' ? 'محمد مصطفى' : 'Alex',
            );
            final children = [
              (baseFamily['children'] as List).first,
              {
                'id': 'child-2',
                'familyId': 'fam-1',
                'displayName': locale.languageCode == 'ar' ? 'سارة' : 'Sam',
                'birthDate': '2016-06-15',
                'screenTimeTodayMinutes': 10,
              },
            ];

            final api = FakeApiClient({
              ...p07Routes(
                familyMe: {
                  ...baseFamily,
                  'children': children,
                },
                alerts: [
                  {
                    'id': 'req-frame-1',
                    'childId': 'child-1',
                    'deviceId': 'dev-1',
                    'severity': 'info',
                    'category': 'app_blocked',
                    'title': 'Time request',
                    'body': 'Body',
                    'metadata': {
                      'requestType': 'time',
                      'reason': 'daily_limit',
                      'minutes': '15',
                    },
                    'createdAt': weekdayNow
                        .subtract(const Duration(minutes: 4))
                        .toIso8601String(),
                    'acknowledged': false,
                  },
                  {
                    'id': 'urgent-frame-1',
                    'childId': 'child-2',
                    'severity': 'critical',
                    'category': 'sos',
                    'title': 'SOS pressed',
                    'body': 'SOS body',
                    'createdAt': weekdayNow
                        .subtract(const Duration(minutes: 8))
                        .toIso8601String(),
                    'acknowledged': false,
                  },
                ],
              ),
              'GET /v1/location/child-1/latest': (_) => {
                    'latest': {
                      'lat': 25.1124,
                      'lng': 55.1980,
                      'accuracyMeters': 18.0,
                      'timestamp': weekdayNow.subtract(const Duration(minutes: 4)).toIso8601String(),
                      'recordedAt': weekdayNow
                          .subtract(const Duration(minutes: 4))
                          .toIso8601String(),
                    },
                  },
            });

            await tester.pumpWidget(
              buildP07App(
                api: api,
                locale: locale,
                themeMode: mode,
                size: size,
                textScale: scale,
              ),
            );
            await flushHttp(tester);
            await tester.pumpAndSettle();

            final exceptions = drainExceptions(tester);
            expect(exceptions, isEmpty, reason: 'Overflow in $label: $exceptions');

            final framesDir = Platform.environment['OSRA_P07_FRAMES_DIR'];
            if (framesDir != null && framesDir.isNotEmpty) {
              final boundary = tester.renderObject<RenderRepaintBoundary>(
                find.byKey(frameBoundaryKey),
              );
              await tester.runAsync(() async {
                final image = await boundary.toImage(pixelRatio: 2.0);
                final byteData =
                    await image.toByteData(format: ui.ImageByteFormat.png);
                image.dispose();
                if (byteData != null) {
                  final outDir = Directory(framesDir);
                  if (!outDir.existsSync()) outDir.createSync(recursive: true);
                  final scalePct = (scale * 100).round();
                  final name =
                      'p07_home_${locale.languageCode}_${mode.name}_${size.width.toInt()}_$scalePct.png';
                  File('${outDir.path}/$name')
                      .writeAsBytesSync(byteData.buffer.asUint8List());
                }
              });
            }

            if (locale.languageCode == 'ar') {
              final ctx = tester.element(find.byType(HomeP07Screen));
              expect(Directionality.of(ctx), TextDirection.rtl);
              final lockAction = find.byKey(const ValueKey('homeActionLock-child-1'));
              await tester.scrollUntilVisible(
                lockAction,
                120,
                scrollable: homeVerticalScrollable(),
              );
              await tester.pumpAndSettle();
              // One word, as on the child's page and in the other languages (Arabic Bureau, 26 Dec).
              expect(find.descendant(of: lockAction, matching: find.text('قفل')), findsOneWidget);
              expect(AppLocalizations.of(ctx).homeUnlockAllDevices, 'فتح القفل');
              expect(find.text('إيقاف الإنترنت مؤقتًا'), findsWidgets);
              for (final t in tester.widgetList<Text>(find.byType(Text))) {
                final s = t.data ?? '';
                expect(
                  RegExp(r'[\u0660-\u0669\u06F0-\u06F9]').hasMatch(s),
                  isFalse,
                  reason: 'Arabic-Indic digit found in "$s"',
                );
              }
            }

            if (size.width == 320 && scale == 2.0) {
              final b1 = find.byKey(const ValueKey('homeActionPlus15-child-1'));
              final b2 = find.byKey(const ValueKey('homeActionPlus30-child-1'));
              final b3 = find.byKey(const ValueKey('homeActionPlus60-child-1'));
              await tester.scrollUntilVisible(
                b3,
                120,
                scrollable: homeVerticalScrollable(),
              );
              await tester.pumpAndSettle();
              // #1577 (UI/UX 7 Dec): in single-column mode the four time extras wrap 2x2, so
              // +15 and +30 share a row and +1 h starts the next one.
              expect(
                (tester.getRect(b2).top - tester.getRect(b1).top).abs(),
                lessThan(1),
              );
              expect(
                tester.getRect(b3).top,
                greaterThanOrEqualTo(tester.getRect(b1).bottom - 0.5),
              );
              expect(drainExceptions(tester), isEmpty);
              // U86 (#650): at 320px and 200% text, the bottom bar stays one row
              // (all four tabs share the same top Y and total bar height <= 80).
              // Mutant: restoring `twoRows = scale > 1.35 || width < 340` puts
              // `p07Tab-family` on a second row and fails these assertions.
              final homeRect = tester.getRect(find.byKey(const ValueKey('p07Tab-home')));
              for (final tabKey in const [
                ValueKey('p07Tab-alerts'),
                ValueKey('p07Tab-family'),
                ValueKey('p07Tab-settings'),
              ]) {
                final r = tester.getRect(find.byKey(tabKey));
                expect((r.top - homeRect.top).abs(), lessThanOrEqualTo(1.0));
              }
              expect(
                tester.getRect(find.byKey(const ValueKey('p07BottomNav'))).height,
                lessThanOrEqualTo(80.0),
              );
              // #1363 Row 1: the Family tab is "Parents" (en) / the Bureau's Arabic label. The
              // Arabic label is longer than the old one, so at 320 px it must still sit inside its
              // tab rather than being clipped or pushed under a neighbour.
              final familyTabFinder = find.byKey(const ValueKey('p07Tab-family'));
              final familyLabelFinder = find.descendant(
                of: familyTabFinder,
                matching:
                    find.text(lookupAppLocalizations(locale).homeTabFamily),
              );
              expect(familyLabelFinder, findsOneWidget);
              final familyLabelRect = tester.getRect(familyLabelFinder);
              final familyTabRect = tester.getRect(familyTabFinder);
              expect(
                familyLabelRect.left,
                greaterThanOrEqualTo(familyTabRect.left - 0.5),
              );
              expect(
                familyLabelRect.right,
                lessThanOrEqualTo(familyTabRect.right + 0.5),
              );
              // U86 (#650, UI/UX 7214846306): Alerts badge text scale is clamped
              // to <= 1.3x so the badge does not hide the bell icon at 200% text.
              // Mutant: removing `MediaQuery.withClampedTextScaling(maxScaleFactor: 1.3)`
              // around `Badge` leaves the badge's textScaler at 2.0 and fails this check.
              final badgeFinder = find.byKey(const ValueKey('p07AlertsBadge'));
              expect(badgeFinder, findsOneWidget);
              final badgeCtx = tester.element(badgeFinder);
              expect(
                MediaQuery.textScalerOf(badgeCtx).scale(1.0),
                lessThanOrEqualTo(1.3),
              );
              // Mutant: using bare const TextStyle(fontSize: 10, ...) on Badge.textStyle
              // drops the app theme's fontFamily (null/platform default) and fails this check.
              final badgeWidget = tester.widget<Badge>(badgeFinder);
              final badgeLabelFinder = find.descendant(
                of: badgeFinder,
                matching: find.byType(Text),
              );
              expect(badgeLabelFinder, findsOneWidget);
              final expectedFamily =
                  Theme.of(badgeCtx).textTheme.labelSmall?.fontFamily;
              expect(badgeWidget.textStyle?.fontFamily, equals(expectedFamily));
              if (expectedFamily != null) {
                expect(badgeWidget.textStyle?.fontFamily, isNotNull);
              }
              if (framesDir != null && framesDir.isNotEmpty) {
                final boundary = tester.renderObject<RenderRepaintBoundary>(
                  find.byKey(frameBoundaryKey),
                );
                await tester.runAsync(() async {
                  final image = await boundary.toImage(pixelRatio: 2.0);
                  final byteData =
                      await image.toByteData(format: ui.ImageByteFormat.png);
                  image.dispose();
                  if (byteData != null) {
                    final name =
                        'p07_home_${locale.languageCode}_${mode.name}_320_200_actions.png';
                    File('$framesDir/$name')
                        .writeAsBytesSync(byteData.buffer.asUint8List());
                  }
                });
              }
            }
          });
        }
      }
    }
  });

  group('#1577 Rest of today on the Home card', () {
    // A missing action, a grant label over a placeholder, or inconsistent
    // callbacks for touch and accessibility must fail this check.
    for (final locale in AppLocalizations.supportedLocales) {
      for (final spoken in [false, true]) {
        testWidgets('iPhone-only notices in $locale, semantics=$spoken',
            (tester) async {
          final api = FakeApiClient(p07Routes(
            familyMe: familyMeTwoChildren(alexPlatform: 'ios'),
          ));
          await tester.pumpWidget(buildP07App(api: api, locale: locale));
          await flushHttp(tester);
          await tester.pumpAndSettle();
          final l = lookupAppLocalizations(locale);
          final labels = {
            'Plus15': l.homeBonusPlus15,
            'Plus30': l.homeBonusPlus30,
            'Plus60': l.homeBonusPlus1h,
            'Plus120': l.homeBonusPlus2h,
            'RestOfToday': l.homeBonusRestOfToday,
            'PauseInternet': l.homePauseInternet,
            'Lock': l.homeLockAllDevices,
          };
          final before = api.requests.where((r) => r.method == 'POST').length;
          for (final entry in labels.entries) {
            final action = entry.key;
            final tile = find.byKey(ValueKey('homeAction$action-child-1'));
            await tester.scrollUntilVisible(tile, 100,
                scrollable: homeVerticalScrollable());
            await tester.pumpAndSettle();
            if (spoken) {
              final node = tester.getSemantics(tile);
              expect(node.getSemanticsData().flagsCollection.isButton, isTrue, reason: action);
              expect(node.hint, isEmpty, reason: action);
              expect(node.label, '${entry.value}, ${l.homeNotYetOnIphone}',
                  reason: action);
              expect(node.getSemanticsData().hasAction(SemanticsAction.tap),
                  isTrue, reason: action);
              node.owner!.performAction(node.id, SemanticsAction.tap);
            } else {
              await tester.tap(tile);
            }
            await tester.pumpAndSettle();
            expect(find.byType(SnackBarAction), findsNothing, reason: action);
            expect(find.text(l.stRestOfTodayHold), findsNothing, reason: action);
            expect(find.descendant(
              of: find.byType(SnackBar),
              matching: find.text(l.homeNotYetOnIphone),
            ), findsOneWidget, reason: action);
            ScaffoldMessenger.of(tester.element(tile)).hideCurrentSnackBar();
            await tester.pumpAndSettle();
            await tester.pump(const Duration(seconds: 6));
            await flushHttp(tester);
            expect(api.requests.where((r) => r.method == 'POST').length,
                before, reason: action);
            expect(drainExceptions(tester), isEmpty);
          }
        });
      }
    }

    // A missing active semantics handler or a bypassed hold would break Undo.
    testWidgets('Rest of today screen reader tap respects hold and Undo', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'POST /v1/controls/children/child-1/bonus': (_) => ruleSetPayload('child-1'),
      });
      await tester.pumpWidget(buildP07App(api: api, bonusHold: const Duration(seconds: 5)));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      final tile = find.byKey(const ValueKey('homeActionRestOfToday-child-1'));
      await tester.scrollUntilVisible(tile, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      final l = lookupAppLocalizations(const Locale('en'));
      bool canActivate() => tester.getSemantics(tile)
          .getSemanticsData().hasAction(SemanticsAction.tap);
      expect(canActivate(), isTrue);
      final node = tester.getSemantics(tile);
      expect(node.label, l.stRestOfTodayLabel);
      expect(node.hint, l.stRestOfTodayHint);
      node.owner!.performAction(node.id, SemanticsAction.tap);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(l.stRestOfTodayHold), findsOneWidget);
      expect(tester.getSemantics(tile).label, l.stRestOfTodayLabel);
      expect(tester.getSemantics(tile).hint, l.stRestOfTodayHint);
      expect(canActivate(), isFalse, reason: 'One grant at a time during the hold');
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), isEmpty);
      await tester.tap(find.widgetWithText(SnackBarAction, l.undo));
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await flushHttp(tester);
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), isEmpty);
      expect(canActivate(), isTrue, reason: 'Undo should restore the action');
      expect(drainExceptions(tester), isEmpty);
    });

    // Caching device availability by child ID, or treating a mixed card as
    // iPhone-only, would leave the old label or action after a refresh.
    testWidgets('Home updates the same card as a second platform joins and leaves',
        (tester) async {
      final both = familyMeMixedDevices();
      final iphone = {
        ...both,
        'devices': (both['devices'] as List)
            .where((device) => device['id'] != 'dev-3')
            .toList(),
      };
      var family = iphone;
      const endpoint = '/v1/controls/children/child-1/bonus';
      final api = FakeApiClient({
        ...p07Routes(),
        'GET /v1/family/me': (_) => family,
        'GET /v1/devices/dev-3/commands/history': (_) => {'items': <dynamic>[]},
        'POST $endpoint': (_) => ruleSetPayload('child-1'),
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      final card = find.byKey(const ValueKey('homeChildCard-child-1'));
      final banner = find.byKey(const ValueKey('homeIosControlsNotYet-child-1'));
      final tile = find.byKey(const ValueKey('homeActionRestOfToday-child-1'));
      final element = tester.element(card);
      final scope = ProviderScope.containerOf(element, listen: false);
      final l = lookupAppLocalizations(const Locale('en'));
      final notice = '${l.homeBonusRestOfToday}, ${l.homeNotYetOnIphone}';

      Future<void> refresh(Map<String, dynamic> next) async {
        family = next;
        scope.invalidate(familyProvider);
        await flushHttp(tester);
        await tester.pumpAndSettle();
        expect(tester.element(card), same(element));
      }

      await tester.scrollUntilVisible(tile, 100, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      expect(banner, findsOneWidget);
      expect(tester.getSemantics(tile).label, notice);
      await refresh(both);
      expect(banner, findsNothing);
      final available = tester.getSemantics(tile);
      expect(available.label, l.stRestOfTodayLabel);
      expect(available.hint, l.stRestOfTodayHint);
      available.owner!.performAction(available.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(find.text(l.stRestOfTodayHold), findsOneWidget);
      expect(api.calls('POST', endpoint), isEmpty);
      await tester.pump(const Duration(seconds: 6));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      expect(api.calls('POST', endpoint).single.data, {'minutes': 1440});

      await refresh(iphone);
      expect(banner, findsOneWidget);
      final restored = tester.getSemantics(tile);
      expect(restored.label, notice);
      expect(restored.hint, isEmpty);
      restored.owner!.performAction(restored.id, SemanticsAction.tap);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(SnackBar, l.homeNotYetOnIphone), findsOneWidget);
      expect(find.byType(SnackBarAction), findsNothing);
      await tester.pump(const Duration(seconds: 6));
      await flushHttp(tester);
      expect(api.calls('POST', endpoint), hasLength(1));
      expect(drainExceptions(tester), isEmpty);
    });

    /// Mutant: give the Semantics wrapper `excludeSemantics: true` without an action (Claude's
    /// 04:23 review item 3) — the node then has a label and no tap, and this row fails.
    testWidgets('shown on a limited day: it is pressable, holds, then grants 1440', (tester) async {
      final api = FakeApiClient({
        ...p07Routes(),
        'POST /v1/controls/children/child-1/bonus': (_) => ruleSetPayload('child-1'),
      });
      await tester.pumpWidget(buildP07App(api: api, bonusHold: const Duration(seconds: 5)));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      final tile = find.byKey(const ValueKey('homeActionRestOfToday-child-1'));
      await tester.scrollUntilVisible(tile, 120, scrollable: homeVerticalScrollable());
      await tester.pumpAndSettle();
      expect(tile, findsOneWidget);

      // Item 3: a parent using a screen reader must be able to press what they hear.
      final handle = tester.ensureSemantics();
      expect(
        tester.getSemantics(tile).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
        reason: 'the wrapper carries a label; it must carry the action too',
      );
      handle.dispose();

      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.tap(tile);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      // The hold line names the action, not a duration.
      expect(find.text(l10n.stRestOfTodayHold), findsOneWidget);
      expect(api.calls('POST', '/v1/controls/children/child-1/bonus'), isEmpty);

      await tester.pump(const Duration(seconds: 5));
      await flushHttp(tester);
      await tester.pumpAndSettle();
      final posts = api.calls('POST', '/v1/controls/children/child-1/bonus');
      expect(posts, hasLength(1));
      // The whole cap, not the minutes left on the clock: the endpoint increments a daily counter.
      expect((posts.single.data as Map)['minutes'], 1440);
      expect(find.text(l10n.homeBonusRestOfTodayGranted), findsOneWidget);
    });

    testWidgets('absent on a day that already has no limit', (tester) async {
      final base = ruleSetPayload('child-1');
      final api = FakeApiClient({
        ...p07Routes(),
        'GET /v1/rules/child-1': (_) => {
          ...base,
          'screenTime': {
            ...(base['screenTime'] as Map<String, dynamic>),
            'dailyLimitMinutes': 1440,
            'weekendLimitMinutes': 1440,
          },
        },
      });
      await tester.pumpWidget(buildP07App(api: api));
      await flushHttp(tester);
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('homeActionRestOfToday-child-1')), findsNothing);
    });
  });
}
