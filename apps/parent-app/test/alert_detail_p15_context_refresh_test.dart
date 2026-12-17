import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/bounded_refetch.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/social_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_api_client.dart';

final _effectsProvider =
    Provider<RealtimeEffects>((ref) => RealtimeEffects.fromRef(ref));

Alert _alert({
  required String id,
  required String childId,
  required String eventId,
  String category = 'social_concern',
  String? latestEventId,
  List<String>? sourceEventIds,
}) =>
    Alert(
      id: id,
      childId: childId,
      deviceId: childId == 'child-1' ? 'dev-1' : 'dev-2',
      severity: 'warning',
      category: category,
      title: category == 'gaming_chat' ? 'Grouped concern' : 'Concerning message',
      body: '',
      createdAt: DateTime.utc(2026, 11, 26, 11, 42),
      metadata: {
        'app': category == 'gaming_chat' ? 'discord' : 'whatsapp',
        'contact': category == 'gaming_chat' ? 'Squad' : 'Jay',
        'concernTypes': [
          category == 'gaming_chat' ? 'grooming' : 'cyberbullying',
        ],
        if (sourceEventIds != null) 'sourceEventIds': sourceEventIds,
        'primarySocialEventId': eventId,
        'latestSourceEventId': latestEventId ?? eventId,
        'socialMessageCount': sourceEventIds?.length ?? 2,
      },
    );

Map<String, Object> _updatedAlertPayload({
  required String alertId,
  required String childId,
  required String category,
  required String eventId,
  String? latestEventId,
  List<String>? sourceEventIds,
  required int beforeCount,
  required int afterCount,
}) =>
    {
      'type': 'alert',
      'payload': {
        'id': alertId,
        'childId': childId,
        'category': category,
        'severity': 'warning',
        'title': category == 'gaming_chat' ? 'Grouped concern' : 'Concerning message',
        'body': '',
        'metadata': {
          'app': category == 'gaming_chat' ? 'discord' : 'whatsapp',
          'contact': category == 'gaming_chat' ? 'Squad' : 'Jay',
          'concernTypes': [
            category == 'gaming_chat' ? 'grooming' : 'cyberbullying',
          ],
          if (sourceEventIds != null) 'sourceEventIds': sourceEventIds,
          'primarySocialEventId': eventId,
          'latestSourceEventId': latestEventId ?? eventId,
          'socialMessageCount': sourceEventIds?.length ?? 2,
          'contextBeforeCount': beforeCount,
          'contextAfterCount': afterCount,
          'contextUpdatedAt': '2026-12-17T00:45:00.000Z',
        },
        'createdAt': '2026-11-26T11:42:00.000Z',
        'updated': true,
      },
    };

