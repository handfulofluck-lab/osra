import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/bounded_refetch.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

final _effectsProvider =
    Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

Map<String, dynamic> _socialAlertJson({
  required String id,
  required String childId,
  String category = 'social_concern',
  required List<String> sourceEventIds,
  required String latestEventId,
  required int flaggedCount,
  required String? flaggedDirection,
  required String lastActivityAt,
  String? updatedAt,
  String title = 'Concerning message',
}) =>
    {
      'id': id,
      'childId': childId,
      'deviceId': 'dev-1',
      'severity': 'warning',
      'category': category,
      'title': title,
      'body': '',
      'createdAt': '2026-12-17T08:00:00.000Z',
      'updatedAt': updatedAt ?? lastActivityAt,
      'lastActivityAt': lastActivityAt,
      'acknowledged': false,
      'attemptCount': flaggedCount,
      'metadata': {
        'app': 'whatsapp',
        'contact': 'Jay',
        'concernTypes': ['cyberbullying'],
        'bodyKey': 'alertBodySocialConcern',
        'primarySocialEventId': sourceEventIds.first,
        'latestSourceEventId': latestEventId,
        'sourceEventIds': sourceEventIds,
        'flaggedCount': flaggedCount,
        'socialMessageCount': flaggedCount,
        'latestAt': lastActivityAt,
        'flaggedDirection': flaggedDirection,
      },
    };

Map<String, dynamic> _realtimeAlertFrame(Map<String, dynamic> alertJson) => {
      'type': 'alert',
      'payload': {
        ...alertJson,
        'updated': true,
      },
    };

class _MembershipFixture {
  late Map<String, dynamic> serverAlert = _socialAlertJson(
    id: 'alert-1',
    childId: 'child-1',
    sourceEventIds: const ['ev-1'],
    latestEventId: 'ev-1',
    flaggedCount: 1,
    flaggedDirection: 'outbound',
    lastActivityAt: '2026-12-17T08:00:00.000Z',
  );

  bool failAlertsLookup = false;
  Completer<Object?>? heldAlertsResponse;
  int ackCalls = 0;

  late final FakeApiClient api = FakeApiClient({
    ...standardRoutes(
      familyMe: {
        ...familyMeTwoChildren(),
        'children': [
          {
            'id': 'child-1',
            'familyId': 'fam-1',
            'displayName': 'Alex',
            'birthDate': '2014-06-15',
          },
        ],
        'devices': [
          {
            'id': 'dev-1',
            'childId': 'child-1',
            'platform': 'android',
            'model': 'Galaxy S23',
            'status': 'online',
          },
        ],
      },
    ),
    'GET /v1/alerts': (_) {
      final pending = heldAlertsResponse;
      if (pending != null) {
        heldAlertsResponse = null;
        return FakeDeferred(pending.future);
      }
      if (failAlertsLookup) {
        return FakeHttpError(500, {'error': 'lookup_failed'});
      }
      return {
        'items': [serverAlert],
        'total': 1,
        'page': 1,
        'limit': 50,
      };
    },
    'GET /v1/social/events': (req) {
      final childId = req.query['childId'] as String?;
      final eventId = req.query['eventId'] as String?;
      final eventIds = req.query['eventIds'] as String?;
      final ev1 = {
        'id': 'ev-1',
        'childId': 'child-1',
        'app': 'whatsapp',
        'contact': 'Jay',
        'severity': 'warning',
        'concernTypes': ['cyberbullying'],
        'preview': 'Initial outbound excerpt',
        'createdAt': '2026-12-17T08:00:00.000Z',
        'flaggedDirection': 'outbound',
      };
      final ev2 = {
        'id': 'ev-2',
        'childId': 'child-1',
        'app': 'whatsapp',
        'contact': 'Jay',
        'severity': 'warning',
        'concernTypes': ['cyberbullying'],
        'preview': 'Later inbound excerpt',
        'createdAt': '2026-12-17T08:02:00.000Z',
        'flaggedDirection': 'inbound',
      };
      if (childId == 'child-1' && eventId == 'ev-1') {
        return {'items': [ev1]};
      }
      if (childId == 'child-1' && eventIds == 'ev-1,ev-2') {
        return {'items': [ev2, ev1]};
      }
      return {'items': <dynamic>[]};
    },
    'POST /v1/alerts/alert-1/ack': (_) {
      ackCalls++;
      return {'ok': true};
    },
  });

