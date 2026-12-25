import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

/// #1960: Parent Insights must treat `kNoLimitMinutes` (1440) as no numeric
/// target in the daily budget ring, text, semantics, trend chart scale,
/// reference line, and legend — while preserving finite limits up to 1439,
/// ordinary finite bonuses, genuine 1440-minute measured usage, and paired
/// temporary-unlimited / post-midnight restoration behaviour.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    for (final code in const ['en', 'ar', 'id', 'ms']) {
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
    required List<InsightsTrendPoint> trend,
    Locale locale = const Locale('en'),
    Size surfaceSize = const Size(420, 1400),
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
      trend: trend,
    );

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
          theme: AppTheme.light,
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

  LimitRingPainter dailyRingPainter(WidgetTester tester) {
    final ringBox = find.byKey(const ValueKey('dailyLimitRing'));
    expect(ringBox, findsOneWidget);
    final customPaint = tester.widget<CustomPaint>(
      find.descendant(of: ringBox, matching: find.byType(CustomPaint)),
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

  group('#1960 trend chart scale, reference line, and legend', () {
    testWidgets(
      'prior unlimited day (1440) does not stretch 45-min series with 90-min final target to 28 h',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final l10n = await pumpInsightsView(
            tester,
            dailyRing: const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 90,
              effectiveLimitMinutes: 90,
            ),
            trend: const [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
              InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 90),
            ],
          );

          final data = trendChartData(tester);
          expect(data.maxY, 120.0);
          expect(data.extraLinesData.horizontalLines, hasLength(1));
          expect(data.extraLinesData.horizontalLines.single.y, 90.0);
          expect(
            find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 90)}'),
            findsOneWidget,
          );
          expect(find.textContaining(formatInsightsDuration(l10n, 1440)), findsNothing);
          expect(find.textContaining(formatInsightsDuration(l10n, 1680)), findsNothing);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'unlimited day followed by normal day with real recorded usage above initial range scales to usage, not 28 h',
      (tester) async {
        for (final trend in const [
          [
            InsightsTrendPoint(day: '2026-12-16', minutes: 180, limitMinutes: 1440),
            InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 90),
          ],
          [
            InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
            InsightsTrendPoint(day: '2026-12-17', minutes: 180, limitMinutes: 90),
          ],
        ]) {
          final l10n = await pumpInsightsView(
            tester,
            dailyRing: const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 90,
              effectiveLimitMinutes: 90,
            ),
            trend: trend,
          );

          // Peak recorded usage is 180 min (> 90-min limit and > 120-min initial range):
          // 180 * 1.15 = 207 -> ceil(207/60) = 4 even hours -> 240.0 min (4 h), never 1680 (28 h).
          final data = trendChartData(tester);
          expect(data.maxY, 240.0);
          expect(data.extraLinesData.horizontalLines, hasLength(1));
          expect(data.extraLinesData.horizontalLines.single.y, 90.0);
          expect(
            find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 90)}'),
            findsOneWidget,
          );
          expect(find.textContaining(formatInsightsDuration(l10n, 1440)), findsNothing);
          expect(find.textContaining(formatInsightsDuration(l10n, 1680)), findsNothing);
        }
      },
    );

    testWidgets(
      'genuine 1440-minute measured usage still gets the 28 h scale',
      (tester) async {
        for (final limit in const [0, 1440]) {
          await pumpInsightsView(
            tester,
            dailyRing: const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 90,
              effectiveLimitMinutes: 90,
            ),
            trend: [
              InsightsTrendPoint(day: '2026-12-16', minutes: 1440, limitMinutes: limit),
              const InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 90),
            ],
          );

          final data = trendChartData(tester);
          expect(
            data.maxY,
            1680.0,
            reason: 'real 1440-minute usage must keep 28 h scale (limit=$limit)',
          );
          expect(data.extraLinesData.horizontalLines, hasLength(1));
          expect(data.extraLinesData.horizontalLines.single.y, 90.0);
        }
      },
    );

    testWidgets(
      'finite 1439-minute limit is preserved in daily budget ring, scale, reference line, and legend',
      (tester) async {
        final l10n = await pumpInsightsView(
          tester,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 1439,
            effectiveLimitMinutes: 1439,
          ),
          trend: const [
            InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1439),
            InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 1439),
          ],
        );

        expect(dailyRingPainter(tester).progress, closeTo(45 / 1439, 1e-6));
        expect(
          find.byKey(const ValueKey('insightsRingRecordedOnly')),
          findsOneWidget,
        );
        expect(
          find.text(l10n.insightsRingLimitOnly(formatInsightsDuration(l10n, 1439))),
          findsOneWidget,
        );

        final data = trendChartData(tester);
        expect(data.maxY, 1680.0);
        expect(data.extraLinesData.horizontalLines, hasLength(1));
        expect(data.extraLinesData.horizontalLines.single.y, 1439.0);
        expect(
          find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 1439)}'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'unlimited last day hides reference line and legend while keeping earlier finite limit in scale',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final l10n = await pumpInsightsView(
            tester,
            dailyRing: const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 1440,
              effectiveLimitMinutes: 1440,
            ),
            trend: const [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 90),
              InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 1440),
            ],
          );

          final data = trendChartData(tester);
          expect(data.maxY, 120.0);
          expect(data.extraLinesData.horizontalLines, isEmpty);
          expect(find.textContaining('${l10n.insightsTrendLimitLine}:'), findsNothing);
          expect(find.textContaining(formatInsightsDuration(l10n, 1440)), findsNothing);

          final labels = collectSemanticsLabels(
            tester.getSemantics(find.byKey(const ValueKey('insightsV2List'))),
          );
          expect(
            labels.where((s) => s.contains(formatInsightsDuration(l10n, 1440))),
            isEmpty,
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'all days unlimited (1440) and all days legacy zero (0) scale purely from recorded usage with no line or legend',
      (tester) async {
        for (final limit in const [1440, 0]) {
          final l10n = await pumpInsightsView(
            tester,
            dailyRing: InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: limit,
              effectiveLimitMinutes: limit,
            ),
            trend: [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: limit),
              InsightsTrendPoint(day: '2026-12-17', minutes: 30, limitMinutes: limit),
            ],
          );

          final data = trendChartData(tester);
          expect(data.maxY, closeTo(45 * 1.15, 1e-6), reason: 'limit=$limit');
          expect(data.extraLinesData.horizontalLines, isEmpty, reason: 'limit=$limit');
          expect(find.textContaining('${l10n.insightsTrendLimitLine}:'), findsNothing);
          expect(find.textContaining(formatInsightsDuration(l10n, 1440)), findsNothing);
        }
      },
    );

    testWidgets(
      'paired ring + chart: temporary unlimited today suppresses scheduled limit line and restores it after local midnight expiry',
      (tester) async {
        // Exact API shape during a rest-of-today grant:
        // daily ring carries effectiveLimitMinutes = 1440, while trend still carries scheduled limitMinutes = 120.
        final l10n = await pumpInsightsView(
          tester,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 120,
            bonusMinutes: 1440,
            effectiveLimitMinutes: 1440,
          ),
          trend: const [
            InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 120),
            InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 120),
          ],
        );

        final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
        expect(find.byKey(const ValueKey('dailyLimitRing')), findsNothing);
        expect(
          find.descendant(
            of: card,
            matching: find.text(l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, 45))),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
          findsOneWidget,
        );
        expect(find.byKey(const ValueKey('insightsRingLimitOnly')), findsNothing);
        expect(
          find.descendant(
            of: card,
            matching: find.textContaining(formatInsightsDuration(l10n, 1440)),
          ),
          findsNothing,
        );

        // Chart suppresses today's scheduled 120-min line & legend while preserving historical 120-min scale.
        final tempData = trendChartData(tester);
        expect(tempData.maxY, 240.0);
        expect(tempData.extraLinesData.horizontalLines, isEmpty);
        expect(find.textContaining('${l10n.insightsTrendLimitLine}:'), findsNothing);

        // Next local day after midnight expiry: server drops yesterday's bonus (bonusMinutes = 0, effective = 120).
        await pumpInsightsView(
          tester,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 120,
            bonusMinutes: 0,
            effectiveLimitMinutes: 120,
          ),
          trend: const [
            InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 120),
            InsightsTrendPoint(day: '2026-12-18', minutes: 45, limitMinutes: 120),
          ],
        );

        expect(dailyRingPainter(tester).progress, closeTo(45 / 120, 1e-6));
        expect(
          find.descendant(
            of: card,
            matching: find.text(l10n.insightsRingLimitOnly(formatInsightsDuration(l10n, 120))),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
          findsNothing,
        );

        final restoredData = trendChartData(tester);
        expect(restoredData.maxY, 240.0);
        expect(restoredData.extraLinesData.horizontalLines, hasLength(1));
        expect(restoredData.extraLinesData.horizontalLines.single.y, 120.0);
        expect(
          find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 120)}'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'paired ring + chart: 1439 + 1, 120 + 1320, and unclamped fromJson 1560 all suppress today target without 28 h stretch',
      (tester) async {
        final cases = <(String, InsightsDailyLimitRing, List<InsightsTrendPoint>)>[
          (
            '1439 + 1 -> 1440',
            const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 1439,
              bonusMinutes: 1,
              effectiveLimitMinutes: 1440,
            ),
            const [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
              InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 1439),
            ],
          ),
          (
            '120 + 1320 -> 1440',
            const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 120,
              bonusMinutes: 1320,
              effectiveLimitMinutes: 1440,
            ),
            const [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
              InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 120),
            ],
          ),
          (
            'fromJson omitted effectiveLimitMinutes (120 + 1440 -> 1560)',
            InsightsDailyLimitRing.fromJson(const {
              'usedMinutes': 45,
              'limitMinutes': 120,
              'bonusMinutes': 1440,
            }),
            const [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
              InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 120),
            ],
          ),
        ];

        for (final (label, ring, trend) in cases) {
          final l10n = await pumpInsightsView(
            tester,
            dailyRing: ring,
            trend: trend,
          );

          final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
          expect(find.byKey(const ValueKey('dailyLimitRing')), findsNothing, reason: label);
          expect(
            find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
            findsOneWidget,
            reason: label,
          );
          expect(
            find.descendant(of: card, matching: find.text(l10n.insightsNoDailyLimit)),
            findsNothing,
            reason: label,
          );
          expect(
            find.descendant(
              of: card,
              matching: find.text(
                l10n.insightsBonusIncluded(formatInsightsDuration(l10n, ring.bonusMinutes)),
              ),
            ),
            findsNothing,
            reason: label,
          );

          final data = trendChartData(tester);
          expect(data.maxY, closeTo(45 * 1.15, 1e-6), reason: label);
          expect(data.extraLinesData.horizontalLines, isEmpty, reason: label);
          expect(find.textContaining('${l10n.insightsTrendLimitLine}:'), findsNothing, reason: label);
        }
      },
    );

    testWidgets(
      'finite-only series with ordinary bonus preserves ring progress, bonus copy, scale, and scheduled line',
      (tester) async {
        final l10n = await pumpInsightsView(
          tester,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 120,
            bonusMinutes: 30,
            effectiveLimitMinutes: 150,
          ),
          trend: const [
            InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 120),
            InsightsTrendPoint(day: '2026-12-17', minutes: 60, limitMinutes: 120),
          ],
        );

        expect(dailyRingPainter(tester).progress, closeTo(45 / 150, 1e-6));
        expect(
          find.text(l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, 45))),
          findsOneWidget,
        );
        expect(
          find.text(l10n.insightsRingLimitOnly(formatInsightsDuration(l10n, 150))),
          findsOneWidget,
        );
        expect(
          find.text(l10n.insightsBonusIncluded(formatInsightsDuration(l10n, 30))),
          findsOneWidget,
        );

        final data = trendChartData(tester);
        expect(data.maxY, 240.0);
        expect(data.extraLinesData.horizontalLines, hasLength(1));
        expect(data.extraLinesData.horizontalLines.single.y, 120.0);
        expect(
          find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 120)}'),
          findsOneWidget,
        );
      },
    );
  });

  group('#1960 daily budget stored unlimited vs rest-of-today across EN, AR, ID, MS', () {
    for (final locale in const [
      Locale('en'),
      Locale('ar'),
      Locale('id'),
      Locale('ms'),
    ]) {
      final tag = locale.languageCode;

      testWidgets('[$tag] stored unlimited (1440) and legacy 0 keep recorded usage and show No daily limit',
          (tester) async {
        final handle = tester.ensureSemantics();
        try {
          for (final stored in const [1440, 0]) {
            final l10n = await pumpInsightsView(
              tester,
              locale: locale,
              dailyRing: InsightsDailyLimitRing(
                usedMinutes: 45,
                limitMinutes: stored,
                bonusMinutes: 0,
                effectiveLimitMinutes: stored,
              ),
              trend: [
                const InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 90),
                InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: stored),
              ],
            );

            final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
            expect(find.byKey(const ValueKey('dailyLimitRing')), findsNothing, reason: '$tag stored=$stored');
            expect(
              find.descendant(
                of: card,
                matching: find.text(l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, 45))),
              ),
              findsOneWidget,
              reason: '$tag stored=$stored must keep recorded minutes visible',
            );
            expect(
              find.descendant(of: card, matching: find.text(l10n.insightsNoDailyLimit)),
              findsOneWidget,
              reason: '$tag stored=$stored must show insightsNoDailyLimit',
            );
            expect(
              find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
              findsNothing,
              reason: '$tag stored=$stored must stay distinct from rest-of-today grant',
            );
            expect(
              find.byKey(const ValueKey('insightsRingLimitOnly')),
              findsNothing,
            );
            expect(
              find.descendant(
                of: card,
                matching: find.textContaining(formatInsightsDuration(l10n, 1440)),
              ),
              findsNothing,
            );

            final labels = collectSemanticsLabels(tester.getSemantics(card));
            expect(
              labels.any((s) => s.contains(l10n.insightsNoDailyLimit)),
              isTrue,
              reason: '$tag stored=$stored semantics must announce no daily limit',
            );
            expect(
              labels.any((s) => s.contains(formatInsightsDuration(l10n, 1440))),
              isFalse,
              reason: '$tag stored=$stored semantics must never announce 24 h',
            );

            // Trend chart suppresses today's unlimited line while keeping earlier finite 90-min scale.
            final data = trendChartData(tester);
            expect(data.maxY, 120.0);
            expect(data.extraLinesData.horizontalLines, isEmpty);
          }
        } finally {
          handle.dispose();
        }
      });

      testWidgets('[$tag] rest-of-today grant shows recorded usage + No limit today, never +24 h bonus, and suppresses chart line',
          (tester) async {
        final handle = tester.ensureSemantics();
        try {
          for (final grant in const [
            InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 120,
              bonusMinutes: 1440,
              effectiveLimitMinutes: 1440,
            ),
            InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 1439,
              bonusMinutes: 1,
              effectiveLimitMinutes: 1440,
            ),
          ]) {
            final l10n = await pumpInsightsView(
              tester,
              locale: locale,
              dailyRing: grant,
              trend: [
                const InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
                InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: grant.limitMinutes),
              ],
            );

            final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
            expect(find.byKey(const ValueKey('dailyLimitRing')), findsNothing);
            expect(
              find.descendant(
                of: card,
                matching: find.text(l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, 45))),
              ),
              findsOneWidget,
              reason: '$tag rest-of-today must keep recorded minutes visible',
            );
            expect(
              find.descendant(of: card, matching: find.text(l10n.homeNoLimitToday)),
              findsOneWidget,
              reason: '$tag rest-of-today must use homeNoLimitToday',
            );
            expect(
              find.descendant(of: card, matching: find.text(l10n.insightsNoDailyLimit)),
              findsNothing,
              reason: '$tag rest-of-today must stay distinct from stored unlimited',
            );
            expect(
              find.byKey(const ValueKey('insightsRingLimitOnly')),
              findsNothing,
            );
            expect(
              find.descendant(
                of: card,
                matching: find.text(
                  l10n.insightsBonusIncluded(formatInsightsDuration(l10n, grant.bonusMinutes)),
                ),
              ),
              findsNothing,
              reason: '$tag must never display bonus text for an unlimited day',
            );
            expect(
              find.descendant(
                of: card,
                matching: find.textContaining(formatInsightsDuration(l10n, 1440)),
              ),
              findsNothing,
            );

            final labels = collectSemanticsLabels(tester.getSemantics(card));
            expect(
              labels.any((s) => s.contains(l10n.homeNoLimitToday)),
              isTrue,
              reason: '$tag rest-of-today semantics must announce No limit today',
            );
            expect(
              labels.any((s) => s.contains(formatInsightsDuration(l10n, 1440))),
              isFalse,
              reason: '$tag rest-of-today semantics must never announce 24 h',
            );

            final data = trendChartData(tester);
            expect(data.maxY, closeTo(45 * 1.15, 1e-6));
            expect(data.extraLinesData.horizontalLines, isEmpty);
            expect(find.textContaining('${l10n.insightsTrendLimitLine}:'), findsNothing);
          }
        } finally {
          handle.dispose();
        }
      });

      testWidgets('[$tag] normal finite bonus and 1439 boundary remain localized and finite',
          (tester) async {
        final l10n = await pumpInsightsView(
          tester,
          locale: locale,
          dailyRing: const InsightsDailyLimitRing(
            usedMinutes: 45,
            limitMinutes: 120,
            bonusMinutes: 30,
            effectiveLimitMinutes: 150,
          ),
          trend: const [
            InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1439),
          ],
        );

        final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
        expect(dailyRingPainter(tester).progress, closeTo(45 / 150, 1e-6));
        expect(
          find.descendant(
            of: card,
            matching: find.text(l10n.insightsRingLimitOnly(formatInsightsDuration(l10n, 150))),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: card,
            matching: find.text(l10n.insightsBonusIncluded(formatInsightsDuration(l10n, 30))),
          ),
          findsOneWidget,
        );

        final data = trendChartData(tester);
        expect(data.maxY, 1680.0);
        expect(data.extraLinesData.horizontalLines.single.y, 1439.0);
        expect(
          find.text('${l10n.insightsTrendLimitLine}: ${formatInsightsDuration(l10n, 1439)}'),
          findsOneWidget,
        );
      });

      testWidgets('[$tag] 320 px at 200% text size renders stored unlimited and rest-of-today without overflow',
          (tester) async {
        for (final (ring, expectedCopy) in [
          (
            const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 1440,
              bonusMinutes: 0,
              effectiveLimitMinutes: 1440,
            ),
            (AppLocalizations l) => l.insightsNoDailyLimit,
          ),
          (
            const InsightsDailyLimitRing(
              usedMinutes: 45,
              limitMinutes: 120,
              bonusMinutes: 1440,
              effectiveLimitMinutes: 1440,
            ),
            (AppLocalizations l) => l.homeNoLimitToday,
          ),
        ]) {
          final l10n = await pumpInsightsView(
            tester,
            locale: locale,
            surfaceSize: const Size(320, 900),
            textScale: 2.0,
            dailyRing: ring,
            trend: const [
              InsightsTrendPoint(day: '2026-12-16', minutes: 45, limitMinutes: 1440),
              InsightsTrendPoint(day: '2026-12-17', minutes: 45, limitMinutes: 120),
            ],
          );

          expect(tester.takeException(), isNull);
          final card = find.byKey(const ValueKey('insightsLimitRingsSection'));
          expect(
            find.descendant(
              of: card,
              matching: find.text(l10n.insightsRingRecordedOnly(formatInsightsDuration(l10n, 45))),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: card, matching: find.text(expectedCopy(l10n))),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: card,
              matching: find.textContaining(formatInsightsDuration(l10n, 1440)),
            ),
            findsNothing,
          );
        }
      });
    }
  });
}
