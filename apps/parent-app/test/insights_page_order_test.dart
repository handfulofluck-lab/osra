import 'dart:ui' as ui;

import 'package:familyshield_parent/features/children/iphone_app_details_card.dart';
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'insights_frame_payload.dart';
import 'insights_rows.dart';
import 'spoken_controls.dart';

/// Insights in the order a parent asks: today against the limit, then the last days, then named rows
/// that say their main fact and open in place.
void main() {
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  const historyRow = ValueKey('usageHistoryButton');
  const todayCard = ValueKey('insightsLimitRingsSection');
  const allRows = [insightsTimelineRow, insightsAppsRow, insightsWebRow, insightsCallsRow, insightsSocialRow];

  Future<FakeApiClient> pump(
    WidgetTester tester, {
    Object? Function()? insights,
    Map<String, FakeRoute> routes = const {},
    Locale locale = const Locale('en'),
    double width = 390,
    double height = 2400,
    double textScale = 1,
    bool dark = false,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(() {
      tester.view.reset();
      tester.platformDispatcher.clearTextScaleFactorTestValue();
    });
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/reports/insights': (_) => insights == null ? frameInsightsPayload() : insights(),
      ...routes,
    });
    final theme = withFrameFonts(dark ? AppTheme.dark : AppTheme.light);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: theme,
        routerConfig: GoRouter(
          initialLocation: '/r',
          routes: [
            GoRoute(
              path: '/r',
              builder: (_, __) => const RepaintBoundary(
                key: ValueKey('frameRoot'),
                child: ReportsScreen(childId: 'child-1'),
              ),
            ),
            GoRoute(
              path: '/child/:id/history',
              builder: (_, s) => Scaffold(body: Text('HISTORY ${s.pathParameters['id']}')),
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    return api;
  }

  double top(WidgetTester tester, Key key) => tester.getTopLeft(find.byKey(key)).dy;

  Finder inRow(Key row, String text) => find.descendant(of: find.byKey(row), matching: find.text(text));

  testWidgets('today, then the number of days, then the trend, then the rows in order', (tester) async {
    await pump(tester);
    final order = [
      todayCard,
      const ValueKey('insightsWindowControl'),
      const ValueKey('insightsTrendLineChart'),
      ...allRows,
      historyRow,
    ];
    for (var i = 1; i < order.length; i++) {
      expect(top(tester, order[i]), greaterThan(top(tester, order[i - 1])), reason: '${order[i]}');
    }
    expect(find.descendant(of: find.byKey(todayCard), matching: find.text('4 h 45 min recorded')), findsOneWidget);
    expect(find.descendant(of: find.byKey(todayCard), matching: find.text('Limit 2 h')), findsOneWidget);
  });

  testWidgets('each closed row says its main fact, and nothing is loaded for calls until it opens', (tester) async {
    final api = await pump(tester);
    expect(inRow(insightsTimelineRow, 'Latest: \u2066Instagram\u2069 (Message to check)'), findsOneWidget);
    expect(inRow(insightsAppsRow, 'Most used: \u2066YouTube\u2069, 3 h 15 min'), findsOneWidget);
    expect(inRow(insightsWebRow, '14 sites visited'), findsOneWidget);
    expect(inRow(insightsCallsRow, '2 calls, 4 SMS'), findsOneWidget);
    expect(inRow(insightsSocialRow, '1 social concern'), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryDonut')), findsNothing);
    expect(api.calls('GET', '/v1/reports/activity'), isEmpty);

    await tapInsightsRow(tester, insightsAppsRow);
    expect(find.byKey(const ValueKey('insightsCategoryDonut')), findsOneWidget);
    await tapInsightsRow(tester, insightsAppsRow);
    expect(find.byKey(const ValueKey('insightsCategoryDonut')), findsNothing);
  });

  testWidgets('rows the server holds back from a guardian are not shown as empty', (tester) async {
    // Mutant: ignore `timelineWithheld`; the page then says that nothing happened.
    Map<String, dynamic> payload({required bool withheld}) {
      final summary = {...frameInsightsPayload()['summary'] as Map, 'calls': 0, 'sms': 0, 'urlVisits': 0, 'socialConcerns': 0}
        ..remove('topBlockedDomains');
      return {...frameInsightsPayload(), 'timeline': const [], 'summary': summary, if (withheld) 'timelineWithheld': true};
    }

    await pump(tester, height: 1000, insights: () => payload(withheld: true));
    expect(find.text('No recent activity in this period'), findsNothing);
    for (final row in [insightsTimelineRow, insightsWebRow, insightsCallsRow, insightsSocialRow]) {
      expect(find.byKey(row), findsNothing, reason: '$row');
    }
    expect(find.byKey(insightsAppsRow), findsOneWidget);
    expect(find.byKey(historyRow), findsOneWidget);
    expect(find.text('4 h 45 min recorded'), findsOneWidget);
    await maybeCaptureFrame(tester, 'insights-guardian-without-social.png');

    await tester.pumpWidget(const SizedBox());
    await pump(tester, height: 1000, insights: () => payload(withheld: false));
    expect(find.text('No recent activity in this period'), findsOneWidget);
    expect(find.byKey(insightsSocialRow), findsOneWidget);
  });

  testWidgets('the same rows are left out for a child who has only an iPhone', (tester) async {
    // Mutant: drop `!withheld` from either row of the iPhone page.
    Map<String, dynamic> payload({required bool withheld}) {
      final summary = {...frameInsightsPayload()['summary'] as Map, 'calls': 0, 'sms': 0, 'urlVisits': 1, 'socialConcerns': 0};
      return {...frameInsightsPayload(), 'timeline': const [], 'summary': summary, if (withheld) 'timelineWithheld': true};
    }

    final iphone = <String, FakeRoute>{'GET /v1/family/me': (_) => familyMeTwoChildren(alexModel: 'iPhone 15', alexPlatform: 'ios')};
    await pump(tester, insights: () => payload(withheld: true), routes: iphone);
    expect(find.byType(IphoneAppDetailsCard), findsOneWidget);
    expect(find.byKey(insightsCallsRow), findsNothing);
    expect(find.byKey(insightsSocialRow), findsNothing);
    expect(find.byKey(historyRow), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await pump(tester, insights: () => payload(withheld: false), routes: iphone);
    expect(find.byKey(insightsCallsRow), findsOneWidget);
    expect(find.byKey(insightsSocialRow), findsOneWidget);
  });

  testWidgets('an open row stays open when the parent picks another number of days', (tester) async {
    await pump(tester);
    await tapInsightsRow(tester, insightsTimelineRow);
    expect(find.byKey(const ValueKey('timelineItem-soc-c-1')), findsOneWidget);
    await tester.tap(find.text('30d'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('timelineItem-soc-c-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('insightsCategoryDonut')), findsNothing);
  });

  testWidgets('an open row is still open after scrolling away and back on a short phone', (tester) async {
    await pump(tester, width: 320, height: 568, textScale: 2);
    await tapInsightsRow(tester, insightsAppsRow);
    final list = find.byKey(const ValueKey('insightsV2List'));
    await tester.drag(list, const Offset(0, 6000));
    await tester.pumpAndSettle();
    expect(find.byKey(todayCard).hitTestable(), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(insightsAppsRow), 200, scrollable: find.byType(Scrollable).first);
    expect(find.byKey(const ValueKey('insightsBreakdownTitle')), findsOneWidget);
  });

  testWidgets('an empty timeline and a missing app breakdown are plain lines that do not open', (tester) async {
    await pump(tester, insights: () {
      final payload = frameInsightsPayload();
      return {...payload, 'timeline': const [], 'categories': const [], 'apps': const []};
    });
    expect(inRow(insightsTimelineRow, 'No recent activity in this period'), findsOneWidget);
    expect(inRow(insightsAppsRow, 'App breakdown unavailable for this period'), findsOneWidget);
    for (final row in [insightsTimelineRow, insightsAppsRow]) {
      expect(find.descendant(of: find.byKey(row), matching: find.byType(ExpansionTile)), findsNothing);
    }
  });

  testWidgets('the history row opens its page', (tester) async {
    await pump(tester);
    expect(find.byIcon(Icons.show_chart), findsOneWidget, reason: 'a named row, not a second icon at the top');
    await tester.tap(find.byKey(historyRow));
    await tester.pumpAndSettle();
    expect(find.text('HISTORY child-1'), findsOneWidget);
  });

  testWidgets('history stays one tap away when the report cannot load', (tester) async {
    await pump(tester, insights: () => const FakeHttpError(500));
    await tester.tap(find.byKey(historyRow));
    await tester.pumpAndSettle();
    expect(find.text('HISTORY child-1'), findsOneWidget);
  });

  test('the limit bar fills from the reading start', () async {
    Future<(bool, bool)> ends(TextDirection direction) async {
      final recorder = ui.PictureRecorder();
      LimitBarPainter(
        progress: 0.5,
        color: const Color(0xFF000000),
        trackColor: const Color(0xFFFFFFFF),
        textDirection: direction,
      ).paint(Canvas(recorder), const Size(100, 10));
      final image = await recorder.endRecording().toImage(100, 10);
      final bytes = (await image.toByteData())!;
      bool black(int x) => bytes.getUint8((5 * 100 + x) * 4) < 40;
      return (black(20), black(80));
    }

    expect(await ends(TextDirection.ltr), (true, false));
    expect(await ends(TextDirection.rtl), (false, true));
  });

  for (final locale in AppLocalizations.supportedLocales) {
    for (final (width, scale, dark) in [(390.0, 1.0, false), (320.0, 2.0, true)]) {
      testWidgets('frame ${locale.languageCode} ${width.toInt()} x$scale', (tester) async {
        debugDisableShadows = false;
        try {
          final name = '${locale.languageCode}-${width.toInt()}.png';
          await pump(
            tester,
            locale: locale,
            width: width,
            height: scale == 1 ? 1180 : 2500,
            textScale: scale,
            dark: dark,
          );
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'insights-$name');

          tester.view.physicalSize = Size(width, scale == 1 ? 3000 : 7000);
          await tester.pumpAndSettle();
          for (final row in allRows) {
            await tapInsightsRow(tester, row);
          }
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'insights-open-$name');
        } finally {
          debugDisableShadows = true;
        }
      });
    }
  }

  testWidgets('a screen reader can use every control, with the rows closed and open', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, height: 6000);
    expect(unusableControls(tester, minSize: 48), isEmpty);
    for (final row in allRows) {
      await tapInsightsRow(tester, row);
    }
    expect(unusableControls(tester, minSize: 48), isEmpty, reason: 'open');
    handle.dispose();
  });
}
