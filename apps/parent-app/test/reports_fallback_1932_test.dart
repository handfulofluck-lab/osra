import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/children/iphone_app_details_card.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/widgets/error_retry_view.dart';

import 'day_choice.dart';
import 'fake_api_client.dart';

/// #1932: a fallback Reports window must keep a usable date selector, and
/// Reports must not claim "no activity" or a zero usage figure while the
/// device list is still loading.
///
/// Synthetic fixtures only, no device or network.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> insightsPayload(
    int days, {
    int urlVisits = 0,
    List<Map<String, dynamic>> topApps = const [],
    int total = 0,
  }) =>
      {
        'childId': 'child-1',
        'days': days,
        'totalAppMinutes': total,
        'avgDailyMinutes': 0,
        'categories': const <Map<String, dynamic>>[],
        'apps': const <Map<String, dynamic>>[],
        'trend': const <Map<String, dynamic>>[],
        'limitRings': {
          'daily': {
            'usedMinutes': total,
            'limitMinutes': 120,
            'bonusMinutes': 0,
            'effectiveLimitMinutes': 120,
          },
          'apps': const <Map<String, dynamic>>[],
        },
        'timeline': const <Map<String, dynamic>>[],
        'summary': {
          'totalAppMinutes': total,
          'topApps': topApps,
          'urlVisits': urlVisits,
          if (urlVisits > 0)
            'topBlockedDomains': const <Map<String, dynamic>>[],
          'socialConcerns': 0,
          'calls': 0,
          'sms': 0,
        },
      };

  Map<String, dynamic> summaryPayload({int total = 140, int urlVisits = 0}) => {
        'totalAppMinutes': total,
        'topApps': total > 0
            ? [
                {
                  'packageId': 'com.example.game',
                  'name': 'Game',
                  'minutes': total
                },
              ]
            : const <Map<String, dynamic>>[],
        'urlVisits': urlVisits,
        if (urlVisits > 0) 'topBlockedDomains': const <Map<String, dynamic>>[],
        'socialConcerns': 0,
        'calls': 0,
        'sms': 0,
      };

  Map<String, dynamic> familyWithPlatforms(List<String> platforms) {
    final now = DateTime.now().toUtc().toIso8601String();
    final devices = <Map<String, dynamic>>[];
    for (var i = 0; i < platforms.length; i++) {
      final platform = platforms[i];
      devices.add({
        'id': 'dev-${i + 1}',
        'childId': 'child-1',
        'platform': platform,
        'model': platform == 'ios' ? 'iPhone 15' : 'Pixel 8',
        'osVersion': '18',
        'status': 'online',
        'batteryPct': 80,
        'lastSeen': now,
      });
    }
    return {
      'family': {
        'id': 'fam-1',
        'name': 'QA Family',
        'region': 'US',
        'createdAt': now,
      },
      'parent': {
        'id': 'par-1',
        'familyId': 'fam-1',
        'email': 'qa@osratech.com',
        'displayName': 'QA Parent',
        'role': 'owner',
        'mfaEnabled': false,
      },
      'children': [
        {
          'id': 'child-1',
          'familyId': 'fam-1',
          'displayName': 'Omar',
          'birthDate': '2015-06-15',
          'screenTimeTodayMinutes': 0,
        },
      ],
      'devices': devices,
    };
  }

  Future<FakeApiClient> pumpReports(
    WidgetTester tester,
    Map<String, FakeRoute> routes, {
    bool settle = true,
    Locale locale = const Locale('en'),
    double width = 393,
    double height = 852,
    double textScale = 1.0,
  }) async {
    tester.view.physicalSize = Size(width, height);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = FakeApiClient(routes);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(width, height),
            textScaler: TextScaler.linear(textScale),
          ),
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const ReportsScreen(childId: 'child-1'),
          ),
        ),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    return api;
  }

  Finder selector() => find.byWidgetPredicate((w) => w is SegmentedButton<int>);

  int? selectedDays(WidgetTester tester) {
    final buttons = tester.widgetList<SegmentedButton<int>>(selector());
    if (buttons.isEmpty) {
      // Where the three don't fit in a row they are chips.
      final chips = find.byKey(const ValueKey('reportsWindowControl'));
      return chips.evaluate().isEmpty ? null : chosenDays(tester, chips).firstOrNull;
    }
    return buttons.first.selected.firstOrNull;
  }

  group('#1932 fallback keeps a usable date selector', () {
    testWidgets('initial 7-day legacy fallback keeps the 7/30 controls', (
      tester,
    ) async {
      final api = await pumpReports(tester, {
        ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
        'GET /v1/reports/insights': (_) => const FakeHttpError(404),
        'GET /v1/reports/summary': (_) => summaryPayload(),
      });

      expect(selector(), findsOneWidget);
      expect(selectedDays(tester), 7);
      expect(find.text('7d'), findsNothing);
      expect(find.text('7 days'), findsOneWidget);
      expect(find.text('30 days'), findsOneWidget);
      expect(find.byType(TopAppsChart), findsOneWidget);
      expect(api.calls('GET', '/v1/reports/summary').single.query['days'], 7);
    });

    testWidgets(
      'switching from 7-day Insights to a 14-day fallback keeps the 7/14/30 selector and the requested range',
      (tester) async {
        final api = await pumpReports(tester, {
          ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
          'GET /v1/reports/insights': (req) {
            final days = req.query['days'] as int? ?? 7;
            if (days == 14) return const FakeHttpError(404);
            return insightsPayload(days);
          },
          'GET /v1/reports/summary': (_) => summaryPayload(),
        });

        expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
        expect(selectedDays(tester), 7);

        await tester.tap(find.text('14d'));
        await tester.pumpAndSettle();

        expect(
          api.calls('GET', '/v1/reports/summary').last.query['days'],
          14,
          reason: 'the fallback must request the period the parent picked',
        );
        expect(
          selector(),
          findsOneWidget,
          reason: 'a parent must be able to leave a fallback window',
        );
        expect(selectedDays(tester), 14, reason: '14 stays 14');
        expect(find.byType(TopAppsChart), findsOneWidget);

        await tester.tap(find.text('7d'));
        await tester.pumpAndSettle();
        expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 7);
        expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
        expect(selectedDays(tester), 7);
      },
    );

    testWidgets(
      'switching from 7-day Insights to a 30-day fallback keeps a selector and allows repeated switching',
      (tester) async {
        final api = await pumpReports(tester, {
          ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
          'GET /v1/reports/insights': (req) {
            final days = req.query['days'] as int? ?? 7;
            if (days == 30) return const FakeHttpError(404);
            return insightsPayload(days);
          },
          'GET /v1/reports/summary': (_) => summaryPayload(),
        });

        await tester.tap(find.text('30d'));
        await tester.pumpAndSettle();

        expect(api.calls('GET', '/v1/reports/summary').last.query['days'], 30);
        expect(selector(), findsOneWidget);
        expect(selectedDays(tester), 30);

        await tester.tap(find.text('14d'));
        await tester.pumpAndSettle();
        expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 14);
        expect(selector(), findsOneWidget);
        expect(selectedDays(tester), 14);

        await tester.tap(find.text('30d'));
        await tester.pumpAndSettle();
        expect(api.calls('GET', '/v1/reports/summary').last.query['days'], 30);
        expect(selector(), findsOneWidget);
        expect(selectedDays(tester), 30);
      },
    );

    testWidgets(
      'a 500 is not a fallback: Retry refetches the same requested range',
      (tester) async {
        var failuresLeft = 1;
        final api = await pumpReports(tester, {
          ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
          'GET /v1/reports/insights': (req) {
            final days = req.query['days'] as int? ?? 7;
            if (days == 30 && failuresLeft > 0) {
              failuresLeft -= 1;
              return const FakeHttpError(500);
            }
            return insightsPayload(days);
          },
          'GET /v1/reports/summary': (_) => summaryPayload(),
        });

        await tester.tap(find.text('30d'));
        await tester.pumpAndSettle();

        expect(find.byType(ErrorRetryView), findsOneWidget);
        expect(
          api.calls('GET', '/v1/reports/summary'),
          isEmpty,
          reason: 'a 500 must never be treated as a fallback',
        );
        expect(
          selectedDays(tester),
          30,
          reason: 'the displayed period must stay on the requested 30 days',
        );

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 30);
        expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
        expect(api.calls('GET', '/v1/reports/summary'), isEmpty);
        expect(selectedDays(tester), 30);
      },
    );

    testWidgets(
      'refreshing a completed Insights report that answers 500 shows Retry and recovers at the same range',
      (tester) async {
        var failNext14 = false;
        final api = await pumpReports(tester, {
          ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
          'GET /v1/reports/insights': (req) {
            final days = req.query['days'] as int? ?? 7;
            if (days == 14 && failNext14) {
              failNext14 = false;
              return const FakeHttpError(500);
            }
            return insightsPayload(days);
          },
          'GET /v1/reports/summary': (_) => summaryPayload(),
        });

        await tester.tap(find.text('14d'));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
        expect(selectedDays(tester), 14);

        failNext14 = true;
        await tester.tap(find.byTooltip('Refresh'));
        await tester.pumpAndSettle();

        expect(find.byType(ErrorRetryView), findsOneWidget,
            reason: 'a completed report error must beat retained report data');
        expect(find.byKey(const ValueKey('insightsV2List')), findsNothing,
            reason: 'the stale report must not stay visible under a 500');
        expect(selectedDays(tester), 14);
        expect(api.calls('GET', '/v1/reports/summary'), isEmpty);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(
          api.calls('GET', '/v1/reports/insights').last.query['days'],
          14,
        );
        expect(find.byType(ErrorRetryView), findsNothing);
        expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
        expect(selectedDays(tester), 14);
      },
    );

    testWidgets(
      'refreshing a completed legacy Summary that answers 500 shows Retry and recovers at the same range',
      (tester) async {
        var summaryCalls = 0;
        final api = await pumpReports(tester, {
          ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
          'GET /v1/reports/insights': (_) => const FakeHttpError(404),
          'GET /v1/reports/summary': (_) {
            summaryCalls += 1;
            if (summaryCalls == 2) return const FakeHttpError(500);
            return summaryPayload(
                total: summaryCalls == 1 ? 140 : 22, urlVisits: 1);
          },
        });

        expect(find.textContaining('Total 140 min'), findsOneWidget);
        expect(find.byType(ErrorRetryView), findsNothing);

        await tester.tap(find.byTooltip('Refresh'));
        await tester.pumpAndSettle();

        expect(find.byType(ErrorRetryView), findsOneWidget,
            reason:
                'a completed Summary error must beat retained Summary data');
        expect(find.textContaining('Total 140 min'), findsNothing,
            reason: 'the stale Summary must not stay visible under a 500');
        expect(selectedDays(tester), 7);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(api.calls('GET', '/v1/reports/summary').last.query['days'], 7);
        expect(find.byType(ErrorRetryView), findsNothing);
        expect(find.textContaining('Total 22 min'), findsOneWidget);
        expect(selectedDays(tester), 7);
      },
    );
  });

  group('#1932 pending family metadata never claims no activity or zero usage',
      () {
    for (final path in ['insights', 'legacy-summary']) {
      for (final entry in <String, List<String>>{
        'iPhone-only': ['ios'],
        'Android-only': ['android'],
        'mixed': ['ios', 'android'],
      }.entries) {
        testWidgets(
          '$path ${entry.key}: empty report waits without a no-activity claim',
          (tester) async {
            final familyCompleter = Completer<Object?>();
            var familyCalls = 0;
            final routes = <String, FakeRoute>{
              ...standardRoutes(familyMe: familyWithPlatforms(entry.value)),
              'GET /v1/family/me': (_) {
                familyCalls += 1;
                if (familyCalls == 1)
                  return FakeDeferred(familyCompleter.future);
                return familyWithPlatforms(entry.value);
              },
              'GET /v1/reports/insights': (_) => path == 'insights'
                  ? insightsPayload(7)
                  : const FakeHttpError(404),
              'GET /v1/reports/summary': (_) => summaryPayload(total: 0),
            };
            await pumpReports(tester, routes, settle: false);

            expect(
              find.textContaining('No activity'),
              findsNothing,
              reason:
                  'while family metadata is pending Reports must not claim there is no activity',
            );
            expect(find.textContaining('0 min'), findsNothing);
            expect(find.byType(CircularProgressIndicator), findsWidgets);

            familyCompleter.complete(familyWithPlatforms(entry.value));
            await tester.pump();
            await tester.pumpAndSettle();

            if (entry.key == 'iPhone-only') {
              expect(find.byType(IphoneAppDetailsCard), findsOneWidget);
              expect(find.textContaining('No activity'), findsNothing);
            } else {
              expect(find.byType(IphoneAppDetailsCard), findsNothing);
              expect(
                find.text('No activity recorded in the last 7 days'),
                findsOneWidget,
              );
            }
          },
        );

        testWidgets(
          '$path ${entry.key}: one URL visit and zero app minutes shows the visit but no false zero',
          (tester) async {
            final familyCompleter = Completer<Object?>();
            var familyCalls = 0;
            final routes = <String, FakeRoute>{
              ...standardRoutes(familyMe: familyWithPlatforms(entry.value)),
              'GET /v1/family/me': (_) {
                familyCalls += 1;
                if (familyCalls == 1)
                  return FakeDeferred(familyCompleter.future);
                return familyWithPlatforms(entry.value);
              },
              'GET /v1/reports/insights': (_) => path == 'insights'
                  ? insightsPayload(7, urlVisits: 1)
                  : const FakeHttpError(404),
              'GET /v1/reports/summary': (_) =>
                  summaryPayload(total: 0, urlVisits: 1),
            };
            await pumpReports(tester, routes, settle: false);

            expect(
              find.text('1 site visited'),
              findsOneWidget,
              reason:
                  'platform-independent web content shows while family is pending',
            );
            expect(
              find.byType(CircularProgressIndicator),
              findsWidgets,
              reason: 'the usage part shows a progress indicator in its place',
            );
            expect(find.textContaining('0 min'), findsNothing);
            expect(find.textContaining('No app usage'), findsNothing);
            expect(find.textContaining('No activity'), findsNothing);

            familyCompleter.complete(familyWithPlatforms(entry.value));
            await tester.pump();
            await tester.pumpAndSettle();

            expect(find.text('1 site visited'), findsOneWidget);
            if (entry.key == 'iPhone-only') {
              expect(find.byType(IphoneAppDetailsCard), findsOneWidget);
              expect(find.textContaining('0 min'), findsNothing);
            } else {
              expect(find.byType(IphoneAppDetailsCard), findsNothing);
              expect(find.textContaining('0 min'), findsWidgets);
            }
          },
        );
      }
    }
  });

  testWidgets(
    'family metadata failure offers a retry in the usage part that refetches and recovers',
    (tester) async {
      final familyCompleter = Completer<Object?>();
      var familyCalls = 0;
      final api = await pumpReports(
          tester,
          {
            ...standardRoutes(familyMe: familyWithPlatforms(['ios'])),
            'GET /v1/family/me': (_) {
              familyCalls += 1;
              if (familyCalls == 1) return FakeDeferred(familyCompleter.future);
              return familyWithPlatforms(['ios']);
            },
            'GET /v1/reports/insights': (_) => insightsPayload(7, urlVisits: 1),
            'GET /v1/reports/summary': (_) =>
                summaryPayload(total: 0, urlVisits: 1),
          },
          settle: false);

      familyCompleter.complete(const FakeHttpError(500));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        find.byType(ErrorRetryView),
        findsOneWidget,
        reason: 'a metadata failure needs a usable recovery path',
      );
      expect(
        find.text('1 site visited'),
        findsOneWidget,
        reason: 'other sections stay while the usage part shows the retry',
      );
      expect(find.textContaining('No activity'), findsNothing);
      expect(find.textContaining('0 min'), findsNothing);

      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(api.calls('GET', '/v1/family/me').length, greaterThanOrEqualTo(2));
      expect(find.byType(IphoneAppDetailsCard), findsOneWidget);
    },
  );

  group('#1932 compact labels, accessible names and 320 px / 200 %', () {
    testWidgets(
      'AR RTL 14-day fallback: no overflow, 14 يومًا announced and selected, 7 recovers',
      (tester) async {
        final ar = await AppLocalizations.delegate.load(const Locale('ar'));
        final handle = tester.ensureSemantics();
        final api = await pumpReports(
          tester,
          {
            ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
            'GET /v1/reports/insights': (req) {
              final days = req.query['days'] as int? ?? 7;
              if (days == 14) return const FakeHttpError(404);
              return insightsPayload(days);
            },
            'GET /v1/reports/summary': (_) => summaryPayload(),
          },
          locale: const Locale('ar'),
          width: 320,
          height: 640,
          textScale: 2.0,
        );

        await tester.ensureVisible(find.text(ar.daysShort(14)));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ar.daysShort(14)));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(selectedDays(tester), 14);
        final selectedRect = tester.getRect(find.text(ar.daysShort(14)));
        expect(selectedRect.left, greaterThanOrEqualTo(0));
        expect(selectedRect.right, lessThanOrEqualTo(320));
        final label = RegExp(RegExp.escape(ar.reportWindowDays(14)));
        expect(find.bySemanticsLabel(label), findsWidgets);
        final node = tester.getSemantics(find.bySemanticsLabel(label).first);
        expect(
            node.getSemanticsData().label, contains(ar.reportWindowDays(14)));
        expect(node.getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue);

        await tester.ensureVisible(find.text(ar.daysShort(7)));
        await tester.pumpAndSettle();
        await tester.tap(find.text(ar.daysShort(7)));
        await tester.pumpAndSettle();
        final sevenRect = tester.getRect(find.text(ar.daysShort(7)));
        expect(sevenRect.left, greaterThanOrEqualTo(0));
        expect(sevenRect.right, lessThanOrEqualTo(320));
        expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 7);
        expect(tester.takeException(), isNull);
        handle.dispose();
      },
    );

    testWidgets(
      'FR 14-day fallback and initial legacy 7/30: no overflow, 14 jours announced',
      (tester) async {
        final fr = await AppLocalizations.delegate.load(const Locale('fr'));
        final handle = tester.ensureSemantics();
        await pumpReports(
          tester,
          {
            ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
            'GET /v1/reports/insights': (req) {
              final days = req.query['days'] as int? ?? 7;
              if (days == 14) return const FakeHttpError(404);
              return insightsPayload(days);
            },
            'GET /v1/reports/summary': (_) => summaryPayload(),
          },
          locale: const Locale('fr'),
          width: 320,
          height: 640,
          textScale: 2.0,
        );
        await tester.ensureVisible(find.text(fr.daysShort(14)));
        await tester.pumpAndSettle();
        await tester.tap(find.text(fr.daysShort(14)));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(fr.daysShort(14)), findsOneWidget);
        final rect = tester.getRect(find.text(fr.daysShort(14)));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
        final label = RegExp(RegExp.escape(fr.reportWindowDays(14)));
        expect(find.bySemanticsLabel(label), findsWidgets);
        handle.dispose();
      },
    );

    testWidgets(
      'FR initial legacy fallback keeps 7 / 30 labels without overflow at 2.0x',
      (tester) async {
        final fr = await AppLocalizations.delegate.load(const Locale('fr'));
        await pumpReports(
          tester,
          {
            ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
            'GET /v1/reports/insights': (_) => const FakeHttpError(404),
            'GET /v1/reports/summary': (_) => summaryPayload(),
          },
          locale: const Locale('fr'),
          width: 320,
          height: 640,
          textScale: 2.0,
        );
        expect(tester.takeException(), isNull);
        expect(find.text(fr.sevenDays), findsOneWidget);
        expect(find.text(fr.thirtyDays), findsOneWidget);
        final rect = tester.getRect(find.text(fr.sevenDays));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
      },
    );

    testWidgets(
      'EN 14-day 500 keeps Retry and the way back to 7 usable at 2.0x',
      (tester) async {
        final handle = tester.ensureSemantics();
        final api = await pumpReports(
          tester,
          {
            ...standardRoutes(familyMe: familyWithPlatforms(['android'])),
            'GET /v1/reports/insights': (req) {
              final days = req.query['days'] as int? ?? 7;
              if (days == 14) return const FakeHttpError(500);
              return insightsPayload(days);
            },
            'GET /v1/reports/summary': (_) => summaryPayload(),
          },
          width: 320,
          height: 640,
          textScale: 2.0,
        );
        await tester.ensureVisible(find.text('14d'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('14d'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(ErrorRetryView), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(selectedDays(tester), 14);
        expect(find.bySemanticsLabel(RegExp('14 days')), findsWidgets);
        final rect = tester.getRect(find.text('14d'));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));

        await tester.tap(find.text('7d'));
        await tester.pumpAndSettle();
        expect(api.calls('GET', '/v1/reports/insights').last.query['days'], 7);
        expect(find.byKey(const ValueKey('insightsV2List')), findsOneWidget);
        expect(tester.takeException(), isNull);
        handle.dispose();
      },
    );

    testWidgets(
      'pending family and metadata error recovery at 320 px / 200 % in EN and AR RTL',
      (tester) async {
        for (final locale in const [Locale('en'), Locale('ar')]) {
          final l10n = await AppLocalizations.delegate.load(locale);
          final familyCompleter = Completer<Object?>();
          var familyCalls = 0;
          await pumpReports(
            tester,
            {
              ...standardRoutes(familyMe: familyWithPlatforms(['ios'])),
              'GET /v1/family/me': (_) {
                familyCalls += 1;
                if (familyCalls == 1)
                  return FakeDeferred(familyCompleter.future);
                return familyWithPlatforms(['ios']);
              },
              'GET /v1/reports/insights': (_) =>
                  insightsPayload(7, urlVisits: 1),
              'GET /v1/reports/summary': (_) =>
                  summaryPayload(total: 0, urlVisits: 1),
            },
            settle: false,
            locale: locale,
            width: 320,
            height: 640,
            textScale: 2.0,
          );
          expect(find.textContaining(l10n.noActivityDays(7)), findsNothing);
          expect(find.textContaining('0 min'), findsNothing);
          familyCompleter.complete(const FakeHttpError(500));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.takeException(), isNull);
          expect(find.byType(ErrorRetryView), findsOneWidget);
          expect(find.text(l10n.retry), findsOneWidget);
          expect(find.textContaining(l10n.noActivityDays(7)), findsNothing);
          await tester.ensureVisible(find.text(l10n.retry));
          await tester.pumpAndSettle();
          await tester.tap(find.text(l10n.retry));
          await tester.pumpAndSettle();
          expect(find.byType(IphoneAppDetailsCard), findsOneWidget);
          expect(tester.takeException(), isNull);
          // Let the next locale start from a fresh tree.
          await tester.pumpWidget(const SizedBox.shrink());
        }
      },
    );
  });
}
