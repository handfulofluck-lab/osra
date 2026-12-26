import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/social_vote_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'fake_api_client.dart';

Alert _socialAlert({String eventId = 'ev-1'}) => Alert(
      id: 'alert-1',
      attemptCount: 2,
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'high',
      category: 'social_concern',
      title: 'Concerning message',
      body: '',
      createdAt: DateTime.utc(2026, 11, 26, 11, 42),
      metadata: {
        'app': 'whatsapp',
        'contact': 'Jay',
        'concernTypes': ['cyberbullying'],
        'primarySocialEventId': eventId,
        'latestSourceEventId': eventId,
        'socialMessageCount': 2,
      },
    );

FakeApiClient _makeApi({
  Map<String, FakeRoute> extraRoutes = const {},
  String platform = 'android',
  bool withContext = false,
  bool contactUncertain = false,
  String? direction,
}) =>
    FakeApiClient({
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
              'platform': platform,
              'model': platform == 'ios' ? 'iPhone 15' : 'Galaxy S23',
              'status': 'online',
            },
          ],
        },
      ),
      ...extraRoutes,
      'GET /v1/social/events': (_) => {
            'items': [
              {
                'id': 'ev-1',
                'childId': 'child-1',
                'app': 'whatsapp',
                'contact': 'Jay',
                'preview': 'Flagged excerpt',
                'contactUncertain': contactUncertain,
                'createdAt': '2026-11-26T11:42:00Z',
                if (direction != null) 'flaggedDirection': direction,
                if (withContext) ...{
                  'flaggedDirection': 'inbound',
                  'contextBefore': [
                    {'text': 'Earlier fixture', 'direction': 'outbound'},
                  ],
                  'contextAfter': [
                    {'text': 'Later fixture', 'direction': 'inbound'},
                  ],
                },
              },
              if (withContext)
                {
                  'id': 'different-conversation',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Unlinked fixture',
                },
            ],
          },
    });

