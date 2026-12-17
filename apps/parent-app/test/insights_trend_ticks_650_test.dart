import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/core/date_formatting.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/l10n/app_localizations_fr.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

/// #650 regression: the Insights trend day axis must not overlap, clip or wrap
/// its date labels at 320 px / 200% (EN + AR), while 390 px / 100% keeps all
/// three ticks and both variants preserve all seven accessible date/value rows.
const _days = <String>[
  '2026-12-29',
  '2026-12-30',
  '2026-12-31',
  '2027-01-01',
  '2027-01-02',
  '2027-01-03',
  '2027-01-04',
];
/// Neon's French control window (#650#7809062268): wide French dates crossing
/// January -> February: 27 janv., 30 janv., 2 fevr.
const _frDays = <String>[
  '2026-01-27',
  '2026-01-28',
  '2026-01-29',
  '2026-01-30',
  '2026-01-31',
  '2026-02-01',
  '2026-02-02',
];
/// Window ending on 2026-12-29 so the last full AR label (29 ديسمبر, 180 px at
/// 200%) is wider than the 141.6 px plot; Tier 2 must use day numbers.
const _decEndDays = <String>[
  '2026-12-23',
  '2026-12-24',
  '2026-12-25',
  '2026-12-26',
  '2026-12-27',
  '2026-12-28',
  '2026-12-29',
];
/// Cross-month windows for the Arabic 320 px / 200% tier checks.
const _decJanCrossDays = <String>[
  '2026-12-28',
  '2026-12-29',
  '2026-12-30',
  '2026-12-31',
  '2027-01-01',
  '2027-01-02',
  '2027-01-03',
];
const _janFebCrossDays = <String>[
  '2027-01-28',
  '2027-01-29',
  '2027-01-30',
  '2027-01-31',
  '2027-02-01',
  '2027-02-02',
  '2027-02-03',
];
final List<String> _leapFebDays = List.generate(
  30,
  (i) => DateTime.utc(2028, 2, 12)
      .add(Duration(days: i))
      .toIso8601String()
      .substring(0, 10),
);
const _minutes = <int>[45, 30, 50, 20, 40, 55, 35];
const _limitMinutes = 60;
const _chartKey = ValueKey('insightsTrendLineChart');
const _dayListKey = ValueKey('insightsTrendDayListControl');
const _half = 3;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await configureDateFormatting();
  });

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> payload(List<String> days) => {
        'childId': 'child-1',
        'days': 7,
        'totalAppMinutes': 245,
        'avgDailyMinutes': 35,
        'categories': [
          {
            'category': 'video',
            'minutes': 245,
            'sharePct': 100,
            'appCount': 1,
            'apps': [
              {
                'packageId': 'com.google.android.youtube',
                'name': 'YouTube',
                'category': 'video',
                'minutes': 245,
                'todayMinutes': 35,
                'dailyLimitMinutes': _limitMinutes,
              },
            ],
          },
        ],
        'apps': [
          {
            'packageId': 'com.google.android.youtube',
            'name': 'YouTube',
            'category': 'video',
            'minutes': 245,
            'todayMinutes': 35,
            'dailyLimitMinutes': _limitMinutes,
          },
        ],
        'trend': [
          for (var i = 0; i < days.length; i++)
            {
              'day': days[i],
              'minutes': _minutes[i % _minutes.length],
              'limitMinutes': _limitMinutes,
            },
        ],
        'limitRings': {
          'daily': {
            'usedMinutes': 35,
            'limitMinutes': _limitMinutes,
            'bonusMinutes': 0,
            'effectiveLimitMinutes': _limitMinutes,
          },
          'apps': [
            {
              'packageId': 'com.google.android.youtube',
              'name': 'YouTube',
              'category': 'video',
              'usedMinutes': 35,
              'limitMinutes': _limitMinutes,
            },
          ],
        },
        'timeline': [
          {
            'id': 't-1',
            'ts': DateTime.utc(2027, 1, 4, 10).toIso8601String(),
            'kind': 'app_usage',
            'category': 'video',
            'title': 'YouTube',
            'minutes': 35,
            'blocked': false,
            'severity': null,
          },
        ],
        'summary': {
          'totalAppMinutes': 245,
          'urlVisits': 0,
          'topBlockedDomains': <dynamic>[],
          'socialConcerns': 0,
          'calls': 0,
          'sms': 0,
        },
      };

  Future<void> pumpInsights(
    WidgetTester tester, {
    required Locale locale,
    required double width,
    required double scale,
    required List<String> days,
  }) async {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final data = payload(days);
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/reports/insights': (req) => data,
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 900),
            textScaler: TextScaler.linear(scale),
          ),
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light.copyWith(platform: TargetPlatform.android),
            home: const ReportsScreen(childId: 'child-1'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  String shortDay(String locale, String iso) =>
      DateFormat.MMMd(locale).format(DateTime.parse(iso));

  String shortNumericDay(String locale, String iso) =>
      DateFormat.Md(locale).format(DateTime.parse(iso));

  String shortDayNumber(String locale, String iso) =>
      DateFormat.d(locale).format(DateTime.parse(iso));

  Rect plotRectFor(WidgetTester tester, Finder chart) {
    final xAxisBoxes = find.descendant(
      of: chart,
      matching: find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == 'SideTitlesFlex',
      ),
    );
    Rect? widest;
    for (final element in xAxisBoxes.evaluate()) {
      final renderObject = element.renderObject;
      if (renderObject is! RenderBox || !renderObject.hasSize) continue;
      final rect = renderObject.localToGlobal(Offset.zero) & renderObject.size;
      if (widest == null || rect.width > widest.width) widest = rect;
    }
    expect(widest, isNotNull, reason: 'plot bounds not found');
    return widest!;
  }

  Map<String, Rect> collectRenderedTicks(
    WidgetTester tester,
    Finder chart,
    Iterable<String> labels,
  ) {
    final rendered = <String, Rect>{};
    for (final label in labels) {
      final matches = find.descendant(of: chart, matching: find.text(label));
      if (matches.evaluate().isNotEmpty) {
        expect(matches, findsOneWidget,
            reason: 'duplicate rendered tick for "$label"');
        rendered[label] = tester.getRect(matches);
      }
    }
    return rendered;
  }

  void expectTickGeometry(
    WidgetTester tester,
    Finder chart,
    Map<String, Rect> rendered,
    Rect chartRect,
    Rect plotRect,
  ) {
    for (final entry in rendered.entries) {
      final label = entry.key;
      final rect = entry.value;
      final textFinder =
          find.descendant(of: chart, matching: find.text(label));
      final element = tester.element(textFinder);
      final widget = tester.widget<Text>(textFinder);
      final effectiveStyle =
          DefaultTextStyle.of(element).style.merge(widget.style);
      final painter = TextPainter(
        text: TextSpan(text: label, style: effectiveStyle),
        textDirection: Directionality.of(element),
        textScaler: MediaQuery.textScalerOf(element),
      )..layout();
      final paragraph = tester.renderObject<RenderParagraph>(textFinder);
      expect(paragraph.didExceedMaxLines, isFalse,
          reason: '"$label" exceeded max lines');
      expect(rect.height, lessThanOrEqualTo(painter.height + 0.5),
          reason: '"$label" wrapped: $rect vs ${painter.height}');
      expect(rect.width, greaterThanOrEqualTo(painter.width - 0.5),
          reason: '"$label" squeezed: $rect vs ${painter.width}');
      expect(rect.left, greaterThanOrEqualTo(plotRect.left - 0.5),
          reason: '"$label" outside plot left: $rect vs $plotRect');
      expect(rect.right, lessThanOrEqualTo(plotRect.right + 0.5),
          reason: '"$label" outside plot right: $rect vs $plotRect');
      expect(rect.top, greaterThanOrEqualTo(chartRect.top - 0.5),
          reason: '"$label" clipped top: $rect vs $chartRect');
      expect(rect.bottom, lessThanOrEqualTo(chartRect.bottom + 0.5),
          reason: '"$label" clipped bottom: $rect vs $chartRect');
    }
    final ordered = rendered.keys.toList()
      ..sort((a, b) => rendered[a]!.left.compareTo(rendered[b]!.left));
    for (var i = 0; i + 1 < ordered.length; i++) {
      final a = rendered[ordered[i]]!;
      final b = rendered[ordered[i + 1]]!;
      expect(b.left, greaterThanOrEqualTo(a.right - 0.01),
          reason: 'ticks "${ordered[i]}" $a and "${ordered[i + 1]}" $b overlap');
    }
  }

  Future<void> expectAccessibleEntries(
    WidgetTester tester,
    String locale,
    List<String> days,
  ) async {
    final l10n = switch (locale) {
      'ar' => AppLocalizationsAr(),
      'fr' => AppLocalizationsFr(),
      _ => AppLocalizationsEn(),
    };
    for (var i = 0; i < days.length; i++) {
      final label = l10n.insightsTrendDayPointA11y(
        shortDay(locale, days[i]),
        formatInsightsDuration(l10n, _minutes[i % _minutes.length]),
      );
      expect(
        find.bySemanticsLabel(label),
        findsOneWidget,
        reason: 'missing accessible day entry $i: $label',
      );
    }
  }

  Future<void> runVariantBody(
    WidgetTester tester, {
    required String locale,
    required double width,
    required double scale,
    required bool expectAllThree,
    required List<String> days,
  }) async {
    await pumpInsights(
      tester,
      locale: Locale(locale),
      width: width,
      scale: scale,
      days: days,
    );

    final chart = find.byKey(_chartKey);
    await tester.scrollUntilVisible(
      chart,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);

    final chartRect = tester.getRect(chart);
    final plotRect = plotRectFor(tester, chart);
    final expectedLabels = <String, int>{
      for (final i in <int>[0, _half, days.length - 1])
        shortDay(locale, days[i]): i,
    };

    final chartTexts = find.descendant(of: chart, matching: find.byType(Text));
    final rects = <String, Rect>{};
    for (final label in expectedLabels.keys) {
      final matches = find.descendant(of: chart, matching: find.text(label));
      if (matches.evaluate().isNotEmpty) {
        expect(
          matches,
          findsOneWidget,
          reason: 'duplicate rendered tick for "$label"',
        );
        rects[label] = tester.getRect(matches);
      }
    }

    // The last tick (index 6, requested by #650) is always required; when space
    // is tight fewer ticks are valid, and the accessible list keeps all seven.
    expect(
      rects.containsKey(shortDay(locale, days.last)),
      isTrue,
      reason: 'last date tick missing: ${rects.keys.toList()}',
    );
    expect(rects, isNotEmpty);
    // Whenever two or more ticks survive, the range endpoints must survive:
    // drop the middle tick first (Neon French control, #650#7809062268).
    if (rects.length >= 2) {
      expect(
        rects.containsKey(shortDay(locale, days.first)),
        isTrue,
        reason: 'first date tick missing with >=2 ticks: ${rects.keys.toList()}',
      );
    }
    if (expectAllThree) {
      expect(
        rects.length,
        3,
        reason: '390/100 control must keep all three ticks when they fit, got '
            '${rects.keys.toList()}',
      );
    }

    final uniqueLabels = rects.keys.toList();
    final geometry = <String, ({Rect rect, TextPainter painter, bool exceeded})>{};
    for (final label in uniqueLabels) {
      final rect = rects[label]!;
      final textFinder =
          find.descendant(of: chart, matching: find.text(label));
      final element = tester.element(textFinder);
      final widget = tester.widget<Text>(textFinder);
      final effectiveStyle =
          DefaultTextStyle.of(element).style.merge(widget.style);
      final painter = TextPainter(
        text: TextSpan(text: label, style: effectiveStyle),
        textDirection: Directionality.of(element),
        textScaler: MediaQuery.textScalerOf(element),
      )..layout();
      final paragraph = tester.renderObject<RenderParagraph>(textFinder);
      geometry[label] = (
        rect: rect,
        painter: painter,
        exceeded: paragraph.didExceedMaxLines,
      );
      debugPrint('[650][$locale ${width.toInt()}px x${scale.toStringAsFixed(0)}] '
          '"$label" rect=${rect.left.toStringAsFixed(1)},'
          '${rect.top.toStringAsFixed(1)} ${rect.width.toStringAsFixed(1)}x'
          '${rect.height.toStringAsFixed(1)} '
          'natural=${painter.width.toStringAsFixed(1)}x'
          '${painter.height.toStringAsFixed(1)} '
          'chart=${chartRect.left.toStringAsFixed(1)}..'
          '${chartRect.right.toStringAsFixed(1)}x'
          '${chartRect.top.toStringAsFixed(1)}..'
          '${chartRect.bottom.toStringAsFixed(1)}');
    }
    for (final label in uniqueLabels) {
      final rect = rects[label]!;
      final g = geometry[label]!;
      final painter = g.painter;

      // No wrapping / squeezing: rendered box equals the natural single line.
      expect(g.exceeded, isFalse, reason: '"$label" exceeded max lines');
      expect(rect.height, lessThanOrEqualTo(painter.height + 0.5),
          reason: '"$label" wrapped to ${rect.height} vs ${painter.height}');
      expect(rect.width, greaterThanOrEqualTo(painter.width - 0.5),
          reason: '"$label" squeezed to ${rect.width} vs ${painter.width}');

      // No clipping outside the actual plot / chart bounds.
      expect(rect.left, greaterThanOrEqualTo(plotRect.left - 0.5),
          reason: '"$label" outside plot left: $rect vs $plotRect');
      expect(rect.right, lessThanOrEqualTo(plotRect.right + 0.5),
          reason: '"$label" outside plot right: $rect vs $plotRect');
      expect(rect.top, greaterThanOrEqualTo(chartRect.top - 0.5),
          reason: '"$label" clipped at top: $rect vs $chartRect');
      expect(rect.bottom, lessThanOrEqualTo(chartRect.bottom + 0.5),
          reason: '"$label" clipped at bottom: $rect vs $chartRect');
    }

    // The deterministic window always crosses a month boundary.
    expect(
      shortDay(locale, days.first),
      isNot(shortDay(locale, days.last)),
    );

    if (scale > 1.3) {
      // 320/200: largeText shows the accessible day list directly.
      await expectAccessibleEntries(tester, locale, days);
    } else {
      // 390/100: the day list lives in the collapsed control; expand it.
      final control = find.byKey(_dayListKey);
      await tester.scrollUntilVisible(
        control,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(control);
      await tester.pumpAndSettle();
      await expectAccessibleEntries(tester, locale, days);
    }

    // No real collision between rendered tick rectangles.
    final ordered = uniqueLabels.toList()
      ..sort((a, b) => rects[a]!.left.compareTo(rects[b]!.left));
    for (var i = 0; i + 1 < ordered.length; i++) {
      final a = rects[ordered[i]]!;
      final b = rects[ordered[i + 1]]!;
      debugPrint('[650][$locale ${width.toInt()}px x${scale.toStringAsFixed(0)}] '
          'gap "${ordered[i]}" -> "${ordered[i + 1]}" = '
          '${(b.left - a.right).toStringAsFixed(1)} px');
      expect(
        b.left,
        greaterThanOrEqualTo(a.right - 0.01),
        reason: 'ticks "${ordered[i]}" $a and "${ordered[i + 1]}" $b overlap',
      );
    }

    expect(tester.takeException(), isNull);
    expect(chartTexts, findsWidgets);
  }

  Future<void> runVariant(
    WidgetTester tester, {
    required String locale,
    required double width,
    required double scale,
    required bool expectAllThree,
    List<String> days = _days,
  }) async {
    final handle = tester.ensureSemantics();
    try {
      await runVariantBody(
        tester,
        locale: locale,
        width: width,
        scale: scale,
        expectAllThree: expectAllThree,
        days: days,
      );
    } finally {
      handle.dispose();
    }
  }

  testWidgets('390 px / 100% EN control keeps all three ticks, no collision',
      (tester) async {
    await runVariant(
      tester,
      locale: 'en',
      width: 390,
      scale: 1.0,
      expectAllThree: true,
    );
  });

  testWidgets('390 px / 100% AR control ticks do not overlap, clip or wrap',
      (tester) async {
    await runVariant(
      tester,
      locale: 'ar',
      width: 390,
      scale: 1.0,
      expectAllThree: false,
    );
  });

  testWidgets('320 px / 100% EN keeps three short ticks when they fit',
      (tester) async {
    await runVariant(
      tester,
      locale: 'en',
      width: 320,
      scale: 1.0,
      expectAllThree: true,
    );
  });

  testWidgets('320 px / 200% EN trend ticks do not overlap, clip or wrap',
      (tester) async {
    await runVariant(
      tester,
      locale: 'en',
      width: 320,
      scale: 2.0,
      expectAllThree: false,
    );
  });

  testWidgets('320 px / 200% AR trend ticks do not overlap, clip or wrap',
      (tester) async {
    await runVariant(
      tester,
      locale: 'ar',
      width: 320,
      scale: 2.0,
      expectAllThree: false,
    );
  });

  testWidgets('390 px / 100% FR control keeps all three wide ticks, no collision',
      (tester) async {
    await runVariant(
      tester,
      locale: 'fr',
      width: 390,
      scale: 1.0,
      expectAllThree: true,
      days: _frDays,
    );
  });

  testWidgets('320 px / 200% FR trend ticks do not overlap, clip or wrap',
      (tester) async {
    await runVariant(
      tester,
      locale: 'fr',
      width: 320,
      scale: 2.0,
      expectAllThree: false,
      days: _frDays,
    );
  });

  testWidgets(
      '320 px / 200% AR window ending Dec 29 uses the compact tier with non-empty ticks and 7 accessible entries',
      (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpInsights(
        tester,
        locale: const Locale('ar'),
        width: 320,
        scale: 2.0,
        days: _decEndDays,
      );
      final chart = find.byKey(_chartKey);
      await tester.scrollUntilVisible(
        chart,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final chartRect = tester.getRect(chart);
      final plotRect = plotRectFor(tester, chart);
      final fullLabels = <String>{for (final d in _decEndDays) shortDay('ar', d)};
      final numericLabels = <String>{
        for (final d in _decEndDays) shortNumericDay('ar', d)
      };
      final dayNumbers = <String>{
        for (final d in _decEndDays) shortDayNumber('ar', d)
      };
      for (final label in fullLabels) {
        expect(
          find.descendant(of: chart, matching: find.text(label)),
          findsNothing,
          reason: 'full label "$label" should not fit in the 141.6 px plot',
        );
      }
      final renderedNumeric =
          collectRenderedTicks(tester, chart, numericLabels);
      final renderedNumbers =
          collectRenderedTicks(tester, chart, dayNumbers);
      final rendered = {...renderedNumeric, ...renderedNumbers};
      debugPrint('[650][wide-last ar 320px x2] tier='
          '${renderedNumeric.isNotEmpty ? 'Md' : renderedNumbers.isNotEmpty ? 'd' : 'none'} '
          'ticks=${rendered.length} ${rendered.keys.toList()} '
          'rects=${rendered.map((k, r) => MapEntry(k, '${r.left.toStringAsFixed(1)}..${r.right.toStringAsFixed(1)}'))} '
          'plot=${plotRect.left.toStringAsFixed(1)}..'
          '${plotRect.right.toStringAsFixed(1)}');
      expect(rendered, isNotEmpty,
          reason: 'compact tier must not leave the date axis blank');
      expect(renderedNumeric.isNotEmpty && renderedNumbers.isNotEmpty, isFalse,
          reason: 'ticks must use one format throughout');
      expectTickGeometry(tester, chart, rendered, chartRect, plotRect);
      await expectAccessibleEntries(tester, 'ar', _decEndDays);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets(
      '320 px / 200% AR cross-month Dec 28 - Jan 3 keeps the full January tick (Tier 1), no overlap',
      (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpInsights(
        tester,
        locale: const Locale('ar'),
        width: 320,
        scale: 2.0,
        days: _decJanCrossDays,
      );
      final chart = find.byKey(_chartKey);
      await tester.scrollUntilVisible(
        chart,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final chartRect = tester.getRect(chart);
      final plotRect = plotRectFor(tester, chart);
      final fullLabels =
          <String>{for (final d in _decJanCrossDays) shortDay('ar', d)};
      final dayNumbers = <String>{
        for (final d in _decJanCrossDays) shortDayNumber('ar', d)
      };
      final renderedFull = collectRenderedTicks(tester, chart, fullLabels);
      final renderedNumbers = collectRenderedTicks(tester, chart, dayNumbers);
      debugPrint('[650][cross-decjan ar 320px x2] full=${renderedFull.keys.toList()} '
          'numbers=${renderedNumbers.keys.toList()}');
      expect(renderedFull, isNotEmpty,
          reason: 'full January label fits, so Tier 1 must stay selected');
      expect(renderedNumbers, isEmpty,
          reason: 'must not switch to day numbers while a full label fits');
      expect(
        renderedFull.containsKey(shortDay('ar', _decJanCrossDays.last)),
        isTrue,
        reason: 'last full tick missing: ${renderedFull.keys.toList()}',
      );
      expectTickGeometry(tester, chart, renderedFull, chartRect, plotRect);
      await expectAccessibleEntries(tester, 'ar', _decJanCrossDays);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets(
      '320 px / 200% AR cross-month Jan 28 - Feb 3 uses a single compact tier without overlap',
      (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpInsights(
        tester,
        locale: const Locale('ar'),
        width: 320,
        scale: 2.0,
        days: _janFebCrossDays,
      );
      final chart = find.byKey(_chartKey);
      await tester.scrollUntilVisible(
        chart,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final chartRect = tester.getRect(chart);
      final plotRect = plotRectFor(tester, chart);
      final fullLabels =
          <String>{for (final d in _janFebCrossDays) shortDay('ar', d)};
      final numericLabels = <String>{
        for (final d in _janFebCrossDays) shortNumericDay('ar', d)
      };
      final dayNumbers = <String>{
        for (final d in _janFebCrossDays) shortDayNumber('ar', d)
      };
      for (final label in fullLabels) {
        expect(
          find.descendant(of: chart, matching: find.text(label)),
          findsNothing,
          reason: 'full label "$label" should not fit at 320/200% AR',
        );
      }
      final renderedNumeric =
          collectRenderedTicks(tester, chart, numericLabels);
      final renderedNumbers =
          collectRenderedTicks(tester, chart, dayNumbers);
      final rendered = {...renderedNumeric, ...renderedNumbers};
      debugPrint('[650][cross-janfeb ar 320px x2] tier='
          '${renderedNumeric.isNotEmpty ? 'Md' : renderedNumbers.isNotEmpty ? 'd' : 'none'} '
          'ticks=${rendered.length} ${rendered.keys.toList()} '
          'rects=${rendered.map((k, r) => MapEntry(k, '${r.left.toStringAsFixed(1)}..${r.right.toStringAsFixed(1)}'))} '
          'plot=${plotRect.left.toStringAsFixed(1)}..'
          '${plotRect.right.toStringAsFixed(1)}');
      expect(rendered, isNotEmpty,
          reason: 'compact tier must not leave the date axis blank');
      expect(renderedNumeric.isNotEmpty && renderedNumbers.isNotEmpty, isFalse,
          reason: 'ticks must use one format throughout');
      expectTickGeometry(tester, chart, rendered, chartRect, plotRect);
      await expectAccessibleEntries(tester, 'ar', _janFebCrossDays);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });

  testWidgets(
      '320 px / 200% AR 30-day leap-Feb window 12 Feb - 12 Mar 2028 renders unique ticks and 30 accessible entries',
      (tester) async {
    final handle = tester.ensureSemantics();
    try {
      await pumpInsights(
        tester,
        locale: const Locale('ar'),
        width: 320,
        scale: 2.0,
        days: _leapFebDays,
      );
      final chart = find.byKey(_chartKey);
      await tester.scrollUntilVisible(
        chart,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final chartRect = tester.getRect(chart);
      final plotRect = plotRectFor(tester, chart);
      final fullLabels = <String>{for (final d in _leapFebDays) shortDay('ar', d)};
      final numericLabels = <String>{
        for (final d in _leapFebDays) shortNumericDay('ar', d)
      };
      final dayNumbers = <String>{
        for (final d in _leapFebDays) shortDayNumber('ar', d)
      };
      // collectRenderedTicks fails if the same label text appears twice, so a
      // repeated label (e.g. day-number 12 / 27 / 12) is caught.
      final renderedFull = collectRenderedTicks(tester, chart, fullLabels);
      final renderedNumeric =
          collectRenderedTicks(tester, chart, numericLabels);
      final renderedNumbers =
          collectRenderedTicks(tester, chart, dayNumbers);
      final rendered = {
        ...renderedFull,
        ...renderedNumeric,
        ...renderedNumbers,
      };
      final tierCounts = [
        if (renderedFull.isNotEmpty) 'MMMd',
        if (renderedNumeric.isNotEmpty) 'Md',
        if (renderedNumbers.isNotEmpty) 'd',
      ];
      debugPrint('[650][leap-feb ar 320px x2] tier=${tierCounts.join('+')} '
          'ticks=${rendered.length} ${rendered.keys.toList()} '
          'rects=${rendered.map((k, r) => MapEntry(k, '${r.left.toStringAsFixed(1)}..${r.right.toStringAsFixed(1)}'))} '
          'plot=${plotRect.left.toStringAsFixed(1)}..'
          '${plotRect.right.toStringAsFixed(1)}');
      expect(rendered, isNotEmpty,
          reason: '30-day compact tier must not leave the date axis blank');
      expect(tierCounts.length, 1,
          reason: 'ticks must use one format throughout');
      expect(rendered.keys.toSet().length, rendered.length,
          reason: 'rendered tick labels must be unique');
      expectTickGeometry(tester, chart, rendered, chartRect, plotRect);
      await expectAccessibleEntries(tester, 'ar', _leapFebDays);
      expect(tester.takeException(), isNull);
    } finally {
      handle.dispose();
    }
  });
}