  List<Map<String, dynamic>> alertQueries() => [
        for (final req in api.calls('GET', '/v1/alerts'))
          Map<String, dynamic>.from(req.query),
      ];

  List<Map<String, dynamic>> socialQueries() => [
        for (final req in api.calls('GET', '/v1/social/events'))
          Map<String, dynamic>.from(req.query),
      ];
}

Widget _harness(FakeApiClient api) {
  return ProviderScope(
    overrides: [
      apiClientProvider.overrideWithValue(api),
      p15AlertDetailEnabledProvider.overrideWithValue(true),
    ],
    child: MaterialApp(
      locale: const Locale('en'),
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const Scaffold(body: SizedBox.shrink()),
    ),
  );
}

void _expectBoundBubble(
  WidgetTester tester, {
  required String messageText,
  required String expectedHeader,
  required bool insideGroupedSubMessages,
  required String phase,
}) {
  final msgFinder = find.text(messageText);
  expect(msgFinder, findsOneWidget, reason: '$phase: missing "$messageText"');
  final bubbleFinder = find.ancestor(
    of: msgFinder,
    matching: find.byKey(const ValueKey('socialContextFlagged')),
  );
  expect(bubbleFinder, findsOneWidget,
      reason: '$phase: "$messageText" must sit in one flagged bubble');
  final headerFinder = find.descendant(
    of: bubbleFinder,
    matching: find.byKey(const ValueKey('socialContextFlaggedHeader')),
  );
  expect(headerFinder, findsOneWidget,
      reason: '$phase: "$messageText" bubble must have one header');
  expect(
    tester.widget<Text>(headerFinder).data,
    expectedHeader,
    reason: '$phase: "$messageText" must carry "$expectedHeader"',
  );
  final inSubList = find.descendant(
    of: find.byKey(const ValueKey('p15GroupedSubMessagesList')),
    matching: msgFinder,
  );
  expect(
    inSubList,
    insideGroupedSubMessages ? findsOneWidget : findsNothing,
    reason: '$phase: "$messageText" grouped-list placement mismatch',
  );
}

void _expectOutboundSingleState(WidgetTester tester, String phase) {
  final sender =
      tester.widget<Text>(find.byKey(const ValueKey('p15Sender'))).data!;
  expect(sender, startsWith('Sent to '),
      reason: '$phase: outbound alert must show Sent to, got "$sender"');
  expect(sender, contains('Jay'));
  expect(find.text('If your child sent a hurtful message'), findsOneWidget);
  expect(find.text("A hurtful message in your child's chat"), findsNothing);
  expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsNothing);
  _expectBoundBubble(
    tester,
    messageText: 'Initial outbound excerpt',
    expectedHeader: 'Flagged message · Sent',
    insideGroupedSubMessages: false,
    phase: phase,
  );
  expect(find.text('Later inbound excerpt'), findsNothing);
}

