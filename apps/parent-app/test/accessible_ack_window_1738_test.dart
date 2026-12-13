import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/app_messenger.dart';
import 'package:familyshield_parent/features/alerts/alert_acknowledge_button.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

/// #1738 (UI/UX Bureau ruling 7641356338): "Mark as reviewed" tells the server only when its Undo snackbar
/// closes. #1733 made that snackbar stay for a TalkBack or VoiceOver parent, so for exactly those parents
/// nothing was ever sent while they stayed on the page, and the review was lost if the app was put away.
///
/// The rule now: with a screen reader the snackbar stays 30 seconds ([kAckAccessibleUndoWindow]) and then
/// leaves the screen, and in either mode going to the background closes it at once, so the review is sent.
///
/// Mutants these rows are written to fail on (each was run, see the PR):
/// - the helper ignores `accessibleWindow` (no timer) → (a), (e-a);
/// - the window ends but the snackbar is left on screen → (a), (e-a) ("the snackbar is gone");
/// - no close on `paused`/`detached` → (c), (e-c), (g);
/// - the button does not pass `accessibleWindow` → (a), (c); Home does not → (e-a), (e-c);
/// - the accessible window is not 30 seconds → (a);
/// - Undo no longer restores the button → (b);
/// - a new Undo snackbar no longer closes the one before as "not undone" → (d);
/// - the four-second window changes for everyone else → (f);
/// - every Undo snackbar gets the window, also the callers that act first → (h).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final en = lookupAppLocalizations(const Locale('en'));

  /// TalkBack or VoiceOver on, delivered the way the platform delivers it.
  void screenReader(WidgetTester tester, bool on) {
    tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(accessibleNavigation: on);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }

  /// The app is put away: the states a phone goes through on Home or lock.
  Future<void> background(WidgetTester tester) async {
    addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
    for (final state in const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
  }

  /// The parent comes back. A paused app draws no frames, so what is on screen is only seen after this.
  Future<void> foreground(WidgetTester tester) async {
    for (final state in const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
    await tester.pumpAndSettle();
  }

  Alert alert(String id) =>
      Alert.fromJson(alertJson(id, 'warning', 'web_threat', 'Blocked site visited', DateTime(2026, 12, 12)));

  /// Two alerts with their own "Mark as reviewed" button, as on the alerts list. `saved` is what reached the server.
  Future<List<String>> pumpButtons(WidgetTester tester) async {
    final saved = <String>[];
    await tester.pumpWidget(MaterialApp(
      navigatorObservers: [UndoSnackBarRouteObserver()],
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Column(children: [
          for (final id in const ['a1', 'a2'])
            AlertAcknowledgeButton(alert: alert(id), buttonKey: ValueKey('ack-$id'), onAckOverride: () => saved.add(id)),
        ]),
      ),
    ));
    return saved;
  }

  bool enabled(WidgetTester tester, String id) =>
      tester.widget<ButtonStyleButton>(find.byKey(ValueKey('ack-$id'))).onPressed != null;

  group('#1738 Mark as reviewed with a screen reader', () {
    testWidgets('(a) acknowledge and stay: nothing sent at 29 s, sent at 30 s, and the snackbar is gone', (tester) async {
      screenReader(tester, true);
      final saved = await pumpButtons(tester);
      await tester.tap(find.byKey(const ValueKey('ack-a1')));
      await tester.pump();
      expect(find.text(en.undo), findsOneWidget);

      await tester.pump(const Duration(seconds: 29));
      expect(saved, isEmpty, reason: 'the 30-second window is still open');
      expect(find.text(en.undo), findsOneWidget, reason: 'Undo is still offered at 29 s');

      await tester.pump(const Duration(seconds: 1, milliseconds: 100));
      await tester.pumpAndSettle();
      expect(saved, ['a1'], reason: 'the window ended, so the review is sent');
      expect(find.byType(SnackBar), findsNothing, reason: 'an Undo that can no longer undo must not stay on screen');
      expect(kAckAccessibleUndoWindow, const Duration(seconds: 30));

      await tester.pump(const Duration(minutes: 2));
      expect(saved, ['a1'], reason: 'sent once');
    });

    testWidgets('(b) Undo at 20 s: nothing is sent and the button is back', (tester) async {
      screenReader(tester, true);
      final saved = await pumpButtons(tester);
      await tester.tap(find.byKey(const ValueKey('ack-a1')));
      await tester.pump();
      expect(enabled(tester, 'a1'), isFalse, reason: 'it reads Reviewed while the window is open');

      await tester.pump(const Duration(seconds: 20));
      await tester.tap(find.text(en.undo));
      await tester.pumpAndSettle();
      expect(saved, isEmpty);
      expect(enabled(tester, 'a1'), isTrue, reason: 'the alert can be reviewed again');
      expect(find.text(en.alertMarkReviewed), findsNWidgets(2));
      expect(find.byType(SnackBar), findsNothing);

      await tester.pump(const Duration(minutes: 2));
      expect(saved, isEmpty, reason: 'the window that was undone must not send later');
    });

    testWidgets('(c) the app goes to the background at 5 s: sent at once', (tester) async {
      screenReader(tester, true);
      final saved = await pumpButtons(tester);
      await tester.tap(find.byKey(const ValueKey('ack-a1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(saved, isEmpty);

      await background(tester);
      await tester.pump();
      expect(saved, ['a1'], reason: 'Reviewed must never be shown and then not saved');

      await foreground(tester);
      expect(find.byType(SnackBar), findsNothing, reason: 'no Undo is waiting when the parent comes back');
      expect(enabled(tester, 'a1'), isFalse, reason: 'it stays reviewed');

      await tester.pump(const Duration(minutes: 2));
      expect(saved, ['a1'], reason: 'the window ending later sends nothing more');
    });

    testWidgets('(d) one alert then another: the first is sent when its snackbar is replaced', (tester) async {
      screenReader(tester, true);
      final saved = await pumpButtons(tester);
      await tester.tap(find.byKey(const ValueKey('ack-a1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(saved, isEmpty);

      await tester.tap(find.byKey(const ValueKey('ack-a2')));
      await tester.pump();
      await tester.pump();
      expect(saved, ['a1'], reason: 'the second review closes the first as not undone');
      expect(find.byKey(const ValueKey('alertAckUndoSnack-a2')), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);

      // The first alert's window ending (at 30 s from its tap) must not take the second alert's snackbar away.
      await tester.pump(const Duration(seconds: 25));
      expect(saved, ['a1']);
      expect(find.byKey(const ValueKey('alertAckUndoSnack-a2')), findsOneWidget);

      await tester.pump(const Duration(seconds: 5, milliseconds: 100));
      await tester.pumpAndSettle();
      expect(saved, ['a1', 'a2']);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('#1738 everyone else', () {
    testWidgets('(f) without a screen reader the window is four seconds, as before', (tester) async {
      screenReader(tester, false);
      final saved = await pumpButtons(tester);
      await tester.tap(find.byKey(const ValueKey('ack-a1')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400)); // the snackbar's entrance; its timer starts after it
      await tester.pump(const Duration(seconds: 3));
      expect(saved, isEmpty, reason: 'still inside four seconds');
      expect(find.text(en.undo), findsOneWidget);

      await tester.pump(const Duration(seconds: 1, milliseconds: 500));
      await tester.pumpAndSettle();
      expect(saved, ['a1']);
      expect(find.byType(SnackBar), findsNothing);
      expect(kAckUndoWindow, const Duration(seconds: 4));
    });

    testWidgets('(g) without a screen reader, going to the background inside the four seconds also sends at once',
        (tester) async {
      screenReader(tester, false);
      final saved = await pumpButtons(tester);
      await tester.tap(find.byKey(const ValueKey('ack-a1')));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(saved, isEmpty);
      await background(tester);
      await tester.pump();
      expect(saved, ['a1']);
      await foreground(tester);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('(h) an Undo snackbar whose caller acts first keeps staying with a screen reader, and ignores the background',
        (tester) async {
      screenReader(tester, true);
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('HOME'))));
      SnackBarClosedReason? reason;
      showUndoSnackBar(ScaffoldMessenger.of(tester.element(find.text('HOME'))),
              message: 'Device renamed', undoLabel: en.undo, onUndo: () {})
          .closed
          .then((r) => reason = r);
      await tester.pump();
      await tester.pump(const Duration(seconds: 45));
      expect(find.text('Device renamed'), findsOneWidget, reason: 'no window was asked for (#1733)');
      await background(tester);
      await tester.pump();
      expect(reason, isNull);
      await foreground(tester);
      expect(find.text('Device renamed'), findsOneWidget);
      expect(reason, isNull);

      closeUndoSnackBars();
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('#1738 Home "Mark as reviewed" with a screen reader', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
    });

    final now = DateTime.utc(2026, 12, 5, 12, 0);

    /// Home with two unreviewed safety alerts, so the card's button is "mark all".
    Future<FakeApiClient> pumpHome(WidgetTester tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final alerts = [
        for (final id in const ['safety-1', 'safety-2'])
          <String, dynamic>{
            'id': id,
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
      final api = FakeApiClient({
        ...standardRoutes(alerts: alerts, unacked: 2),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (req) {
          final filtered =
              req.query['ack'] == 'false' ? alerts.where((a) => a['acknowledged'] != true).toList() : alerts;
          return {
            'items': filtered,
            'total': filtered.length,
            'page': 1,
            'limit': 50,
            'meta': {'total': filtered.length, 'page': 1, 'limit': 50},
          };
        },
        for (final a in alerts)
          'POST /v1/alerts/${a['id']}/ack': (_) {
            a['acknowledged'] = true;
            return {'ok': true};
          },
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p07HomeEnabledProvider.overrideWithValue(true),
          clockProvider.overrideWithValue(() => now),
        ],
        child: MaterialApp(
          theme: AppTheme.light,
          navigatorObservers: [UndoSnackBarRouteObserver()],
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const DashboardScreen(),
        ),
      ));
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('homeSafetyAlertsMarkReviewedButton'));
      await tester.scrollUntilVisible(
        button,
        120,
        scrollable: find.descendant(of: find.byKey(const ValueKey('p07HomeList')), matching: find.byType(Scrollable)),
      );
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pump();
      expect(find.byKey(const ValueKey('homeAckUndoSnack')), findsOneWidget);
      return api;
    }

    int acks(FakeApiClient api) =>
        api.calls('POST', '/v1/alerts/safety-1/ack').length + api.calls('POST', '/v1/alerts/safety-2/ack').length;

    testWidgets('(e-a) stay on Home: no alert is sent at 29 s, both at 30 s, and the snackbar is gone', (tester) async {
      screenReader(tester, true);
      final api = await pumpHome(tester);
      await tester.pump(const Duration(seconds: 29));
      expect(acks(api), 0, reason: 'the 30-second window is still open');
      expect(find.byKey(const ValueKey('homeAckUndoSnack')), findsOneWidget);

      await tester.pump(const Duration(seconds: 1, milliseconds: 100));
      await tester.pumpAndSettle();
      expect(api.calls('POST', '/v1/alerts/safety-1/ack'), hasLength(1));
      expect(api.calls('POST', '/v1/alerts/safety-2/ack'), hasLength(1));
      expect(find.byKey(const ValueKey('homeAckUndoSnack')), findsNothing);
    });

    testWidgets('(e-c) the app goes to the background at 5 s: both alerts are sent at once', (tester) async {
      screenReader(tester, true);
      final api = await pumpHome(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(acks(api), 0);

      await background(tester);
      // Still in the background: the two requests go out one after the other, with no frame drawn.
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(api.calls('POST', '/v1/alerts/safety-1/ack'), hasLength(1));
      expect(api.calls('POST', '/v1/alerts/safety-2/ack'), hasLength(1));
      await foreground(tester);
      expect(find.byKey(const ValueKey('homeAckUndoSnack')), findsNothing);
      expect(acks(api), 2, reason: 'each alert is sent once');
    });
  });
}
