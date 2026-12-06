import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/features/alerts/alert_acknowledge_button.dart' show kAckUndoWindow;
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

final _effectsProvider =
    Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

Future<void> _flush(WidgetTester tester) async {
  // #1562: Mark as reviewed waits out the Undo window before it tells the server.
  // Snackbar entrance, then the Undo window (its timer starts once the entrance ends), then exit.
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(kAckUndoWindow + const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 400));
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// #1515 + #1292: Home safety card, non-social alert detail, P-15 fallback, and
/// child-page AlertTile must all expose a clear labelled "Mark as reviewed"
/// button (EN + AR) that calls POST /v1/alerts/:id/ack, disables as "Reviewed"
/// once pressed so a second press does nothing, and clears Home immediately,
/// while social alerts with a source event keep the Concerning/Not concerning vote.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  final now = DateTime.utc(2026, 12, 5, 12, 0);

  Widget buildHome({
    required FakeApiClient api,
    Locale locale = const Locale('en'),
    double textScale = 1.0,
    Size size = const Size(390, 844),
  }) {
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (_, __) => const DashboardScreen(),
          routes: [
            GoRoute(
              path: 'alerts/:id',
              builder: (_, s) => AlertDetailScreen(
                alertId: s.pathParameters['id']!,
                initialAlert: s.extra is Alert ? s.extra as Alert : null,
              ),
            ),
          ],
        ),
      ],
    );
    return ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        p07HomeEnabledProvider.overrideWithValue(true),
        clockProvider.overrideWithValue(() => now),
      ],
      child: MaterialApp.router(
        locale: locale,
        theme: AppTheme.light,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        routerConfig: router,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            size: size,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Directionality(
            textDirection: locale.languageCode == 'ar'
                ? TextDirection.rtl
                : TextDirection.ltr,
            child: child!,
          ),
        ),
      ),
    );
  }

  group('#1515 Home safety alerts card — Mark as reviewed', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
          'single safety alert acknowledges on server and clears Home (${locale.languageCode})',
          (tester) async {
        // Mutant: removing homeSafetyAlertsMarkReviewedButton or skipping
        // POST /v1/alerts/:id/ack leaves homeSafetyAlertsCard on Home.
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final alerts = [
          <String, dynamic>{
            'id': 'safety-1',
            'childId': 'child-1',
            'severity': 'warning',
            'category': 'tamper',
            'title': 'Location turned off',
            'body': 'Location services were turned off.',
            'createdAt': now.toIso8601String(),
            'acknowledged': false,
            'metadata': {'type': 'location_disabled'},
          },
        ];

        final routes = <String, FakeRoute>{
          ...standardRoutes(alerts: alerts, unacked: 1),
          'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
          'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
          'GET /v1/alerts': (req) {
            final filtered = req.query['ack'] == 'false'
                ? alerts.where((a) => a['acknowledged'] != true).toList()
                : alerts;
            return {
              'items': filtered,
              'total': filtered.length,
              'page': 1,
              'limit': 50,
              'meta': {'total': filtered.length, 'page': 1, 'limit': 50},
            };
          },
          'POST /v1/alerts/safety-1/ack': (_) {
            alerts[0]['acknowledged'] = true;
            return {'ok': true};
          },
        };
        final api = FakeApiClient(routes);

        await tester.pumpWidget(buildHome(api: api, locale: locale));
        await _flush(tester);
        await tester.pumpAndSettle();

        final ackBtn =
            find.byKey(const ValueKey('homeSafetyAlertsMarkReviewedButton'));
        await tester.scrollUntilVisible(
          ackBtn,
          120,
          scrollable: find.descendant(
            of: find.byKey(const ValueKey('p07HomeList')),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();

        expect(ackBtn, findsOneWidget);
        expect(
          find.text(locale.languageCode == 'ar'
              ? 'تأكيد المراجعة'
              : 'Mark as reviewed'),
          findsOneWidget,
        );

        await tester.tap(ackBtn);
        await _flush(tester);
        await tester.pumpAndSettle();

        expect(api.calls('POST', '/v1/alerts/safety-1/ack'), hasLength(1));
        expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsNothing);
      });
    }

    testWidgets(
        '#1562 Home hides the alert during the Undo window, sends nothing, and Undo brings it back',
        (tester) async {
      // Mutant: rendering widget.alerts unfiltered keeps the "to review" card on Home during the window.
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final alerts = [
        <String, dynamic>{
          'id': 'safety-1', 'childId': 'child-1', 'severity': 'warning', 'category': 'tamper',
          'title': 'Location turned off', 'body': 'Location services were turned off.',
          'createdAt': now.toIso8601String(), 'acknowledged': false,
          'metadata': {'type': 'location_disabled'},
        },
      ];
      final routes = <String, FakeRoute>{
        ...standardRoutes(alerts: alerts, unacked: 1),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (req) {
          final filtered = req.query['ack'] == 'false'
              ? alerts.where((a) => a['acknowledged'] != true).toList()
              : alerts;
          return {
            'items': filtered, 'total': filtered.length, 'page': 1, 'limit': 50,
            'meta': {'total': filtered.length, 'page': 1, 'limit': 50},
          };
        },
        'POST /v1/alerts/safety-1/ack': (_) {
          alerts[0]['acknowledged'] = true;
          return {'ok': true};
        },
      };
      final api = FakeApiClient(routes);
      await tester.pumpWidget(buildHome(api: api, locale: const Locale('en')));
      await _flush(tester);
      await tester.pumpAndSettle();

      final ackBtn = find.byKey(const ValueKey('homeSafetyAlertsMarkReviewedButton'));
      await tester.scrollUntilVisible(
        ackBtn,
        120,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('p07HomeList')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(ackBtn);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 400));

      // Inside the Undo window: the card is gone and the server has not been told.
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsNothing);
      expect(find.byKey(const ValueKey('homeAckUndoSnack')), findsOneWidget);
      expect(api.calls('POST', '/v1/alerts/safety-1/ack'), isEmpty);

      await tester.tap(find.text('Undo'));
      await _flush(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/alerts/safety-1/ack'), isEmpty);
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsOneWidget);
    });

    testWidgets(
        'multiple safety alerts show Mark all as reviewed and ack every alert on server',
        (tester) async {
      // Mutant: acking only alerts.first leaves safety-2 open and keeps Home card visible.
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final alerts = [
        <String, dynamic>{
          'id': 'safety-1',
          'childId': 'child-1',
          'severity': 'warning',
          'category': 'tamper',
          'title': 'Location turned off',
          'createdAt': now.toIso8601String(),
          'acknowledged': false,
        },
        <String, dynamic>{
          'id': 'safety-2',
          'childId': 'child-1',
          'severity': 'warning',
          'category': 'vpn_detected',
          'title': 'VPN revoked',
          'createdAt': now.subtract(const Duration(minutes: 5)).toIso8601String(),
          'acknowledged': false,
        },
      ];

      final routes = <String, FakeRoute>{
        ...standardRoutes(alerts: alerts, unacked: 2),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (req) {
          final filtered = req.query['ack'] == 'false'
              ? alerts.where((a) => a['acknowledged'] != true).toList()
              : alerts;
          return {
            'items': filtered,
            'total': filtered.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': filtered.length, 'page': 1, 'limit': 50},
          };
        },
        'POST /v1/alerts/safety-1/ack': (_) {
          alerts[0]['acknowledged'] = true;
          return {'ok': true};
        },
        'POST /v1/alerts/safety-2/ack': (_) {
          alerts[1]['acknowledged'] = true;
          return {'ok': true};
        },
      };
      final api = FakeApiClient(routes);

      await tester.pumpWidget(buildHome(api: api));
      await _flush(tester);
      await tester.pumpAndSettle();

      final ackBtn =
          find.byKey(const ValueKey('homeSafetyAlertsMarkReviewedButton'));
      await tester.scrollUntilVisible(
        ackBtn,
        120,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('p07HomeList')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mark all as reviewed'), findsOneWidget);
      await tester.tap(ackBtn);
      await _flush(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/alerts/safety-1/ack'), hasLength(1));
      expect(api.calls('POST', '/v1/alerts/safety-2/ack'), hasLength(1));
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsNothing);
    });

    testWidgets(
        'second mounted parent Home clears immediately on alert_acknowledged WS frame (#1515)',
        (tester) async {
      // Mutant: omitting `case 'alert_acknowledged':` in `applyRealtimeMessage`
      // leaves a second parent already on Home seeing the dismissed tamper alert.
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final alerts = [
        <String, dynamic>{
          'id': 'safety-cross-1',
          'childId': 'child-1',
          'severity': 'warning',
          'category': 'tamper',
          'title': 'Location turned off',
          'createdAt': now.toIso8601String(),
          'acknowledged': false,
        },
      ];
      final routes = <String, FakeRoute>{
        ...standardRoutes(alerts: alerts, unacked: 1),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (req) {
          final filtered = req.query['ack'] == 'false'
              ? alerts.where((a) => a['acknowledged'] != true).toList()
              : alerts;
          return {
            'items': filtered,
            'total': filtered.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': filtered.length, 'page': 1, 'limit': 50},
          };
        },
      };
      final api = FakeApiClient(routes);

      await tester.pumpWidget(buildHome(api: api));
      await _flush(tester);
      await tester.pumpAndSettle();

      final card = find.byKey(const ValueKey('homeSafetyAlertsCard'));
      await tester.scrollUntilVisible(
        card,
        120,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('p07HomeList')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expect(card, findsOneWidget);

      // Parent A acknowledges on the server and gateway broadcasts alert_acknowledged.
      alerts[0]['acknowledged'] = true;
      final container = ProviderScope.containerOf(tester.element(card));
      applyRealtimeMessage(container.read(_effectsProvider), {
        'type': 'alert_acknowledged',
        'payload': {
          'alertId': 'safety-cross-1',
          'childId': 'child-1',
          'category': 'tamper',
        },
      });
      await _flush(tester);
      await tester.pumpAndSettle();

      expect(card, findsNothing);
    });

    testWidgets(
        'fresh alert arriving during in-flight Mark as reviewed keeps button enabled for the new alert (#1515)',
        (tester) async {
      // Mutant: setting a single `_acknowledged = true` boolean after the in-flight
      // ack finishes locks the button disabled on 'Reviewed' even though safety-new
      // arrived mid-flight and was never acknowledged.
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final ack1Completer = Completer<Object?>();
      final alerts = [
        <String, dynamic>{
          'id': 'safety-old',
          'childId': 'child-1',
          'severity': 'warning',
          'category': 'tamper',
          'title': 'Location turned off',
          'createdAt': now.subtract(const Duration(minutes: 2)).toIso8601String(),
          'acknowledged': false,
        },
      ];
      final routes = <String, FakeRoute>{
        ...standardRoutes(alerts: alerts, unacked: 1),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (req) {
          final filtered = req.query['ack'] == 'false'
              ? alerts.where((a) => a['acknowledged'] != true).toList()
              : alerts;
          return {
            'items': filtered,
            'total': filtered.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': filtered.length, 'page': 1, 'limit': 50},
          };
        },
        'POST /v1/alerts/safety-old/ack': (_) => FakeDeferred(ack1Completer.future),
        'POST /v1/alerts/safety-new/ack': (_) {
          for (final a in alerts) {
            if (a['id'] == 'safety-new') a['acknowledged'] = true;
          }
          return {'ok': true};
        },
      };
      final api = FakeApiClient(routes);

      await tester.pumpWidget(buildHome(api: api));
      await _flush(tester);
      await tester.pumpAndSettle();

      final ackBtn =
          find.byKey(const ValueKey('homeSafetyAlertsMarkReviewedButton'));
      await tester.scrollUntilVisible(
        ackBtn,
        120,
        scrollable: find.descendant(
          of: find.byKey(const ValueKey('p07HomeList')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(tester.element(ackBtn));

      // Tap Mark as reviewed for safety-old (in-flight).
      await tester.tap(ackBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // While safety-old's ack is pending, safety-new arrives via realtime alert frame.
      alerts.insert(0, {
        'id': 'safety-new',
        'childId': 'child-1',
        'severity': 'warning',
        'category': 'vpn_detected',
        'title': 'VPN revoked',
        'createdAt': now.toIso8601String(),
        'acknowledged': false,
      });
      applyRealtimeMessage(container.read(_effectsProvider), {
        'type': 'alert',
        'payload': {'id': 'safety-new', 'acknowledged': false},
      });
      await _flush(tester);

      // Now safety-old finishes acknowledging on server; safety-new is still unacked.
      for (final a in alerts) {
        if (a['id'] == 'safety-old') a['acknowledged'] = true;
      }
      ack1Completer.complete({'ok': true});
      await _flush(tester);
      await tester.pumpAndSettle();

      // Card remains visible for safety-new and button MUST stay enabled ("Mark as reviewed").
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsOneWidget);
      expect(find.text('Mark as reviewed'), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(ackBtn).onPressed, isNotNull);

      // Tapping again acknowledges safety-new and clears the card.
      await tester.tap(ackBtn);
      await _flush(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/alerts/safety-old/ack'), hasLength(1));
      expect(api.calls('POST', '/v1/alerts/safety-new/ack'), hasLength(1));
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsNothing);
    });
  });

  group('#1292 Non-social alert detail — Mark as reviewed', () {
    for (final locale in const [Locale('en'), Locale('ar')]) {
      testWidgets(
          'tamper alert detail shows Mark as reviewed, acks once, and disables as Reviewed (${locale.languageCode})',
          (tester) async {
        // Mutant: omitting AlertAcknowledgeButton from _GeneralAlertDetailBody
        // leaves no button to dismiss a tamper/protection alert; leaving it
        // enabled after tap lets a second press post a duplicate /ack.
        final alert = Alert(
          id: 'tamper-1',
          childId: 'child-1',
          deviceId: 'dev-1',
          severity: 'warning',
          category: 'tamper',
          title: 'App data cleared',
          body: 'Agent data was cleared.',
          metadata: const {'type': 'agent_data_cleared'},
          createdAt: now,
          acknowledged: false,
        );
        final routes = standardRoutes(alerts: [
          {
            'id': 'tamper-1',
            'childId': 'child-1',
            'deviceId': 'dev-1',
            'severity': 'warning',
            'category': 'tamper',
            'title': 'App data cleared',
            'body': 'Agent data was cleared.',
            'metadata': {'type': 'agent_data_cleared'},
            'createdAt': now.toIso8601String(),
            'acknowledged': false,
          },
        ]);
        routes['POST /v1/alerts/tamper-1/ack'] = (_) => {'ok': true};
        final api = FakeApiClient(routes);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: localizedTestApp(
              AlertDetailScreen(alertId: 'tamper-1', initialAlert: alert),
              locale: locale,
              textDirection: locale.languageCode == 'ar'
                  ? TextDirection.rtl
                  : TextDirection.ltr,
              theme: AppTheme.light,
            ),
          ),
        );
        await _flush(tester);
        await tester.pumpAndSettle();

        final btnFinder = find.byKey(const ValueKey('alertDetailMarkReviewed'));
        await tester.scrollUntilVisible(btnFinder, 120);
        await tester.pumpAndSettle();

        expect(btnFinder, findsOneWidget);
        expect(
          find.text(locale.languageCode == 'ar'
              ? 'تأكيد المراجعة'
              : 'Mark as reviewed'),
          findsOneWidget,
        );

        await tester.tap(btnFinder);
        await _flush(tester);
        await tester.pumpAndSettle();

        expect(api.calls('POST', '/v1/alerts/tamper-1/ack'), hasLength(1));
        expect(
          find.text(
              locale.languageCode == 'ar' ? 'تمت المراجعة' : 'Reviewed'),
          findsOneWidget,
        );
        final disabledBtn = tester.widget<ButtonStyleButton>(btnFinder);
        expect(disabledBtn.onPressed, isNull);

        // Second press must do nothing.
        await tester.tap(btnFinder, warnIfMissed: false);
        await _flush(tester);
        expect(api.calls('POST', '/v1/alerts/tamper-1/ack'), hasLength(1));
      });
    }
  });

  group('#1515 Child Alerts tab AlertTile button & P-15 social vote control', () {
    testWidgets(
        'AlertTile shows clear labelled Mark as reviewed button, disables as Reviewed after tap, and fits 320px / 200% scale',
        (tester) async {
      // Mutant: reverting AlertTile to a bare IconButton(Icons.check) breaks
      // the labelled button check and leaves the control clickable a second time.
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      var ackCount = 0;
      final alert = Alert(
        id: 'tile-1',
        childId: 'child-1',
        severity: 'warning',
        category: 'tamper',
        title: 'Location turned off',
        body: 'Location services were turned off.',
        createdAt: now,
        acknowledged: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          child: localizedTestApp(
            MediaQuery(
              data: const MediaQueryData(
                size: Size(320, 640),
                textScaler: TextScaler.linear(2.0),
              ),
              child: Scaffold(
                body: ListView(
                  children: [
                    AlertTile(
                      alert: alert,
                      onAck: () {
                        ackCount += 1;
                      },
                    ),
                  ],
                ),
              ),
            ),
            theme: AppTheme.light,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final ackBtn = find.byKey(const ValueKey('alert-ack-tile-1'));
      expect(ackBtn, findsOneWidget);
      expect(find.text('Mark as reviewed'), findsOneWidget);

      await tester.tap(ackBtn);
      await _flush(tester);
      await tester.pumpAndSettle();

      expect(ackCount, 1);
      expect(find.text('Reviewed'), findsOneWidget);
      expect(tester.widget<ButtonStyleButton>(ackBtn).onPressed, isNull);

      await tester.tap(ackBtn, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(ackCount, 1);
    });

    testWidgets(
        '#1562 Undo within the window keeps the alert open and never calls the server',
        (tester) async {
      // Mutant: acking before the Undo window ends (or ignoring Undo) makes ackCount 1.
      var ackCount = 0;
      final alert = Alert(
        id: 'undo-1',
        childId: 'child-1',
        severity: 'warning',
        category: 'tamper',
        title: 'Location turned off',
        body: 'Location services were turned off.',
        createdAt: now,
        acknowledged: false,
      );
      await tester.pumpWidget(
        ProviderScope(
          child: localizedTestApp(
            Scaffold(
              body: ListView(
                children: [
                  AlertTile(alert: alert, onAck: () => ackCount += 1),
                ],
              ),
            ),
            theme: AppTheme.light,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('alert-ack-undo-1')));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Reviewed'), findsWidgets);
      expect(find.text('Undo'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await _flush(tester);
      await tester.pumpAndSettle();

      expect(ackCount, 0);
      expect(find.text('Mark as reviewed'), findsOneWidget);
    });

    testWidgets(
        'P-15 social alert without source event falls back to Mark as reviewed button',
        (tester) async {
      // Mutant: omitting the else branch in AlertDetailP15Body leaves a social
      // alert whose sourceEventId is absent with neither vote controls nor Mark as reviewed.
      final alert = Alert(
        id: 'soc-no-event',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Possible concern in WhatsApp',
        body: 'Review this message.',
        metadata: const {'app': 'whatsapp'},
        createdAt: now,
        acknowledged: false,
      );
      final routes = standardRoutes();
      routes['POST /v1/alerts/soc-no-event/ack'] = (_) => {'ok': true};
      final api = FakeApiClient(routes);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            apiClientProvider.overrideWithValue(api),
            p15AlertDetailEnabledProvider.overrideWithValue(true),
          ],
          child: localizedTestApp(
            Scaffold(
              body: AlertDetailP15Body(
                alert: alert,
                showAllAlertsButton: false,
                nowProvider: () => now,
              ),
            ),
            theme: AppTheme.light,
          ),
        ),
      );
      await _flush(tester);
      await tester.pumpAndSettle();

      final btn = find.byKey(const ValueKey('p15MarkReviewed'));
      await tester.scrollUntilVisible(btn, 150);
      await tester.pumpAndSettle();
      expect(btn, findsOneWidget);
      expect(find.byKey(const ValueKey('p15VoteFooter')), findsNothing);

      await tester.tap(btn);
      await _flush(tester);
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/alerts/soc-no-event/ack'), hasLength(1));
      expect(find.text('Reviewed'), findsOneWidget);
    });
  });
}