void _expectMixedGroupedState(WidgetTester tester, String phase) {
  final sender =
      tester.widget<Text>(find.byKey(const ValueKey('p15Sender'))).data!;
  expect(sender, startsWith('Chat with '),
      reason: '$phase: mixed group must show neutral Chat with, got "$sender"');
  expect(sender, contains('Jay'));
  expect(sender, isNot(startsWith('Sent to ')));
  expect(sender, isNot(startsWith('From ')));
  expect(find.text("A hurtful message in your child's chat"), findsOneWidget);
  expect(find.text('If your child sent a hurtful message'), findsNothing);
  expect(find.text('If your child is being bullied online'), findsNothing);
  expect(find.byKey(const ValueKey('p15Action-helpBlock')), findsOneWidget);
  _expectBoundBubble(
    tester,
    messageText: 'Later inbound excerpt',
    expectedHeader: 'Flagged message · Received',
    insideGroupedSubMessages: false,
    phase: phase,
  );
  _expectBoundBubble(
    tester,
    messageText: 'Initial outbound excerpt',
    expectedHeader: 'Flagged message · Sent',
    insideGroupedSubMessages: true,
    phase: phase,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // Mutant: reverting alert_detail_screen.dart to short-circuit on `initialAlert != null`
  // for matching social alerts keeps `sourceEventIds: ['ev-1']`, leaving `'Sent to Jay'`
  // and hiding `p15Action-helpBlock` after the opposite-direction event joins the group.
  testWidgets(
      '#1708 in-app open social detail updates to neutral mixed group when an inbound event joins on refresh',
      (tester) async {
    tester.view.physicalSize = const Size(390, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final fixture = _MembershipFixture();
    final initialOutbound = Alert.fromJson(fixture.serverAlert);

    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container =
        ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => AlertDetailScreen(
          alertId: initialOutbound.id,
          initialAlert: initialOutbound,
          nowProvider: () => DateTime.utc(2026, 12, 17, 8, 5),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    _expectOutboundSingleState(tester, 'in-app initial open');
    final initialAlertReads = fixture.alertQueries().length;
    expect(fixture.ackCalls, 0);

    // Server appends opposite-direction ev-2 into the same alert and broadcasts WS alert.
    fixture.serverAlert = _socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: const ['ev-1', 'ev-2'],
      latestEventId: 'ev-2',
      flaggedCount: 2,
      flaggedDirection: null,
      lastActivityAt: '2026-12-17T08:02:00.000Z',
    );
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _realtimeAlertFrame(fixture.serverAlert),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(
      fixture.alertQueries().length,
      greaterThan(initialAlertReads),
      reason: 'realtime alert update must trigger a new lookup revision',
    );
    final groupedReads = fixture
        .socialQueries()
        .where((q) =>
            q['childId'] == 'child-1' &&
            q['eventIds'] == 'ev-1,ev-2' &&
            q['limit'] == 2 &&
            q['eventId'] == null)
        .toList();
    expect(
      groupedReads.length,
      1,
      reason: 'new membership must fire one exact grouped read; '
          'queries=${fixture.socialQueries()}',
    );
    _expectMixedGroupedState(tester, 'in-app after mixed refresh');
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  testWidgets(
      '#1708 deep-link control (initialAlert == null) also transitions to neutral mixed group on refresh',
      (tester) async {
    tester.view.physicalSize = const Size(390, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final fixture = _MembershipFixture();
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container =
        ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => AlertDetailScreen(
          alertId: 'alert-1',
          nowProvider: () => DateTime.utc(2026, 12, 17, 8, 5),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    _expectOutboundSingleState(tester, 'deep-link initial open');
    final initialAlertReads = fixture.alertQueries().length;

    fixture.serverAlert = _socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: const ['ev-1', 'ev-2'],
      latestEventId: 'ev-2',
      flaggedCount: 2,
      flaggedDirection: null,
      lastActivityAt: '2026-12-17T08:02:00.000Z',
    );
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _realtimeAlertFrame(fixture.serverAlert),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(fixture.alertQueries().length, greaterThan(initialAlertReads));
    final groupedReads = fixture
        .socialQueries()
        .where((q) =>
            q['childId'] == 'child-1' &&
            q['eventIds'] == 'ev-1,ev-2' &&
            q['limit'] == 2)
        .toList();
    expect(groupedReads.length, 1);
    _expectMixedGroupedState(tester, 'deep-link after mixed refresh');
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  testWidgets(
      '#1708 in-app social detail rejects mismatched child/older replies and retains newer mixed alert across held/failed reloads',
      (tester) async {
    tester.view.physicalSize = const Size(390, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final fixture = _MembershipFixture();
    final initialOutbound = Alert.fromJson(fixture.serverAlert);

    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container =
        ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => AlertDetailScreen(
          alertId: initialOutbound.id,
          initialAlert: initialOutbound,
          nowProvider: () => DateTime.utc(2026, 12, 17, 8, 5),
        ),
      ),
    );
    await tester.pumpAndSettle();
    _expectOutboundSingleState(tester, 'guards initial');

    // Step 1: advance to v2 mixed group.
    final v2Alert = _socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: const ['ev-1', 'ev-2'],
      latestEventId: 'ev-2',
      flaggedCount: 2,
      flaggedDirection: null,
      lastActivityAt: '2026-12-17T08:02:00.000Z',
    );
    fixture.serverAlert = v2Alert;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _realtimeAlertFrame(v2Alert),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    _expectMixedGroupedState(tester, 'guards v2 adopted');

    // Step 2: mismatched childId on subsequent refresh must be rejected.
    fixture.serverAlert = _socialAlertJson(
      id: 'alert-1',
      childId: 'child-other',
      sourceEventIds: const ['ev-1'],
      latestEventId: 'ev-1',
      flaggedCount: 3,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:03:00.000Z',
    );
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _realtimeAlertFrame(v2Alert),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    _expectMixedGroupedState(tester, 'after mismatched childId reply');

    // Step 3: older reply (fewer sourceEventIds / lower flaggedCount / earlier timestamp) must be rejected.
    fixture.serverAlert = _socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: const ['ev-1'],
      latestEventId: 'ev-1',
      flaggedCount: 1,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:00:00.000Z',
    );
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _realtimeAlertFrame(v2Alert),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    _expectMixedGroupedState(tester, 'after older v1 reply');

    // Step 4: another refresh that is held in loading and then fails (HTTP 500) must NOT regress to initialAlert.
    final held = Completer<Object?>();
    fixture.heldAlertsResponse = held;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _realtimeAlertFrame(v2Alert),
    );
    await tester.pump();
    _expectMixedGroupedState(tester, 'while subsequent reload is held');

    held.complete(FakeHttpError(500, {'error': 'temporary_outage'}));
    await tester.pumpAndSettle();
    _expectMixedGroupedState(tester, 'after subsequent reload fails 500');

    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  testWidgets(
      '#1708 unrelated category opened with initialAlert keeps its initial snapshot untouched',
      (tester) async {
    final unrelatedInitial = Alert(
      id: 'alert-web-1',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'warning',
      category: 'web_threat',
      title: 'Blocked website',
      body: 'Original body line',
      metadata: const {'domain': 'original-example.test'},
      createdAt: DateTime.utc(2026, 12, 17, 8, 0),
    );
    final api = FakeApiClient({
      ...standardRoutes(),
      'GET /v1/alerts': (_) => {
            'items': [
              {
                'id': 'alert-web-1',
                'childId': 'child-1',
                'deviceId': 'dev-1',
                'severity': 'warning',
                'category': 'web_threat',
                'title': 'Blocked website',
                'body': 'Replaced remote body line',
                'metadata': {'domain': 'replaced-example.test'},
                'createdAt': '2026-12-17T08:00:00.000Z',
                'acknowledged': false,
              },
            ],
            'total': 1,
            'page': 1,
            'limit': 50,
          },
    });
    await tester.pumpWidget(_harness(api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => AlertDetailScreen(
          alertId: unrelatedInitial.id,
          initialAlert: unrelatedInitial,
          nowProvider: () => DateTime.utc(2026, 12, 17, 8, 5),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('original-example.test'), findsOneWidget);
    expect(find.textContaining('replaced-example.test'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test(
      '#1708 selectFreshSocialAlert accepts capped 25 -> 26 update, rejects replay 25, and guards identity/timestamp',
      () {
    final ids25 = [for (var i = 1; i <= 25; i++) 'ev-$i'];
    // Mirrors socialAlertWindow.ts mergeSourceEventIds cap (25): retains first, drops second, appends 26th.
    final ids26Capped = ['ev-1', for (var i = 3; i <= 26; i++) 'ev-$i'];
    expect(ids25, hasLength(25));
    expect(ids26Capped, hasLength(25));

    final rev25 = Alert.fromJson(_socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: ids25,
      latestEventId: 'ev-25',
      flaggedCount: 25,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:05:00.000Z',
    ));
    final rev26 = Alert.fromJson(_socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: ids26Capped,
      latestEventId: 'ev-26',
      flaggedCount: 26,
      flaggedDirection: null,
      lastActivityAt: '2026-12-17T08:05:00.000Z',
    ));

    // 25 -> 26 with identical capped 25-ID list length must be accepted.
    final accepted26 = selectFreshSocialAlert(
      baseline: rev25,
      candidate: rev26,
      alertId: 'alert-1',
    );
    expect(accepted26.socialMessageCount, 26);
    expect(accepted26.socialSourceEventIds.last, 'ev-26');
    expect(accepted26.metadata['flaggedDirection'], isNull);

    // Replaying 25 afterward must NOT replace 26.
    final afterReplay25 = selectFreshSocialAlert(
      baseline: accepted26,
      candidate: rev25,
      alertId: 'alert-1',
    );
    expect(afterReplay25.socialMessageCount, 26);
    expect(afterReplay25.socialSourceEventIds.last, 'ev-26');

    // Count-only 25 -> 26 with UNCHANGED 25-ID list and identical timestamp must also be accepted,
    // and replaying 25 afterward must be rejected.
    final rev26CountOnly = Alert.fromJson(_socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: ids25,
      latestEventId: 'ev-25',
      flaggedCount: 26,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:05:00.000Z',
    ));
    final accepted26CountOnly = selectFreshSocialAlert(
      baseline: rev25,
      candidate: rev26CountOnly,
      alertId: 'alert-1',
    );
    expect(accepted26CountOnly.socialMessageCount, 26);
    expect(
      selectFreshSocialAlert(
        baseline: accepted26CountOnly,
        candidate: rev25,
        alertId: 'alert-1',
      ).socialMessageCount,
      26,
    );

    // Equal non-advancing revision (same IDs, count, timestamp, ack, direction) keeps baseline
    // (preserves social_alert_detail_test.dart blank-contact snapshot).
    final equalBlank = Alert.fromJson({
      ..._socialAlertJson(
        id: 'alert-1',
        childId: 'child-1',
        sourceEventIds: const ['ev-1'],
        latestEventId: 'ev-1',
        flaggedCount: 1,
        flaggedDirection: null,
        lastActivityAt: '2026-12-17T08:05:00.000Z',
      ),
      'metadata': {
        'app': 'whatsapp',
        'contact': '  ',
        'concernTypes': ['cyberbullying'],
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-1',
        'sourceEventIds': ['ev-1'],
        'flaggedCount': 1,
      },
    });
    final equalNamed = Alert.fromJson({
      ..._socialAlertJson(
        id: 'alert-1',
        childId: 'child-1',
        sourceEventIds: const ['ev-1'],
        latestEventId: 'ev-1',
        flaggedCount: 1,
        flaggedDirection: null,
        lastActivityAt: '2026-12-17T08:05:00.000Z',
      ),
      'metadata': {
        'app': 'whatsapp',
        'contact': 'Test Group',
        'concernTypes': ['cyberbullying'],
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-1',
        'sourceEventIds': ['ev-1'],
        'flaggedCount': 1,
      },
    });
    expect(
      selectFreshSocialAlert(
        baseline: equalBlank,
        candidate: equalNamed,
        alertId: 'alert-1',
      ),
      same(equalBlank),
    );

    // Equal count + equal list length with earlier timestamp must be rejected.
    final earlierRev26 = Alert.fromJson(_socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      sourceEventIds: ids26Capped,
      latestEventId: 'ev-26',
      flaggedCount: 26,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:04:00.000Z',
    ));
    expect(
      selectFreshSocialAlert(
        baseline: accepted26,
        candidate: earlierRev26,
        alertId: 'alert-1',
      ).metadata['flaggedDirection'],
      isNull,
    );

    // Alert ID, child ID, and category mismatches must all be rejected.
    final wrongAlertId = Alert.fromJson(_socialAlertJson(
      id: 'alert-other',
      childId: 'child-1',
      sourceEventIds: ids26Capped,
      latestEventId: 'ev-27',
      flaggedCount: 27,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:06:00.000Z',
    ));
    final wrongChildId = Alert.fromJson(_socialAlertJson(
      id: 'alert-1',
      childId: 'child-other',
      sourceEventIds: ids26Capped,
      latestEventId: 'ev-27',
      flaggedCount: 27,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:06:00.000Z',
    ));
    final wrongCategory = Alert.fromJson(_socialAlertJson(
      id: 'alert-1',
      childId: 'child-1',
      category: 'gaming_chat',
      sourceEventIds: ids26Capped,
      latestEventId: 'ev-27',
      flaggedCount: 27,
      flaggedDirection: 'outbound',
      lastActivityAt: '2026-12-17T08:06:00.000Z',
    ));
    for (final mismatch in [wrongAlertId, wrongChildId, wrongCategory]) {
      expect(
        selectFreshSocialAlert(
          baseline: accepted26,
          candidate: mismatch,
          alertId: 'alert-1',
        ),
        same(accepted26),
      );
    }
  });
}
