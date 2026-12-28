import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart' show appRoutes;
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart'
    show p07HomeEnabledProvider;
import 'package:familyshield_parent/features/reports/insights_v2_view.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:familyshield_parent/widgets/error_retry_view.dart';

import 'fake_api_client.dart';

/// #1058 child-switch race coverage on the real app navigation path.
///
/// Synthetic two-child fixture only (Alex = child-1, Sam = child-2). The first
/// child's Insights request is held while the app navigates to the second
/// child's Reports at the same range (7 days), then released last.
///
/// Mutants that break this suite:
/// - Mixing the late child-1 payload (100 min / 1 h 40 min) into child-2's
///   screen fails the retained 50 min / summary total and the absent child-1
///   value assertions.
/// - Replacing the 404 fallback summary with the wrong child's data fails the
///   summary request `childId == child-2` assertion even when the fake returns
///   the expected amount.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Map<String, dynamic> insightsFor(String childId, int total) {
    final anchor = DateTime.utc(2026, 12, 17);
    final trend = <Map<String, dynamic>>[];
    for (var i = 0; i < 7; i++) {
      final day = anchor.subtract(Duration(days: 6 - i));
      trend.add({
        'day':
            '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}',
        'minutes': i == 6 ? total : 0,
        'limitMinutes': 120,
      });
    }
    final app = {
      'packageId': 'com.example.$childId',
      'name': childId == 'child-1' ? 'Alex Study App' : 'Sam Study App',
      'category': 'learning',
      'minutes': total,
      'todayMinutes': total,
      'dailyLimitMinutes': null,
    };
    return {
      'childId': childId,
      'days': 7,
      'totalAppMinutes': total,
      'avgDailyMinutes': (total / 7).round(),
      'categories': [
        {
          'category': 'learning',
          'minutes': total,
          'sharePct': 100,
          'appCount': 1,
          'apps': [app],
        },
      ],
      'apps': [app],
      'trend': trend,
      'limitRings': {
        'daily': {
          'usedMinutes': total >= 120 ? 120 : total,
          'limitMinutes': 120,
          'bonusMinutes': 0,
          'effectiveLimitMinutes': 120,
        },
        'apps': const <Map<String, dynamic>>[],
      },
      'timeline': const <Map<String, dynamic>>[],
      'summary': {
        'totalAppMinutes': total,
        'topApps': const <Map<String, dynamic>>[],
        'urlVisits': 0,
        'socialConcerns': 0,
        'calls': 0,
        'sms': 0,
      },
    };
  }

  Map<String, dynamic> summaryFor(String childId, int total) => {
        'childId': childId,
        'totalAppMinutes': total,
        'topApps': [
          {'name': childId == 'child-1' ? 'Alex Summary App' : 'Sam Summary App', 'minutes': total},
        ],
        'urlVisits': 0,
        'socialConcerns': 0,
        'calls': 0,
        'sms': 0,
      };

  Future<void> flush(WidgetTester tester, {int frames = 16}) async {
    for (var i = 0; i < frames; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<GoRouter> pumpApp(WidgetTester tester, FakeApiClient api) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final router = GoRouter(initialLocation: '/', routes: appRoutes);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p07HomeEnabledProvider.overrideWithValue(true),
      ],
      child: MaterialApp.router(
        theme: AppTheme.light,
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
      ),
    ));
    await flush(tester);
    await tester.pumpAndSettle();
    return router;
  }

  String currentPath(GoRouter router) =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;

  Finder appBarText(String text, {bool skipOffstage = true}) => find.descendant(
        of: find.byType(AppBar, skipOffstage: skipOffstage),
        matching: find.text(text, skipOffstage: skipOffstage),
        skipOffstage: skipOffstage,
      );

  Future<void> openChildReports(
    WidgetTester tester,
    GoRouter router,
    String childId,
    String name,
  ) async {
    final filter = find.byKey(ValueKey('homeFilterChip-$childId'));
    expect(filter, findsOneWidget, reason: 'home filter chip for $childId');
    await tester.tap(filter);
    await tester.pumpAndSettle();
    final header = find.byKey(ValueKey('homeChildHeader-$childId'));
    await tester.ensureVisible(header);
    await tester.pumpAndSettle();
    await tester.tap(header);
    await tester.pump();
    await tester.pumpAndSettle();
    await flush(tester);
    expect(currentPath(router), '/child/$childId');
    expect(appBarText(name), findsOneWidget,
        reason: 'child-detail app bar must show $name');
    final reports = find.byKey(const ValueKey('reportsButton'));
    expect(reports, findsOneWidget);
    await tester.tap(reports);
    await tester.pump();
    await flush(tester);
    expect(currentPath(router), '/child/$childId/reports');
  }

  Future<void> back(WidgetTester tester, GoRouter router, String expectedPath) async {
    router.pop();
    await tester.pump();
    await flush(tester);
    await tester.pumpAndSettle();
    expect(currentPath(router), expectedPath);
  }

  Map<String, FakeRoute> routesWith({
    required FakeRoute insights,
    FakeRoute? summary,
  }) =>
      {
        ...standardRoutes(),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/reports/insights': insights,
        if (summary != null) 'GET /v1/reports/summary': summary,
      };

  testWidgets(
      'child-1 held response finishing last does not mix into child-2 selected name/totals (real app routes)',
      (tester) async {
    final deferredChild1 = Completer<Object?>();
    var child1InsightsCalls = 0;
    final api = FakeApiClient(routesWith(insights: (req) {
      final childId = req.query['childId'] as String?;
      expect(req.query['days'], 7, reason: 'same range 7 days for both children');
      if (childId == 'child-1') {
        child1InsightsCalls++;
        return FakeDeferred(deferredChild1.future);
      }
      return insightsFor('child-2', 50);
    }));

    final router = await pumpApp(tester, api);
    expect(find.byKey(const ValueKey('homeChildCard-child-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('homeChildCard-child-2')), findsOneWidget);

    await openChildReports(tester, router, 'child-1', 'Alex');
    expect(find.byType(ReportsScreen), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    final callsBeforeSwitch = api.calls('GET', '/v1/reports/insights');
    expect(callsBeforeSwitch, hasLength(1));
    expect(callsBeforeSwitch.single.query['childId'], 'child-1');
    expect(deferredChild1.isCompleted, isFalse);
    expect(find.text('50 min'), findsNothing);
    expect(find.text('1 h 40 min'), findsNothing);

    await back(tester, router, '/child/child-1');
    expect(appBarText('Alex'), findsOneWidget);
    await back(tester, router, '/');
    expect(find.byKey(const ValueKey('homeChildCard-child-1')), findsOneWidget);
    await openChildReports(tester, router, 'child-2', 'Sam');
    await tester.pumpAndSettle();

    expect(currentPath(router), '/child/child-2/reports');
    final calls = api.calls('GET', '/v1/reports/insights');
    expect(calls, hasLength(2));
    expect(calls[0].query['childId'], 'child-1');
    expect(calls[1].query['childId'], 'child-2');
    expect(calls[1].query['days'], 7);
    expect(find.text('50 min'), findsWidgets);
    expect(find.text('1 h 40 min'), findsNothing);
    expect(appBarText('Sam', skipOffstage: false), findsOneWidget);
    expect(appBarText('Alex', skipOffstage: false), findsNothing);

    deferredChild1.complete(insightsFor('child-1', 100));
    await tester.pumpAndSettle();
    await flush(tester);

    expect(currentPath(router), '/child/child-2/reports');
    expect(find.text('50 min'), findsWidgets,
        reason: 'Sam totals must remain after late child-1 response');
    expect(find.text('1 h 40 min'), findsNothing,
        reason: 'late Alex total must not replace Sam totals');
    expect(appBarText('Sam', skipOffstage: false), findsOneWidget);
    expect(appBarText('Alex', skipOffstage: false), findsNothing);
    expect(child1InsightsCalls, 1);
    expect(tester.takeException(), isNull);

    router.pop();
    await tester.pumpAndSettle();
    expect(currentPath(router), '/child/child-2');
    expect(appBarText('Sam'), findsOneWidget);
    expect(appBarText('Alex'), findsNothing);
  });

  testWidgets(
      'child-2 unavailable report keeps Sam name/error together while held child-1 response finishes last (real app routes)',
      (tester) async {
    final deferredChild1 = Completer<Object?>();
    final api = FakeApiClient(routesWith(insights: (req) {
      final childId = req.query['childId'] as String?;
      expect(req.query['days'], 7);
      if (childId == 'child-1') return FakeDeferred(deferredChild1.future);
      return const FakeHttpError(503);
    }));

    final router = await pumpApp(tester, api);
    await openChildReports(tester, router, 'child-1', 'Alex');
    expect(find.byType(ReportsScreen), findsOneWidget);
    expect(deferredChild1.isCompleted, isFalse);

    await back(tester, router, '/child/child-1');
    await back(tester, router, '/');
    await openChildReports(tester, router, 'child-2', 'Sam');
    await tester.pumpAndSettle();
    await flush(tester);

    expect(currentPath(router), '/child/child-2/reports');
    final calls = api.calls('GET', '/v1/reports/insights');
    expect(calls, hasLength(2));
    expect(calls[0].query['childId'], 'child-1');
    expect(calls[1].query['childId'], 'child-2');
    expect(calls[1].query['days'], 7);
    expect(find.byType(ErrorRetryView), findsOneWidget,
        reason: 'child-2 unavailable response shows error/retry state');
    expect(find.text('1 h 40 min'), findsNothing);
    expect(find.text('Alex Study App'), findsNothing);
    expect(find.text('50 min'), findsNothing);
    expect(appBarText('Sam', skipOffstage: false), findsOneWidget);
    expect(appBarText('Alex', skipOffstage: false), findsNothing);

    deferredChild1.complete(insightsFor('child-1', 100));
    await tester.pumpAndSettle();
    await flush(tester);

    expect(currentPath(router), '/child/child-2/reports');
    expect(api.calls('GET', '/v1/reports/insights'), hasLength(2),
        reason: 'late child-1 completion must not trigger a new request');
    expect(find.byType(ErrorRetryView), findsOneWidget,
        reason: 'late child-1 success must not replace child-2 unavailable state');
    expect(find.byType(InsightsV2View), findsNothing);
    expect(find.text('1 h 40 min'), findsNothing);
    expect(find.text('Alex Study App'), findsNothing);
    expect(appBarText('Sam', skipOffstage: false), findsOneWidget);
    expect(appBarText('Alex', skipOffstage: false), findsNothing);
    expect(tester.takeException(), isNull);

    router.pop();
    await tester.pumpAndSettle();
    expect(currentPath(router), '/child/child-2');
    expect(appBarText('Sam'), findsOneWidget);
  });

  testWidgets(
      'child-2 Insights 404 falls back to one held child-2 summary request, renders distinct summary, and keeps it when held child-1 finishes last',
      (tester) async {
    final deferredChild1 = Completer<Object?>();
    final deferredSummary = Completer<Object?>();
    var child1InsightsCalls = 0;
    final api = FakeApiClient(routesWith(
      insights: (req) {
        final childId = req.query['childId'] as String?;
        expect(req.query['days'], 7);
        if (childId == 'child-1') {
          child1InsightsCalls++;
          return FakeDeferred(deferredChild1.future);
        }
        return const FakeHttpError(404);
      },
      summary: (req) {
        return FakeDeferred(deferredSummary.future);
      },
    ));

    final router = await pumpApp(tester, api);
    await openChildReports(tester, router, 'child-1', 'Alex');
    expect(deferredChild1.isCompleted, isFalse);

    await back(tester, router, '/child/child-1');
    await back(tester, router, '/');
    await openChildReports(tester, router, 'child-2', 'Sam');

    // 404 Insights fell through to exactly one summary request for child-2 at
    // the same 7-day range, and that request is held in the loading state.
    final summaryCalls = api.calls('GET', '/v1/reports/summary');
    expect(summaryCalls, hasLength(1),
        reason: 'exactly one summary request for child-2 after Insights 404');
    expect(summaryCalls.single.query['childId'], 'child-2',
        reason: 'summary request must use the selected child-2');
    expect(summaryCalls.single.query['days'], 7,
        reason: 'summary request must use the same 7-day range');
    expect(deferredSummary.isCompleted, isFalse);
    expect(find.byType(CircularProgressIndicator), findsOneWidget,
        reason: 'loading state observed while the summary is held');
    expect(find.textContaining('Total '), findsNothing);
    expect(find.textContaining('1 h 40 min'), findsNothing);

    // Render a distinct nonzero summary for Sam.
    deferredSummary.complete(summaryFor('child-2', 35));
    await tester.pumpAndSettle();
    await flush(tester);

    expect(find.textContaining('Total 35 min'), findsOneWidget,
        reason: 'distinct summary total must render');
    expect(find.textContaining('avg 5 min/day'), findsOneWidget);
    expect(find.textContaining('1 h 40 min'), findsNothing);
    expect(find.text('50 min'), findsNothing);
    expect(find.byType(ErrorRetryView), findsNothing);
    expect(appBarText('Sam', skipOffstage: false), findsOneWidget);
    expect(appBarText('Alex', skipOffstage: false), findsNothing);

    // Release the first child's Insights last: the summary must stay correct.
    deferredChild1.complete(insightsFor('child-1', 100));
    await tester.pumpAndSettle();
    await flush(tester);

    expect(currentPath(router), '/child/child-2/reports');
    expect(api.calls('GET', '/v1/reports/summary'), hasLength(1),
        reason: 'late child-1 response must not refetch or replace the summary');
    expect(find.textContaining('Total 35 min'), findsOneWidget,
        reason: 'summary must remain correct after late child-1 response');
    expect(find.textContaining('avg 5 min/day'), findsOneWidget);
    expect(find.textContaining('1 h 40 min'), findsNothing,
        reason: 'wrong child value must never appear');
    expect(find.text('50 min'), findsNothing);
    expect(find.byType(InsightsV2View), findsNothing);
    expect(appBarText('Sam', skipOffstage: false), findsOneWidget);
    expect(appBarText('Alex', skipOffstage: false), findsNothing);
    expect(child1InsightsCalls, 1);
    expect(tester.takeException(), isNull);

    router.pop();
    await tester.pumpAndSettle();
    expect(currentPath(router), '/child/child-2');
    expect(appBarText('Sam'), findsOneWidget);
    expect(appBarText('Alex'), findsNothing);
  });
}
