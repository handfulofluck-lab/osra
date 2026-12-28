import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/session_token_store.dart';
import 'package:familyshield_parent/features/alerts/alerts_overflow_menu.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/alerts_bulk_provider.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';

import 'fake_api_client.dart';

Map<String, dynamic> _familyJson() => {
      'family': {'id': 'fam-1', 'name': 'QA Family', 'region': 'US'},
      'parent': {
        'id': 'par-1',
        'email': 'qa@osratech.com',
        'displayName': 'QA Parent',
        'role': 'owner',
      },
      'children': [
        {'id': 'child-1', 'displayName': 'Layla'},
        {'id': 'child-2', 'displayName': 'Omar'},
      ],
      'devices': <dynamic>[],
    };

Map<String, dynamic> _alert({
  required String id,
  String childId = 'child-1',
  String severity = 'warning',
  String category = 'tamper',
  String title = 'Tamper alert',
  bool acknowledged = false,
  int attemptCount = 1,
  String createdAt = '2026-11-27T09:00:00Z',
  Map<String, dynamic> metadata = const {},
}) =>
    {
      'id': id,
      'childId': childId,
      'severity': severity,
      'category': category,
      'title': title,
      'body': '',
      'metadata': metadata,
      'createdAt': createdAt,
      'acknowledged': acknowledged,
      'attemptCount': attemptCount,
    };

Map<String, dynamic> _feed(List<Map<String, dynamic>> items) => {
      'items': items,
      'meta': {'total': items.length, 'page': 1, 'limit': 20},
    };

/// A fake that answers `GET /v1/alerts` from a mutable server list, so a test can add an alert
/// while the feed is open. `ack=false` answers the unacknowledged summary the bell reads.
Map<String, FakeRoute> _alertRoutes(List<Map<String, dynamic>> serverAlerts) => {
      'GET /v1/alerts': (req) {
        if (req.query['ack'] == 'false') {
          final unacked = [
            for (final alert in serverAlerts)
              if (alert['acknowledged'] != true) alert,
          ];
          return {
            'items': unacked,
            'meta': {'total': unacked.length, 'page': 1, 'limit': 50},
          };
        }
        return _feed(List<Map<String, dynamic>>.from(serverAlerts));
      },
    };

Widget _p14Harness(FakeApiClient api, {Locale locale = const Locale('en')}) {
  return ProviderScope(
    key: UniqueKey(),
    overrides: [apiClientProvider.overrideWithValue(api)],
    child: MaterialApp(
      locale: locale,
      theme: AppTheme.light,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const AlertsP14Screen(liveRefreshInterval: Duration.zero),
    ),
  );
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('alerts-overflow-menu')));
  await tester.pumpAndSettle();
}

Future<void> _closeMenu(WidgetTester tester) async {
  await tester.tapAt(const Offset(8, 8));
  await tester.pumpAndSettle();
}

