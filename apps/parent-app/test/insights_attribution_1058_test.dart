import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';
import 'insights_rows.dart';

/// #1058 Parent implementation regressions: recorded screen time vs time
/// attributed to apps, denominators, selected category, empty breakdown,
/// zero totals with other activity, grouped/accessible totals and selector
/// semantics. Synthetic fixtures only.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> appJson(
    String packageId,
    String name,
    String category,
    int minutes, {
    int todayMinutes = 0,
  }) =>
      {
        'packageId': packageId,
        'name': name,
        'category': category,
        'minutes': minutes,
        'todayMinutes': todayMinutes,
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

  List<Map<String, dynamic>> trendJson(int recorded, {int avg = 0}) {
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

  Map<String, dynamic> payload({
    required int recorded,
    int avg = 0,
    List<Map<String, dynamic>> categories = const [],
    List<Map<String, dynamic>> apps = const [],
    int urlVisits = 0,
    List<Map<String, dynamic>> timeline = const [],
    List<Map<String, dynamic>> appRings = const [],
  }) =>
      {
        'childId': 'child-1',
        'days': 7,
        'totalAppMinutes': recorded,
        'avgDailyMinutes': avg,
        'categories': categories,
        'apps': apps,
        'trend': trendJson(recorded, avg: avg),
        'limitRings': {
          'daily': {
            'usedMinutes': recorded,
            'limitMinutes': 120,
            'bonusMinutes': 0,
            'effectiveLimitMinutes': 120,
          },
          'apps': appRings,
        },
        'timeline': timeline,
        'summary': {
          'totalAppMinutes': 0,
          'topApps': const <Map<String, dynamic>>[],
          'urlVisits': urlVisits,
          if (urlVisits > 0)
            'topBlockedDomains': const <Map<String, dynamic>>[],
          'socialConcerns': 0,
          'calls': 0,
          'sms': 0,
        },
      };

  Map<String, dynamic> caseC() {
    final a = appJson('com.example.a', 'App A', 'video', 30);
    final b = appJson('com.example.b', 'App B', 'video', 10);
    final c = appJson('com.example.c', 'App C', 'communication', 10);
    return payload(
      recorded: 100,
      avg: 14,
      categories: [
        categoryJson('video', 40, 80, [a, b]),
        categoryJson('communication', 10, 20, [c]),
      ],
      apps: [a, b, c],
    );
  }

  Map<String, dynamic> caseVideo100() {
    final a = appJson('com.example.a', 'App A', 'video', 60);
    final b = appJson('com.example.b', 'App B', 'video', 40);
    final c = appJson('com.example.c', 'App C', 'communication', 20);
    return payload(
      recorded: 120,
      avg: 17,
      categories: [
        categoryJson('video', 100, 83, [a, b]),
        categoryJson('communication', 20, 17, [c]),
      ],
      apps: [a, b, c],
    );
  }

  List<SemanticsData> collectSemanticData(SemanticsNode root) {
    final entries = <SemanticsData>[];
    void visit(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.label.isNotEmpty || data.value.isNotEmpty) {
        entries.add(data);
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(root);
    return entries;
  }

  List<SemanticsData> allSemanticNodes(WidgetTester tester, Finder anchor) {
    var root = tester.getSemantics(anchor);
    while (root.parent != null) {
      root = root.parent!;
    }
    return collectSemanticData(root);
  }

  List<SemanticsData> subtreeSemanticNodes(
    WidgetTester tester,
    Finder subtree,
  ) =>
      collectSemanticData(tester.getSemantics(subtree));

  List<String> allSemanticLabels(WidgetTester tester, Finder anchor) {
    return [
      for (final data in allSemanticNodes(tester, anchor))
        if (data.label.isNotEmpty) data.label,
    ];
  }

  Future<FakeApiClient> pumpInsights(
    WidgetTester tester,
    Map<String, dynamic> body, {
    Locale locale = const Locale('en'),
    double width = 412,
    double height = 1000,
    double textScale = 1.0,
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
      'GET /v1/reports/insights': (_) => body,
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ReportsScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  /// Opens the "Time by app and category" row when the target is inside it, then scrolls to it.
  Future<void> reveal(WidgetTester tester, Finder target) async {
    if (target.evaluate().isEmpty &&
        find.byKey(const ValueKey('insightsBreakdownTitle')).evaluate().isEmpty) {
      await tapInsightsRow(tester, insightsAppsRow);
    }
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }

  double? barValue(WidgetTester tester, String rowKey) {
    final row = find.byKey(ValueKey(rowKey));
    if (row.evaluate().isEmpty) return null;
    final bar = find.descendant(
      of: row,
      matching: find.byType(LinearProgressIndicator),
    );
    if (bar.evaluate().isEmpty) return null;
    return tester.widget<LinearProgressIndicator>(bar.first).value;
  }

  group('#1058 recorded time vs attributed app time', () {
    testWidgets(
      '100 recorded / 50 attributed: approved labels, discrepancy, donut 50 and flat bars 60/20/20',
      (tester) async {
        await pumpInsights(tester, caseC());

        expect(find.text('Recorded screen time'), findsOneWidget);
        expect(find.textContaining('1 h 40 min'), findsWidgets);
        expect(
          find.text('Recorded time may be incomplete or change later.'),
          findsOneWidget,
        );
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsBreakdownTitle')),
        );
        expect(find.text('Time attributed to apps'), findsOneWidget);
        expect(
          find.text(
            'App times can add up to more or less than the recorded total.',
          ),
          findsOneWidget,
        );
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsCategoryDonut')),
        );
        expect(find.text('50 min'), findsWidgets);
        expect(find.text('across apps'), findsOneWidget);
        expect(find.textContaining('80%'), findsWidgets);
        expect(find.textContaining('20%'), findsWidgets);

        await reveal(tester, find.byKey(const ValueKey('insightsAppsSection')));
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTimeRow-com.example.a')),
        );
        expect(barValue(tester, 'insightsTimeRow-com.example.a'),
            closeTo(0.60, 0.001));
        expect(barValue(tester, 'insightsTimeRow-com.example.b'),
            closeTo(0.20, 0.001));
        expect(barValue(tester, 'insightsTimeRow-com.example.c'),
            closeTo(0.20, 0.001));
      },
    );

    testWidgets(
      '85 recorded / 70 attributed: headline stays 85 and the only app bar is 100%',
      (tester) async {
        final a = appJson('com.example.only', 'Only App', 'video', 70,
            todayMinutes: 70);
        await pumpInsights(
          tester,
          payload(
            recorded: 85,
            avg: 12,
            categories: [
              categoryJson('video', 70, 100, [a])
            ],
            apps: [a],
          ),
        );

        expect(find.text('Recorded screen time'), findsOneWidget);
        expect(find.textContaining('1 h 25 min'), findsWidgets);
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsCategoryDonut')),
        );
        expect(find.textContaining('1 h 10 min'), findsWidgets);
        await reveal(tester, find.byKey(const ValueKey('insightsAppsSection')));
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTimeRow-com.example.only')),
        );
        expect(barValue(tester, 'insightsTimeRow-com.example.only'),
            closeTo(1.0, 0.001));
      },
    );

    testWidgets(
      '70 recorded / 40+30 attributed: equal totals show no discrepancy and 57/43 bars',
      (tester) async {
        final yt = appJson('com.google.android.youtube', 'YouTube', 'video', 40,
            todayMinutes: 40);
        final rb = appJson('com.roblox.client', 'Roblox', 'games', 30,
            todayMinutes: 30);
        await pumpInsights(
          tester,
          payload(
            recorded: 70,
            avg: 10,
            categories: [
              categoryJson('video', 40, 57, [yt]),
              categoryJson('games', 30, 43, [rb]),
            ],
            apps: [yt, rb],
          ),
        );

        expect(find.text('Recorded screen time'), findsOneWidget);
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsBreakdownTitle')),
        );
        expect(
          find.text(
            'App times can add up to more or less than the recorded total.',
          ),
          findsNothing,
        );
        await reveal(tester, find.byKey(const ValueKey('insightsAppsSection')));
        await reveal(
          tester,
          find.byKey(
              const ValueKey('insightsTimeRow-com.google.android.youtube')),
        );
        expect(
          barValue(tester, 'insightsTimeRow-com.google.android.youtube'),
          closeTo(40 / 70, 0.001),
        );
        expect(
          barValue(tester, 'insightsTimeRow-com.roblox.client'),
          closeTo(30 / 70, 0.001),
        );
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('insightsTrendLineChart')),
          -200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Highest 1 h 10 min'), findsOneWidget);
        expect(find.textContaining('Average 10 min a day'), findsOneWidget);
      },
    );

    testWidgets(
      'grouped rows keep category denominators, announce each group total once and switch back to flat shares',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpInsights(tester, caseC());
        await reveal(tester, find.text('By category'));
        await tester.tap(find.text('By category'));
        await tester.pumpAndSettle();
        await reveal(
          tester,
          find.byKey(
            const ValueKey('insightsCatAppRow-video-com.example.a'),
          ),
        );

        expect(
          barValue(tester, 'insightsCatAppRow-video-com.example.a'),
          closeTo(0.75, 0.001),
        );
        expect(
          barValue(tester, 'insightsCatAppRow-video-com.example.b'),
          closeTo(0.25, 0.001),
        );
        expect(
          barValue(tester, 'insightsCatAppRow-communication-com.example.c'),
          closeTo(1.0, 0.001),
        );
        expect(find.bySemanticsLabel(RegExp(r'Video & audio, 40 min')),
            findsWidgets);
        expect(
            find.bySemanticsLabel(RegExp(r'Messaging, 10 min')), findsWidgets);

        await reveal(tester, find.text('By time'));
        await tester.tap(find.text('By time'));
        await tester.pumpAndSettle();
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTimeRow-com.example.a')),
        );
        expect(barValue(tester, 'insightsTimeRow-com.example.a'),
            closeTo(0.60, 0.001));
        expect(barValue(tester, 'insightsTimeRow-com.example.b'),
            closeTo(0.20, 0.001));
        expect(barValue(tester, 'insightsTimeRow-com.example.c'),
            closeTo(0.20, 0.001));
        handle.dispose();
      },
    );

    testWidgets(
      'selected category uses its own total for centre and flat rows; All restores attributed sum',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpInsights(tester, caseC());
        await reveal(
            tester, find.byKey(const ValueKey('categoryFilter-video')));
        await tester.tap(find.byKey(const ValueKey('categoryFilter-video')));
        await tester.pumpAndSettle();
        await reveal(tester, find.byKey(const ValueKey('insightsAppsSection')));

        expect(find.text('40 min'), findsWidgets);
        expect(find.text('Video & audio'), findsWidgets);
        // Once in the header of the breakdown and once in the donut's centre.
        expect(find.bySemanticsLabel(RegExp(r'^Video & audio, 40 min$')),
            findsNWidgets(2));
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTimeRow-com.example.a')),
        );
        expect(barValue(tester, 'insightsTimeRow-com.example.a'),
            closeTo(0.75, 0.001));
        expect(barValue(tester, 'insightsTimeRow-com.example.b'),
            closeTo(0.25, 0.001));
        expect(find.byKey(const ValueKey('insightsTimeRow-com.example.c')),
            findsNothing);

        await reveal(tester, find.byKey(const ValueKey('categoryFilter-all')));
        await tester.tap(find.byKey(const ValueKey('categoryFilter-all')));
        await tester.pumpAndSettle();
        expect(find.text('50 min'), findsWidgets);
        expect(find.text('across apps'), findsOneWidget);
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTimeRow-com.example.a')),
        );
        expect(barValue(tester, 'insightsTimeRow-com.example.a'),
            closeTo(0.60, 0.001));
        expect(barValue(tester, 'insightsTimeRow-com.example.c'),
            closeTo(0.20, 0.001));
        handle.dispose();
      },
    );

    testWidgets(
      '115 recorded with deliberately empty attribution shows the unavailable note and no bars or sort controls',
      (tester) async {
        await pumpInsights(tester, payload(recorded: 115, avg: 16));

        expect(find.text('Recorded screen time'), findsOneWidget);
        expect(find.textContaining('1 h 55 min'), findsWidgets);
        expect(
          find.text('App breakdown unavailable for this period'),
          findsWidgets,
        );
        expect(find.text('No app usage recorded'), findsNothing);
        expect(
            find.byKey(const ValueKey('insightsCategoryDonut')), findsNothing);
        expect(find.byKey(const ValueKey('insightsAppsSection')), findsNothing);
        expect(find.text('By category'), findsNothing);
      },
    );

    testWidgets(
      'recorded 0 with attributed > 0 shows 0 min, caveat, discrepancy and the 20-minute breakdown',
      (tester) async {
        final a = appJson('com.example.a', 'App A', 'video', 20);
        await pumpInsights(
          tester,
          payload(
            recorded: 0,
            avg: 0,
            categories: [
              categoryJson('video', 20, 100, [a])
            ],
            apps: [a],
          ),
        );

        expect(find.text('Recorded screen time'), findsOneWidget);
        expect(find.text('0 min'), findsWidgets);
        expect(
          find.text('Recorded time may be incomplete or change later.'),
          findsOneWidget,
        );
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsBreakdownTitle')),
        );
        expect(
          find.text(
            'App times can add up to more or less than the recorded total.',
          ),
          findsOneWidget,
        );
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsCategoryDonut')),
        );
        expect(find.text('20 min'), findsWidgets);
      },
    );

    testWidgets(
      'zero recorded and zero attributed with another activity keeps the page and shows no no-activity claim or bars',
      (tester) async {
        await pumpInsights(
          tester,
          payload(
            recorded: 0,
            avg: 0,
            urlVisits: 1,
            timeline: [
              {
                'id': 't-1',
                'ts': DateTime.utc(2026, 12, 16, 9).toIso8601String(),
                'kind': 'blocked_web',
                'category': 'browsing',
                'title': 'blocked.example',
                'minutes': null,
                'blocked': true,
                'severity': null,
              },
            ],
          ),
        );

        expect(find.textContaining('No activity recorded'), findsNothing);
        expect(find.text('Recorded screen time'), findsOneWidget);
        expect(
          find.text('Recorded time may be incomplete or change later.'),
          findsOneWidget,
        );
        final scrollable = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('1 site visited'),
          200,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();
        expect(find.text('1 site visited'), findsOneWidget);
        expect(find.byType(LinearProgressIndicator), findsNothing);
      },
    );
  });

  group('#1058 ring, trend list and readability', () {
    testWidgets(
      'ring shows recorded and limit without left/over-by and is decorative',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpInsights(tester, caseC());
        final ringsCard = find.byKey(
          const ValueKey('insightsLimitRingsSection'),
        );
        await reveal(tester, ringsCard);
        expect(find.text('1 h 40 min recorded'), findsOneWidget);
        expect(find.text('Limit 2 h'), findsOneWidget);
        expect(find.textContaining('left'), findsNothing);
        expect(find.textContaining('Over by'), findsNothing);
        expect(find.bySemanticsLabel(RegExp(r'Daily budget:')), findsNothing);
        expect(find.bySemanticsLabel(RegExp(r'100%')), findsNothing);
        handle.dispose();
      },
    );

    testWidgets(
      'trend chart is one summary node and day amounts appear once after expanding the day list',
      (tester) async {
        final handle = tester.ensureSemantics();
        await pumpInsights(tester, caseC());
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTrendLineChart')),
        );
        expect(
          find.bySemanticsLabel(RegExp(r'^Daily trend, Recorded time')),
          findsOneWidget,
        );
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTrendDayListControl')),
        );
        expect(find.text('Recorded time by day'), findsOneWidget);
        await tester.tap(
          find.byKey(const ValueKey('insightsTrendDayListControl')),
        );
        await tester.pumpAndSettle();
        final pairs = find.bySemanticsLabel(RegExp(r'recorded$'));
        expect(pairs.evaluate().length, 7);
        handle.dispose();
      },
    );

    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
        '${locale.languageCode}: at 320 px / 200% a 100-minute selected category moves the value and caption below the ring',
        (tester) async {
          final l10n = await AppLocalizations.delegate.load(locale);
          await pumpInsights(tester, caseVideo100(),
              locale: locale, width: 320, height: 1600, textScale: 2.0);
          await reveal(
            tester,
            find.byKey(const ValueKey('insightsCategoryDonut')),
          );
          expect(find.byKey(const ValueKey('categoryFilter-video')),
              findsOneWidget);
          await tester.tap(find.byKey(const ValueKey('categoryFilter-video')));
          await tester.pumpAndSettle();

          final expectedValue = l10n.hoursMinutesShort(1, 40);
          final valueFinder = find.byKey(const ValueKey('insightsDonutValue'));
          final captionFinder =
              find.byKey(const ValueKey('insightsDonutCaption'));
          expect(valueFinder, findsOneWidget);
          expect(captionFinder, findsOneWidget);
          expect(tester.widget<Text>(valueFinder).data, expectedValue);
          expect(
            tester.widget<Text>(captionFinder).data,
            l10n.insightsCategoryVideo,
          );

          final donut = tester
              .getRect(find.byKey(const ValueKey('insightsCategoryDonut')));
          final value = tester.getRect(valueFinder);
          final caption = tester.getRect(captionFinder);
          expect(value.top, greaterThanOrEqualTo(donut.bottom));
          expect(caption.top, greaterThanOrEqualTo(value.bottom));
          expect(value.left, greaterThanOrEqualTo(0));
          expect(value.right, lessThanOrEqualTo(320));
          expect(caption.left, greaterThanOrEqualTo(0));
          expect(caption.right, lessThanOrEqualTo(320));
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      'at 320 px / 200% the donut readout does not repeat the caption as a standalone semantics line in All or selected',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        final handle = tester.ensureSemantics();
        await pumpInsights(tester, caseC(),
            width: 320, height: 1600, textScale: 2.0);
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsCategoryDonut')),
        );
        bool hasStandaloneCaption(List<String> labels, String caption) =>
            labels.any((label) =>
                label.split('\n').any((line) => line.trim() == caption));

        var labels = allSemanticLabels(
            tester, find.byKey(const ValueKey('categoryFilter-all')));
        expect(labels, contains('across apps, 50 min'));
        expect(hasStandaloneCaption(labels, 'across apps'), isFalse);
        expect(find.bySemanticsLabel(RegExp('Video & audio')), findsWidgets);

        await tester.tap(find.byKey(const ValueKey('categoryFilter-video')));
        await tester.pumpAndSettle();
        labels = allSemanticLabels(
            tester, find.byKey(const ValueKey('categoryFilter-video')));
        expect(labels, contains('Video & audio, 40 min'));
        expect(hasStandaloneCaption(labels, 'Video & audio'), isFalse);
        expect(
          find.bySemanticsLabel(RegExp('Video & audio')),
          findsWidgets,
        );
        expect(
          find.bySemanticsLabel(
              RegExp(RegExp.escape(l10n.insightsAllCategories))),
          findsWidgets,
        );
        handle.dispose();
      },
    );
  });

  group('#1058 Insights window selector accessible names', () {
    for (final locale in const [Locale('en'), Locale('fr'), Locale('ar')]) {
      testWidgets(
        '${locale.languageCode}: 14-day segment announces the full localized duration with selected state',
        (tester) async {
          final l10n = await AppLocalizations.delegate.load(locale);
          final handle = tester.ensureSemantics();
          await pumpInsights(tester, caseC(), locale: locale);
          await tester.tap(find.text(l10n.daysShort(14)));
          await tester.pumpAndSettle();
          final label = RegExp(RegExp.escape(l10n.reportWindowDays(14)));
          expect(find.bySemanticsLabel(label), findsWidgets);
          final node = tester.getSemantics(find.bySemanticsLabel(label).first);
          expect(node.getSemanticsData().label,
              contains(l10n.reportWindowDays(14)));
          expect(
            node.getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue,
          );
          handle.dispose();
        },
      );
    }
  });

  group('#1058 accessibility and reading-order coverage', () {
    // Mutants that break this test:
    //  - Dropping Semantics(label: insightsAppShareA11y(...), excludeSemantics: true)
    //    in _AppUsageRow (insights_v2_view.dart) loses the single accessible
    //    row label and/or leaks child Text nodes.
    //  - Dropping excludeSemantics: true on the row OR removing ExcludeSemantics
    //    around LinearProgressIndicator leaks duplicate percentage/bar
    //    announcements (value '60%'/'20%') or removes the bar's exclusion guard.
    testWidgets(
      'flat app rows announce exact accessible share labels once without repeated basis or bar announcements',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        final handle = tester.ensureSemantics();
        await pumpInsights(tester, caseC(), width: 412, height: 1600);
        await reveal(tester, find.byKey(const ValueKey('insightsAppsSection')));
        await reveal(
          tester,
          find.byKey(const ValueKey('insightsTimeRow-com.example.c')),
        );

        final expectedRows = <(String, String)>[
          (
            'insightsTimeRow-com.example.a',
            l10n.insightsAppShareA11y(firstStrongIsolate('App A'), '30 min', 60),
          ),
          (
            'insightsTimeRow-com.example.b',
            l10n.insightsAppShareA11y(firstStrongIsolate('App B'), '10 min', 20),
          ),
          (
            'insightsTimeRow-com.example.c',
            l10n.insightsAppShareA11y(firstStrongIsolate('App C'), '10 min', 20),
          ),
        ];

        final sectionNodes = subtreeSemanticNodes(
          tester,
          find.byKey(const ValueKey('insightsAppsSection')),
        );
        final sectionLines = <String>[
          for (final n in sectionNodes)
            for (final line in n.label.split('\n'))
              if (line.trim().isNotEmpty) line.trim(),
        ];
        final nonButtonLines = <String>[
          for (final n in sectionNodes)
            if (!n.flagsCollection.isButton)
              for (final line in n.label.split('\n'))
                if (line.trim().isNotEmpty) line.trim(),
        ];

        expect(
          nonButtonLines,
          [for (final (_, expectedLabel) in expectedRows) expectedLabel],
          reason:
              'apps section must announce only the three accessible row labels in order',
        );

        for (final (rowKey, expectedLabel) in expectedRows) {
          final rowFinder = find.byKey(ValueKey(rowKey));
          expect(rowFinder, findsOneWidget);
          expect(
            sectionLines.where((line) => line == expectedLabel).length,
            1,
            reason: 'row label appears exactly once in apps section: $rowKey',
          );

          final barFinder = find.descendant(
            of: rowFinder,
            matching: find.byType(LinearProgressIndicator),
          );
          expect(barFinder, findsOneWidget);
          final excludedBar = find.descendant(
            of: rowFinder,
            matching: find.ancestor(
              of: barFinder,
              matching: find.byType(ExcludeSemantics),
            ),
          );
          expect(
            excludedBar,
            findsOneWidget,
            reason: 'bar inside $rowKey must be wrapped in ExcludeSemantics',
          );
        }

        // No repeated breakdown basis and no bar percentage semantics anywhere
        // inside the app-rows section.
        expect(
          sectionNodes.where(
            (n) => n.label.contains(l10n.insightsAttributedToApps),
          ),
          isEmpty,
        );
        expect(
          sectionNodes.where(
            (n) =>
                n.value.isNotEmpty ||
                n.label.contains('%') ||
                n.value.contains('%'),
          ),
          isEmpty,
        );
        handle.dispose();
      },
    );

    // Mutants that break this test:
    //  - Removing ltrIsolate(...) around insightsSharePercent(cat.sharePct) on
    //    _CategoryFilterPill (insights_v2_view.dart) drops U+2066/U+2069 around
    //    80% and 20% in Arabic RTL text and semantics.
    //  - Dropping or ignoring textScale in pumpInsights (forcing 1.0x) fails
    //    the ambient MediaQuery text-scale assertion (16 -> 32).
    //  - Setting TextScaler.noScaling on the pill Text widget leaves ambient
    //    MediaQuery at 32 while failing the RenderParagraph textScaler check
    //    (16 -> 32) on the single RichText descendant.
    testWidgets(
      'ar: at 320 px / 200% category filter pills keep LTR-isolated 80% and 20% runs without overflow',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('ar'));
        final handle = tester.ensureSemantics();
        await pumpInsights(
          tester,
          caseC(),
          locale: const Locale('ar'),
          width: 320,
          height: 1600,
          textScale: 2.0,
        );
        await reveal(
          tester,
          find.byKey(const ValueKey('categoryFilter-video')),
        );

        final expectedPills = <(String, String)>[
          (
            'categoryFilter-video',
            '${l10n.insightsCategoryVideo} ${ltrIsolate(l10n.insightsSharePercent(80))}',
          ),
          (
            'categoryFilter-communication',
            '${l10n.insightsCategoryCommunication} ${ltrIsolate(l10n.insightsSharePercent(20))}',
          ),
        ];

        for (final (pillKey, expectedText) in expectedPills) {
          final pillFinder = find.byKey(ValueKey(pillKey));
          expect(pillFinder, findsOneWidget);

          final textFinder = find.descendant(
            of: pillFinder,
            matching: find.byType(Text),
          );
          expect(textFinder, findsOneWidget);
          expect(
            MediaQuery.textScalerOf(tester.element(textFinder)).scale(16),
            closeTo(32.0, 0.01),
            reason: 'ambient MediaQuery on Arabic pill $pillKey must be 2.0x',
          );
          final richFinder = find.descendant(
            of: textFinder,
            matching: find.byType(RichText),
          );
          expect(richFinder, findsOneWidget);
          expect(
            tester.renderObject<RenderParagraph>(richFinder).textScaler.scale(16),
            closeTo(32.0, 0.01),
            reason:
                'rendered Arabic pill paragraph $pillKey must apply 2.0x textScaler',
          );
          final actualText = tester.widget<Text>(textFinder).data;
          expect(actualText, expectedText);
          expect(actualText, contains('\u2066'));
          expect(actualText, contains('\u2069'));

          final pillData = tester.getSemantics(pillFinder).getSemanticsData();
          final pillSubtree = subtreeSemanticNodes(tester, pillFinder);
          final pillLabels = [
            for (final n in pillSubtree)
              if (n.label.isNotEmpty) n.label,
          ];
          expect(pillLabels, [expectedText]);
          expect(
            pillData.flagsCollection.isButton ||
                pillSubtree.any((n) => n.flagsCollection.isButton),
            isTrue,
          );

          final rect = tester.getRect(pillFinder);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(320));
        }

        expect(tester.takeException(), isNull);
        handle.dispose();
      },
    );

    // Mutants that break this test:
    //  - Moving insightsAppTimesMayDiffer above the breakdown header, wrapping
    //    it in ExcludeSemantics, or giving it header/button semantics breaks
    //    the discrepancy reading-order assertions.
    //  - Moving insightsAppBreakdownUnavailable above the recorded headline/
    //    caveat, excluding it from semantics, or giving it header/button
    //    semantics breaks the unavailable-note reading-order assertions.
    testWidgets(
      'discrepancy and unavailable notes stay plain text in reading order after their headers',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        final handle = tester.ensureSemantics();

        List<(String, SemanticsData)> readingLines(
          List<SemanticsData> nodes,
        ) =>
            [
              for (final n in nodes)
                for (final line in n.label.split('\n'))
                  if (line.trim().isNotEmpty) (line.trim(), n),
            ];

        // 1) Discrepancy note (100 recorded / 50 attributed): plain text
        //    directly after the breakdown header and before the donut centre.
        await pumpInsights(tester, caseC(), width: 412, height: 2400);

        await tapInsightsRow(tester, insightsAppsRow);
        final discrepancyLines = readingLines(
          allSemanticNodes(
            tester,
            find.byKey(const ValueKey('insightsV2List')),
          ),
        );
        final recordedHeaderIdx = discrepancyLines.indexWhere(
          (entry) => entry.$1 == l10n.insightsRecordedScreenTime,
        );
        final breakdownHeaderLabel = l10n.insightsBreakdownHeaderA11y(
          l10n.insightsAttributedToApps,
          '50 min',
        );
        final breakdownHeaderIdx = discrepancyLines.indexWhere(
          (entry) => entry.$1 == breakdownHeaderLabel,
        );
        final discrepancyMatches = discrepancyLines
            .where((entry) => entry.$1 == l10n.insightsAppTimesMayDiffer)
            .toList();
        final discrepancyIdx = discrepancyLines.indexWhere(
          (entry) => entry.$1 == l10n.insightsAppTimesMayDiffer,
        );
        final donutIdx = discrepancyLines.indexWhere(
          (entry) => entry.$1 == 'across apps, 50 min',
        );

        expect(recordedHeaderIdx, greaterThanOrEqualTo(0));
        expect(breakdownHeaderIdx, greaterThan(recordedHeaderIdx));
        expect(
          discrepancyLines[breakdownHeaderIdx].$2.flagsCollection.isHeader,
          isTrue,
        );
        expect(discrepancyMatches, hasLength(1));
        expect(discrepancyIdx, greaterThan(breakdownHeaderIdx));
        expect(donutIdx, greaterThan(discrepancyIdx));
        expect(
          discrepancyLines[discrepancyIdx].$2.flagsCollection.isHeader,
          isFalse,
        );
        expect(
          discrepancyLines[discrepancyIdx].$2.flagsCollection.isButton,
          isFalse,
        );
        expect(
          discrepancyLines[discrepancyIdx].$2.hasAction(SemanticsAction.tap),
          isFalse,
        );

        // 2) Unavailable note (115 recorded / 0 attributed): plain text in
        //    reading order after the recorded headline and caveat.
        await pumpInsights(
          tester,
          payload(recorded: 115, avg: 16),
          width: 412,
          height: 2400,
        );

        final unavailableLines = readingLines(
          allSemanticNodes(
            tester,
            find.byKey(const ValueKey('insightsV2List')),
          ),
        );
        final unavailHeadlineIdx = unavailableLines.indexWhere(
          (entry) => entry.$1 == l10n.insightsRecordedScreenTime,
        );
        final unavailCaveatIdx = unavailableLines.indexWhere(
          (entry) => entry.$1 == l10n.insightsRecordedMayBeIncomplete,
        );
        final unavailMatches = unavailableLines
            .where((entry) => entry.$1 == l10n.insightsAppBreakdownUnavailable)
            .toList();
        final unavailIdx = unavailableLines.indexWhere(
          (entry) => entry.$1 == l10n.insightsAppBreakdownUnavailable,
        );

        expect(unavailHeadlineIdx, greaterThanOrEqualTo(0));
        expect(unavailCaveatIdx, greaterThan(unavailHeadlineIdx));
        expect(unavailMatches, hasLength(1));
        expect(unavailIdx, greaterThan(unavailCaveatIdx));
        expect(
          unavailableLines[unavailIdx].$2.flagsCollection.isHeader,
          isFalse,
        );
        expect(
          unavailableLines[unavailIdx].$2.flagsCollection.isButton,
          isFalse,
        );
        expect(
          unavailableLines[unavailIdx].$2.hasAction(SemanticsAction.tap),
          isFalse,
        );
        expect(
          unavailableLines.where(
            (entry) => entry.$1.contains(l10n.insightsAttributedToApps),
          ),
          isEmpty,
        );
        handle.dispose();
      },
    );
  });
}