class _Fixture {
  late final FakeApiClient api = FakeApiClient({
    ...standardRoutes(),
    'GET /v1/alerts': (_) => {
          'items': <dynamic>[],
          'total': 0,
          'page': 1,
          'limit': 50,
        },
    'GET /v1/social/events': (req) {
      final childId = req.query['childId'] as String?;
      final eventId = req.query['eventId'] as String?;
      final eventIds = req.query['eventIds'] as String?;
      final unrelated = _event(
        id: 'unrelated-evt',
        childId: 'child-1',
        preview: 'Unrelated fixture',
        createdAt: '2026-11-26T11:40:00Z',
        contextBefore: const ['Unrelated earlier line'],
        contextAfter: const ['Unrelated context line'],
      );
      if (childId == 'child-1' && eventId == 'ev-1') {
        return _respond(ev1Response());
      }
      if (childId == 'child-2' && eventId == 'ev-2') {
        return _respond(ev2Response());
      }
      if (childId == 'child-1' && eventIds == 'ev-1,ev-2,ev-3') {
        return {
          'items': [
            _event(
              id: 'ev-1',
              childId: 'child-1',
              preview: 'First grouped excerpt',
              createdAt: '2026-11-26T11:40:00Z',
            ),
            _event(
              id: 'ev-2',
              childId: 'child-1',
              preview: 'Second grouped excerpt',
              createdAt: '2026-11-26T11:41:00Z',
            ),
            _event(
              id: 'ev-3',
              childId: 'child-1',
              preview: 'Grouped flagged excerpt',
              createdAt: '2026-11-26T11:42:00Z',
              contextBefore: laterEv3 ? const ['Earlier grouped line'] : null,
              contextAfter: laterEv3 ? const ['Grouped later line'] : null,
            ),
            unrelated,
          ],
        };
      }
      if (childId == 'child-1' && eventIds == 'ev-mix-in,ev-mix-out') {
        return {
          'items': [
            _event(
              id: 'ev-mix-in',
              childId: 'child-1',
              preview: 'Older inbound mixed excerpt',
              createdAt: '2026-11-26T11:41:00Z',
              flaggedDirection: 'inbound',
            ),
            _event(
              id: 'ev-mix-out',
              childId: 'child-1',
              preview: 'Newer outbound mixed excerpt',
              createdAt: '2026-11-26T11:42:00Z',
              flaggedDirection: 'outbound',
              contextBefore:
                  laterMixOut ? const ['Earlier mixed context line'] : null,
              contextAfter:
                  laterMixOut ? const ['Later mixed context line'] : null,
            ),
            unrelated,
          ],
        };
      }
      return {'items': [unrelated]};
    },
    'POST /v1/alerts/alert-1/ack': (_) {
      ackCalls++;
      return {'ok': true};
    },
    'POST /v1/alerts/alert-2/ack': (_) {
      ackCalls++;
      return {'ok': true};
    },
    'POST /v1/alerts/alert-group/ack': (_) {
      ackCalls++;
      return {'ok': true};
    },
    'POST /v1/alerts/alert-mixed/ack': (_) {
      ackCalls++;
      return {'ok': true};
    },
  });

  Map<String, dynamic> _event({
    required String id,
    required String childId,
    required String preview,
    required String createdAt,
    String? flaggedDirection,
    List<String>? contextBefore,
    List<String>? contextAfter,
  }) {
    final resolvedDirection = flaggedDirection ??
        ((contextBefore != null || contextAfter != null) ? 'outbound' : null);
    return {
      'id': id,
      'childId': childId,
      'app': 'whatsapp',
      'contact': 'Jay',
      'severity': 'warning',
      'concernTypes': ['cyberbullying'],
      'preview': preview,
      'createdAt': createdAt,
      if (resolvedDirection != null) 'flaggedDirection': resolvedDirection,
      if (contextBefore != null)
        'contextBefore': [
          for (final line in contextBefore)
            {'text': line, 'direction': 'inbound'},
        ],
      if (contextAfter != null)
        'contextAfter': [
          for (final line in contextAfter)
            {'text': line, 'direction': 'outbound'},
        ],
    };
  }

  Object _respond(Map<String, dynamic> response) {
    final pending = heldResponse;
    if (pending != null) {
      heldResponse = null;
      return FakeDeferred(pending.future);
    }
    return response;
  }

  Map<String, dynamic> _unrelatedEvent() => _event(
        id: 'unrelated-evt',
        childId: 'child-1',
        preview: 'Unrelated fixture',
        createdAt: '2026-11-26T11:40:00Z',
        contextBefore: const ['Unrelated earlier line'],
        contextAfter: const ['Unrelated context line'],
      );

  Map<String, dynamic> ev1Response() => {
        'items': [
          _event(
            id: 'ev-1',
            childId: 'child-1',
            preview: 'Flagged excerpt',
            createdAt: '2026-11-26T11:42:00Z',
            contextBefore: laterEv1 ? const ['Earlier fixture'] : null,
            contextAfter: laterEv1 ? [laterEv1Text] : null,
          ),
          _unrelatedEvent(),
        ],
      };

  Map<String, dynamic> ev2Response() => {
        'items': [
          _event(
            id: 'ev-2',
            childId: 'child-2',
            preview: 'Child two excerpt',
            createdAt: '2026-11-26T11:41:00Z',
            contextBefore: laterEv2 ? const ['Child two earlier'] : null,
            contextAfter: laterEv2 ? const ['Child two later line'] : null,
          ),
          _unrelatedEvent(),
        ],
      };