bool _menuItemEnabled(WidgetTester tester, String key) => tester
    .widget<PopupMenuItem<AlertsMenuAction>>(find.byKey(ValueKey(key)))
    .enabled;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final effectsProvider =
      Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

  // Mutant: skipping the child name in the labels, or marking a pending request read, fails.
  testWidgets('the ⋮ menu names the selected child and leaves requests to their own buttons',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes([
        _alert(id: 'a-tamper', severity: 'critical', createdAt: '2026-11-27T09:10:00Z'),
        _alert(
          id: 'r-access',
          severity: 'info',
          category: 'app_blocked',
          title: 'Access requested',
          createdAt: '2026-11-27T09:20:00Z',
          metadata: {
            'requestType': 'access',
            'packageId': 'com.roblox.client',
            'appName': 'Roblox',
          },
        ),
      ]),
    });

    await tester.pumpWidget(_p14Harness(api));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('alerts-overflow-menu')), findsOneWidget);
    await _openMenu(tester);
    expect(find.text('Mark all as read'), findsOneWidget);
    expect(find.text('Dismiss all'), findsNothing);

    await _closeMenu(tester);

    // Selecting a child chip scopes the action to that child.
    await tester.tap(find.byKey(const ValueKey('p14-child-child-1')));
    await tester.pumpAndSettle();
    await _openMenu(tester);
    expect(find.textContaining('Mark all as read for'), findsOneWidget);
    expect(find.textContaining('Dismiss all for'), findsNothing);
    expect(find.textContaining('Layla'), findsWidgets);

    // The request still waits for a decision; only the alert is marked.
    await tester.tap(find.byKey(const ValueKey('alerts-menu-mark-all-read')));
    await tester.pumpAndSettle();
    expect(find.text('1 alert marked as read'), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('p14-needs-you-count'))).data, '1');
    expect(find.byKey(const ValueKey('p14-row-r-access')), findsOneWidget);
  });

  // Mutant: enabling "Mark all as read" with nothing unread fails the
  // enabled=false assertions.
  testWidgets('Mark all as read greys out when nothing is unread',
      (tester) async {
    final readApi = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes([
        _alert(id: 'a-read', severity: 'critical', acknowledged: true),
      ]),
    });

    await tester.pumpWidget(_p14Harness(readApi));
    await tester.pumpAndSettle();

    await _openMenu(tester);
    expect(_menuItemEnabled(tester, 'alerts-menu-mark-all-read'), isFalse);
    await _closeMenu(tester);

    final emptyApi = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes(const []),
    });

    await tester.pumpWidget(_p14Harness(emptyApi));
    await tester.pumpAndSettle();

    await _openMenu(tester);
    expect(_menuItemEnabled(tester, 'alerts-menu-mark-all-read'), isFalse);
  });

  // Mutant: counting locally read rows under "Needs you" leaves the count
  // visible after Mark all as read, even though the rows stay in the feed.
  testWidgets('local read marks clear the "Needs you" count and keep rows',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes([_alert(id: 'warning-item')]),
    });
    await tester.pumpWidget(_p14Harness(api));
    await tester.pumpAndSettle();

    final badge = find.byKey(const ValueKey('p14-needs-you-count'));
    expect(badge, findsOneWidget);
    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('alerts-menu-mark-all-read')));
    await tester.pumpAndSettle();

    expect(badge, findsNothing);
    expect(find.byKey(const ValueKey('p14-row-warning-item')), findsOneWidget);
    expect(api.calls('POST', '/v1/alerts/warning-item/ack'), isEmpty);
  });

  // Mutant: dropping the read mark from `alertsBadgeCountProvider` (or not restoring it on Undo)
  // leaves the bell at 1 / 0 respectively and fails the counts.
  testWidgets('Mark all as read clears the bell and Undo rings it again', (tester) async {
    final serverAlerts = <Map<String, dynamic>>[
      _alert(id: 'a1', severity: 'warning', createdAt: '2026-11-27T08:00:00Z'),
      _alert(
        id: 'a2',
        severity: 'critical',
        category: 'sos',
        createdAt: '2026-11-27T08:30:00Z',
      ),
    ];

    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes(serverAlerts),
    });

    await tester.pumpWidget(_p14Harness(api));
    await tester.pumpAndSettle();

    final container =
        ProviderScope.containerOf(tester.element(find.byType(AlertsP14Screen)));
    // Opening the feed marks what it shows as seen (#936), so the bell starts clear.
    expect(container.read(alertsBadgeCountProvider).valueOrNull, 0);
    expect(find.byKey(const ValueKey('p14-unread-dot-a1')), findsOneWidget);

    // A new alert arrives while the feed is open: the bell goes to 1 and the row arrives.
    serverAlerts.insert(
      0,
      _alert(
        id: 'a3',
        severity: 'critical',
        category: 'sos',
        createdAt: '2026-11-27T09:30:00Z',
      ),
    );
    applyRealtimeMessage(container.read(effectsProvider), {
      'type': 'alert',
      'payload': {'id': 'a3', 'acknowledged': false, 'attemptCount': 1},
    });
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();

    expect(container.read(alertsBadgeCountProvider).valueOrNull, 1);
    expect(find.byKey(const ValueKey('p14-row-a3')), findsOneWidget);
    expect(find.byKey(const ValueKey('p14-unread-dot-a3')), findsOneWidget);

    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('alerts-menu-mark-all-read')));
    await tester.pumpAndSettle();

    expect(find.text('3 alerts marked as read'), findsOneWidget);
    // #1317 review (Codex): the open SOS alert a3 is not cleared by the bulk read mark; #936's
    // feed-open behaviour is unchanged, and this rule is about the marks only.
    expect(container.read(alertsBadgeCountProvider).valueOrNull, 1);
    expect(find.byKey(const ValueKey('p14-unread-dot-a3')), findsNothing);
    expect(find.byKey(const ValueKey('p14-row-a3')), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();

    expect(container.read(alertsBadgeCountProvider).valueOrNull, 1);
    expect(find.byKey(const ValueKey('p14-unread-dot-a3')), findsOneWidget);
  });

  // Mutant: ignoring historic dismissal marks resurfaces the ordinary alert,
  // and applying them to unresolved SOS hides an urgent alert.
  testWidgets('past dismissals stay stored and an open SOS remains visible',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      kAlertsBulkStateKey: '{"d":{"a-tamper":1,"a-sos":1}}',
    });
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes([
        _alert(
          id: 'a-sos',
          severity: 'critical',
          category: 'sos',
          createdAt: '2026-11-27T09:10:00Z',
        ),
        _alert(id: 'a-tamper', createdAt: '2026-11-27T08:00:00Z'),
      ]),
    });

    await tester.pumpWidget(_p14Harness(api));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('p14-row-a-tamper')), findsNothing);
    expect(find.byKey(const ValueKey('p14-row-a-sos')), findsOneWidget);
  });

  // Mutant: the legacy feed (the tab the P-07 shell renders) losing the menu, or consuming a
  // pinned decision card, fails these finders.
  testWidgets('the legacy AlertsScreen carries the same menu and keeps pending requests',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes([
        _alert(id: 'a-tamper', createdAt: '2026-11-27T09:00:00Z'),
        _alert(
          id: 'r-access',
          severity: 'info',
          category: 'app_blocked',
          title: 'Access requested',
          createdAt: '2026-11-27T08:30:00Z',
          metadata: {
            'requestType': 'access',
            'packageId': 'com.roblox.client',
            'appName': 'Roblox',
          },
        ),
      ]),
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AlertsScreen(liveRefreshInterval: Duration.zero),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('alerts-overflow-menu')), findsOneWidget);
    await _openMenu(tester);
    expect(find.text('Mark all as read'), findsOneWidget);
    expect(find.text('Dismiss all'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('alerts-menu-mark-all-read')));
    await tester.pumpAndSettle();

    // The pending request stays pending and reading an alert leaves its row.
    expect(find.text('1 alert marked as read'), findsOneWidget);
    expect(
      tester.widget<SnackBar>(find.byType(SnackBar)).duration,
      const Duration(seconds: 6),
    );
    expect(find.byKey(const ValueKey('a-tamper')), findsOneWidget);
    expect(find.byKey(const ValueKey('r-access')), findsOneWidget);
  });

  // #1317 review (Codex): the same rule on the legacy layout — reading an open SOS marks it read but
  // does not clear it from the bell, while an ordinary alert is cleared.
  testWidgets('the legacy feed reads an open SOS without clearing it from the bell',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(familyMe: _familyJson()),
      ..._alertRoutes([
        _alert(id: 'l-tamper', createdAt: '2026-11-27T09:00:00Z'),
        _alert(
          id: 'l-sos',
          severity: 'critical',
          category: 'sos',
          createdAt: '2026-11-27T09:30:00Z',
        ),
      ]),
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [apiClientProvider.overrideWithValue(api)],
        child: MaterialApp(
          locale: const Locale('en'),
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const AlertsScreen(liveRefreshInterval: Duration.zero),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await _openMenu(tester);
    await tester.tap(find.byKey(const ValueKey('alerts-menu-mark-all-read')));
    await tester.pumpAndSettle();

    final container =
        ProviderScope.containerOf(tester.element(find.byType(AlertsScreen)));
    final sos = Alert.fromJson(
      _alert(id: 'l-sos', severity: 'critical', category: 'sos'),
    );
    final tamper = Alert.fromJson(_alert(id: 'l-tamper'));

    expect(find.text('2 alerts marked as read'), findsOneWidget);
    expect(container.read(alertsBulkProvider).isRead(sos), isTrue);
    expect(container.read(alertsBulkProvider).isCleared(sos), isFalse,
        reason: 'a bulk read or dismiss never clears an open SOS from the bell');
    expect(container.read(alertsBulkProvider).isCleared(tamper), isTrue);
    expect(find.byKey(const ValueKey('l-sos')), findsOneWidget);
  });

  test('read and dismissed marks survive a reload and skip an open SOS', () async {
    final notifier = AlertsBulkNotifier();
    final tamper = Alert.fromJson(_alert(id: 'a1'));
    final sos = Alert.fromJson(
      _alert(id: 'a2', severity: 'critical', category: 'sos'),
    );

    await notifier.markRead([tamper]);
    await notifier.dismiss([tamper, sos]);

    final reloaded = AlertsBulkNotifier();
    await reloaded.load();
    expect(reloaded.state.isRead(tamper), isTrue);
    expect(reloaded.state.isDismissed(tamper), isTrue);
    // An open SOS is never dismissed and never leaves the feed.
    expect(reloaded.state.isDismissed(sos), isFalse);
    expect(reloaded.state.visibleAlerts([tamper, sos]), [sos]);
  });

  test('an old bulk-state write cannot recreate state after a generation change', () async {
    final store = SessionTokenStore();
    final started = Completer<void>();
    final preferences = Completer<SharedPreferences>();
    final notifier = AlertsBulkNotifier(
      tokenStore: store,
      preferencesLoader: () {
        if (!started.isCompleted) started.complete();
        return preferences.future;
      },
    );
    final pending = notifier.markRead([Alert.fromJson(_alert(id: 'account-a-alert'))]);
    await started.future;
    store.advanceGeneration();
    final prefs = await SharedPreferences.getInstance();
    preferences.complete(prefs);
    await pending;
    await notifier.markRead([Alert.fromJson(_alert(id: 'late-account-a-alert'))]);
    expect(prefs.getString(kAlertsBulkStateKey), isNull);
  });

  test('a newer attempt on a grouped row comes back after it was read and dismissed',
      () async {
    final notifier = AlertsBulkNotifier();
    final first = Alert.fromJson(_alert(id: 'a1', attemptCount: 1));
    await notifier.markRead([first]);
    await notifier.dismiss([first]);

    final bumped = Alert.fromJson(_alert(id: 'a1', attemptCount: 3));
    expect(notifier.state.isRead(bumped), isFalse);
    expect(notifier.state.isDismissed(bumped), isFalse);
    expect(notifier.state.visibleAlerts([bumped]), [bumped]);
  });

  test('a read open SOS is not cleared by the bulk marks, and a read acknowledged SOS is',
      () async {
    final notifier = AlertsBulkNotifier();
    final openSos = Alert.fromJson(
      _alert(id: 'a-sos', severity: 'critical', category: 'sos'),
    );
    final ackedSos = Alert.fromJson(
      _alert(id: 'a-sos-2', severity: 'critical', category: 'sos', acknowledged: true),
    );
    final tamper = Alert.fromJson(_alert(id: 'a1'));

    await notifier.markRead([openSos, ackedSos, tamper]);

    // #1317 review (Codex): reading does not clear an open SOS from the bell — the bell is where an
    // unresolved emergency stays counted until the API records it acknowledged.
    expect(notifier.state.isRead(openSos), isTrue);
    expect(notifier.state.isCleared(openSos), isFalse);
    expect(notifier.state.isCleared(ackedSos), isTrue);
    expect(notifier.state.isCleared(tamper), isTrue);
  });

  test('cleared ids come off the bell summary', () {
    final summary = UnacknowledgedAlertsSummary(
      total: 2,
      items: [
        Alert.fromJson(_alert(id: 'a1')),
        Alert.fromJson(_alert(id: 'a2')),
      ],
    );
    const seen = AlertsSeenState(hasViewedFeed: true, seenUnackedBaseline: 2);

    expect(computeUnseenAlertCount(summary, seen), 2);
    expect(
      computeUnseenAlertCount(summary, seen, clearedIds: {'a1', 'a2'}),
      0,
    );
    expect(computeUnseenAlertCount(summary, seen, clearedIds: {'a1'}), 1);
  });
}
