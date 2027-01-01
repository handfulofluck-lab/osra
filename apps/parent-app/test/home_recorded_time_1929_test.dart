import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';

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

  final weekdayNow = DateTime.utc(2026, 11, 26, 12, 30); // Thu 16:30 UAE
  const today = '2026-11-26';

  Future<void> flushHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Map<String, dynamic> childPayload({
    Object? minutes = 40,
    Object? usageDay = today,
    bool omitMinutes = false,
    bool omitDay = false,
  }) {
    final map = <String, dynamic>{
      'id': 'child-1',
      'familyId': 'fam-1',
      'displayName': 'Alex',
      'birthDate': '2013-06-15',
    };
    if (!omitMinutes) map['screenTimeTodayMinutes'] = minutes;
    if (!omitDay) map['screenTimeUsageDay'] = usageDay;
    return map;
  }

  Map<String, dynamic> familyPayload({
    Map<String, dynamic>? child,
    String platform = 'android',
  }) {
    final base = familyMeTwoChildren(alexPlatform: platform);
    base['family'] = {
      ...(base['family'] as Map<String, dynamic>),
      'utcOffsetMinutes': 240,
    };
    base['children'] = [child ?? childPayload()];
    base['devices'] = [
      {
        'id': 'dev-1',
        'childId': 'child-1',
        'platform': platform,
        'model': platform == 'ios' ? 'iPhone 13' : 'Pixel 7a',
        'osVersion': '14',
        'status': 'online',
        'batteryPct': 55,
        'lastSeen': weekdayNow.toIso8601String(),
      },
    ];
    return base;
  }

  Map<String, dynamic> rulesPayload({
    int daily = 60,
    int weekend = 60,
  }) {
    final rules = ruleSetPayload('child-1');
    rules['screenTime'] = {
      ...(rules['screenTime'] as Map<String, dynamic>),
      'dailyLimitMinutes': daily,
      'weekendLimitMinutes': weekend,
    };
    return rules;
  }

  Map<String, dynamic> ackBonus(int minutes) {
    final cmd = commandJson(
      'grant-$minutes',
      'bonus_time',
      'acked',
      weekdayNow,
      ackedAt: weekdayNow,
    );
    cmd['payload'] = {'minutes': minutes};
    return cmd;
  }

  FakeApiClient makeApi({
    required Map<String, dynamic> family,
    Object? rules,
    Object? history,
    FakeRoute? rulesRoute,
    FakeRoute? historyRoute,
  }) {
    return FakeApiClient({
      ...standardRoutes(familyMe: family, alerts: const []),
      'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
      'GET /v1/rules/child-1': rulesRoute ?? (_) => rules ?? rulesPayload(),
      'GET /v1/devices/dev-1/commands/history':
          historyRoute ?? (_) => history ?? {'items': <dynamic>[]},
    });
  }

  Widget buildHomeApp({
    required FakeApiClient api,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 844),
    bool dark = false,
  }) {
    return ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => weekdayNow),
      ],
      child: MaterialApp(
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
        themeMode: dark ? ThemeMode.dark : ThemeMode.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const HomeP07Screen(),
      ),
    );
  }

  Future<FakeApiClient> pumpHome(
    WidgetTester tester, {
    Map<String, dynamic>? family,
    Object? rules,
    Object? history,
    FakeRoute? rulesRoute,
    FakeRoute? historyRoute,
    Locale locale = const Locale('en'),
    double textScale = 1.0,
    Size size = const Size(390, 844),
    bool dark = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = makeApi(
      family: family ?? familyPayload(),
      rules: rules,
      history: history,
      rulesRoute: rulesRoute,
      historyRoute: historyRoute,
    );
    await tester.pumpWidget(buildHomeApp(
      api: api,
      locale: locale,
      size: size,
      dark: dark,
    ));
    await flushHttp(tester);
    await tester.pumpAndSettle();
    return api;
  }

  const caveat = 'Recorded time may be incomplete or change later.';
  const caveatAr = 'قد يكون الوقت المسجَّل غير مكتمل أو يتغيّر لاحقًا.';

  void expectEffectiveTextScale(WidgetTester tester, double factor) {
    final context =
        tester.element(find.byKey(const ValueKey('homeTimeBlock-child-1')));
    expect(
        MediaQuery.textScalerOf(context).scale(16), closeTo(16 * factor, 0.01));
  }

  group('#1929 Child input parsing and invalid dates', () {
    test(
        'rejects impossible, malformed and stale days and keeps a positive legacy value',
        () {
      final offset = 240;
      final now = DateTime.utc(2026, 3, 1, 20, 3); // 00:03, 2 Mar Dubai
      HomeTimeSummary summary(
        int minutes, {
        Object? day = '2026-03-02',
        bool omitDay = false,
        bool omitMinutes = false,
      }) {
        final child = Child.fromJson(childPayload(
          minutes: minutes,
          usageDay: day,
          omitDay: omitDay,
          omitMinutes: omitMinutes,
        ));
        return computeHomeTimeSummary(
          usedMinutes: child.screenTimeTodayMinutes,
          usageDay: child.screenTimeUsageDay,
          rules: const RuleSet(
            screenTime: ScreenTimeRule(
              dailyLimitMinutes: 60,
              weekendLimitMinutes: 60,
              schoolDays: [1, 2, 3, 4, 5],
            ),
          ),
          now: now,
          utcOffsetMinutes: offset,
          primaryDeviceHistory: const [],
        );
      }

      expect(summary(40).usedMinutes, 40);
      expect(summary(40).remainingMinutes, 20);
      // Stale valid day is unavailable, not today's usage.
      expect(summary(40, day: '2026-03-01').remainingMinutes, 60);
      // Impossible days must not roll over into 2 March.
      expect(summary(40, day: '2026-02-30').remainingMinutes, 60);
      expect(summary(40, day: '2026-01-61').remainingMinutes, 60);
      expect(summary(40, day: ' 2026-03-02 ').remainingMinutes, 60);
      expect(summary(40, day: 'not-a-day').remainingMinutes, 60);
      // Legacy UTC without usageDay: positive value stays visible for today.
      expect(summary(40, omitDay: true).remainingMinutes, 20);
      // Stale valid day: 2024-02-29 is a real day but not today in 2026.
      expect(summary(40, day: '2024-02-29').usedMinutes, 0);
      expect(summary(40, day: '2025-02-29').usedMinutes, 0);

      // Leap day control on the actual day: 2024-02-29 is accepted, 2025-02-29 is rejected.
      final leapNow = DateTime.utc(2024, 2, 28, 20, 3); // 00:03, 29 Feb Dubai
      HomeTimeSummary onLeapDay(int minutes, String day) =>
          computeHomeTimeSummary(
            usedMinutes: minutes,
            usageDay: day,
            rules: const RuleSet(
              screenTime: ScreenTimeRule(
                dailyLimitMinutes: 60,
                weekendLimitMinutes: 60,
                schoolDays: [1, 2, 3, 4, 5],
              ),
            ),
            now: leapNow,
            utcOffsetMinutes: offset,
            primaryDeviceHistory: const [],
          );
      expect(onLeapDay(40, '2024-02-29').usedMinutes, 40);
      expect(onLeapDay(40, '2024-02-29').remainingMinutes, 20);
      expect(onLeapDay(40, '2025-02-29').amountAvailable, isFalse);
    });
  });

  group('#1929 Home recorded time states', () {
    testWidgets(
        'state 1: 40 recorded / 60 limit shows recorded, limit and caveat, no left',
        (tester) async {
      await pumpHome(tester);
      expect(find.text('40 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      expect(find.textContaining('left'), findsNothing);
      expect(find.textContaining('of 1 h'), findsNothing);
      final bar = find.byKey(const ValueKey('homeTimeProgress-child-1'));
      expect(bar, findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bar).value,
          closeTo(40 / 60, 0.001));
      final context = tester.element(find.byType(HomeP07Screen));
      final tokens = Theme.of(context).extension<AppTokens>()!;
      expect(tester.widget<LinearProgressIndicator>(bar).color,
          tokens.onSurfaceVariant);
      expect(tester.widget<LinearProgressIndicator>(bar).backgroundColor,
          tokens.border);
    });

    testWidgets(
        'state 2: above limit shows plain facts with full neutral bar, no Over by',
        (tester) async {
      await pumpHome(tester,
          family: familyPayload(child: childPayload(minutes: 70)));
      expect(find.text('1 h 10 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      expect(find.textContaining('Over by'), findsNothing);
      expect(find.textContaining('left'), findsNothing);
      final bar = find.byKey(const ValueKey('homeTimeProgress-child-1'));
      expect(bar, findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bar).value, 1.0);
      final context = tester.element(find.byType(HomeP07Screen));
      final tokens = Theme.of(context).extension<AppTokens>()!;
      expect(tester.widget<LinearProgressIndicator>(bar).color,
          tokens.onSurfaceVariant);
    });

    testWidgets(
        'state 3: invalid date or missing amount shows unavailable with limit, no zero, caveat or bar',
        (tester) async {
      await pumpHome(tester,
          family: familyPayload(
              child: childPayload(minutes: 40, usageDay: '2026-02-30')));
      expect(find.text("Today's recorded time isn't available yet."),
          findsOneWidget);
      expect(find.text('Limit 1 h'), findsOneWidget);
      expect(find.text(caveat), findsNothing);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('homeTimeBlock-child-1')),
              matching: find.textContaining('0 min')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
    });

    testWidgets('state 3: missing amount is unavailable and distinct from zero',
        (tester) async {
      await pumpHome(tester,
          family: familyPayload(child: childPayload(omitMinutes: true)));
      expect(find.text("Today's recorded time isn't available yet."),
          findsOneWidget);
      expect(find.text('Limit 1 h'), findsOneWidget);
      expect(
          find.descendant(
              of: find.byKey(const ValueKey('homeTimeBlock-child-1')),
              matching: find.textContaining('0 min')),
          findsNothing);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
    });

    testWidgets('state 4: unlimited today shows No limit today and no bar',
        (tester) async {
      await pumpHome(tester, rules: rulesPayload(daily: 1440, weekend: 1440));
      expect(find.text('40 min recorded · No limit today'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
      expect(find.text('No limit'), findsNothing);
    });

    testWidgets(
        'state 5: rules loaded with no daily limit shows No daily limit set',
        (tester) async {
      await pumpHome(tester, rules: rulesPayload(daily: 0, weekend: 0));
      expect(find.text('40 min recorded'), findsOneWidget);
      expect(find.text('No daily limit set'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
    });

    testWidgets(
        'state 6: legacy positive value without a day is shown with caveat',
        (tester) async {
      await pumpHome(tester,
          family:
              familyPayload(child: childPayload(minutes: 40, omitDay: true)));
      expect(find.text('40 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
    });

    testWidgets(
        'state 7: dated zero today shows 0 min recorded with caveat and bar',
        (tester) async {
      await pumpHome(tester,
          family: familyPayload(child: childPayload(minutes: 0)));
      expect(find.text('0 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      final bar = find.byKey(const ValueKey('homeTimeProgress-child-1'));
      expect(bar, findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bar).value, 0.0);
    });

    testWidgets(
        'state 8: failed rules shows recorded plus Limit unavailable, never unconfigured',
        (tester) async {
      await pumpHome(tester, rulesRoute: (_) => const FakeHttpError(500));
      expect(find.text('40 min recorded'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      expect(find.text('No daily limit set'), findsNothing);
      expect(find.text('Limit 1 h'), findsNothing);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
    });

    testWidgets('state 8: loaded-empty bonus history shows the known limit',
        (tester) async {
      await pumpHome(tester, history: {'items': <dynamic>[]});
      expect(find.text('40 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsNothing);
    });

    testWidgets(
        'state 8: failed bonus history shows Limit unavailable while keeping recorded',
        (tester) async {
      await pumpHome(tester, historyRoute: (_) => const FakeHttpError(500));
      expect(find.text('40 min recorded'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsOneWidget);
      expect(find.text(caveat), findsOneWidget);
      expect(find.text('Limit 1 h'), findsNothing);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
    });

    testWidgets(
        'state 8: failed refresh after a cached acked total hides both cached limits and recovers',
        (tester) async {
      var historyCalls = 0;
      await pumpHome(tester, historyRoute: (_) {
        historyCalls++;
        if (historyCalls == 1) {
          return {
            'items': [ackBonus(30)]
          };
        }
        if (historyCalls == 2) {
          return const FakeHttpError(500);
        }
        return {
          'items': [ackBonus(15)]
        };
      });
      // First success: 60 + 30 = 1 h 30 min.
      expect(find.text('40 min recorded · Limit 1 h 30 min'), findsOneWidget);
      final context = tester.element(find.byType(HomeP07Screen));
      final container = ProviderScope.containerOf(context);
      // Refresh fails: cached 1 h 30 min must not be shown as confirmed.
      await container.refresh(deviceCommandHistoryProvider('dev-1'));
      await tester.pumpAndSettle();
      expect(find.text('40 min recorded'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsOneWidget);
      expect(find.textContaining('Limit 1 h 30 min'), findsNothing);
      expect(find.textContaining('Limit 1 h'), findsNothing);
      // Recovery with a 15-minute grant: 75 min -> 1 h 15 min.
      await container.refresh(deviceCommandHistoryProvider('dev-1'));
      await tester.pumpAndSettle();
      expect(find.text('40 min recorded · Limit 1 h 15 min'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsNothing);
    });

    testWidgets(
        'iPhone-only zero stays unsupported, iPhone-only positive shows the time block',
        (tester) async {
      await pumpHome(tester,
          family:
              familyPayload(platform: 'ios', child: childPayload(minutes: 0)));
      expect(find.byKey(const ValueKey('homeIosTimeNotYet-child-1')),
          findsOneWidget);
      expect(find.textContaining('0 min recorded'), findsNothing);

      await pumpHome(tester,
          family:
              familyPayload(platform: 'ios', child: childPayload(minutes: 40)));
      expect(find.text('40 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.byKey(const ValueKey('homeIosTimeNotYet-child-1')),
          findsNothing);
    });

    testWidgets(
        'Android zero keeps the time block and is not the iPhone unsupported state',
        (tester) async {
      await pumpHome(tester,
          family: familyPayload(child: childPayload(minutes: 0)));
      expect(find.text('0 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.byKey(const ValueKey('homeIosTimeNotYet-child-1')),
          findsNothing);
    });
  });

  group('#1929 Home large text and semantics', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
          '${locale.languageCode}: 320 px / 200% stacks amount then limit, caveat once, no overflow',
          (tester) async {
        final handle = tester.ensureSemantics();
        await pumpHome(tester,
            locale: locale, textScale: 2.0, size: const Size(320, 900));
        expectEffectiveTextScale(tester, 2.0);
        if (locale.languageCode == 'ar') {
          expect(find.text('المسجَّل اليوم: 40 دقيقة'), findsOneWidget);
          expect(find.text('الحد: ساعة واحدة'), findsOneWidget);
          expect(find.text(caveatAr), findsOneWidget);
        } else {
          expect(find.text('40 min recorded'), findsOneWidget);
          expect(find.text('Limit 1 h'), findsOneWidget);
          expect(find.text(caveat), findsOneWidget);
        }
        expect(tester.takeException(), isNull);
        handle.dispose();
      });
    }

    testWidgets(
        '390 and 320/200 semantics read amount, limit, caveat once with no percentage',
        (tester) async {
      for (final scale in const [1.0, 2.0]) {
        final handle = tester.ensureSemantics();
        await pumpHome(tester,
            textScale: scale,
            size: scale == 1.0 ? const Size(390, 844) : const Size(320, 900));
        expectEffectiveTextScale(tester, scale);
        final label = '40 min recorded, Limit 1 h. $caveat';
        final node = tester
            .getSemantics(find.byKey(const ValueKey('homeTimeBlock-child-1')));
        expect(node.label, label);
        expect(RegExp(r'\d+%').hasMatch(node.label), isFalse);
        handle.dispose();
      }
    });

    testWidgets('Arabic semantics joins amount and limit with the Arabic comma',
        (tester) async {
      final handle = tester.ensureSemantics();
      await pumpHome(tester, locale: const Locale('ar'));
      const label = 'المسجَّل اليوم: 40 دقيقة، الحد: ساعة واحدة. $caveatAr';
      final node = tester
          .getSemantics(find.byKey(const ValueKey('homeTimeBlock-child-1')));
      expect(node.label, label);
      expect(RegExp(r'\d+%').hasMatch(node.label), isFalse);
      handle.dispose();
    });
  });
  group('#1929 wording, loading and stacked cases', () {
    testWidgets('French state 1, state 4 and state 8 use settled copy',
        (tester) async {
      await pumpHome(tester,
          locale: const Locale('fr'),
          family: familyPayload(child: childPayload(minutes: 40)));
      expect(find.text('Enregistré\u00a0: 40 min · Limite\u00a0: 1 h'), findsOneWidget);
      expect(
          find.text(
              'Le temps enregistré peut être incomplet ou changer par la suite.'),
          findsOneWidget);

      await pumpHome(tester,
          locale: const Locale('fr'),
          rules: rulesPayload(daily: 1440, weekend: 1440));
      expect(find.text('Enregistré\u00a0: 40 min · Pas de limite aujourd’hui'),
          findsOneWidget);

      await pumpHome(tester,
          locale: const Locale('fr'),
          rulesRoute: (_) => const FakeHttpError(500));
      expect(find.text('Enregistré\u00a0: 40 min'), findsOneWidget);
      expect(find.text('Limite indisponible pour le moment'), findsOneWidget);
    });

    testWidgets('rules still loading shows Limit unavailable, then resolves',
        (tester) async {
      final completer = Completer<Object?>();
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = makeApi(
        family: familyPayload(),
        rulesRoute: (_) => FakeDeferred(completer.future),
      );
      await tester.pumpWidget(buildHomeApp(api: api));
      await flushHttp(tester);
      await tester.pump();
      expect(find.text('40 min recorded'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsOneWidget);
      expect(find.text('No daily limit set'), findsNothing);
      completer.complete(rulesPayload());
      await tester.pumpAndSettle();
      expect(find.text('40 min recorded · Limit 1 h'), findsOneWidget);
      expect(find.text('Limit not available right now'), findsNothing);
    });

    testWidgets(
        'state 4 stacked 320 px / 200% shows amount then No limit today without bar',
        (tester) async {
      await pumpHome(tester,
          rules: rulesPayload(daily: 1440, weekend: 1440),
          textScale: 2.0,
          size: const Size(320, 900));
      expectEffectiveTextScale(tester, 2.0);
      expect(find.text('40 min recorded'), findsOneWidget);
      expect(find.text('No limit today'), findsOneWidget);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'state 3 plus state 8 composes unavailable amount and unavailable limit',
        (tester) async {
      await pumpHome(tester,
          family: familyPayload(
              child: childPayload(minutes: 40, usageDay: '2026-02-30')),
          rulesRoute: (_) => const FakeHttpError(500));
      expect(find.text("Today's recorded time isn't available yet."),
          findsOneWidget);
      expect(find.text('Limit not available right now'), findsOneWidget);
      expect(find.text(caveat), findsNothing);
      expect(
          find.byKey(const ValueKey('homeTimeProgress-child-1')), findsNothing);
    });

    testWidgets('stacked Arabic state 4 shows recorded then No limit today',
        (tester) async {
      await pumpHome(tester,
          locale: const Locale('ar'),
          rules: rulesPayload(daily: 1440, weekend: 1440),
          textScale: 2.0,
          size: const Size(320, 900));
      expectEffectiveTextScale(tester, 2.0);
      expect(find.text('المسجَّل اليوم: 40 دقيقة'), findsOneWidget);
      expect(find.text('بلا حد اليوم'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
  group('#1929 light and dark tracks, narrow 200% layouts', () {
    for (final dark in const [false, true]) {
      testWidgets(
          '${dark ? 'dark' : 'light'}: track and fill use neutral tokens; 320 px / 200% stacks',
          (tester) async {
        await pumpHome(tester, dark: dark);
        final bar = find.byKey(const ValueKey('homeTimeProgress-child-1'));
        expect(bar, findsOneWidget);
        final context = tester.element(find.byType(HomeP07Screen));
        final tokens = Theme.of(context).extension<AppTokens>()!;
        expect(tester.widget<LinearProgressIndicator>(bar).color,
            tokens.onSurfaceVariant);
        expect(tester.widget<LinearProgressIndicator>(bar).backgroundColor,
            tokens.border);
        expect(tokens.border, isNot(tokens.surfaceContainer));

        await pumpHome(tester,
            dark: dark, textScale: 2.0, size: const Size(320, 900));
        expectEffectiveTextScale(tester, 2.0);
        expect(find.text('40 min recorded'), findsOneWidget);
        expect(find.text('Limit 1 h'), findsOneWidget);
        expect(find.text(caveat), findsOneWidget);
        final bar2 = find.byKey(const ValueKey('homeTimeProgress-child-1'));
        expect(bar2, findsOneWidget);
        expect(tester.widget<LinearProgressIndicator>(bar2).backgroundColor,
            tokens.border);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
