import 'dart:ui' show Tristate;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_ur.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';

/// #1058 headline window accessibility: the recorded-time headline must expose
/// the full localized window label once, after the caveat, with no second short
/// spoken line, while the visible short text and selected chip stay unchanged.
///
/// Synthetic fixture only; the fake returns a fixed seven-day payload even
/// after a window selection, so these checks cover the headline state driven by
/// the selected window (`7 → 14 → 30`), not a different data shape.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> appJson(
    String packageId,
    String name,
    String category,
    int minutes,
  ) =>
      {
        'packageId': packageId,
        'name': name,
        'category': category,
        'minutes': minutes,
        'todayMinutes': 0,
        'dailyLimitMinutes': null,
      };

  Map<String, dynamic> categoryJson(
    String category,
    int minutes,
    int sharePct,
    List<Map<String, dynamic>> apps,
  ) =>
      {
        'category': category,
        'minutes': minutes,
        'sharePct': sharePct,
        'appCount': apps.length,
        'apps': apps,
      };

  List<Map<String, dynamic>> trendJson(int recorded) {
    final today = DateTime.utc(2026, 12, 16);
    return [
      for (var i = 0; i < 7; i++)
        {
          'day': today
              .subtract(Duration(days: 6 - i))
              .toIso8601String()
              .substring(0, 10),
          'minutes': i == 6 ? recorded : 0,
          'limitMinutes': 120,
        },
    ];
  }

  Map<String, dynamic> payload({int recorded = 100, int avg = 14}) {
    final a = appJson('com.example.a', 'App A', 'video', 30);
    final b = appJson('com.example.b', 'App B', 'video', 10);
    final c = appJson('com.example.c', 'App C', 'communication', 10);
    return {
      'childId': 'child-1',
      'days': 7,
      'totalAppMinutes': recorded,
      'avgDailyMinutes': avg,
      'categories': [
        categoryJson('video', 40, 80, [a, b]),
        categoryJson('communication', 10, 20, [c]),
      ],
      'apps': [a, b, c],
      'trend': trendJson(recorded),
      'limitRings': {
        'daily': {
          'usedMinutes': recorded,
          'limitMinutes': 120,
          'bonusMinutes': 0,
          'effectiveLimitMinutes': 120,
        },
        'apps': <Map<String, dynamic>>[],
      },
      'timeline': <Map<String, dynamic>>[],
      'summary': {
        'totalAppMinutes': 0,
        'topApps': <Map<String, dynamic>>[],
        'urlVisits': 0,
        'socialConcerns': 0,
        'calls': 0,
        'sms': 0,
      },
    };
  }

  Future<void> pumpInsights(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
    double width = 412,
    double height = 2400,
    double textScale = 1.0,
    LocalizationsDelegate<AppLocalizations>? delegate,
    TargetPlatform? platform,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1.0;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/reports/insights': (_) => payload(),
    });
    final delegates = delegate == null
        ? AppLocalizations.localizationsDelegates
        : <LocalizationsDelegate<dynamic>>[
            delegate,
            ...AppLocalizations.localizationsDelegates.skip(1),
          ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: delegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: platform == null ? null : ThemeData(platform: platform),
          home: const ReportsScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder headlineColumn(AppLocalizations l10n) => find
      .ancestor(
        of: find.text(l10n.insightsRecordedScreenTime),
        matching: find.byType(Column),
      )
      .first;

  List<String?> headlineVisibleTexts(
    WidgetTester tester,
    AppLocalizations l10n,
  ) =>
      find
          .descendant(
            of: headlineColumn(l10n),
            matching: find.byType(Text),
          )
          .evaluate()
          .map((e) => (e.widget as Text).data)
          .toList();

  SemanticsNode headlineNode(WidgetTester tester, AppLocalizations l10n) {
    final title = find
        .descendant(
          of: headlineColumn(l10n),
          matching: find.text(l10n.insightsRecordedScreenTime),
        )
        .first;
    return tester.getSemantics(title);
  }

  List<String> nodeLines(SemanticsNode node) => [
        for (final line in node.getSemanticsData().label.split('\n'))
          if (line.trim().isNotEmpty) line.trim(),
      ];

  Future<void> selectWindow(
    WidgetTester tester,
    int days,
    AppLocalizations l10n,
  ) async {
    final control = find.byKey(const ValueKey('insightsWindowControl'));
    expect(control, findsOneWidget);
    final target = find.descendant(
      of: control,
      matching: find.text(l10n.daysShort(days)),
    );
    expect(target, findsOneWidget,
        reason: 'selector text for $days must be unique inside the control');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
    final segmented = tester.widget<SegmentedButton<int>>(control);
    expect(segmented.selected, {days},
        reason: 'existing chip must stay selected for $days');
  }

  int selectedChipCount(
    WidgetTester tester,
    String expectedLabel,
    Finder anchor,
  ) {
    final root = tester.getSemantics(anchor);
    var count = 0;
    void visit(SemanticsNode node) {
      final d = node.getSemanticsData();
      if (d.label == expectedLabel &&
          d.flagsCollection.isButton &&
          d.flagsCollection.isSelected == Tristate.isTrue) {
        count++;
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(root);
    return count;
  }

  void expectHeadline(
    WidgetTester tester,
    AppLocalizations l10n, {
    required int days,
    required String expectedSpoken,
    required List<String> previousSpoken,
    required String tag,
  }) {
    final visible = headlineVisibleTexts(tester, l10n);
    expect(visible, hasLength(4), reason: '$tag visible headline rows');
    expect(visible[0], l10n.insightsRecordedScreenTime, reason: tag);
    expect(visible[1], formatInsightsDuration(l10n, 100), reason: tag);
    expect(visible[2], l10n.insightsRecordedMayBeIncomplete, reason: tag);
    expect(visible[3], l10n.daysShort(days),
        reason: '$tag visible short text must stay unchanged');

    final node = headlineNode(tester, l10n);
    final data = node.getSemanticsData();
    expect(data.flagsCollection.isButton, isFalse,
        reason: '$tag headline window is plain text, not a button');
    expect(data.flagsCollection.isSelected, Tristate.none,
        reason: '$tag headline window is not a selectable chip');
    expect(data.hasAction(SemanticsAction.tap), isFalse,
        reason: '$tag headline window has no tap action');

    final lines = nodeLines(node);
    expect(lines, <String>[
      l10n.insightsRecordedScreenTime,
      formatInsightsDuration(l10n, 100),
      l10n.insightsRecordedMayBeIncomplete,
      expectedSpoken,
    ], reason: '$tag headline speaks one full window line after the caveat');
    expect(lines.where((l) => l == expectedSpoken), hasLength(1),
        reason: '$tag full window label appears once in the headline');
    for (final previous in previousSpoken) {
      expect(lines.contains(previous), isFalse,
          reason: '$tag stale previous window "$previous" must be gone');
    }

    expect(selectedChipCount(tester, expectedSpoken, find.byKey(const ValueKey('insightsWindowControl'))), 1,
        reason: '$tag exactly one selected chip exposes the window label');
  }

  void expectHeadlineWindowRenderedScale(
    WidgetTester tester,
    AppLocalizations l10n, {
    required int days,
    required double scale,
    required String tag,
  }) {
    final windowText = find
        .descendant(of: headlineColumn(l10n), matching: find.byType(Text))
        .at(3);
    final widget = tester.widget<Text>(windowText);
    expect(widget.data, l10n.daysShort(days), reason: '$tag visible short text');
    expect(widget.semanticsLabel, l10n.reportWindowDays(days),
        reason: '$tag spoken full label');
    expect(
      MediaQuery.textScalerOf(tester.element(windowText)).scale(16),
      closeTo(16.0 * scale, 0.01),
      reason: '$tag ambient MediaQuery on headline window must be ${scale}x',
    );
    final richFinder = find.descendant(
      of: windowText,
      matching: find.byType(RichText),
    );
    expect(richFinder, findsOneWidget);
    expect(
      tester.renderObject<RenderParagraph>(richFinder).textScaler.scale(16),
      closeTo(16.0 * scale, 0.01),
      reason:
          '$tag rendered headline window paragraph must apply ${scale}x textScaler',
    );
  }

  group('#1058 headline window accessibility', () {
    testWidgets(
        'en: 7 → 14 → 30 headline speaks the full localized window once after the caveat, chip stays selected, visible text unchanged',
        (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      final handle = tester.ensureSemantics();
      try {
        await pumpInsights(tester);
        final spoken = [for (final d in [7, 14, 30]) l10n.reportWindowDays(d)];
        expect(spoken.toSet(), hasLength(3),
            reason: 'EN full labels differ from the short chips');
        for (final d in [7, 14, 30]) {
          if (d != 7) await selectWindow(tester, d, l10n);
          expectHeadline(
            tester,
            l10n,
            days: d,
            expectedSpoken: l10n.reportWindowDays(d),
            previousSpoken: [
              for (final p in [7, 14, 30])
                if (p != d) l10n.reportWindowDays(p),
            ],
            tag: 'en $d',
          );
          // The old headline announced the short form as its own line.
          if (l10n.daysShort(d) != l10n.reportWindowDays(d)) {
            expect(nodeLines(headlineNode(tester, l10n)).contains(l10n.daysShort(d)),
                isFalse,
                reason: 'en $d short abbreviation must not be spoken');
          }
          expect(tester.takeException(), isNull);
        }
      } finally {
        handle.dispose();
      }
    });

    for (final locale in const [Locale('ar'), Locale('ur')]) {
      testWidgets(
          '${locale.languageCode} equal-label real locale: one plain full window line after the caveat, no duplicate or stale line on 7 → 14 → 30',
          (tester) async {
        final l10n = await AppLocalizations.delegate.load(locale);
        final handle = tester.ensureSemantics();
        try {
          await pumpInsights(tester, locale: locale);
          for (final d in [7, 14, 30]) {
            if (d != 7) await selectWindow(tester, d, l10n);
            expect(l10n.daysShort(d), l10n.reportWindowDays(d),
                reason: '${locale.languageCode} $d is an equal-label window');
            expectHeadline(
              tester,
              l10n,
              days: d,
              expectedSpoken: l10n.reportWindowDays(d),
              previousSpoken: [
                for (final p in [7, 14, 30])
                  if (p != d) l10n.reportWindowDays(p),
              ],
              tag: '${locale.languageCode} $d',
            );
            expect(tester.takeException(), isNull);
          }
        } finally {
          handle.dispose();
        }
      });

      testWidgets(
          '${locale.languageCode} probe marker: headline label comes from reportWindowDays, not daysShort, and clears stale value on 7 → 14 → 30',
          (tester) async {
        final real = await AppLocalizations.delegate.load(locale);
        final handle = tester.ensureSemantics();
        try {
          await pumpInsights(
            tester,
            locale: locale,
            delegate: const _WindowProbeDelegate(),
          );
          for (final d in [7, 14, 30]) {
            if (d != 7) await selectWindow(tester, d, real);
            final probe = _WindowProbeDelegate.labelFor(d);
            expect(probe, isNot(real.reportWindowDays(d)),
                reason: 'test-only marker must be distinct from real strings');
            // The visible headline short text stays real.
            final visible = headlineVisibleTexts(tester, real);
            expect(visible.last, real.daysShort(d),
                reason: '${locale.languageCode} $d visible short text unchanged');
            final lines = nodeLines(headlineNode(tester, real));
            expect(lines, hasLength(4),
                reason: '${locale.languageCode} $d one plain line per row');
            expect(lines.last, probe,
                reason:
                    '${locale.languageCode} $d headline label must be supplied by reportWindowDays');
            expect(lines.contains(real.daysShort(d)), isFalse,
                reason: '${locale.languageCode} $d bare daysShort must not be spoken');
            for (final p in [7, 14, 30]) {
              if (p != d) {
                expect(lines.contains(_WindowProbeDelegate.labelFor(p)), isFalse,
                    reason: '${locale.languageCode} $d no stale marker for $p');
              }
            }
            expect(tester.takeException(), isNull);
          }
        } finally {
          handle.dispose();
        }
      });
    }

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
          '${locale.languageCode} 320 px / 200%: headline follows 7 → 14 → 30 with one full window line after the caveat and no overflow',
          (tester) async {
        final l10n = await AppLocalizations.delegate.load(locale);
        final handle = tester.ensureSemantics();
        try {
          await pumpInsights(
            tester,
            locale: locale,
            width: 320,
            height: 2400,
            textScale: 2.0,
          );
          for (final d in [7, 14, 30]) {
            if (d != 7) await selectWindow(tester, d, l10n);
            expectHeadline(
              tester,
              l10n,
              days: d,
              expectedSpoken: l10n.reportWindowDays(d),
              previousSpoken: [
                for (final p in [7, 14, 30])
                  if (p != d) l10n.reportWindowDays(p),
              ],
              tag: '${locale.languageCode} 320/200 $d',
            );
            expectHeadlineWindowRenderedScale(
              tester,
              l10n,
              days: d,
              scale: 2.0,
              tag: '${locale.languageCode} 320/200 $d',
            );
            expect(tester.takeException(), isNull);
          }
        } finally {
          handle.dispose();
        }
      });
    }


    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
          '${locale.languageCode} iOS theme: insightsWindowControlIos selected value and card-spoken headline lines through 7 → 14 → 30',
          (tester) async {
        final l10n = await AppLocalizations.delegate.load(locale);
        final handle = tester.ensureSemantics();
        try {
          await pumpInsights(
            tester,
            locale: locale,
            platform: TargetPlatform.iOS,
          );
          final iosControl =
              find.byKey(const ValueKey('insightsWindowControlIos'));
          expect(iosControl, findsOneWidget,
              reason: 'iOS theme uses the Cupertino selector');
          expect(find.byKey(const ValueKey('insightsWindowControl')),
              findsNothing);

          for (final d in [7, 14, 30]) {
            if (d != 7) {
              final target = find.descendant(
                of: iosControl,
                matching: find.text(l10n.daysShort(d)),
              );
              expect(target, findsOneWidget);
              await tester.ensureVisible(target);
              await tester.pumpAndSettle();
              await tester.tap(target);
              await tester.pumpAndSettle();
            }
            final control = tester.widget<CupertinoSlidingSegmentedControl<int>>(
              iosControl,
            );
            expect(control.groupValue, d,
                reason: 'iOS selector selected value must follow $d');

            // Actual spoken lines within the recorded-time card, read from the
            // exposed semantics tree rather than assumed selector grouping.
            final lines = nodeLines(headlineNode(tester, l10n));
            expect(lines, <String>[
              l10n.insightsRecordedScreenTime,
              formatInsightsDuration(l10n, 100),
              l10n.insightsRecordedMayBeIncomplete,
              l10n.reportWindowDays(d),
            ], reason: 'iOS ${locale.languageCode} $d card spoken lines');
            expect(
              lines.where((l) => l == l10n.reportWindowDays(d)),
              hasLength(1),
              reason: 'iOS ${locale.languageCode} $d one full window line',
            );
            for (final p in [7, 14, 30]) {
              if (p != d) {
                expect(lines.contains(l10n.reportWindowDays(p)), isFalse,
                    reason: 'iOS ${locale.languageCode} $d no stale $p line');
              }
            }
            expect(
              headlineVisibleTexts(tester, l10n).last,
              l10n.daysShort(d),
              reason: 'iOS ${locale.languageCode} $d visible short text stays',
            );
            expect(tester.takeException(), isNull);
          }
        } finally {
          handle.dispose();
        }
      });
    }
  });
}

class _WindowProbeDelegate extends LocalizationsDelegate<AppLocalizations> {
  const _WindowProbeDelegate();

  static String labelFor(int days) => 'PROBE-FULL-WINDOW-$days';

  @override
  bool isSupported(Locale locale) =>
      AppLocalizations.delegate.isSupported(locale);

  @override
  Future<AppLocalizations> load(Locale locale) async {
    if (locale.languageCode == 'ar') return _ProbeAr();
    if (locale.languageCode == 'ur') return _ProbeUr();
    return AppLocalizations.delegate.load(locale);
  }

  @override
  bool shouldReload(covariant LocalizationsDelegate<AppLocalizations> old) =>
      false;
}

class _ProbeAr extends AppLocalizationsAr {
  @override
  String reportWindowDays(int count) => _WindowProbeDelegate.labelFor(count);
}

class _ProbeUr extends AppLocalizationsUr {
  @override
  String reportWindowDays(int count) => _WindowProbeDelegate.labelFor(count);
}
