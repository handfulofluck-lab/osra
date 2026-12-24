import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/theme/app_tokens.dart';

/// #1968: Omit the decorative daily limit ring (`dailyLimitRing`) and its
/// spacer when there is no finite daily target (`<= 0` or `>= 1440`,
/// including rest-of-today grants), align details flush with the card start in
/// LTR/RTL at both 390/100% and 320/200%, keep per-app rings, preserve the
/// finite ring at zero usage and the 1-minute lower bound, and use `tokens.border`
/// for both daily and per-app ring tracks so zero-usage tracks differ from the
/// card surface in both Light and Dark themes.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final code in const ['en', 'ar']) {
      await initializeDateFormatting(code);
    }
  });

  List<String> collectSemanticsLabels(SemanticsNode root) {
    final labels = <String>[];
    void visit(SemanticsNode node) {
      final label = node.getSemanticsData().label;
      if (label.isNotEmpty) labels.add(label);
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(root);
    return labels;
  }

  Future<AppLocalizations> pumpInsightsView(
    WidgetTester tester, {
    required InsightsDailyLimitRing dailyRing,
    List<InsightsAppLimitRing> appRings = const [],
    List<InsightsTrendPoint> trend = const [
      InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 90),
      InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 1440),
    ],
    Locale locale = const Locale('en'),
    ThemeData? theme,
    TargetPlatform platform = TargetPlatform.android,
    Size surfaceSize = const Size(390, 900),
    double textScale = 1.0,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = surfaceSize;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final totalMinutes = trend.fold<int>(0, (sum, p) => sum + p.minutes);
    final avgMinutes = trend.isEmpty ? 0 : (totalMinutes / trend.length).round();

    final insights = ChildInsightsV2(
      childId: 'child-1',
      days: 7,
      totalAppMinutes: totalMinutes,
      avgDailyMinutes: avgMinutes,
      dailyRing: dailyRing,
      appRings: appRings,
      trend: trend,
    );

    final baseTheme = theme ?? AppTheme.light;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: surfaceSize,
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          theme: baseTheme.copyWith(platform: platform),
          home: Scaffold(
            body: InsightsV2View(
              insights: insights,
              days: 7,
              onDaysChanged: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return lookupAppLocalizations(locale);
  }

  LimitRingPainter ringPainterIn(WidgetTester tester, Finder box) {
    expect(box, findsOneWidget);
    final customPaint = tester.widget<CustomPaint>(
      find.descendant(of: box, matching: find.byType(CustomPaint)),
    );
    return customPaint.painter! as LimitRingPainter;
  }

  LineChartData trendChartData(WidgetTester tester) {
    final chartBox = find.byKey(const ValueKey('insightsTrendLineChart'));
    expect(chartBox, findsOneWidget);
    final chart = tester.widget<LineChart>(
      find.descendant(of: chartBox, matching: find.byType(LineChart)),
    );
    return chart.data;
  }

  Color surfaceCardColor(WidgetTester tester, Finder cardFinder) {
    final cardMatches = find.descendant(
      of: cardFinder,
      matching: find.byType(Card),
    );
    if (cardMatches.evaluate().isNotEmpty) {
      return tester.widget<Card>(cardMatches.first).color!;
    }
    final widget = tester.widget<Widget>(cardFinder);
    if (widget is Card) {
      return widget.color!;
    }
    final container = widget as Container;
    return (container.decoration! as BoxDecoration).color!;
  }

  group('#1968 no-target layout removes decorative ring and blank space', () {
    const noTargetCases = <(String, int, InsightsDailyLimitRing, String)>[
      (
        'permanent unlimited, 0 min',
        0,
        InsightsDailyLimitRing(
          usedMinutes: 0,
          limitMinutes: 1440,
          bonusMinutes: 0,
          effectiveLimitMinutes: 1440,
        ),
        'unlimited',
      ),
      (
        'permanent unlimited, 45 min',
        45,
        InsightsDailyLimitRing(
          usedMinutes: 45,
          limitMinutes: 1440,
          bonusMinutes: 0,
          effectiveLimitMinutes: 1440,
        ),
        'unlimited',
      ),
      (
        'rest-of-today grant, 0 min',
        0,
        InsightsDailyLimitRing(
          usedMinutes: 0,
          limitMinutes: 120,
          bonusMinutes: 1440,
          effectiveLimitMinutes: 1560,
        ),
        'restOfToday',
      ),
      (
        'rest-of-today grant, 45 min',
        45,
        InsightsDailyLimitRing(
          usedMinutes: 45,
          limitMinutes: 120,
          bonusMinutes: 1320,
          effectiveLimitMinutes: 1440,
        ),
        'restOfToday',
      ),
    ];

    for (final (locale, isRtl) in const [
      (Locale('en'), false),
      (Locale('ar'), true),
    ]) {
      for (final (viewportTag, size, scale) in const [
        ('390/100%', Size(390, 900), 1.0),
        ('320/200%', Size(320, 900), 2.0),
      ]) {
        for (final (label, usedMin, ring, mode) in noTargetCases) {
          testWidgets(
            '[${locale.languageCode} $viewportTag] $label omits ring and flush-aligns details without blank gap',
            (tester) async {
              final l10n = await pumpInsightsView(
                tester,
                locale: locale,
                surfaceSize: size,
                textScale: scale,
                dailyRing: ring,
              );

              expect(tester.takeException(), isNull);
              expect(
                find.byKey(const ValueKey('dailyLimitRing')),
                findsNothing,
                reason: '$label must omit dailyLimitRing when !hasFiniteLimit',
              );

              final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
              expect(card, findsOneWidget);

              final titleFinder = find.descendant(
                of: card,
                matching: find.text(l10n.insightsLimitRingsTitle),
              );
              final budgetFinder = find.descendant(
                of: card,
                matching: find.text(l10n.insightsDailyBudgetLabel),
              );
              expect(titleFinder, findsOneWidget);
              expect(budgetFinder, findsOneWidget);

              final titleRect = tester.getRect(titleFinder);
              final budgetRect = tester.getRect(budgetFinder);

              // Details block must sit flush with the card's start inset (both
              // at 390/100% and 320/200%, and in both LTR and RTL).
              if (isRtl) {
                expect(
                  budgetRect.right,
                  closeTo(titleRect.right, 1.0),
                  reason: 'RTL start edge must align without blank ring gap',
                );
              } else {
                expect(
                  budgetRect.left,
                  closeTo(titleRect.left, 1.0),
                  reason: 'LTR start edge must align without blank ring gap',
                );
              }

              // Vertical distance between header and details must only be the
              // standard AppSpace.md (12 px) gap — never an 84 + 8 px ring spacer.
              expect(
                budgetRect.top - titleRect.bottom,
                lessThanOrEqualTo(AppSpace.md + 2.0),
                reason: 'No vertical blank ring space above Daily budget',
              );

              // Recorded usage and the two distinct no-target messages stay intact.
              expect(
                find.descendant(
                  of: card,
                  matching: find.text(
                    l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, usedMin)),
                  ),
                ),
                findsOneWidget,
              );
              if (mode == 'restOfToday') {
                expect(
                  find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
                  findsOneWidget,
                );
                expect(
                  find.descendant(of: card, matching: find.text(l10n.insightsNoDailyLimit)),
                  findsNothing,
                );
              } else {
                expect(
                  find.descendant(of: card, matching: find.text(l10n.insightsNoDailyLimit)),
                  findsOneWidget,
                );
                expect(
                  find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
                  findsNothing,
                );
              }
            },
          );
        }
      }
    }

    testWidgets(
      'no-target card eliminates ring space vs finite card at both 390/100% and 320/200%',
      (tester) async {
        // 320/200%: vertical ring + spacer (84 + 8 = 92 px) is eliminated above Daily budget.
        final l10n = await pumpInsightsView(
          tester,
          surfaceSize: const Size(320, 900),
          textScale: 2.0,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 120,
            bonusMinutes: 0,
            effectiveLimitMinutes: 120,
          ),
        );
        expect(find.byKey(const ValueKey('dailyLimitRing')), findsOneWidget);
        final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
        final finiteHeight = tester.getSize(card).height;
        final finiteGap =
            tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsDailyBudgetLabel))).top -
                tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsLimitRingsTitle))).bottom;

        await pumpInsightsView(
          tester,
          surfaceSize: const Size(320, 900),
          textScale: 2.0,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 1440,
            bonusMinutes: 0,
            effectiveLimitMinutes: 1440,
          ),
        );
        expect(find.byKey(const ValueKey('dailyLimitRing')), findsNothing);
        final noLimitHeight = tester.getSize(card).height;
        final noLimitGap =
            tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsDailyBudgetLabel))).top -
                tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsLimitRingsTitle))).bottom;

        expect(noLimitHeight, lessThan(finiteHeight));
        expect(finiteGap - noLimitGap, greaterThanOrEqualTo(84.0));
        expect(find.text(l10n.insightsNoDailyLimit), findsOneWidget);

        // 390/100%: horizontal ring + spacer (84 + 16 = 100 px) is eliminated beside Daily budget.
        await pumpInsightsView(
          tester,
          surfaceSize: const Size(390, 900),
          textScale: 1.0,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 120,
            bonusMinutes: 0,
            effectiveLimitMinutes: 120,
          ),
        );
        final finiteIndent =
            tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsDailyBudgetLabel))).left -
                tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsLimitRingsTitle))).left;

        await pumpInsightsView(
          tester,
          surfaceSize: const Size(390, 900),
          textScale: 1.0,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 1440,
            bonusMinutes: 0,
            effectiveLimitMinutes: 1440,
          ),
        );
        final noLimitIndent =
            tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsDailyBudgetLabel))).left -
                tester.getRect(find.descendant(of: card, matching: find.text(l10n.insightsLimitRingsTitle))).left;

        expect(finiteIndent, greaterThanOrEqualTo(84.0));
        expect(noLimitIndent, closeTo(0.0, 1.0));
      },
    );

    testWidgets(
      'per-app finite rings survive below an unlimited daily budget without daily blank gap',
      (tester) async {
        final l10n = await pumpInsightsView(
          tester,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 1440,
            bonusMinutes: 0,
            effectiveLimitMinutes: 1440,
          ),
          appRings: const [
            InsightsAppLimitRing(
              packageId: 'com.example.game',
              name: 'Space Game',
              usedMinutes: 30,
              limitMinutes: 60,
            ),
          ],
        );

        expect(find.byKey(const ValueKey('dailyLimitRing')), findsNothing);
        final appRing = find.byKey(const ValueKey('appLimitRing-com.example.game'));
        expect(appRing, findsOneWidget);

        final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
        final titleRect = tester.getRect(
          find.descendant(of: card, matching: find.text(l10n.insightsLimitRingsTitle)),
        );
        final budgetRect = tester.getRect(
          find.descendant(of: card, matching: find.text(l10n.insightsDailyBudgetLabel)),
        );
        final appRingRect = tester.getRect(appRing);

        expect(budgetRect.left, closeTo(titleRect.left, 1.0));
        expect(appRingRect.top, greaterThan(budgetRect.bottom));
        expect(find.text(l10n.insightsSharePercent(50)), findsOneWidget);
        expect(find.text(l10n.insightsNoDailyLimit), findsOneWidget);
      },
    );
  });

  group('#1968 finite zero-usage, 1-minute boundary, and light/dark track visibility', () {
    for (final (themeName, theme, platform) in [
      ('Light Material', AppTheme.light, TargetPlatform.android),
      ('Dark Material', AppTheme.dark, TargetPlatform.android),
      ('Light Cupertino', AppTheme.light, TargetPlatform.iOS),
      ('Dark Cupertino', AppTheme.dark, TargetPlatform.iOS),
    ]) {
      testWidgets(
        '[$themeName] finite limit at 0 usage keeps daily & per-app rings with track != card surface (tokens.border)',
        (tester) async {
          final handle = tester.ensureSemantics();
          try {
            final l10n = await pumpInsightsView(
              tester,
              theme: theme,
              platform: platform,
              dailyRing: const InsightsDailyLimitRing(
                usedMinutes: 0,
                limitMinutes: 120,
                bonusMinutes: 0,
                effectiveLimitMinutes: 120,
              ),
              appRings: const [
                InsightsAppLimitRing(
                  packageId: 'com.example.zero',
                  name: 'Zero App',
                  usedMinutes: 0,
                  limitMinutes: 60,
                ),
              ],
              trend: const [
                InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 120),
                InsightsTrendPoint(day: '2026-12-17', minutes: 0, limitMinutes: 120),
              ],
            );

            final cardFinder =
                find.byKey(const ValueKey('insightsLimitRingsSection'));
            final dailyRingFinder = find.byKey(const ValueKey('dailyLimitRing'));
            final appRingFinder =
                find.byKey(const ValueKey('appLimitRing-com.example.zero'));

            expect(dailyRingFinder, findsOneWidget);
            expect(appRingFinder, findsOneWidget);

            final dailyPainter = ringPainterIn(tester, dailyRingFinder);
            final appPainter = ringPainterIn(tester, appRingFinder);
            expect(dailyPainter.progress, 0.0);
            expect(appPainter.progress, 0.0);

            final tokens = theme.extension<AppTokens>()!;
            final cardColor = surfaceCardColor(tester, cardFinder);
            expect(
              dailyPainter.trackColor,
              tokens.border,
              reason: '$themeName daily track must use tokens.border',
            );
            expect(
              appPainter.trackColor,
              tokens.border,
              reason: '$themeName per-app track must use tokens.border',
            );
            expect(
              dailyPainter.trackColor.toARGB32(),
              isNot(cardColor.toARGB32()),
              reason: '$themeName daily zero-usage track must stand out from card background',
            );
            expect(
              appPainter.trackColor.toARGB32(),
              isNot(cardColor.toARGB32()),
              reason: '$themeName per-app zero-usage track must stand out from card background',
            );

            // Finite 0-usage text, per-app 0% percentage, and semantics intact.
            expect(
              find.text(l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, 0))),
              findsOneWidget,
            );
            expect(
              find.text(l10n.insightsRingLimitOnly(formatInsightsDuration(l10n, 120))),
              findsOneWidget,
            );
            expect(find.text(l10n.insightsSharePercent(0)), findsOneWidget);
            final labels = collectSemanticsLabels(tester.getSemantics(cardFinder));
            expect(labels.any((s) => s.contains(l10n.insightsDailyBudgetLabel)), isTrue);
          } finally {
            handle.dispose();
          }
        },
      );
    }

    testWidgets(
      '1-minute finite daily limit boundary keeps daily ring and trend target line (catches > 1 mutant)',
      (tester) async {
        final l10n = await pumpInsightsView(
          tester,
          dailyRing: const InsightsDailyLimitRing(
            // Nothing used yet: at or over the limit the ring is left out (#2122).
            usedMinutes: 0,
            limitMinutes: 1,
            bonusMinutes: 0,
            effectiveLimitMinutes: 1,
          ),
          trend: const [
            InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1),
            InsightsTrendPoint(day: '2026-12-17', minutes: 0, limitMinutes: 1),
          ],
        );

        final dailyRingFinder = find.byKey(const ValueKey('dailyLimitRing'));
        expect(dailyRingFinder, findsOneWidget);
        expect(ringPainterIn(tester, dailyRingFinder).progress, 0.0);
        expect(
          find.text(l10n.insightsRingLimitOnly(formatInsightsDuration(l10n, 1))),
          findsOneWidget,
        );

        final data = trendChartData(tester);
        expect(data.extraLinesData.horizontalLines.length, 1);
        expect(data.extraLinesData.horizontalLines.single.y, 1.0);
        expect(
          find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 1)}'),
          findsOneWidget,
        );
      },
    );
  });
}