  bool laterEv1 = false;
  bool laterEv2 = false;
  bool laterEv3 = false;
  bool laterMixOut = false;
  String laterEv1Text = 'Later synthetic line';
  Completer<Object?>? heldResponse;
  int ackCalls = 0;

  List<Map<String, dynamic>> queries() => [
        for (final request in api.calls('GET', '/v1/social/events'))
          Map<String, dynamic>.from(request.query),
      ];

  List<Map<String, dynamic>> singleQueries(String childId, String eventId) =>
      queries()
          .where((q) => q['childId'] == childId && q['eventId'] == eventId)
          .toList();

  List<Map<String, dynamic>> groupedQueries(String childId, String eventIds) =>
      queries()
          .where((q) => q['childId'] == childId && q['eventIds'] == eventIds)
          .toList();
}

void _expectExactSingleQuery(
  Map<String, dynamic> query, {
  required String childId,
  required String eventId,
  required String context,
}) {
  expect(query['childId'], childId, reason: '$context childId; query=$query');
  expect(query['eventId'], eventId, reason: '$context eventId; query=$query');
  expect(query['limit'], 1, reason: '$context limit; query=$query');
  expect(query['eventIds'], isNull, reason: '$context eventIds; query=$query');
}

void _expectExactGroupedQuery(
  Map<String, dynamic> query, {
  required String childId,
  required String eventIds,
  required int limit,
  required String context,
}) {
  expect(query['childId'], childId, reason: '$context childId; query=$query');
  expect(query['eventIds'], eventIds,
      reason: '$context eventIds; query=$query');
  expect(query['limit'], limit, reason: '$context limit; query=$query');
  expect(query['eventId'], isNull, reason: '$context eventId; query=$query');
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

Future<void> _openDetail(
  WidgetTester tester,
  NavigatorState navigator,
  Alert alert,
) async {
  navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => AlertDetailScreen(
        alertId: alert.id,
        initialAlert: alert,
        nowProvider: () => DateTime.utc(2026, 11, 26, 12, 0),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(AlertDetailP15Body), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets(
      '#1948 P-15 open detail: metadata-only updated alert refreshes scoped context',
      (tester) async {
    final fixture = _Fixture();
    final alert = _alert(id: 'alert-1', childId: 'child-1', eventId: 'ev-1');
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container = ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    await _openDetail(tester, navigator, alert);
    final initialQueries = fixture.singleQueries('child-1', 'ev-1');
    expect(initialQueries.length, 1,
        reason: 'initial exact P-15 single-event read; queries=${fixture.queries()}');
    _expectExactSingleQuery(initialQueries.single,
        childId: 'child-1', eventId: 'ev-1', context: 'initial open');
    expect(find.text('Later synthetic line'), findsNothing);
    expect(find.text('Earlier fixture'), findsNothing);
    expect(find.text('Unrelated context line'), findsNothing);

    fixture.laterEv1 = true;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-1',
        childId: 'child-1',
        category: 'social_concern',
        eventId: 'ev-1',
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    final afterQueries = fixture.queries();
    expect(afterQueries.length, 2,
        reason: 'metadata-only matching social update must add one scoped read; '
            'queries=$afterQueries');
    _expectExactSingleQuery(fixture.singleQueries('child-1', 'ev-1').last,
        childId: 'child-1', eventId: 'ev-1', context: 'after updated frame');
    expect(find.text('Later synthetic line'), findsOneWidget);
    expect(find.text('Earlier fixture'), findsOneWidget);
    expect(find.text('Unrelated context line'), findsNothing);
    expect(find.text('Unrelated fixture'), findsNothing);
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsOneWidget);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  testWidgets(
      '#1949 P-15 matching update keeps the old context visible during a held reload',
      (tester) async {
    final fixture = _Fixture()
      ..laterEv1 = true
      ..laterEv1Text = 'Older context line';
    final alert = _alert(id: 'alert-1', childId: 'child-1', eventId: 'ev-1');
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container = ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    await _openDetail(tester, navigator, alert);
    expect(find.text('Older context line'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    fixture.laterEv1Text = 'Newer context line';
    final gate = Completer<Object?>();
    fixture.heldResponse = gate;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-1',
        childId: 'child-1',
        category: 'social_concern',
        eventId: 'ev-1',
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    await tester.pump();

    expect(find.text('Older context line'), findsOneWidget,
        reason: 'old context must stay visible while the matching refresh is pending');
    expect(find.byType(CircularProgressIndicator), findsNothing,
        reason: 'a reload must not show the first-load spinner');
    expect(find.text('Newer context line'), findsNothing);

    gate.complete(fixture.ev1Response());
    await tester.pumpAndSettle();

    expect(find.text('Newer context line'), findsOneWidget);
    expect(find.text('Older context line'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Unrelated context line'), findsNothing);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);

    // A failed held reload must never show the previous result; error wins.
    fixture.laterEv1Text = 'Error-covered line';
    final errorGate = Completer<Object?>();
    fixture.heldResponse = errorGate;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-1',
        childId: 'child-1',
        category: 'social_concern',
        eventId: 'ev-1',
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    await tester.pump();
    expect(find.text('Newer context line'), findsOneWidget,
        reason: 'a pending reload keeps the previous line visible');
    expect(find.byType(CircularProgressIndicator), findsNothing);

    errorGate.complete(FakeHttpError(500, {'error': 'boom'}));
    await tester.pumpAndSettle();
    expect(find.text('Newer context line'), findsNothing,
        reason: 'error must not display the previous context result');
    expect(find.text('Error-covered line'), findsNothing);
    expect(find.byType(PreviewRetryCard), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);

    // Retry and recover.
    fixture.laterEv1Text = 'Recovered context line';
    await tester.tap(find.descendant(
      of: find.byType(PreviewRetryCard),
      matching: find.bySubtype<ButtonStyleButton>(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Recovered context line'), findsOneWidget);
    expect(find.text('Newer context line'), findsNothing);
    expect(find.byType(PreviewRetryCard), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  testWidgets(
      '#1949 P-15 changed selection shows first-load spinner and never the previous result',
      (tester) async {
    final fixture = _Fixture()
      ..laterEv1 = true
      ..laterEv1Text = 'Previous selection line'
      ..laterEv2 = true;
    final alert1 = _alert(id: 'alert-1', childId: 'child-1', eventId: 'ev-1');
    final alert2 = _alert(id: 'alert-2', childId: 'child-2', eventId: 'ev-2');
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    await _openDetail(tester, navigator, alert1);
    expect(find.text('Previous selection line'), findsOneWidget);
    await tester.tap(find.byType(BackButtonIcon));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));

    final gate = Completer<Object?>();
    fixture.heldResponse = gate;
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => AlertDetailScreen(
          alertId: alert2.id,
          initialAlert: alert2,
          nowProvider: () => DateTime.utc(2026, 11, 26, 12, 0),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget,
        reason: 'a new selection first-load must show the spinner');
    expect(find.text('Previous selection line'), findsNothing,
        reason: 'a changed child/event selection must not show the previous result');

    gate.complete(fixture.ev2Response());
    await tester.pumpAndSettle();
    expect(find.text('Child two later line'), findsOneWidget);
    expect(find.text('Previous selection line'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
  });

  test(
      '#1949 socialConcernProvider watches the child refresh token independently',
      () async {
    final fixture = _Fixture();
    final container = ProviderContainer(overrides: [
      apiClientProvider.overrideWithValue(fixture.api),
    ]);
    addTearDown(container.dispose);
    final provider =
        socialConcernProvider((childId: 'child-1', eventId: 'ev-1'));
    final subscription = container.listen(provider, (_, __) {});
    addTearDown(subscription.close);

    final initial = await container.read(provider.future);
    expect(initial.single.contextAfter, isEmpty);
    expect(fixture.singleQueries('child-1', 'ev-1').length, 1);

    fixture.laterEv1 = true;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-1',
        childId: 'child-1',
        category: 'social_concern',
        eventId: 'ev-1',
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    final updated = await container.read(provider.future);
    expect(updated.single.contextAfter.map((line) => line.text),
        ['Later synthetic line']);
    final queries = fixture.singleQueries('child-1', 'ev-1');
    expect(queries.length, 2,
        reason: 'single-preview provider must refetch after the child token bump');
    _expectExactSingleQuery(queries.last,
        childId: 'child-1', eventId: 'ev-1', context: 'single provider refresh');
  });

  testWidgets(
      '#1948 P-15 no-frame control: pop for disposal and reopen fetches updated context under same scope',
      (tester) async {
    final fixture = _Fixture();
    final alert = _alert(id: 'alert-1', childId: 'child-1', eventId: 'ev-1');
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container = ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    await _openDetail(tester, navigator, alert);
    final initialQueries = fixture.singleQueries('child-1', 'ev-1');
    expect(initialQueries.length, 1);
    _expectExactSingleQuery(initialQueries.single,
        childId: 'child-1', eventId: 'ev-1', context: 'control initial open');
    expect(find.text('Later synthetic line'), findsNothing);

    fixture.laterEv1 = true;
    await tester.tap(find.byType(BackButtonIcon));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AlertDetailScreen), findsNothing);
    expect(fixture.queries().length, 1,
        reason: 'popping detail alone must not issue a social read');

    await _openDetail(tester, navigator, alert);
    final reopenedContainer = ProviderScope.containerOf(
      tester.element(find.byType(AlertDetailP15Body)),
    );
    final reopenedQueries = fixture.singleQueries('child-1', 'ev-1');
    expect(identical(container, reopenedContainer), isTrue,
        reason: 'same ProviderScope must be reused; no full app restart');
    expect(reopenedQueries.length, 2,
        reason: 'reopening after disposal must perform one new scoped read; '
            'queries=${fixture.queries()}');
    _expectExactSingleQuery(reopenedQueries.last,
        childId: 'child-1', eventId: 'ev-1', context: 'control reopen');
    expect(find.text('Later synthetic line'), findsOneWidget);
    expect(find.text('Earlier fixture'), findsOneWidget);
    expect(find.text('Unrelated context line'), findsNothing);
    expect(find.text('Unrelated fixture'), findsNothing);
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      '#1948 P-15 matching update refreshes only the matching child; unrelated child/category do not read',
      (tester) async {
    final fixture = _Fixture();
    final alert1 = _alert(id: 'alert-1', childId: 'child-1', eventId: 'ev-1');
    final alert2 = _alert(id: 'alert-2', childId: 'child-2', eventId: 'ev-2');
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container = ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    await _openDetail(tester, navigator, alert1);
    await _openDetail(tester, navigator, alert2);
    final child1Initial = fixture.singleQueries('child-1', 'ev-1');
    final child2Initial = fixture.singleQueries('child-2', 'ev-2');
    expect(child1Initial.length, 1);
    expect(child2Initial.length, 1);
    _expectExactSingleQuery(child1Initial.single,
        childId: 'child-1', eventId: 'ev-1', context: 'two-child initial child-1');
    _expectExactSingleQuery(child2Initial.single,
        childId: 'child-2', eventId: 'ev-2', context: 'two-child initial child-2');

    fixture.laterEv1 = true;
    // Unrelated category for the same child must not trigger either detail read.
    applyRealtimeMessage(container.read(_effectsProvider), {
      'type': 'alert',
      'payload': {
        'id': 'alert-1',
        'childId': 'child-1',
        'category': 'sos',
        'severity': 'critical',
        'updated': true,
      },
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    expect(fixture.singleQueries('child-1', 'ev-1').length, 1,
        reason: 'unrelated category must not refresh matching child detail; '
            'queries=${fixture.queries()}');
    expect(fixture.singleQueries('child-2', 'ev-2').length, 1,
        reason: 'unrelated category must not refresh unrelated child detail');

    // Matching social update for child-1 refreshes child-1 only.
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-1',
        childId: 'child-1',
        category: 'social_concern',
        eventId: 'ev-1',
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();
    final child1After = fixture.singleQueries('child-1', 'ev-1');
    final child2After = fixture.singleQueries('child-2', 'ev-2');
    expect(child1After.length, 2,
        reason: 'matching child-1 detail must add one scoped read; '
            'queries=${fixture.queries()}');
    _expectExactSingleQuery(child1After.last,
        childId: 'child-1', eventId: 'ev-1', context: 'matching child-1 update');
    expect(child2After.length, 1,
        reason: 'unrelated child-2 detail must not be refetched; '
            'queries=${fixture.queries()}');
    _expectExactSingleQuery(child2After.single,
        childId: 'child-2', eventId: 'ev-2', context: 'unrelated child-2');
    expect(fixture.queries().length, 3,
        reason: 'only the three expected scoped reads; queries=${fixture.queries()}');

    await tester.tap(find.byType(BackButtonIcon));
    await tester.pumpAndSettle();
    expect(find.text('Later synthetic line'), findsOneWidget);
    expect(find.text('Earlier fixture'), findsOneWidget);
    expect(find.text('Unrelated context line'), findsNothing);
    expect(find.text('Unrelated fixture'), findsNothing);
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  testWidgets(
      '#1948 P-15 matching gaming update refreshes exact grouped multi-ID query',
      (tester) async {
    final fixture = _Fixture();
    const eventIds = 'ev-1,ev-2,ev-3';
    final groupedAlert = _alert(
      id: 'alert-group',
      childId: 'child-1',
      eventId: 'ev-1',
      latestEventId: 'ev-3',
      sourceEventIds: const ['ev-1', 'ev-2', 'ev-3'],
      category: 'gaming_chat',
    );
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container = ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    await _openDetail(tester, navigator, groupedAlert);
    final initialQueries = fixture.groupedQueries('child-1', eventIds);
    expect(initialQueries.length, 1,
        reason: 'initial grouped read; queries=${fixture.queries()}');
    _expectExactGroupedQuery(initialQueries.single,
        childId: 'child-1', eventIds: eventIds, limit: 3, context: 'grouped initial');
    expect(find.text('Grouped later line'), findsNothing);
    expect(find.text('Grouped flagged excerpt'), findsOneWidget);

    fixture.laterEv3 = true;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-group',
        childId: 'child-1',
        category: 'gaming_chat',
        eventId: 'ev-1',
        latestEventId: 'ev-3',
        sourceEventIds: const ['ev-1', 'ev-2', 'ev-3'],
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    final afterQueries = fixture.groupedQueries('child-1', eventIds);
    expect(afterQueries.length, 2,
        reason: 'matching gaming update must add one exact grouped read; '
            'queries=${fixture.queries()}');
    _expectExactGroupedQuery(afterQueries.last,
        childId: 'child-1',
        eventIds: eventIds,
        limit: 3,
        context: 'grouped after gaming update');
    expect(find.text('Grouped later line'), findsOneWidget);
    expect(find.text('Earlier grouped line'), findsOneWidget);
    expect(find.text('Grouped flagged excerpt'), findsOneWidget);
    expect(find.text('Unrelated context line'), findsNothing);
    expect(find.text('Unrelated fixture'), findsNothing);
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsOneWidget);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });

  // Mutants:
  // - Swapping exactEvent/sub flaggedDirection only after refresh (keeping one Sent + one
  //   Received on screen) fails the per-message bubble header bindings after refresh.
  // - Computing card direction from exactEvent alone (dropping linkedEvents at
  //   alert_detail_p15.dart:198) fails p15Sender, neutral coach card, and p15Action-helpBlock.
  testWidgets(
      '#1708 / #1948 P-15 mixed-direction grouped refresh preserves neutral card and per-message sender labels',
      (tester) async {
    tester.view.physicalSize = const Size(390, 4200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    void expectNeutralMixedCard(String phase) {
      final sender =
          tester.widget<Text>(find.byKey(const ValueKey('p15Sender'))).data!;
      expect(
        sender,
        startsWith('Chat with '),
        reason: '$phase: mixed group must keep neutral header, got "$sender"',
      );
      expect(sender, contains('Jay'),
          reason: '$phase: header must keep contact name');
      expect(sender, isNot(startsWith('From ')));
      expect(sender, isNot(startsWith('Sent to ')));
      expect(
        find.text("A hurtful message in your child's chat"),
        findsOneWidget,
        reason: '$phase: mixed cyberbullying group must keep neutral coaching',
      );
      expect(find.text('If your child is being bullied online'), findsNothing);
      expect(find.text('If your child sent a hurtful message'), findsNothing);
      expect(
        find.byKey(const ValueKey('p15Action-helpBlock')),
        findsOneWidget,
        reason: '$phase: mixed group must keep Help block action',
      );
    }

    void expectBoundFlaggedLabel({
      required String messageText,
      required String expectedHeader,
      required bool insideGroupedSubMessages,
      required String phase,
    }) {
      final messageFinder = find.text(messageText);
      expect(messageFinder, findsOneWidget,
          reason: '$phase: missing "$messageText"');
      final bubbleFinder = find.ancestor(
        of: messageFinder,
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
        matching: messageFinder,
      );
      expect(
        inSubList,
        insideGroupedSubMessages ? findsOneWidget : findsNothing,
        reason: '$phase: "$messageText" grouped-list placement mismatch',
      );
    }

    final fixture = _Fixture();
    const eventIds = 'ev-mix-in,ev-mix-out';
    final mixedAlert = _alert(
      id: 'alert-mixed',
      childId: 'child-1',
      eventId: 'ev-mix-in',
      latestEventId: 'ev-mix-out',
      sourceEventIds: const ['ev-mix-in', 'ev-mix-out'],
      category: 'social_concern',
    );
    await tester.pumpWidget(_harness(fixture.api));
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    final container =
        ProviderScope.containerOf(tester.element(find.byType(Navigator)));

    await _openDetail(tester, navigator, mixedAlert);
    final initialQueries = fixture.groupedQueries('child-1', eventIds);
    expect(initialQueries.length, 1,
        reason: 'initial mixed grouped read; queries=${fixture.queries()}');
    _expectExactGroupedQuery(
      initialQueries.single,
      childId: 'child-1',
      eventIds: eventIds,
      limit: 2,
      context: 'mixed grouped initial',
    );
    expect(find.text('Earlier mixed context line'), findsNothing);
    expect(find.text('Later mixed context line'), findsNothing);
    expectNeutralMixedCard('before refresh');
    expectBoundFlaggedLabel(
      messageText: 'Newer outbound mixed excerpt',
      expectedHeader: 'Flagged message · Sent',
      insideGroupedSubMessages: false,
      phase: 'before refresh',
    );
    expectBoundFlaggedLabel(
      messageText: 'Older inbound mixed excerpt',
      expectedHeader: 'Flagged message · Received',
      insideGroupedSubMessages: true,
      phase: 'before refresh',
    );
    expect(fixture.ackCalls, 0);

    fixture.laterMixOut = true;
    applyRealtimeMessage(
      container.read(_effectsProvider),
      _updatedAlertPayload(
        alertId: 'alert-mixed',
        childId: 'child-1',
        category: 'social_concern',
        eventId: 'ev-mix-in',
        latestEventId: 'ev-mix-out',
        sourceEventIds: const ['ev-mix-in', 'ev-mix-out'],
        beforeCount: 1,
        afterCount: 1,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    final afterQueries = fixture.groupedQueries('child-1', eventIds);
    expect(
      afterQueries.length,
      2,
      reason: 'matching mixed social update must add one exact grouped read; '
          'queries=${fixture.queries()}',
    );
    _expectExactGroupedQuery(
      afterQueries.last,
      childId: 'child-1',
      eventIds: eventIds,
      limit: 2,
      context: 'mixed grouped after refresh',
    );
    expect(find.text('Earlier mixed context line'), findsOneWidget);
    expect(find.text('Later mixed context line'), findsOneWidget);
    expect(find.text('Unrelated context line'), findsNothing);
    expect(find.text('Unrelated fixture'), findsNothing);
    expectNeutralMixedCard('after refresh');
    expectBoundFlaggedLabel(
      messageText: 'Newer outbound mixed excerpt',
      expectedHeader: 'Flagged message · Sent',
      insideGroupedSubMessages: false,
      phase: 'after refresh',
    );
    expectBoundFlaggedLabel(
      messageText: 'Older inbound mixed excerpt',
      expectedHeader: 'Flagged message · Received',
      insideGroupedSubMessages: true,
      phase: 'after refresh',
    );
    expect(find.byType(AlertDetailP15Body), findsOneWidget);
    expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsOneWidget);
    expect(fixture.ackCalls, 0);
    expect(tester.takeException(), isNull);
    await tester.pump(kAlertRefetchDelay);
    await tester.pumpAndSettle();
  });
}
