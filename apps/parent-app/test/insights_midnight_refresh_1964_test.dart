import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/app.dart' show appWideRefreshProvider;
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/widgets/error_retry_view.dart';

import 'fake_api_client.dart';

/// #1964 synthetic widget tests — refresh today's budget at family midnight
/// and on resume. Family calendar is taken from the family envelope
/// (`timezone` / `timezoneSource`); no handset-clock guessing.
class _ResumeHost extends ConsumerWidget {
  const _ResumeHost({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(appWideRefreshProvider);
    return child;
  }
}

Map<String, dynamic> _familyWithTimezone(String timezone,
    {String source = 'parent'}) {
  final base = familyMeTwoChildren();
  return {
    ...base,
    'family': {
      ...Map<String, dynamic>.from(base['family'] as Map),
      'timezone': timezone,
      'timezoneSource': source,
    },
  };
}

Map<String, dynamic> _insightsPayload({
  required String childId,
  required String lastDay,
  required int totalAppMinutes,
  required int todayUsedMinutes,
  required int limitMinutes,
  required int bonusMinutes,
  required int effectiveLimitMinutes,
}) {
  final last = DateTime.parse('${lastDay}T00:00:00Z');
  final trend = <Map<String, dynamic>>[];
  for (var i = 6; i >= 0; i--) {
    final d = last.subtract(Duration(days: i));
    final iso =
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    trend.add({
      'day': iso,
      'minutes': i == 0
          ? todayUsedMinutes
          : (i == 1 ? totalAppMinutes - todayUsedMinutes : 0),
      'limitMinutes': limitMinutes,
    });
  }
  return {
    'childId': childId,
    'days': 7,
    'totalAppMinutes': totalAppMinutes,
    'avgDailyMinutes': (totalAppMinutes / 7).round(),
    'categories': const <Map<String, dynamic>>[],
    'apps': const <Map<String, dynamic>>[],
    'trend': trend,
    'limitRings': {
      'daily': {
        'usedMinutes': todayUsedMinutes,
        'limitMinutes': limitMinutes,
        'bonusMinutes': bonusMinutes,
        'effectiveLimitMinutes': effectiveLimitMinutes,
      },
      'apps': const <Map<String, dynamic>>[],
    },
    'timeline': const <Map<String, dynamic>>[],
    'summary': {
      'totalAppMinutes': totalAppMinutes,
      'topApps': const <Map<String, dynamic>>[],
      'urlVisits': 0,
      'socialConcerns': 0,
      'calls': 0,
      'sms': 0,
    },
  };
}

Map<String, dynamic> _grantPayload(
        {String childId = 'child-1', required String lastDay}) =>
    _insightsPayload(
      childId: childId,
      lastDay: lastDay,
      totalAppMinutes: 45,
      todayUsedMinutes: 45,
      limitMinutes: 120,
      bonusMinutes: 1440,
      effectiveLimitMinutes: 1440,
    );

Map<String, dynamic> _finitePayload({
  String childId = 'child-1',
  required String lastDay,
  int total = 45,
  int limit = 120,
}) =>
    _insightsPayload(
      childId: childId,
      lastDay: lastDay,
      totalAppMinutes: total,
      todayUsedMinutes: 0,
      limitMinutes: limit,
      bonusMinutes: 0,
      effectiveLimitMinutes: limit,
    );

Future<void> _pumpReports(
  WidgetTester tester, {
  required FakeApiClient api,
  required dynamic Function() now,
  required String timezone,
  String childId = 'child-1',
  ValueNotifier<String>? childNotifier,
  bool settle = true,
}) async {
  tester.view.physicalSize = const Size(412, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  Widget screen() {
    if (childNotifier != null) {
      return ValueListenableBuilder<String>(
        valueListenable: childNotifier,
        builder: (_, id, __) => ReportsScreen(key: ValueKey(id), childId: id),
      );
    }
    return ReportsScreen(key: ValueKey(childId), childId: childId);
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        clockProvider.overrideWithValue(() => now() as DateTime),
      ],
      child: _ResumeHost(
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: screen(),
        ),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
  }
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

void _backgroundAndResume(WidgetTester tester) {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
      '#1964 resume after family-local midnight refetches today budget and trend for the same child and range',
      (tester) async {
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        expect(req.query['childId'], 'child-1');
        expect(req.query['days'], 7);
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    // 23:55 Dubai 16 Dec = 14:55 New York (handset zone in scenario).
    var now = DateTime.utc(2026, 12, 16, 19, 55);
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'Asia/Dubai',
    );
    expect(requests, 1);
    expect(find.text('Limit 2 h'), findsNothing);

    // 00:05 Dubai 17 Dec = 15:05 New York 16 Dec.
    now = DateTime.utc(2026, 12, 16, 20, 5);
    _backgroundAndResume(tester);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason:
            'resume after family-local midnight must refetch Insights for the same child and range');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(find.text('No limit today'), findsNothing);
    expect(find.text('45 min'), findsWidgets);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 staying on screen across family-local midnight refreshes via the family-calendar timer',
      (tester) async {
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59); // 23:59 Dubai.
    await _pumpReports(tester,
        api: api, now: () => now, timezone: 'Asia/Dubai');
    expect(requests, 1);

    now = DateTime.utc(2026, 12, 16, 20, 0, 10); // 00:00:10 Dubai 17 Dec.
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason: 'family-local midnight while open must refetch Insights');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(find.text('45 min'), findsWidgets);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 rebuild after family date changes but before due timer still refreshes (timer race regression)',
      (tester) async {
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59); // 23:59 Dubai.
    await _pumpReports(tester,
        api: api, now: () => now, timezone: 'Asia/Dubai');
    expect(requests, 1);