Widget _harness({
  required FakeApiClient api,
  required bool p15Enabled,
  Alert? alert,
  Locale locale = const Locale('en'),
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
}) {
  final router = GoRouter(
    initialLocation: '/alerts/alert-1',
    routes: [
      GoRoute(
        path: '/alerts/:id',
        builder: (_, s) => AlertDetailScreen(
          alertId: s.pathParameters['id']!,
          initialAlert: alert ?? _socialAlert(),
          nowProvider: () => DateTime.utc(2026, 11, 26, 12, 0),
        ),
      ),
      GoRoute(path: '/alerts', builder: (_, __) => const Scaffold(body: Text('ALERTS'))),
      GoRoute(path: '/child/:id/social', builder: (_, __) => const Scaffold(body: Text('SOCIAL'))),
      GoRoute(path: '/child/:id/rules', builder: (_, __) => const Scaffold(body: Text('RULES'))),
    ],
  );
  return ProviderScope(
    key: UniqueKey(),
    overrides: [
      apiClientProvider.overrideWithValue(api),
      p15AlertDetailEnabledProvider.overrideWithValue(p15Enabled),
    ],
    child: MaterialApp.router(
      locale: locale,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeMode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      routerConfig: router,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  group('#1905 grouped vote reviews', () {
    const feedback = '/v1/social/events/ev-1/feedback';
    const ack = '/v1/alerts/alert-1/ack';
    Map<String, dynamic> saved(RecordedRequest req) => {
      'feedback': {
        'verdict': req.body['verdict'],
        'parentDisplayName': 'QA',
        'firstVotedAt': '2026-11-26T11:59:00Z',
        'lastChangedAt': '2026-11-26T11:59:00Z',
      },
    };
    Future<FakeApiClient> open(
      WidgetTester tester, {
      FakeRoute? vote,
      FakeRoute? review,
      FakeRoute? alerts,
    }) async {
      final api = _makeApi(
        direction: 'inbound',
        extraRoutes: {
          if (alerts != null) 'GET /v1/alerts': alerts,
          'POST $feedback': vote ?? saved,
          'DELETE $feedback': (_) => {'feedback': null},
          'POST $ack': review ?? (_) => {'ok': true},
        },
      );
      await tester.pumpWidget(_harness(api: api, p15Enabled: true));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('p15VoteFooter')),
        150,
      );
      return api;
    }

    Future<void> press(WidgetTester tester, String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pump();
      await tester.pumpAndSettle();
      await tester.pump();
      await tester.pumpAndSettle();
    }

    Future<void> expire(WidgetTester tester) async {
      // Start the snackbar timer after its entrance animation, then allow dismissal.
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      // Complete the invalidated detail, feed and family reads after a successful review.
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    }

    // Mutants: omit the ack, ack on open, use a live count, or commit before Undo closes.
    for (final choice in ['Concerning', 'Not concerning']) {
      testWidgets(
        '$choice sends exactly one guarded review after Undo closes',
        (tester) async {
          final api = await open(tester);
          expect(api.calls('POST', ack), isEmpty);
          await press(tester, choice);
          expect(api.calls('POST', ack), isEmpty);
          await expire(tester);
          expect(api.calls('POST', feedback), hasLength(1));
          expect(api.calls('POST', ack).single.body, {'seenCount': 2});
        },
      );
    }
    testWidgets(
      'a successful vote refreshes the tab count and the Home summary',
      (tester) async {
        var reviewed = false;
        final api = await open(
          tester,
          review: (_) {
            reviewed = true;
            return {'ok': true};
          },
          alerts: (req) {
            final pendingOnly = req.query['ack'] == 'false';
            final include = !pendingOnly || !reviewed;
            return {
              'items': [
                if (include)
                  {
                    'id': 'alert-1',
                    'childId': 'child-1',
                    'deviceId': 'dev-1',
                    'category': 'social_concern',
                    'severity': 'warning',
                    'attemptCount': 2,
                    'acknowledged': reviewed,
                    'metadata': {
                      'app': 'whatsapp',
                      'latestSourceEventId': 'ev-1',
                      'flaggedCount': 2,
                    },
                  },
              ],
              'total': include ? 1 : 0,
              'page': 1,
              'limit': 50,
            };
          },
        );
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(AlertDetailP15Body)),
          listen: false,
        );
        final feed = alertsProvider(const AlertFilter());
        int tabCount() =>
            scope.read(feed).requireValue.items.where(p14NeedsParent).length;
        scope.read(unacknowledgedAlertsProvider);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(tabCount(), 1);
        expect(scope.read(unacknowledgedAlertsProvider).requireValue.total, 1);
        await press(tester, 'Concerning');
        await expire(tester);
        expect(scope.read(lastAcknowledgedAlertProvider)?.alertId, 'alert-1');
        expect(tabCount(), 0);
        scope.read(unacknowledgedAlertsProvider);
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pumpAndSettle();
        expect(scope.read(unacknowledgedAlertsProvider).requireValue.total, 0);
        expect(api.calls('POST', ack), hasLength(1));
      },
    );
    testWidgets('a reset during Undo invalidates the review', (tester) async {
      final api = await open(tester);
      await press(tester, 'Concerning');
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailP15Body)),
        listen: false,
      );
      scope.read(socialVoteProvider('ev-1').notifier).reset();
      await expire(tester);
      expect(api.calls('POST', ack), isEmpty);
    });
    // Mutant: a late 200 must not mark an alert seen for the next signed-in parent.
    testWidgets('a reset during the review drops the late response', (tester) async {
      final reply = Completer<Object?>();
      final api = await open(tester, review: (_) => FakeDeferred(reply.future));
      await press(tester, 'Concerning');
      // The pending line spins until the answer arrives, so nothing settles here.
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 500));
      }
      expect(api.calls('POST', ack), hasLength(1));
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(AlertDetailP15Body)),
        listen: false,
      );
      scope.read(socialVoteProvider('ev-1').notifier).reset();
      reply.complete({'ok': true});
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      expect(scope.read(lastAcknowledgedAlertProvider), isNull);
    });
    testWidgets('clearing the vote during Undo leaves review pending', (
      tester,
    ) async {
      final api = await open(tester);
      await press(tester, 'Concerning');
      await press(tester, 'Clear vote');
      await expire(tester);
      expect(api.calls('DELETE', feedback), hasLength(1));
      expect(api.calls('POST', ack), isEmpty);
    });
    testWidgets('Undo cancels review and withdraws the feedback', (
      tester,
    ) async {
      final api = await open(tester);
      await press(tester, 'Concerning');
      await press(tester, 'Undo');
      await expire(tester);
      expect(api.calls('DELETE', feedback), hasLength(1));
      expect(api.calls('POST', ack), isEmpty);
    });
    testWidgets('changing verdict does not commit the superseded review', (
      tester,
    ) async {
      final api = await open(tester);
      await press(tester, 'Concerning');
      await press(tester, 'Not concerning');
      expect(api.calls('POST', ack), isEmpty);
      await expire(tester);
      expect(api.calls('POST', feedback), hasLength(2));
      expect(api.calls('POST', ack), hasLength(1));
    });
    testWidgets('failed feedback does not review until a successful retry', (
      tester,
    ) async {
      var calls = 0;
      final api = await open(
        tester,
        vote: (req) => ++calls == 1 ? const FakeNetworkError() : saved(req),
      );
      await press(tester, 'Concerning');
      await expire(tester);
      expect(api.calls('POST', ack), isEmpty);
      await press(tester, 'Retry');
      await expire(tester);
      expect(api.calls('POST', feedback), hasLength(2));
      expect(api.calls('POST', ack), hasLength(1));
    });
    testWidgets('a review retry never repeats the feedback', (tester) async {
      var calls = 0;
      final api = await open(
        tester,
        review: (_) => ++calls == 1 ? const FakeHttpError(503) : {'ok': true},
      );
      await press(tester, 'Concerning');
      await expire(tester);
      await press(tester, 'Retry');
      expect(api.calls('POST', ack), hasLength(2));
      expect(api.calls('POST', feedback), hasLength(1));
    });
    for (final status in [403, 409]) {
      testWidgets(
        'review $status leaves review pending without retrying feedback or ack',
        (tester) async {
          final api = await open(tester, review: (_) => FakeHttpError(status));
          await press(tester, 'Concerning');
          await expire(tester);
          expect(find.text('Retry'), findsNothing);
          await expire(tester);
          expect(api.calls('POST', ack), hasLength(1));
          expect(api.calls('POST', feedback), hasLength(1));
        },
      );
    }
    testWidgets(
      'a new line after a vote replaces the stale detail without another ack',
      (tester) async {
        var changed = false;
        final api = await open(
          tester,
          review: (_) {
            changed = true;
            return const FakeHttpError(409, {'error': 'alert_changed'});
          },
          alerts: (_) => {
            'items': [
              if (changed)
                {
                  'id': 'alert-1',
                  'childId': 'child-1',
                  'deviceId': 'dev-1',
                  'category': 'social_concern',
                  'attemptCount': 3,
                  'acknowledged': false,
                  'metadata': {
                    'app': 'whatsapp',
                    'contact': 'Jay',
                    'flaggedCount': 3,
                    'latestSourceEventId': 'ev-1',
                  },
                },
            ],
            'total': changed ? 1 : 0,
            'page': 1,
            'limit': 20,
          },
        );
        await press(tester, 'Concerning');
        await expire(tester);
        expect(api.calls('POST', ack).single.body, {'seenCount': 2});
        final body = tester.widget<AlertDetailP15Body>(
          find.byType(AlertDetailP15Body),
        );
        expect(body.alert.attemptCount, 3);
        expect(body.alert.acknowledged, isFalse);
      },
    );
    testWidgets('leaving a detail after voting still commits only once', (
      tester,
    ) async {
      final api = await open(tester);
      await press(tester, 'Concerning');
      await tester.tap(find.byType(BackButtonIcon));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDetailP15Body), findsNothing);
      await expire(tester);
      expect(api.calls('POST', ack).single.body, {'seenCount': 2});
    });
    testWidgets('unavailable vote restores explicit guarded review', (
      tester,
    ) async {
      final api = await open(tester, vote: (_) => const FakeHttpError(403));
      await press(tester, 'Concerning');
      expect(api.calls('POST', ack), isEmpty);
      await press(tester, 'Mark as reviewed');
      await expire(tester);
      expect(api.calls('POST', ack).single.body, {'seenCount': 2});
    });
  });

  // Mutant: showing the old activity link in place of the exact context leaves
  // the flagged message and both surrounding lines hidden on this route.
  testWidgets('the alert detail opens directly on its exact flagged context',
      (tester) async {
    final api = _makeApi(withContext: true);
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.text('Flagged excerpt'), findsOneWidget);
    expect(find.text('Earlier fixture'), findsOneWidget);
    expect(find.text('Later fixture'), findsOneWidget);
    expect(find.text('Unlinked fixture'), findsNothing);
    expect(find.byKey(const ValueKey('p15OpenSocial')), findsNothing);
    expect(
      api.calls('GET', '/v1/social/events').map((request) => request.query['eventId']),
      contains('ev-1'),
    );
  });

  // Flip4, 11 Dec: closed-chat (notification) captures are always uncertain, and hiding their stored
  // context left those alerts without it. Mutant: gating the lines on uncertainty again fails the two
  // context finds; ignoring uncertainty for the sender fails the 'Jay' find.
  testWidgets('an uncertain chat shows its stored context but not the unconfirmed sender',
      (tester) async {
    final api = _makeApi(withContext: true, contactUncertain: true);
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.text('Flagged excerpt'), findsOneWidget);
    expect(find.text('Earlier fixture'), findsOneWidget);
    expect(find.text('Later fixture'), findsOneWidget);
    expect(find.textContaining('Jay'), findsNothing);
  });

  // Mutant: falling back to the child's broad concerns query for an alert
  // without an event ID requests unrelated sensitive data on this screen.
  testWidgets('an alert without an exact event ID does not load the vault',
      (tester) async {
    final api = _makeApi(withContext: true);
    await tester.pumpWidget(_harness(
      api: api,
      p15Enabled: true,
      alert: _socialAlert(eventId: ''),
    ));
    await tester.pumpAndSettle();

    expect(find.byType(PreviewUnavailableCard), findsOneWidget);
    expect(find.text('Flagged excerpt'), findsNothing);
    expect(find.text('Unlinked fixture'), findsNothing);
    expect(api.calls('GET', '/v1/social/events'), isEmpty);
  });

  // Mutant: forcing the P-15 switch branch to `if (false)` fails `p15AlertDetailScroll` / `p15Sender`.
  testWidgets('P-15 ON shows sender (#1059), can-be-wrong framing, Fix 2 Help Alex block Jay, #1065 vote footer, and NO Mark reviewed / encrypted banner',
      (tester) async {
    // #1735: "Help Alex block Jay" belongs to a line the child received, so this row is an inbound one.
    final api = _makeApi(direction: 'inbound');
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsOneWidget);
    expect(find.byKey(const ValueKey('p15Sender')), findsOneWidget);
    expect(find.textContaining('Jay'), findsWidgets);
    expect(find.byKey(const ValueKey('p15CanBeWrong')), findsOneWidget);

    // Forbidden elements: no "Mark reviewed", no "encrypted on device".
    expect(find.textContaining('Mark reviewed'), findsNothing);
    expect(find.textContaining('encrypted on device'), findsNothing);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('p15Action-helpBlock')), 150);
    expect(find.textContaining('Help'), findsWidgets);
    expect(find.textContaining('block'), findsWidgets);

    await tester.scrollUntilVisible(find.byKey(const ValueKey('p15VoteFooter')), 150);
    expect(find.byKey(const ValueKey('p15VoteFooter')), findsOneWidget);
    expect(find.text('Was OSRA right to flag this?'), findsOneWidget);
    expect(find.text('Concerning'), findsOneWidget);
    expect(find.text('Not concerning'), findsOneWidget);
  });

  // Mutant: changing `d.platform.toLowerCase() == 'ios'` to `'ios9'` fails `p15IphoneNotYet`.
  testWidgets('P-15 ON shows iPhone Not yet available state for iPhone-only child (Fix 8)', (tester) async {
    final api = _makeApi(platform: 'ios');
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('p15IphoneNotYet')), findsOneWidget);
    expect(find.text('Not yet available on iPhone'), findsOneWidget);
  });

  // U91 (#650): the preview's fallback is its own sentence. A network error
  // legitimately says "no connection"; an unrecognised failure must not borrow
  // the alerts-list string and tell the parent the wrong thing failed.
  // Mutant: passing `l10n.alertsLoadFailed` as the fallback fails this test.
  testWidgets('U91: an unrecognised preview failure falls back to the preview line, not the alerts list one',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthDate': '2014-06-15'},
          ],
          'devices': [
            {'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Galaxy S23', 'status': 'online'},
          ],
        },
      ),
      'GET /v1/social/events': (_) => throw StateError('preview_unavailable'),
    });
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    final en = lookupAppLocalizations(const Locale('en'));
    final card = find.byType(PreviewRetryCard);
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(en.p15PreviewLoadFailed)), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text(en.alertsLoadFailed)), findsNothing);
  });

  // Mutant: removing PreviewRetryCard branch in AlertDetailP15Body fails `PreviewRetryCard` & retry recovery.
  testWidgets('P-15 ON shows PreviewRetryCard on transient error and recovers on Retry (K31 note 3)',
      (tester) async {
    var shouldFail = true;
    final api = FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthDate': '2014-06-15'},
          ],
          'devices': [
            {'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Galaxy S23', 'status': 'online'},
          ],
        },
      ),
      'GET /v1/social/events': (_) {
        if (shouldFail) throw FakeNetworkError();
        return {
          'items': [
            {
              'id': 'ev-1',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Flagged excerpt',
              'createdAt': '2026-11-26T11:42:00Z',
            },
          ],
        };
      },
    });
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.byType(PreviewRetryCard), findsOneWidget);
    expect(find.byKey(const ValueKey('p15OpenSocial')), findsNothing);

    shouldFail = false;
    await tester.tap(find.descendant(of: find.byType(PreviewRetryCard), matching: find.bySubtype<ButtonStyleButton>()));
    await tester.pumpAndSettle();

    expect(find.byType(PreviewRetryCard), findsNothing);
    expect(find.text('Flagged excerpt'), findsOneWidget);
  });

  // Mutant: removing PreviewUnavailableCard branch in AlertDetailP15Body fails `PreviewUnavailableCard`.
  testWidgets('P-15 ON shows PreviewUnavailableCard when preview is expired/missing (K31 note 3)',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthDate': '2014-06-15'},
          ],
          'devices': [
            {'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Galaxy S23', 'status': 'online'},
          ],
        },
      ),
      'GET /v1/social/events': (_) => {'items': <Map<String, dynamic>>[]},
    });
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.byType(PreviewUnavailableCard), findsOneWidget);
    expect(find.byKey(const ValueKey('p15OpenSocial')), findsNothing);
  });

  // Mutant: dropping the `noPermission` branch in `AlertDetailP15Body` or removing the
  // `availability != SocialPreviewAvailability.noPermission` guard on the feedback footer
  // fails `PreviewUnavailableCard` or reveals the message / feedback buttons.
  testWidgets('P-15 ON shows PreviewUnavailableCard on 403 and hides the message and feedback',
      (tester) async {
    final api = FakeApiClient({
      ...standardRoutes(
        familyMe: {
          ...familyMeTwoChildren(),
          'children': [
            {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthDate': '2014-06-15'},
          ],
          'devices': [
            {'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Galaxy S23', 'status': 'online'},
          ],
        },
      ),
      'GET /v1/social/events': (_) => const FakeHttpError(
            403,
            {'error': 'permission_required', 'permission': 'social'},
          ),
    });
    await tester.pumpWidget(_harness(api: api, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(find.byType(PreviewUnavailableCard), findsOneWidget);
    expect(find.byKey(const ValueKey('p15OpenSocial')), findsNothing);
    expect(find.text('Flagged excerpt'), findsNothing);
    expect(find.byKey(const ValueKey('alertFeedbackConcerning')), findsNothing);
  });

  // Mutant: removing wrapping/flex constraints inside PreviewRetryCard or PreviewUnavailableCard
  // triggers a RenderFlex overflow at 320x568 @ 2.0x in EN or AR.
  testWidgets(
      'Bureau 320x568 @ 2.0x sweep covers PreviewRetryCard and PreviewUnavailableCard (expired + noPermission) in EN/AR light/dark',
      (tester) async {
    final baseFamily = {
      ...familyMeTwoChildren(),
      'children': [
        {'id': 'child-1', 'familyId': 'fam-1', 'displayName': 'Alex', 'birthDate': '2014-06-15'},
      ],
      'devices': [
        {'id': 'dev-1', 'childId': 'child-1', 'platform': 'android', 'model': 'Galaxy S23', 'status': 'online'},
      ],
    };

    final states = <(String, FakeRoute, Type)>[
      ('transientError', (_) => throw FakeNetworkError(), PreviewRetryCard),
      ('expired', (_) => {'items': <Map<String, dynamic>>[]}, PreviewUnavailableCard),
      (
        'noPermission',
        (_) => const FakeHttpError(403, {'error': 'permission_required', 'permission': 'social'}),
        PreviewUnavailableCard,
      ),
    ];

    for (final (label, route, expectedCard) in states) {
      final api = FakeApiClient({
        ...standardRoutes(familyMe: baseFamily),
        'GET /v1/social/events': route,
      });
      for (final locale in const [Locale('en'), Locale('ar')]) {
        for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
          tester.view.physicalSize = const Size(320, 568);
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(_harness(
            api: api,
            p15Enabled: true,
            locale: locale,
            themeMode: mode,
            textScale: 2.0,
          ));
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsOneWidget);
          await tester.scrollUntilVisible(
            find.byType(expectedCard),
            150,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'Overflow on $label ($locale $mode 320x568 @ 2.0x)',
          );
          expect(find.byType(expectedCard), findsOneWidget);
        }
      }
    }
  });

  // Mutant: ignoring `p15AlertDetailEnabledProvider` fails `alertDetailScroll` fallback.
  testWidgets('P-15 OFF falls back to legacy _SocialAlertDetailBody', (tester) async {
    final api = _makeApi();
    await tester.pumpWidget(_harness(api: api, p15Enabled: false));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('alertDetailScroll')), findsOneWidget);
    expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsNothing);
  });

  // Mutant: removing the P-15 switch fails `p15AlertDetailScroll` inside the 8-combo matrix (K31 note 1).
  testWidgets('Bureau 8-combo matrix: zero overflow across EN/AR x light/dark x 390/320-200%',
      (tester) async {
    final api = _makeApi();
    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
        for (final (size, scale) in const [
          (Size(390, 844), 1.0),
          (Size(320, 568), 2.0),
        ]) {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.reset);

          await tester.pumpWidget(_harness(
            api: api,
            p15Enabled: true,
            locale: locale,
            themeMode: mode,
            textScale: scale,
          ));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull,
              reason: 'Failed on $locale $mode $size @ ${scale}x');
          expect(find.byKey(const ValueKey('p15AlertDetailScroll')), findsOneWidget);
        }
      }
    }
  });

  // Mutant: selecting `primarySocialEventId` instead of `newestSocialEventId` or defaulting
  // `_subMessagesExpanded` to false fails newest-first ordering and combined-screen visibility (#1430).
  testWidgets(
      'grouped social alert shows newest flagged message first with older messages visible below on one screen (#1430)',
      (tester) async {
    final requestedQueries = <Map<String, dynamic>>[];
    final groupedAlert = Alert(
      id: 'alert-group-1',
      childId: 'child-1',
      deviceId: 'dev-1',
      severity: 'warning',
      category: 'social_concern',
      title: 'Social concern in WhatsApp',
      body: '3 concerning messages on WhatsApp',
      createdAt: DateTime.utc(2026, 12, 2, 10, 0),
      metadata: const {
        'app': 'whatsapp',
        'contact': 'Jay',
        'concernTypes': ['cyberbullying'],
        'flaggedCount': 3,
        'latestAt': '2026-12-02T10:02:00Z',
        'primarySocialEventId': 'ev-1',
        'latestSourceEventId': 'ev-3',
        'sourceEventIds': ['ev-1', 'ev-2', 'ev-3'],
      },
    );

    final api = FakeApiClient({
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
      'GET /v1/social/events': (req) {
        requestedQueries.add(Map<String, dynamic>.from(req.query));
        return {
          'items': [
            // Deliberately returned out of order to verify client-side newest-first sorting.
            {
              'id': 'ev-1',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Primary grouped excerpt',
              'createdAt': '2026-12-02T10:00:00Z',
            },
            {
              'id': 'ev-3',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Third grouped excerpt',
              'createdAt': '2026-12-02T10:02:00Z',
            },
            {
              'id': 'ev-2',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Second grouped excerpt',
              'createdAt': '2026-12-02T10:01:00Z',
            },
            {
              'id': 'unlinked-event',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Should never appear',
              'createdAt': '2026-12-02T10:03:00Z',
            },
          ],
        };
      },
    });

    await tester.pumpWidget(_harness(api: api, alert: groupedAlert, p15Enabled: true));
    await tester.pumpAndSettle();

    expect(
      requestedQueries.any((q) => q['eventIds'] == 'ev-1,ev-2,ev-3'),
      isTrue,
      reason: 'Expected grouped eventIds query, got $requestedQueries',
    );
    // #1430: newest message is shown first AND older messages are immediately visible below on one screen.
    expect(find.text('Third grouped excerpt'), findsOneWidget);
    expect(find.byKey(const ValueKey('p15GroupedSubMessagesToggle')), findsOneWidget);
    expect(find.byKey(const ValueKey('p15GroupedSubMessagesList')), findsOneWidget);
    expect(find.text('Second grouped excerpt'), findsOneWidget);
    expect(find.text('Primary grouped excerpt'), findsOneWidget);
    expect(find.text('Should never appear'), findsNothing);

    final newestY = tester.getTopLeft(find.text('Third grouped excerpt')).dy;
    final secondY = tester.getTopLeft(find.text('Second grouped excerpt')).dy;
    final oldestY = tester.getTopLeft(find.text('Primary grouped excerpt')).dy;
    expect(newestY, lessThan(secondY));
    expect(secondY, lessThan(oldestY));

    // Toggle collapses older messages while keeping the newest message on top.
    await tester.tap(find.byKey(const ValueKey('p15GroupedSubMessagesToggle')));
    await tester.pumpAndSettle();

    expect(find.text('Third grouped excerpt'), findsOneWidget);
    expect(find.byKey(const ValueKey('p15GroupedSubMessagesList')), findsNothing);
    expect(find.text('Second grouped excerpt'), findsNothing);
    expect(find.text('Primary grouped excerpt'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // ADR-0096: the header has the time of the newest message, 11:42. The line below it has its own when it differs by more
  // than a minute, older or newer. Mutants: only older ones; both times always; the second time only above the line.
  for (final (label, writtenAt, readAt, header, own) in [
    ('a minute older', '2026-11-26T11:41:00Z', '2026-11-26T11:41:00Z', ['Written '], null),
    ('more than a minute older', '2026-11-26T11:40:59.999Z', '2026-11-26T11:41:00Z', ['Written '], ['Written ']),
    ('a minute newer', '2026-11-26T11:43:00Z', '2026-11-26T11:43:00Z', ['Written '], null),
    ('more than a minute newer', '2026-11-26T11:43:00.001Z', '2026-11-26T11:44:00Z', ['Written '], ['Written ']),
    ('read ten minutes later', '2026-11-26T11:42:00Z', '2026-11-26T11:52:00Z', ['Written '], null),
    ('read more than ten minutes later', '2026-11-26T11:42:00Z', '2026-11-26T11:52:00.001Z', ['Written ', 'Read by OSRA '], null),
    ('older, and read much later', '2026-11-26T09:00:00Z', '2026-11-26T11:42:00Z', ['Written '], ['Written ', 'Read by OSRA ']),
  ]) {
    testWidgets('the times of an opened alert: $label', (tester) async {
      final alert = Alert(
        id: 'alert-times',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Social concern in WhatsApp',
        body: '1 concerning message on WhatsApp',
        createdAt: DateTime.utc(2026, 11, 26, 11, 55),
        metadata: const {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': ['cyberbullying'],
          'latestAt': '2026-11-26T11:55:00Z',
          'newestMessage': {'at': '2026-11-26T11:42:00Z', 'kind': 'written'},
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-1',
          'sourceEventIds': ['ev-1'],
        },
      );
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-1',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Excerpt ev-1',
                  'createdAt': '2026-11-26T11:55:00Z',
                  'writtenAt': writtenAt,
                  'capturedAt': readAt,
                },
              ],
            },
      });
      await tester.pumpWidget(_harness(api: api, alert: alert, p15Enabled: true));
      await tester.pumpAndSettle();
      void lines(String key, List<String>? starts) {
        final text = find.byKey(ValueKey(key));
        if (starts == null) return expect(text, findsNothing);
        final shown = tester.widget<Text>(text).data!.split('\n');
        expect(shown, [for (final start in starts) startsWith(start)]);
      }
      lines('p15Time', header);
      lines('p15NewestReadAt', own);
      // The older layout has only the header, and adds the second time when the header is about this message.
      await tester.pumpWidget(_harness(api: api, alert: alert, p15Enabled: false));
      await tester.pumpAndSettle();
      lines('alertDetailCountLatest', header);
    });
  }

  // ADR-0096: a message that waited on the phone. Mutants: the time it reached the server; no time for the newest one.
  for (final (readAt, shown) in [('2026-11-26T09:15:00Z', true), ('2026-11-26T11:41:30Z', false)]) {
    testWidgets('a message shows when it was read, not when it arrived: $readAt', (tester) async {
      final alert = Alert(
        id: 'alert-late-2',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Social concern in WhatsApp',
        body: '1 concerning message on WhatsApp',
        createdAt: DateTime.utc(2026, 11, 26, 11, 42),
        metadata: const {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': ['cyberbullying'],
          'latestAt': '2026-11-26T11:42:00Z',
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-1',
          'sourceEventIds': ['ev-1'],
        },
      );
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/social/events': (_) => {
              'items': [
                {
                  'id': 'ev-1',
                  'childId': 'child-1',
                  'app': 'whatsapp',
                  'contact': 'Jay',
                  'preview': 'Excerpt ev-1',
                  'createdAt': '2026-11-26T11:42:00Z',
                  'capturedAt': readAt,
                },
              ],
            },
      });
      await tester.pumpWidget(_harness(api: api, alert: alert, p15Enabled: true));
      await tester.pumpAndSettle();
      final time = find.byKey(const ValueKey('p15NewestReadAt'));
      expect(time, shown ? findsOneWidget : findsNothing);
      if (shown) {
        expect(
          tester.widget<Text>(time).data,
          startsWith('Read by OSRA '),
        );
      }
    });
  }

  // ADR-0096: the line stands under exactly the messages the server names, on top and in the list below.
  // Mutants: the note under every message; only under the newest; only in the list.
  for (final repeats in [
    <String>[],
    ['ev-2'],
    ['ev-1'],
    ['ev-1', 'ev-2'],
  ]) {
    testWidgets('a message that may have been told before says so: $repeats', (tester) async {
      final alert = Alert(
        id: 'alert-late-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'social_concern',
        title: 'Social concern in WhatsApp',
        body: '2 concerning messages on WhatsApp',
        createdAt: DateTime.utc(2026, 11, 26, 6, 0),
        metadata: {
          'app': 'whatsapp',
          'contact': 'Jay',
          'concernTypes': const ['cyberbullying'],
          'flaggedCount': 2,
          'latestAt': '2026-11-26T11:42:00Z',
          'primarySocialEventId': 'ev-1',
          'latestSourceEventId': 'ev-2',
          'sourceEventIds': const ['ev-1', 'ev-2'],
          if (repeats.isNotEmpty) 'maybeRepeatEventIds': repeats,
        },
      );
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/social/events': (_) => {
              'items': [
                for (final (id, at) in [('ev-1', '06:00'), ('ev-2', '11:42')])
                  {
                    'id': id,
                    'childId': 'child-1',
                    'app': 'whatsapp',
                    'contact': 'Jay',
                    'preview': 'Excerpt $id',
                    'createdAt': '2026-11-26T$at:00Z',
                  },
              ],
            },
      });
      await tester.pumpWidget(_harness(api: api, alert: alert, p15Enabled: true));
      await tester.pumpAndSettle();
      expect(find.text('Excerpt ev-1'), findsOneWidget);
      expect(find.text('Excerpt ev-2'), findsOneWidget);
      for (final id in ['ev-1', 'ev-2']) {
        expect(find.byKey(ValueKey('p15MaybeTold-$id')), repeats.contains(id) ? findsOneWidget : findsNothing);
      }
      expect(find.text('OSRA may have already told you about this message.'), findsNWidgets(repeats.length));
    });
  }

  testWidgets(
    'P-15 grouped alert without latestSourceEventId uses last stored sourceEventIds entry over older primary outside the list (#1430)',
    (tester) async {
      // Codex #1459 compatibility fixture: when `latestSourceEventId` is absent and an older
      // `primarySocialEventId` sits outside a capped `sourceEventIds` list, `newestSocialEventId`
      // must pick the last valid ID from `metadata['sourceEventIds']`, never the appended primary.
      final alert = Alert(
        id: 'a-1430-compat',
        childId: 'child-1',
        severity: 'warning',
        category: 'social_concern',
        title: '3 messages from Jay on WhatsApp',
        body: '3 messages from Jay on WhatsApp',
        createdAt: DateTime.utc(2026, 12, 2, 10, 0),
        lastActivityAt: DateTime.utc(2026, 12, 2, 10, 5),
        acknowledged: false,
        metadata: const {
          'app': 'whatsapp',
          'contact': 'Jay',
          'flaggedCount': 3,
          'primarySocialEventId': 'ev-old-primary',
          'sourceEventIds': ['ev-mid', 'ev-newest'],
        },
      );
      expect(alert.newestSocialEventId, 'ev-newest');

      final api = FakeApiClient({
        'GET /v1/social/events': (_) => {
          'items': [
            {
              'id': 'ev-old-primary',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Old primary excerpt',
              'createdAt': '2026-12-02T10:00:00Z',
            },
            {
              'id': 'ev-mid',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Middle retained excerpt',
              'createdAt': '2026-12-02T10:01:00Z',
            },
            {
              'id': 'ev-newest',
              'childId': 'child-1',
              'app': 'whatsapp',
              'contact': 'Jay',
              'preview': 'Newest retained excerpt',
              'createdAt': '2026-12-02T10:02:00Z',
            },
          ],
        },
      });

      await tester.pumpWidget(_harness(api: api, alert: alert, p15Enabled: true));
      await tester.pumpAndSettle();

      expect(find.text('Newest retained excerpt'), findsOneWidget);
      expect(find.text('Middle retained excerpt'), findsOneWidget);
      expect(find.text('Old primary excerpt'), findsOneWidget);

      final newestY = tester.getTopLeft(find.text('Newest retained excerpt')).dy;
      final midY = tester.getTopLeft(find.text('Middle retained excerpt')).dy;
      final oldY = tester.getTopLeft(find.text('Old primary excerpt')).dy;
      expect(newestY, lessThan(midY));
      expect(midY, lessThan(oldY));
      expect(tester.takeException(), isNull);
    },
  );
}
