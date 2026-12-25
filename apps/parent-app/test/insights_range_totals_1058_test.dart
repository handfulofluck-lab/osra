import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';

import 'fake_api_client.dart';

/// Test-only regression for #1058 returned totals across 7 -> 14 -> 30 -> 7 on
/// both Material (Android) and Cupertino (iOS) UI paths, plus held-back 14-day
/// vs 30-day stale-response protection (Codex 7797509177, 7797536243, 7797897713).
///
/// Mutants that break this suite:
/// - Returning a stale 7-day total (23 min) for 14-day or 30-day responses while
///   keeping `days` and the selected chip label on 14d/30d fails both sequential
///   tests at location [1] ('23 min' instead of '50 min').
/// - Letting a held-back 14-day response (50 min) overwrite the rendered 30-day
///   headline (1 h 21 min) after completion fails both race tests on the headline
///   duration, full-period semantics line, and absence of '50 min'.
///
/// Synthetic widget fixture only — distinct from physical TalkBack/VoiceOver
/// speech and live server/database aggregation evidence.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  // Synthetic daily minutes (Codex 7797536243):
  // days before today: 0 -> 11, 6 -> 12, 7 -> 13, 13 -> 14, 14 -> 15, 29 -> 16,
  // 30 -> 99 (excluded from every 7/14/30 window).
  // Window sums: 7d -> 23, 14d -> 50, 30d -> 81.
  const dailyByOffset = <int, int>{
    0: 11,
    6: 12,
    7: 13,
    13: 14,
    14: 15,
    29: 16,
    30: 99,
  };

  Map<String, dynamic> buildInsightsFixture(int days) {
    final anchor = DateTime.utc(2026, 12, 17);
    final trend = <Map<String, dynamic>>[];
    var total = 0;
    for (var offset = days - 1; offset >= 0; offset--) {
      final d = anchor.subtract(Duration(days: offset));
      final mins = dailyByOffset[offset] ?? 0;
      total += mins;
      final iso =
          '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      trend.add({'day': iso, 'minutes': mins, 'limitMinutes': 120});
    }
    final avg = (total / days).round();
    final todayMins = dailyByOffset[0]!;
    return {
      'childId': 'child-1',
      'days': days,
      'totalAppMinutes': total,
      'avgDailyMinutes': avg,
      'categories': [
        {
          'category': 'learning',
          'minutes': total,
          'sharePct': 100,
          'appCount': 1,
          'apps': [
            {
              'packageId': 'com.example.study',
              'name': 'Study App',
              'category': 'learning',
              'minutes': total,
              'todayMinutes': todayMins,
              'dailyLimitMinutes': null,
            },
          ],
        },
      ],
      'apps': [
        {
          'packageId': 'com.example.study',
          'name': 'Study App',
          'category': 'learning',
          'minutes': total,
          'todayMinutes': todayMins,
          'dailyLimitMinutes': null,
        },
      ],
      'trend': trend,
      'limitRings': {
        'daily': {
          'usedMinutes': todayMins,
          'limitMinutes': 120,
          'bonusMinutes': 0,
          'effectiveLimitMinutes': 120,
        },
        'apps': const <Map<String, dynamic>>[],
      },
      'timeline': const <Map<String, dynamic>>[],
      'summary': {
        'totalAppMinutes': total,
        'urlVisits': 0,
        'topBlockedDomains': const <Map<String, dynamic>>[],
        'socialConcerns': 0,
        'calls': 0,
        'sms': 0,
      },
    };
  }

  Future<void> pumpReports(
    WidgetTester tester,
    FakeApiClient api, {
    required TargetPlatform platform,
  }) async {
    tester.view.physicalSize = const Size(412, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          theme: ThemeData(platform: platform, useMaterial3: true),
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const ReportsScreen(childId: 'child-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder loadedSelectorFinder(TargetPlatform platform) => find.byKey(
        ValueKey(
          platform == TargetPlatform.iOS
              ? 'insightsWindowControlIos'
              : 'insightsWindowControl',
        ),
      );

  Finder loadingSelectorFinder(TargetPlatform platform) => find.byKey(
        ValueKey(
          platform == TargetPlatform.iOS
              ? 'reportsWindowControlIos'
              : 'reportsWindowControl',
        ),
      );

  Finder headlineColumnFinder(AppLocalizations l10n) => find
      .ancestor(
        of: find.text(l10n.insightsRecordedScreenTime),
        matching: find.byType(Column),
      )
      .first;

  List<String> headlineVisibleTexts(
    WidgetTester tester,
    AppLocalizations l10n,
  ) {
    final texts = find.descendant(
      of: headlineColumnFinder(l10n),
      matching: find.byType(Text),
    );
    return [
      for (final el in texts.evaluate()) (el.widget as Text).data ?? '',
    ];
  }

  List<String> headlineSemanticLines(
    WidgetTester tester,
    AppLocalizations l10n,
  ) {
    final lines = <String>[];
    void visit(SemanticsNode node) {
      final label = node.getSemanticsData().label;
      if (label.isNotEmpty) {
        for (final line in label.split('\n')) {
          if (line.trim().isNotEmpty) lines.add(line.trim());
        }
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(tester.getSemantics(headlineColumnFinder(l10n)));
    return lines;
  }

  void expectHeadlineState(
    WidgetTester tester,
    AppLocalizations l10n, {
    required int days,
    required String expectedDuration,
    required String contextLabel,
  }) {
    // Visible headline keeps the compact short period (`7d` / `14d` / `30d`).
    expect(
      headlineVisibleTexts(tester, l10n),
      [
        l10n.insightsRecordedScreenTime,
        expectedDuration,
        l10n.insightsRecordedMayBeIncomplete,
        l10n.daysShort(days),
      ],
      reason: '$contextLabel: visible headline must match duration and short period',
    );
    // Accessibility tree announces the full localized period (`7 days` / `14 days` / `30 days`) once.
    final semLines = headlineSemanticLines(tester, l10n);
    expect(
      semLines,
      [
        l10n.insightsRecordedScreenTime,
        expectedDuration,
        l10n.insightsRecordedMayBeIncomplete,
        l10n.reportWindowDays(days),
      ],
      reason: '$contextLabel: headline semantics must speak duration and full period once',
    );
    expect(
      semLines.where((line) => line == l10n.reportWindowDays(days)),
      hasLength(1),
      reason: '$contextLabel: full period must appear exactly once in headline semantics',
    );
    expect(
      semLines.contains(l10n.daysShort(days)),
      isFalse,
      reason: '$contextLabel: bare short period must not leak into headline semantics',
    );
  }

  void expectSelectedPeriod(
    WidgetTester tester,
    AppLocalizations l10n,
    TargetPlatform platform,
    int days,
  ) {
    final selFinder = loadedSelectorFinder(platform);
    expect(selFinder, findsOneWidget);
    if (platform == TargetPlatform.iOS) {
      final ctrl =
          tester.widget<CupertinoSlidingSegmentedControl<int>>(selFinder);
      expect(ctrl.groupValue, days);
    } else {
      final ctrl = tester.widget<SegmentedButton<int>>(selFinder);
      expect(ctrl.selected, {days});
    }
    final chipSem = find.descendant(
      of: selFinder,
      matching: find.bySemanticsLabel(l10n.reportWindowDays(days)),
    );
    expect(chipSem, findsOneWidget);
    final data = tester.getSemantics(chipSem).getSemanticsData();
    expect(data.label, l10n.reportWindowDays(days));
    if (platform != TargetPlatform.iOS) {
      expect(data.flagsCollection.isSelected, Tristate.isTrue);
    }
  }

  Future<void> tapWindow(
    WidgetTester tester,
    AppLocalizations l10n,
    Finder selectorFinder,
    int days, {
    bool settle = true,
  }) async {
    final target = find.descendant(
      of: selectorFinder,
      matching: find.text(l10n.daysShort(days)),
    );
    expect(target, findsOneWidget);
    await tester.tap(target);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
    }
  }

  for (final platform in const [TargetPlatform.android, TargetPlatform.iOS]) {
    final tag =
        platform == TargetPlatform.iOS ? 'iOS Cupertino' : 'Android Material';

    testWidgets(
      '$tag: 7 -> 14 -> 30 -> 7 requests each range and syncs headline duration (23m -> 50m -> 1h 21m -> 23m)',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        final handle = tester.ensureSemantics();
        try {
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/reports/insights': (req) {
              final days = (req.query['days'] as int?) ?? 7;
              return buildInsightsFixture(days);
            },
          });

          await pumpReports(tester, api, platform: platform);

          const steps = <(int, String)>[
            (7, '23 min'),
            (14, '50 min'),
            (30, '1 h 21 min'),
            (7, '23 min'),
          ];

          for (var i = 0; i < steps.length; i++) {
            final (days, expectedDuration) = steps[i];
            if (i > 0) {
              await tapWindow(
                tester,
                l10n,
                loadedSelectorFinder(platform),
                days,
              );
            }

            final calls = api.calls('GET', '/v1/reports/insights');
            expect(calls, hasLength(i + 1));
            expect(calls.last.query['days'], days);

            expectSelectedPeriod(tester, l10n, platform, days);
            expectHeadlineState(
              tester,
              l10n,
              days: days,
              expectedDuration: expectedDuration,
              contextLabel: '$tag step $i (days=$days)',
            );
            expect(tester.takeException(), isNull);
          }

          expect(
            api
                .calls('GET', '/v1/reports/insights')
                .map((c) => c.query['days'])
                .toList(),
            [7, 14, 30, 7],
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      '$tag: held-back 14-day response completing after 30-day render does not overwrite 1 h 21 min',
      (tester) async {
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        final handle = tester.ensureSemantics();
        try {
          final deferred14 = Completer<Object?>();
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/reports/insights': (req) {
              final days = (req.query['days'] as int?) ?? 7;
              if (days == 14) {
                return FakeDeferred(deferred14.future);
              }
              return buildInsightsFixture(days);
            },
          });

          await pumpReports(tester, api, platform: platform);
          expectHeadlineState(
            tester,
            l10n,
            days: 7,
            expectedDuration: '23 min',
            contextLabel: '$tag initial 7d',
          );

          // Tap 14d: request is held back while loading spinner shows.
          await tapWindow(
            tester,
            l10n,
            loadedSelectorFinder(platform),
            14,
            settle: false,
          );
          await tester.pump(const Duration(milliseconds: 50));
          await tester.pump();
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          // Selector stays available during loading via _FallbackWindowSelector.
          expect(loadingSelectorFinder(platform), findsOneWidget);
          expect(
            api.calls('GET', '/v1/reports/insights').last.query['days'],
            14,
          );
          expect(deferred14.isCompleted, isFalse);

          // Switch to 30d while 14d is still held back; 30d resolves and renders first.
          await tapWindow(
            tester,
            l10n,
            loadingSelectorFinder(platform),
            30,
          );
          expect(
            api.calls('GET', '/v1/reports/insights').last.query['days'],
            30,
          );
          expectSelectedPeriod(tester, l10n, platform, 30);
          expectHeadlineState(
            tester,
            l10n,
            days: 30,
            expectedDuration: '1 h 21 min',
            contextLabel: '$tag 30d rendered before late 14d',
          );
          expect(deferred14.isCompleted, isFalse);

          // Now release the held-back 14d response (50 min) and settle.
          deferred14.complete(buildInsightsFixture(14));
          await tester.pumpAndSettle();

          // Selected period, visible duration, and spoken full period must remain 30d / 1 h 21 min.
          expectSelectedPeriod(tester, l10n, platform, 30);
          expectHeadlineState(
            tester,
            l10n,
            days: 30,
            expectedDuration: '1 h 21 min',
            contextLabel: '$tag after late 14d response completed',
          );
          expect(find.text('50 min'), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          handle.dispose();
        }
      },
    );
  }
}
