import 'dart:async';

import 'package:familyshield_parent/features/children/child_detail_screen.dart' show AlertTile;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';

import 'fake_api_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  final _effectsProvider = Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

  Widget buildRouterApp({required GoRouter router}) {
    return MaterialApp.router(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      routerConfig: router,
    );
  }

  // #1905 mutant: an unguarded legacy swipe would also close the unseen third line.
  testWidgets('gaming swipe sends the visible count and refreshes on conflict', (tester) async {
    var count = 2;
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (_) => {
        'items': [
          {
            ...alertJson('g1', 'warning', 'gaming_chat', 'Chat', DateTime.now().toUtc()),
            'attemptCount': count,
            'acknowledged': false,
          },
        ],
        'meta': {'total': 1, 'page': 1, 'limit': 20},
      },
      'POST /v1/alerts/g1/ack': (_) {
        count = 3;
        return const FakeHttpError(409, {'error': 'alert_changed'});
      },
    });
    final router = GoRouter(routes: [
      GoRoute(path: '/', builder: (_, __) => const AlertsScreen()),
    ]);
    addTearDown(router.dispose);
    await tester.pumpWidget(ProviderScope(
      overrides: [apiClientProvider.overrideWithValue(api)],
      child: buildRouterApp(router: router),
    ));
    await tester.pumpAndSettle();
    final row = find.byType(Dismissible);
    await tester.drag(row, const Offset(-600, 0));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(api.calls('POST', '/v1/alerts/g1/ack').single.body, {'seenCount': 2});
    expect(find.text('Retry'), findsNothing);
    expect(tester.widget<AlertTile>(find.descendant(of: row, matching: find.byType(AlertTile))).alert.attemptCount, 3);
  });

  group('#936 notifications bell seen state', () {
    testWidgets(
      'clears badge after viewing feed, keeps explicit ack intact, and increments on later alert',
      (tester) async {
        final now = DateTime.now().toUtc();
        final serverAlerts = <Map<String, dynamic>>[
          {
            ...alertJson('a2', 'warning', 'web_threat', 'Blocked site visit', now),
            'acknowledged': false,
            'attemptCount': 1,
          },
          {
            ...alertJson('a1', 'critical', 'sos', 'SOS alert', now.subtract(const Duration(minutes: 5))),
            'acknowledged': false,
            'attemptCount': 1,
          },
        ];

        final api = FakeApiClient({
          ...standardRoutes(),
          'GET /v1/alerts': (req) {
            if (req.query['ack'] == 'false') {
              final unacked = serverAlerts.where((a) => a['acknowledged'] != true).toList();
              return {
                'items': unacked,
                'meta': {'total': unacked.length, 'page': 1, 'limit': 50},
              };
            }
            return {
              'items': List<Map<String, dynamic>>.from(serverAlerts),
              'meta': {'total': serverAlerts.length, 'page': 1, 'limit': 20},
            };
          },
          'POST /v1/alerts/a2/ack': (_) {
            for (final a in serverAlerts) {
              if (a['id'] == 'a2') a['acknowledged'] = true;
            }
            return {'ok': true};
          },
        });

        final router = GoRouter(
          initialLocation: '/',
          routes: [
            GoRoute(path: '/', builder: (_, __) => const DashboardScreen()),
            GoRoute(path: '/alerts', builder: (_, __) => const AlertsScreen()),
          ],
        );

        await tester.pumpWidget(
          ProviderScope(
            overrides: [apiClientProvider.overrideWithValue(api)],
            child: buildRouterApp(router: router),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Dashboard starts with 2 unacked, unseen alerts on the bell badge.
        final badgeBefore = tester.widget<Badge>(find.byType(Badge));
        expect(badgeBefore.isLabelVisible, isTrue);
        expect(find.descendant(of: find.byType(Badge), matching: find.text('2')), findsOneWidget);

        // 2. Tap bell -> open feed, both existing alerts stay visible and unacknowledged.
        await tester.tap(find.byIcon(Icons.notifications_outlined));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('a2')), findsOneWidget);
        expect(find.byKey(const ValueKey('a1')), findsOneWidget);
        expect(api.calls('POST', '/v1/alerts/a2/ack'), isEmpty);

        // 3. Return to dashboard -> badge is cleared even though server ack count is still 2.
        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        final badgeAfterView = tester.widget<Badge>(find.byType(Badge));
        expect(badgeAfterView.isLabelVisible, isFalse);

        final container = ProviderScope.containerOf(tester.element(find.byType(DashboardScreen)));
        expect(await container.read(unacknowledgedCountProvider.future), 2);

        // 4. Open feed again and deliberately acknowledge one alert via swipe -> ack fires & badge stays clear.
        await tester.tap(find.byIcon(Icons.notifications_outlined));
        await tester.pumpAndSettle();
        await tester.drag(find.byKey(const ValueKey('a2')), const Offset(-600, 0));
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        expect(api.calls('POST', '/v1/alerts/a2/ack'), hasLength(1));
        expect(find.byKey(const ValueKey('a1')), findsOneWidget);

        await tester.tap(find.byTooltip('Back'));
        await tester.pumpAndSettle();
        expect(tester.widget<Badge>(find.byType(Badge)).isLabelVisible, isFalse);

        // 5. A new alert arrives later -> bell badge increments from 0 to 1.
        serverAlerts.insert(0, {
          ...alertJson('a3', 'critical', 'tamper', 'Tamper alert', now.add(const Duration(minutes: 1))),
          'acknowledged': false,
          'attemptCount': 1,
        });
        applyRealtimeMessage(container.read(_effectsProvider), {
          'type': 'alert',
          'payload': {'id': 'a3', 'acknowledged': false, 'attemptCount': 1},
        });
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();

        final badgeOnNewAlert = tester.widget<Badge>(find.byType(Badge));
        expect(badgeOnNewAlert.isLabelVisible, isTrue);
        expect(find.descendant(of: find.byType(Badge), matching: find.text('1')), findsOneWidget);
      },
    );

    testWidgets('failed feed load does not mark unseen alerts as seen', (tester) async {
      final now = DateTime.now().toUtc();
      var failFeed = true;
      final serverAlerts = <Map<String, dynamic>>[
        {
          ...alertJson('a1', 'critical', 'sos', 'SOS alert', now),
          'acknowledged': false,
          'attemptCount': 1,
        },
      ];

      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (req) {
          if (req.query['ack'] == 'false') {
            return {
              'items': serverAlerts,
              'meta': {'total': serverAlerts.length, 'page': 1, 'limit': 50},
            };
          }
          if (failFeed) {
            return const FakeHttpError(500, {'error': 'db_timeout'});
          }
          return {
            'items': serverAlerts,
            'meta': {'total': serverAlerts.length, 'page': 1, 'limit': 20},
          };
        },
      });

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(path: '/', builder: (_, __) => const DashboardScreen()),
          GoRoute(path: '/alerts', builder: (_, __) => const AlertsScreen()),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [apiClientProvider.overrideWithValue(api)],
          child: buildRouterApp(router: router),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<Badge>(find.byType(Badge)).isLabelVisible, isTrue);

      // Opening the feed fails with 500 -> returning to dashboard keeps badge visible.
      await tester.tap(find.byIcon(Icons.notifications_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();

      final badgeAfterFailure = tester.widget<Badge>(find.byType(Badge));
      expect(badgeAfterFailure.isLabelVisible, isTrue);
      expect(find.descendant(of: find.byType(Badge), matching: find.text('1')), findsOneWidget);

      // Once the feed succeeds, returning clears the badge.
      failFeed = false;
      await tester.tap(find.byIcon(Icons.notifications_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(tester.widget<Badge>(find.byType(Badge)).isLabelVisible, isFalse);
    });

    test('aggregate attemptCount bump and persisted seen state compute unseen counts accurately', () async {
      final firstSeen = [Alert(id: 'a1', childId: 'c1', severity: 'critical', category: 'sos', title: 'SOS', body: '1 attempt', attemptCount: 1)];
      final notifier = AlertsSeenNotifier();
      await notifier.markFeedViewed(firstSeen, unackedTotalSnapshot: 1, unackedItemsSnapshot: firstSeen);

      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 1, items: firstSeen),
          notifier.state,
        ),
        0,
      );

      // Higher attemptCount (#227) marks an already-seen alert unseen again.
      final bumped = [Alert(id: 'a1', childId: 'c1', severity: 'critical', category: 'sos', title: 'SOS', body: '3 attempts', attemptCount: 3)];
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 1, items: bumped),
          notifier.state,
        ),
        1,
      );

      // Reloaded notifier from SharedPreferences preserves seen state across restart.
      final reloaded = AlertsSeenNotifier();
      await reloaded.load();
      expect(reloaded.state.hasViewedFeed, isTrue);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 1, items: firstSeen),
          reloaded.state,
        ),
        0,
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 2, items: [
            ...firstSeen,
            Alert(id: 'a2', childId: 'c1', severity: 'warning', category: 'tamper', title: 'Tamper', body: 'New'),
          ]),
          reloaded.state,
        ),
        1,
      );
    });

    test('an old seen-state write cannot recreate state after a generation change', () async {
      final store = SessionTokenStore();
      final started = Completer<void>();
      final preferences = Completer<SharedPreferences>();
      final notifier = AlertsSeenNotifier(
        tokenStore: store,
        preferencesLoader: () {
          if (!started.isCompleted) started.complete();
          return preferences.future;
        },
      );
      final pending = notifier.markAcknowledged('account-a-alert');
      await started.future;
      store.advanceGeneration();
      final prefs = await SharedPreferences.getInstance();
      preferences.complete(prefs);
      await pending;
      await notifier.markAcknowledged('late-account-a-alert');
      expect(prefs.getString(kAlertsSeenStateKey), isNull);
    });

    List<Alert> makeUnackedPage(
      int count, {
      String prefix = 'a',
      int attemptCount = 1,
      DateTime? latestAt,
      String category = 'tamper',
      String severity = 'warning',
    }) {
      final anchor = (latestAt ?? DateTime.utc(2026, 12, 17, 21, 0)).toUtc();
      return [
        for (var i = 0; i < count; i++)
          Alert(
            id: '$prefix-$i',
            childId: 'c1',
            severity: severity,
            category: category,
            title: 'Alert $prefix-$i',
            body: 'Body $i',
            createdAt: anchor.subtract(Duration(minutes: i)),
            lastActivityAt: anchor.subtract(Duration(minutes: i)),
            attemptCount: attemptCount,
          ),
      ];
    }

    test('#1971 49->50 control vs 50->51 and 50->55 full-page displacement', () async {
      final t0 = DateTime.utc(2026, 12, 17, 21, 0);

      // Control: 49 seen -> prepend 1 new ID -> total 50 fits on page 1 -> 1.
      final seen49 = makeUnackedPage(49, prefix: 'b49', latestAt: t0);
      final n49 = AlertsSeenNotifier();
      await n49.markFeedViewed(
        seen49.take(20),
        unackedTotalSnapshot: 49,
        unackedItemsSnapshot: seen49,
      );
      final page50After49 = [
        Alert(
          id: 'new-50',
          childId: 'c1',
          severity: 'warning',
          category: 'tamper',
          title: 'New',
          body: 'New',
          createdAt: t0.add(const Duration(minutes: 1)),
          lastActivityAt: t0.add(const Duration(minutes: 1)),
        ),
        ...seen49,
      ];
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 50, items: page50After49),
          n49.state,
        ),
        1,
      );

      // Repro: 50 seen, round-tripped via SharedPreferences -> 1 new ID pushes oldest seen off page 1.
      SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
      final seen50 = makeUnackedPage(50, prefix: 'a50', latestAt: t0);
      final n50 = AlertsSeenNotifier();
      await n50.markFeedViewed(
        seen50.take(20),
        unackedTotalSnapshot: 50,
        unackedItemsSnapshot: seen50,
      );
      final reloaded = AlertsSeenNotifier();
      await reloaded.load();

      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 50, items: seen50),
          reloaded.state,
        ),
        0,
      );

      // 50 -> 51: 1 new ID + 49 seen IDs on page 1, 1 seen ID displaced -> must be 1 (not 2).
      // Mutant: keeping `_unseenAlertCount`'s `unseenInPage + overflow` formula returns 2.
      final new1 = makeUnackedPage(1, prefix: 'n1', latestAt: t0.add(const Duration(minutes: 1)));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 51,
            items: [...new1, ...seen50.take(49)],
          ),
          reloaded.state,
        ),
        1,
      );

      // 50 -> 55: 5 new IDs + 45 seen IDs on page 1 -> must be 5 (not 10).
      final new5 = makeUnackedPage(5, prefix: 'n5', latestAt: t0.add(const Duration(minutes: 5)));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 55,
            items: [...new5, ...seen50.take(45)],
          ),
          reloaded.state,
        ),
        5,
      );
    });

    test('#1971 mixed case: 50 seen -> 1 new ID plus 1 bumped known ID on page 1', () async {
      final t0 = DateTime.utc(2026, 12, 17, 21, 0);
      final seen50 = makeUnackedPage(50, prefix: 'm50', latestAt: t0);
      final notifier = AlertsSeenNotifier();
      await notifier.markFeedViewed(
        seen50.take(20),
        unackedTotalSnapshot: 50,
        unackedItemsSnapshot: seen50,
      );

      final arrivedAt = t0.add(const Duration(minutes: 2));
      final bumpedKnown = Alert(
        id: 'm50-10',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Bumped known',
        body: 'Attempt 2',
        createdAt: t0.subtract(const Duration(minutes: 10)),
        lastActivityAt: arrivedAt,
        attemptCount: 2,
      );
      final newAlert = Alert(
        id: 'm-new-1',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'New alert',
        body: 'Attempt 1',
        createdAt: arrivedAt.add(const Duration(minutes: 1)),
        lastActivityAt: arrivedAt.add(const Duration(minutes: 1)),
      );
      final page = [
        newAlert,
        bumpedKnown,
        for (final a in seen50)
          if (a.id != 'm50-10' && a.id != 'm50-49') a,
      ];
      expect(page.length, 50);

      // Expected 2 (1 new ID + 1 known ID bumped from attempt 1 to 2).
      // Mutants: old additive formula returns 3; net-growth-only (`total - baseline`) returns 1.
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 51, items: page),
          notifier.state,
        ),
        2,
      );
    });

    test('#1971 multi-page arrivals (50->110), acked replacement, reopened, and SOS bulk clear', () async {
      final t0 = DateTime.utc(2026, 12, 17, 21, 0);
      final seen50 = makeUnackedPage(50, prefix: 'p50', latestAt: t0);
      final notifier = AlertsSeenNotifier();
      await notifier.markFeedViewed(
        seen50.take(20),
        unackedTotalSnapshot: 50,
        unackedItemsSnapshot: seen50,
      );

      // 50 -> 110: 60 new alerts fill page 1 (50) and push 10 new + 50 seen beyond page 1 -> 60.
      final new60 = makeUnackedPage(60, prefix: 'n60', latestAt: t0.add(const Duration(minutes: 60)));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 110,
            items: new60.take(50).toList(),
          ),
          notifier.state,
        ),
        60,
      );

      // Unchanged total (50 -> 50): 1 seen acked elsewhere + 1 new ID -> 1.
      final ackedReplaceNew = makeUnackedPage(1, prefix: 'rep', latestAt: t0.add(const Duration(minutes: 1)));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 50,
            items: [...ackedReplaceNew, ...seen50.where((a) => a.id != 'p50-49')],
          ),
          notifier.state,
        ),
        1,
      );

      // 3 acked elsewhere + 2 new (total 49) -> 2.
      final twoNew = makeUnackedPage(2, prefix: 'n2', latestAt: t0.add(const Duration(minutes: 2)));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 49,
            items: [...twoNew, ...seen50.take(47)],
          ),
          notifier.state,
        ),
        2,
      );

      // Bulk clear + open SOS on full-page shift: open SOS stays counted (1) without overflow double-count.
      final newSos = Alert(
        id: 'sos-new',
        childId: 'c1',
        severity: 'critical',
        category: 'sos',
        title: 'SOS',
        body: 'Help',
        createdAt: t0.add(const Duration(minutes: 2)),
        lastActivityAt: t0.add(const Duration(minutes: 2)),
      );
      final newTamper = Alert(
        id: 'tamper-new',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Tamper',
        body: 'New',
        createdAt: t0.add(const Duration(minutes: 1)),
        lastActivityAt: t0.add(const Duration(minutes: 1)),
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 52,
            items: [newSos, newTamper, ...seen50.take(48)],
          ),
          notifier.state,
          clearedIds: {'tamper-new', 'p50-0'},
        ),
        1,
      );
    });

    test('#1971 off-page older row enters on external ack (0) vs positive control re-activity (1)', () async {
      final t0 = DateTime.utc(2026, 12, 17, 21, 0);
      final all110 = makeUnackedPage(110, prefix: 'r', latestAt: t0);
      final first50 = all110.take(50).toList();
      final row51 = all110[50];

      final notifier = AlertsSeenNotifier();
      await notifier.markFeedViewed(
        first50.take(20),
        unackedTotalSnapshot: 110,
        unackedItemsSnapshot: first50,
      );

      // Reload state from SharedPreferences to verify persistence round-trip.
      final reloaded = AlertsSeenNotifier();
      await reloaded.load();

      // Failing case on main & overflow-only: second caregiver acknowledges newest row r-0.
      // No new activity: total drops 110 -> 109 and old row r-50 (51st) enters bottom of page 1.
      final afterExternalAck = [...all110.sublist(1, 51)];
      expect(afterExternalAck.length, 50);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 109, items: afterExternalAck),
          reloaded.state,
        ),
        0,
      );

      // Own-ack shift (Claude readback case): parent explicitly acknowledges r-0 via markAcknowledged
      // (lowering seenUnackedBaseline by 1 and removing r-0 from seenVersions), then old r-50 enters -> 0.
      final ownAckNotifier = AlertsSeenNotifier();
      await ownAckNotifier.load();
      await ownAckNotifier.markAcknowledged(first50.first.id);
      expect(ownAckNotifier.state.seenUnackedBaseline, 109);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 109, items: afterExternalAck),
          ownAckNotifier.state,
        ),
        0,
      );

      // Multiple external acks + 1 new ID: r-0 & r-1 acked elsewhere + 1 new arrival -> total 109,
      // old row r-50 enters bottom of page 1 while n-new enters top -> must be 1 (not 2).
      final oneNewPlusTwoAcked = Alert(
        id: 'r-new-top',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'New after external acks',
        body: 'New',
        createdAt: t0.add(const Duration(minutes: 1)),
        lastActivityAt: t0.add(const Duration(minutes: 1)),
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 109,
            items: [oneNewPlusTwoAcked, ...all110.sublist(2, 51)],
          ),
          reloaded.state,
        ),
        1,
      );

      // Positive control: previously off-page row r-50 gains new activity and moves to top of page 1.
      final reactivatedRow51 = Alert(
        id: row51.id,
        childId: row51.childId,
        severity: row51.severity,
        category: row51.category,
        title: row51.title,
        body: 'New activity on old alert',
        createdAt: row51.createdAt,
        lastActivityAt: t0.add(const Duration(minutes: 2)),
        attemptCount: 2,
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 110,
            items: [reactivatedRow51, ...first50.take(49)],
          ),
          reloaded.state,
        ),
        1,
      );
    });

    test('#1971 timestamp tie at newest row, missing-timestamp fallback, reopened, and legacy JSON', () async {
      final t0 = DateTime.utc(2026, 12, 17, 21, 0);
      final seen50 = makeUnackedPage(50, prefix: 't', latestAt: t0);
      final notifier = AlertsSeenNotifier();
      await notifier.markFeedViewed(
        seen50.take(20),
        unackedTotalSnapshot: 50,
        unackedItemsSnapshot: seen50,
      );

      // Tie near newest row: new alert lands in same millisecond as newest seen row t-0 -> 1.
      final tiedNew = Alert(
        id: 't-new-tie',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Tied new',
        body: 'Tie',
        createdAt: t0,
        lastActivityAt: t0,
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 51,
            items: [tiedNew, ...seen50.take(49)],
          ),
          notifier.state,
        ),
        1,
      );

      // Reopened previously acknowledged alert: markFeedViewed omits acknowledged rows from seenVersions,
      // then reopened unacknowledged alert at t0 + 1m counts as 1 (not 2).
      final ackedAtView = Alert(
        id: 'acked-prev',
        childId: 'c1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Old acked',
        body: 'Acked',
        createdAt: t0.subtract(const Duration(hours: 1)),
        lastActivityAt: t0.subtract(const Duration(hours: 1)),
        acknowledged: true,
        attemptCount: 1,
      );
      final nReopen = AlertsSeenNotifier();
      await nReopen.markFeedViewed(
        [ackedAtView, ...seen50.take(19)],
        unackedTotalSnapshot: 50,
        unackedItemsSnapshot: seen50,
      );
      expect(nReopen.state.seenVersions.containsKey('acked-prev'), isFalse);
      final reopened = Alert(
        id: 'acked-prev',
        childId: 'c1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Reopened',
        body: 'Attempt 2',
        createdAt: ackedAtView.createdAt,
        lastActivityAt: t0.add(const Duration(minutes: 1)),
        acknowledged: false,
        attemptCount: 2,
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 51,
            items: [reopened, ...seen50.take(49)],
          ),
          nReopen.state,
        ),
        1,
      );

      // Missing timestamps (lastActivityAt == null): still avoids 50->51 double count and handles mixed case.
      final noTs50 = [
        for (var i = 0; i < 50; i++)
          Alert(id: 'nts-$i', childId: 'c1', severity: 'warning', category: 'tamper', title: 'A$i', body: 'B$i'),
      ];
      final nNoTs = AlertsSeenNotifier();
      await nNoTs.markFeedViewed(noTs50.take(20), unackedTotalSnapshot: 50, unackedItemsSnapshot: noTs50);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 51,
            items: [
              const Alert(id: 'nts-new', childId: 'c1', severity: 'warning', category: 'tamper', title: 'N', body: 'N'),
              ...noTs50.take(49),
            ],
          ),
          nNoTs.state,
        ),
        1,
      );

      // Legacy persisted JSON (only v/b/s, no cursor or floor fields) restores and avoids 50->51 double count.
      final legacyState = AlertsSeenState.fromJson({
        'v': true,
        'b': 50,
        's': {for (var i = 0; i < 50; i++) 'leg-$i': 1},
      });
      final legacyPage = makeUnackedPage(49, prefix: 'leg', latestAt: t0);
      final legNew = Alert(
        id: 'leg-new',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Leg new',
        body: 'New',
        createdAt: t0.add(const Duration(minutes: 1)),
        lastActivityAt: t0.add(const Duration(minutes: 1)),
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 51, items: [legNew, ...legacyPage]),
          legacyState,
        ),
        1,
      );
    });

    test('#1971 floor tie, unfiltered partial clear, and page-1 limit vs Undo & higher attempt', () async {
      final t0 = DateTime.utc(2026, 12, 17, 21, 0);
      final all110 = makeUnackedPage(110, prefix: 'ft', latestAt: t0);
      final first50 = all110.take(50).toList();
      final notifier110 = AlertsSeenNotifier();
      await notifier110.markFeedViewed(
        first50.take(20),
        unackedTotalSnapshot: 110,
        unackedItemsSnapshot: first50,
      );

      // An old off-page row that ties the 50th row's time was still below the feed page, so it is seen.
      final floorTieRow = Alert(
        id: 'ft-50-tie',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Floor tie',
        body: 'Tie',
        createdAt: first50.last.lastActivityAt,
        lastActivityAt: first50.last.lastActivityAt,
      );
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(
            total: 109,
            items: [...all110.sublist(1, 50), floorTieRow],
          ),
          notifier110.state,
        ),
        0,
      );

      // Unfiltered page fullness under local marks: baseline=1 (cursor=t0), 10 new (>t0) + 40 old (<=t0)
      // on page 1 + 5 old (<=t0) off-page (total=55). Clearing all 40 old rows must still yield 10, not 14.
      // Mutant: stripping clearedIds before checking pageFull yields 14.
      final partialState = AlertsSeenState(
        hasViewedFeed: true,
        seenUnackedBaseline: 1,
        seenVersions: {'old-seen-0': 1},
        seenActivityCursor: t0,
      );
      final tenNew = makeUnackedPage(10, prefix: 'pn', latestAt: t0.add(const Duration(minutes: 10)));
      final fortyOld = makeUnackedPage(40, prefix: 'po', latestAt: t0.subtract(const Duration(minutes: 1)));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 55, items: [...tenNew, ...fortyOld]),
          partialState,
          clearedIds: {for (final a in fortyOld) a.id},
        ),
        10,
      );

      // Codex boundary + Undo/higher-attempt preservation:
      // 50 seen, 60 newer arrive (total=110), parent locally marks all 60 read via AlertsBulkNotifier.
      // Non-SOS sequence (10 -> 11 -> 12 -> 11) + literal SOS sequence (11 -> 12 -> 13 -> 12),
      // plus 50-arrival exact-count controls (0 -> 1 -> 2 -> 1 non-SOS, 1 -> 2 -> 3 -> 2 open SOS),
      // recomputing clearedIds after every step and keeping bumped rows ordered before older SOS rows.
      final seen50 = makeUnackedPage(50, prefix: 'bk', latestAt: t0);
      final nSeen = AlertsSeenNotifier();
      await nSeen.markFeedViewed(seen50.take(20), unackedTotalSnapshot: 50, unackedItemsSnapshot: seen50);

      Set<String> clearedOnPage(List<Alert> pageItems, AlertsBulkState bulkState) => {
            for (final a in pageItems)
              if (bulkState.isCleared(a)) a.id,
          };

      final newer60 = makeUnackedPage(60, prefix: 'bn', latestAt: t0.add(const Duration(minutes: 60)));
      final bulkNonSos = AlertsBulkNotifier();
      await bulkNonSos.markRead(newer60);
      final nonSosPage1 = newer60.take(50).toList();
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: nonSosPage1),
          nSeen.state,
          clearedIds: clearedOnPage(nonSosPage1, bulkNonSos.state),
        ),
        10,
      );
      await bulkNonSos.restoreRead(['bn-0']);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: nonSosPage1),
          nSeen.state,
          clearedIds: clearedOnPage(nonSosPage1, bulkNonSos.state),
        ),
        11,
      );
      final bumpedNonSos1 = Alert(
        id: 'bn-1',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Bumped',
        body: 'Attempt 2',
        createdAt: newer60[1].createdAt,
        lastActivityAt: t0.add(const Duration(minutes: 62)),
        attemptCount: 2,
      );
      final bumpedNonSosPage1 = [bumpedNonSos1, newer60[0], ...newer60.sublist(2, 50)];
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: bumpedNonSosPage1),
          nSeen.state,
          clearedIds: clearedOnPage(bumpedNonSosPage1, bulkNonSos.state),
        ),
        12,
      );
      await bulkNonSos.markRead([bumpedNonSos1]);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: bumpedNonSosPage1),
          nSeen.state,
          clearedIds: clearedOnPage(bumpedNonSosPage1, bulkNonSos.state),
        ),
        11,
      );

      // 50-arrival non-SOS exact-count control (50 seen + 50 newer = 100 total, 0 off-page overflow): 0 -> 1 -> 2 -> 1.
      final newer50 = makeUnackedPage(50, prefix: 'c50', latestAt: t0.add(const Duration(minutes: 50)));
      final bulk50 = AlertsBulkNotifier();
      await bulk50.markRead(newer50);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: newer50),
          nSeen.state,
          clearedIds: clearedOnPage(newer50, bulk50.state),
        ),
        0,
      );
      await bulk50.restoreRead(['c50-0']);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: newer50),
          nSeen.state,
          clearedIds: clearedOnPage(newer50, bulk50.state),
        ),
        1,
      );
      final bumped50_1 = Alert(
        id: 'c50-1',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Bumped 50',
        body: 'Attempt 2',
        createdAt: newer50[1].createdAt,
        lastActivityAt: t0.add(const Duration(minutes: 51)),
        attemptCount: 2,
      );
      final bumped50Page = [bumped50_1, newer50[0], ...newer50.sublist(2, 50)];
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: bumped50Page),
          nSeen.state,
          clearedIds: clearedOnPage(bumped50Page, bulk50.state),
        ),
        2,
      );
      await bulk50.markRead([bumped50_1]);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: bumped50Page),
          nSeen.state,
          clearedIds: clearedOnPage(bumped50Page, bulk50.state),
        ),
        1,
      );

      // 50-arrival open-SOS control (1 SOS + 49 newer non-SOS = 100 total): 1 -> 2 -> 3 -> 2.
      final sos50Top = Alert(
        id: 'c50-sos',
        childId: 'c1',
        severity: 'critical',
        category: 'sos',
        title: 'SOS 50',
        body: 'Help',
        createdAt: t0.add(const Duration(minutes: 50)),
        lastActivityAt: t0.add(const Duration(minutes: 50)),
      );
      final sos50Page = [sos50Top, ...newer50.take(49)];
      final bulkSos50 = AlertsBulkNotifier();
      await bulkSos50.markRead(sos50Page);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: sos50Page),
          nSeen.state,
          clearedIds: clearedOnPage(sos50Page, bulkSos50.state),
        ),
        1,
      );
      await bulkSos50.restoreRead(['c50-0']);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: sos50Page),
          nSeen.state,
          clearedIds: clearedOnPage(sos50Page, bulkSos50.state),
        ),
        2,
      );
      final bumpedSos50_1 = Alert(
        id: 'c50-1',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Bumped over SOS 50',
        body: 'Attempt 2',
        createdAt: newer50[1].createdAt,
        lastActivityAt: t0.add(const Duration(minutes: 51)),
        attemptCount: 2,
      );
      final bumpedSos50Page = [bumpedSos50_1, sos50Top, newer50[0], ...newer50.sublist(2, 49)];
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: bumpedSos50Page),
          nSeen.state,
          clearedIds: clearedOnPage(bumpedSos50Page, bulkSos50.state),
        ),
        3,
      );
      await bulkSos50.markRead([bumpedSos50_1]);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 100, items: bumpedSos50Page),
          nSeen.state,
          clearedIds: clearedOnPage(bumpedSos50Page, bulkSos50.state),
        ),
        2,
      );

      // 60-arrival SOS case with sosTop counted among the 60 newer rows (50 + 60 = 110 total): 11 -> 12 -> 13 -> 12.
      final sosTop = Alert(
        id: 'bn-sos-top',
        childId: 'c1',
        severity: 'critical',
        category: 'sos',
        title: 'SOS',
        body: 'Help',
        createdAt: t0.add(const Duration(minutes: 61)),
        lastActivityAt: t0.add(const Duration(minutes: 61)),
      );
      final all60WithSos = [sosTop, ...newer60.take(59)];
      final withSosPage1 = all60WithSos.take(50).toList();
      final bulkSos60 = AlertsBulkNotifier();
      await bulkSos60.markRead(all60WithSos);
      final clearedWithSos = clearedOnPage(withSosPage1, bulkSos60.state);
      expect(clearedWithSos.contains('bn-sos-top'), isFalse);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: withSosPage1),
          nSeen.state,
          clearedIds: clearedWithSos,
        ),
        11,
      );

      await bulkSos60.restoreRead(['bn-0']);
      expect(bulkSos60.state.isCleared(newer60.first), isFalse);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: withSosPage1),
          nSeen.state,
          clearedIds: clearedOnPage(withSosPage1, bulkSos60.state),
        ),
        12,
      );

      final bumpedBn1 = Alert(
        id: 'bn-1',
        childId: 'c1',
        severity: 'warning',
        category: 'tamper',
        title: 'Bumped',
        body: 'Attempt 2',
        createdAt: newer60[1].createdAt,
        lastActivityAt: t0.add(const Duration(minutes: 62)),
        attemptCount: 2,
      );
      expect(bulkSos60.state.isCleared(bumpedBn1), isFalse);
      final bumpedPage = [bumpedBn1, sosTop, newer60[0], ...newer60.sublist(2, 49)];
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: bumpedPage),
          nSeen.state,
          clearedIds: clearedOnPage(bumpedPage, bulkSos60.state),
        ),
        13,
      );
      await bulkSos60.markRead([bumpedBn1]);
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 110, items: bumpedPage),
          nSeen.state,
          clearedIds: clearedOnPage(bumpedPage, bulkSos60.state),
        ),
        12,
      );

      // markAlertOpened preserves seenActivityCursor and feedFloor through row-51 external-ack shift.
      final socialFirst50 = [
        Alert(
          id: 'soc-0',
          childId: 'c1',
          severity: 'warning',
          category: 'social_concern',
          title: 'Social alert',
          body: 'Message',
          createdAt: t0,
          lastActivityAt: t0,
          metadata: const {'flaggedCount': 2},
          attemptCount: 1,
        ),
        ...all110.sublist(1, 50),
      ];
      final nSocial = AlertsSeenNotifier();
      await nSocial.markFeedViewed(
        socialFirst50.take(20),
        unackedTotalSnapshot: 110,
        unackedItemsSnapshot: socialFirst50,
      );
      await nSocial.markAlertOpened(socialFirst50.first);
      expect(nSocial.state.seenActivityCursor, t0);
      expect(nSocial.state.feedFloor, (
        activity: socialFirst50[19].lastActivityAt!.microsecondsSinceEpoch,
        id: socialFirst50[19].id,
      ));
      expect(
        computeUnseenAlertCount(
          UnacknowledgedAlertsSummary(total: 109, items: all110.sublist(1, 51)),
          nSocial.state,
        ),
        0,
      );
    });
  });
}