    now = DateTime.utc(2026, 12, 16, 20, 0, 10); // 00:00:10 Dubai 17 Dec.
    // A rebuild after the family date changed but before the old due timer fired.
    tester.element(find.byType(ReportsScreen)).markNeedsBuild();
    await tester.pump();
    await tester.pump(const Duration(minutes: 2));
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason:
            'family date change seen during rebuild must still trigger one refresh');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(find.text('45 min'), findsWidgets);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 handset/UTC midnight does not expire the grant; family-local midnight does',
      (tester) async {
    // Family is America/Los_Angeles (UTC-8 in December); handset scenario is UTC.
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('America/Los_Angeles')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 23, 50); // 15:50 Los Angeles 16 Dec.
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'America/Los_Angeles',
    );
    expect(requests, 1);

    // Handset/UTC midnight passes (00:15 UTC 17 Dec = 16:15 LA 16 Dec): no refresh.
    now = DateTime.utc(2026, 12, 17, 0, 15);
    await tester.pump(const Duration(minutes: 25));
    await tester.pumpAndSettle();
    expect(requests, 1,
        reason:
            'handset/UTC midnight must not expire a valid family-day grant');
    expect(find.text('Limit 2 h'), findsNothing);

    // Family-local midnight in Los Angeles (08:00 UTC 17 Dec = 00:00 LA 17 Dec) does refresh.
    now = DateTime.utc(2026, 12, 17, 8, 1);
    await tester.pump(const Duration(hours: 8));
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason: 'family-local midnight must trigger the refresh');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 family-local midnight across the spring-forward DST transition refreshes at the right time',
      (tester) async {
    // America/New_York: 14 Mar 2027 02:00 EST jumps to 03:00 EDT.
    // 01:30 EST = 06:30 UTC; next local midnight (15 Mar 00:00 EDT) = 04:00 UTC
    // the next day => 21.5 hours, not 22.5 or 24.
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('America/New_York')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2027-03-14')
            : _finitePayload(lastDay: '2027-03-15');
      },
    });
    var now = DateTime.utc(2027, 3, 14, 6, 30);
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'America/New_York',
    );
    expect(requests, 1);

    now =
        DateTime.utc(2027, 3, 15, 3, 30); // 23:30 EDT 14 Mar, before midnight.
    await tester.pump(const Duration(hours: 21));
    await tester.pumpAndSettle();
    expect(requests, 1,
        reason: 'no refresh before the family-local midnight across DST');

    now = DateTime.utc(2027, 3, 15, 4, 1); // 00:01 EDT 15 Mar.
    await tester.pump(const Duration(hours: 1));
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason: 'DST-day family-local midnight must trigger the refresh');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 failed refresh after family midnight shows error, not the stale grant as confirmed today',
      (tester) async {
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : const FakeHttpError(503);
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59);
    await _pumpReports(tester,
        api: api, now: () => now, timezone: 'Asia/Dubai');
    expect(requests, 1);

    now = DateTime.utc(2026, 12, 16, 20, 1);
    _backgroundAndResume(tester);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason: 'resume after family midnight must try refresh');
    expect(find.byType(ErrorRetryView), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing,
        reason:
            'stale grant must not be presented as confirmed today after failed refresh');
    expect(find.text('No limit today'), findsNothing);
    expect(find.text('Limit 2 h'), findsNothing,
        reason: 'new limit must not be inferred locally');
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 duplicate refresh triggers (resume twice plus timer) dedupe to one new request',
      (tester) async {
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59);
    await _pumpReports(tester,
        api: api, now: () => now, timezone: 'Asia/Dubai');
    expect(requests, 1);

    now = DateTime.utc(2026, 12, 16, 20, 1);
    _backgroundAndResume(tester);
    _backgroundAndResume(tester);
    await tester.pump();
    await tester.pump(const Duration(minutes: 3));
    await tester.pumpAndSettle();
    expect(requests, 2,
        reason:
            'duplicate resume/timer triggers must not issue duplicate refreshes');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 switching children during an outstanding refresh keeps the new child data and ignores the late old response',
      (tester) async {
    final deferredChild1Refresh = Completer<Object?>();
    var child1Requests = 0;
    var child2Requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        final childId = req.query['childId'] as String?;
        if (childId == 'child-1') {
          child1Requests++;
          if (child1Requests == 1) return _grantPayload(lastDay: '2026-12-16');
          return FakeDeferred(deferredChild1Refresh.future);
        }
        child2Requests++;
        return _finitePayload(
          childId: 'child-2',
          lastDay: '2026-12-17',
          total: 30,
          limit: 60,
        );
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59);
    final childNotifier = ValueNotifier<String>('child-1');
    addTearDown(childNotifier.dispose);
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'Asia/Dubai',
      childId: 'child-1',
      childNotifier: childNotifier,
    );
    expect(child1Requests, 1);

    // Cross family midnight and trigger refresh for child-1 (held).
    now = DateTime.utc(2026, 12, 16, 20, 1);
    _backgroundAndResume(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(child1Requests, 2);

    // Switch to child-2 while child-1 refresh is still outstanding.
    childNotifier.value = 'child-2';
    await tester.pump();
    await tester.pumpAndSettle();
    expect(child2Requests, 1);
    expect(find.text('30 min'), findsWidgets);
    expect(find.text('Limit 1 h'), findsOneWidget);

    // Late child-1 refresh finishes last: must not replace child-2 data.
    deferredChild1Refresh.complete(
      _finitePayload(
        childId: 'child-1',
        lastDay: '2026-12-17',
        total: 99,
        limit: 120,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('30 min'), findsWidgets,
        reason: 'child-2 data must remain after late child-1 response');
    expect(find.text('1 h 39 min'), findsNothing,
        reason: 'late child-1 data must not appear on child-2');
    expect(find.text('Limit 1 h'), findsOneWidget);
    expect(find.text('Limit 2 h'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 disposal while a refresh request is outstanding leaves no exception or late work',
      (tester) async {
    final deferredRefresh = Completer<Object?>();
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        requests++;
        if (requests == 1) return _grantPayload(lastDay: '2026-12-16');
        return FakeDeferred(deferredRefresh.future);
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59);
    await _pumpReports(tester,
        api: api, now: () => now, timezone: 'Asia/Dubai');
    expect(requests, 1);

    now = DateTime.utc(2026, 12, 16, 20, 1);
    _backgroundAndResume(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(requests, 2);

    await _unmount(tester);
    deferredRefresh.complete(_finitePayload(lastDay: '2026-12-17'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(requests, 2,
        reason: 'disposed screen must not issue another request');
  });

  for (final entry in <String, DateTime>{
    'Asia/Kuwait': DateTime.utc(2026, 12, 17, 20, 59),
    'Asia/Bahrain': DateTime.utc(2026, 12, 17, 20, 59),
    'Asia/Muscat': DateTime.utc(2026, 12, 17, 19, 59),
    'Asia/Kuala_Lumpur': DateTime.utc(2026, 12, 17, 15, 59),
  }.entries) {
    testWidgets(
        '#1964 staying open across ${entry.key} local midnight refreshes via the family-calendar timer',
        (tester) async {
      var requests = 0;
      final api = FakeApiClient({
        ...standardRoutes(familyMe: _familyWithTimezone(entry.key)),
        'GET /v1/reports/insights': (req) {
          requests++;
          return requests == 1
              ? _grantPayload(lastDay: '2026-12-17')
              : _finitePayload(lastDay: '2026-12-18');
        },
      });
      var now = entry.value;
      await _pumpReports(tester, api: api, now: () => now, timezone: entry.key);
      expect(requests, 1);

      now = now.add(const Duration(minutes: 1, seconds: 10));
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      expect(requests, 2,
          reason: '${entry.key} local midnight must refetch Insights');
      expect(find.text('Limit 2 h'), findsOneWidget);
      expect(find.textContaining('24 h'), findsNothing);
      expect(find.text('No limit today'), findsNothing);
      expect(find.text('45 min'), findsWidgets);
      expect(tester.takeException(), isNull);
      await _unmount(tester);
    });
  }

  testWidgets(
      '#1964 delayed first family response crossing family midnight refreshes once to finite zero-usage day',
      (tester) async {
    var requests = 0;
    final familyPending = Completer<Object?>();
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => FakeDeferred(familyPending.future),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59, 57); // 23:59:57 Dubai.
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'Asia/Dubai',
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(requests, 1);

    now = now.add(const Duration(seconds: 5)); // 00:00:02 Dubai 17 Dec.
    await tester.pump(const Duration(seconds: 5));
    familyPending.complete(_familyWithTimezone('Asia/Dubai'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(requests, 2,
        reason:
            'first family response after midnight must refresh the earlier-day grant');
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(find.text('No limit today'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 delayed first family response after one second (same day) does not refresh',
      (tester) async {
    var requests = 0;
    final familyPending = Completer<Object?>();
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/family/me': (_) => FakeDeferred(familyPending.future),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59, 57); // 23:59:57 Dubai.
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'Asia/Dubai',
      settle: false,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(requests, 1);

    now = now.add(const Duration(seconds: 1)); // 23:59:58 Dubai, same day.
    await tester.pump(const Duration(seconds: 1));
    familyPending.complete(_familyWithTimezone('Asia/Dubai'));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(requests, 1,
        reason: 'same-day first family response must not refetch Insights');
    expect(find.text('Limit 2 h'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets(
      '#1964 immediate family response crossing five-second family midnight refreshes once',
      (tester) async {
    var requests = 0;
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyWithTimezone('Asia/Dubai')),
      'GET /v1/reports/insights': (req) {
        requests++;
        return requests == 1
            ? _grantPayload(lastDay: '2026-12-16')
            : _finitePayload(lastDay: '2026-12-17');
      },
    });
    var now = DateTime.utc(2026, 12, 16, 19, 59, 57); // 23:59:57 Dubai.
    await _pumpReports(
      tester,
      api: api,
      now: () => now,
      timezone: 'Asia/Dubai',
    );
    expect(requests, 1);

    now = now.add(const Duration(seconds: 5)); // 00:00:02 Dubai 17 Dec.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    expect(requests, 2);
    expect(find.text('Limit 2 h'), findsOneWidget);
    expect(find.textContaining('24 h'), findsNothing);
    expect(find.text('No limit today'), findsNothing);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });
}
