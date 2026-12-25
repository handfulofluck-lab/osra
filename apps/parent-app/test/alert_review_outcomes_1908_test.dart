import 'dart:async';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_acknowledge_button.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alert_review.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/social/social_vote_controls.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/providers/onboarding_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

const _ack = '/v1/alerts/alert-1/ack';
const _feedback = '/v1/social/events/ev-2/feedback';
final _now = DateTime.utc(2026, 12, 24, 12);

Map<String, dynamic> _alertJson({
  int count = 2,
  bool acknowledged = false,
  String latest = 'ev-2',
  List<String> sources = const ['ev-1', 'ev-2'],
  String category = 'social_concern',
}) =>
    {
      'id': 'alert-1',
      'childId': 'child-1',
      'severity': 'warning',
      'category': category,
      'title': 'Concerning message',
      'body': '',
      'attemptCount': count,
      'acknowledged': acknowledged,
      'createdAt': _now.subtract(const Duration(minutes: 20)).toIso8601String(),
      'lastActivityAt':
          _now.subtract(Duration(minutes: 10 - count)).toIso8601String(),
      'metadata': {
        'app': 'whatsapp',
        'contact': 'Jay',
        'concernTypes': ['cyberbullying'],
        'flaggedCount': count,
        'primarySocialEventId': sources.first,
        'latestSourceEventId': latest,
        'sourceEventIds': sources,
      },
    };

Map<String, dynamic> _event(String id, String preview,
        {String direction = 'inbound', int minutesAgo = 10}) =>
    {
      'id': id,
      'childId': 'child-1',
      'app': 'whatsapp',
      'contact': 'Jay',
      'preview': preview,
      'flaggedDirection': direction,
      'createdAt': _now.subtract(Duration(minutes: minutesAgo)).toIso8601String(),
    };

/// The phone flags a third message while the parent answers: the review is refused and the alert grows.
FakeApiClient _growingApi() {
  var grown = false;
  final events = [..._twoEvents, _event('ev-3', 'Third line', minutesAgo: 1)];
  return _api(
    alert: () => grown
        ? _alertJson(count: 3, latest: 'ev-3', sources: ['ev-1', 'ev-2', 'ev-3'])
        : _alertJson(),
    events: (req) {
      final asked = '${req.query['eventIds'] ?? req.query['eventId']}'.split(',');
      return {
        'items': [
          for (final e in events)
            if (asked.contains(e['id'])) e,
        ],
      };
    },
    review: (_) {
      if (grown) return {'alert': _alertJson(count: 3, acknowledged: true)};
      grown = true;
      return FakeHttpError(409, {'error': 'alert_changed', 'alert': _alertJson(count: 3)});
    },
    more: {
      'POST /v1/social/events/ev-3/feedback': (req) => {
            'feedback': {'verdict': req.body['verdict'], 'parentDisplayName': 'QA'},
          },
    },
  );
}

final _twoEvents = [
  _event('ev-1', 'First line', minutesAgo: 12),
  _event('ev-2', 'Second line', minutesAgo: 8),
];

FakeApiClient _api({
  FakeRoute? review,
  FakeRoute? events,
  Map<String, dynamic> Function()? alert,
  FakeRoute? vote,
  Map<String, FakeRoute> more = const {},
}) =>
    FakeApiClient({
      ...standardRoutes(),
      ...more,
      'GET /v1/alerts': (_) => {
            'items': [(alert ?? _alertJson)()],
            'total': 1,
            'page': 1,
            'limit': 50,
          },
      'GET /v1/social/events': events ??
          (req) {
            final asked = {
              ...?(req.query['eventIds'] as String?)?.split(','),
              if (req.query['eventId'] != null) '${req.query['eventId']}',
            };
            return {
              'items': [
                for (final e in _twoEvents)
                  if (asked.isEmpty || asked.contains(e['id'])) e,
              ],
            };
          },
      'POST $_feedback': vote ??
          (req) => {
                'feedback': {
                  'verdict': req.body['verdict'],
                  'parentDisplayName': 'QA',
                  'firstVotedAt': '2026-12-24T11:59:00Z',
                  'lastChangedAt': '2026-12-24T11:59:00Z',
                },
              },
      'DELETE $_feedback': (_) => {'feedback': null},
      'POST $_ack': review ?? (_) => {'alert': _alertJson(acknowledged: true)},
    });

Widget _app(
  FakeApiClient api, {
  bool p15 = true,
  Alert? alert,
  Locale locale = const Locale('en'),
  ThemeMode mode = ThemeMode.light,
  double textScale = 1,
}) {
  final router = GoRouter(
    initialLocation: '/alerts/alert-1',
    routes: [
      GoRoute(
        path: '/alerts',
        builder: (_, __) => const Scaffold(body: Text('ALERTS')),
        routes: [
          GoRoute(
            path: ':id',
            builder: (_, __) => AlertDetailScreen(
              alertId: 'alert-1',
              initialAlert: alert ?? Alert.fromJson(_alertJson()),
              nowProvider: () => _now,
            ),
          ),
        ],
      ),
    ],
  );
  return RepaintBoundary(
    key: const ValueKey('frameRoot'),
    child: ProviderScope(
    key: UniqueKey(),
    overrides: [
      apiClientProvider.overrideWithValue(api),
      p15AlertDetailEnabledProvider.overrideWithValue(p15),
    ],
    child: MaterialApp.router(
      debugShowCheckedModeBanner: false,
      locale: locale,
      theme: withFrameFonts(AppTheme.light),
      darkTheme: withFrameFonts(AppTheme.dark),
      themeMode: mode,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      routerConfig: router,
    ),
  ));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.scrollUntilVisible(target, 150,
      scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(target);
  await _settle(tester);
  await tester.tap(target);
  await _settle(tester);
}

/// Lets the Undo window pass.
Future<void> _undoEnds(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(kAckUndoWindow + const Duration(milliseconds: 500));
  await _settle(tester);
}

const _notice = ValueKey('alertReviewNotice');
const _action = ValueKey('alertReviewAction');
const _pending = ValueKey('alertReviewPending');
const _confirmed = ValueKey('alertReviewConfirmed');

/// The part of [target] that is inside the screen below the app bar.
bool _isInView(WidgetTester tester, Finder target) {
  if (target.evaluate().isEmpty) return false;
  final rect = tester.getRect(target);
  final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
  return rect.top >= kToolbarHeight && rect.bottom <= screen.height;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadFrameFonts);
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({kOnboardingCompleteKey: true});
  });

  Future<void> answer(WidgetTester tester, FakeApiClient api) async {
    await tester.pumpWidget(_app(api));
    await _settle(tester);
    await _tap(tester, find.text('Concerning'));
    await _undoEnds(tester);
  }

  group('#1908 the screen says what became of the review', () {
    testWidgets('"Reviewed" appears only after the server confirms, and no second review starts',
        (tester) async {
      final reply = Completer<Object?>();
      final api = _api(review: (_) => FakeDeferred(reply.future));
      await answer(tester, api);

      expect(find.byKey(_pending), findsOneWidget);
      // Mutant: showing "Reviewed" when the request starts.
      expect(find.text('Reviewed'), findsNothing);
      // Mutant: leaving the choices enabled lets an answer change under a review that is on its way.
      for (final button in tester.widgetList<OutlinedButton>(find.descendant(
          of: find.byType(SocialVoteControls),
          matching: find.byWidgetPredicate((w) => w is OutlinedButton)))) {
        expect(button.onPressed, isNull);
      }
      expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Clear vote'))
              .onPressed,
          isNull);

      reply.complete({'alert': _alertJson(acknowledged: true)});
      await _settle(tester);
      expect(find.byKey(_pending), findsNothing);
      expect(find.byKey(_confirmed), findsOneWidget);
      expect(api.calls('POST', _ack), hasLength(1));
    });

    final failures = <(String, FakeRoute, String, bool)>[
      ('offline', (_) => const FakeNetworkError(),
        "Couldn't mark as reviewed. Check your connection and try again.", true),
      ('server error', (_) => const FakeHttpError(503),
        "Your answer was saved. We couldn't mark this alert as reviewed. Try again.", true),
      ('too many requests', (_) => const FakeHttpError(429),
        'Too many requests right now. Wait a little and try again.', true),
      ('not allowed',
        (_) => const FakeHttpError(403, {'error': 'permission_required', 'permission': 'alerts'}),
        'Your answer was saved. Ask your family owner to let you mark alerts as reviewed.', false),
      ('another message',
        (_) => FakeHttpError(409, {'error': 'alert_changed', 'alert': _alertJson(count: 3)}),
        'Another message was flagged. Review it to clear this alert.', false),
      ('changed without a new message',
        (_) => FakeHttpError(409, {'error': 'alert_changed', 'alert': _alertJson()}),
        'This alert was updated. Check it again before marking it as reviewed.', false),
      ('reviewed elsewhere at a later count',
        (_) => {'alert': _alertJson(count: 3, acknowledged: true)},
        'Another message was flagged. Review it to clear this alert.', false),
    ];
    for (final (name, route, text, retry) in failures) {
      // Mutants: one text for all failures, Retry where a retry cannot help, "Reviewed" for a version
      // the parent has not seen.
      testWidgets('$name: its own sentence, retry: $retry', (tester) async {
        final api = _api(review: route);
        await answer(tester, api);
        expect(find.descendant(of: find.byKey(_notice), matching: find.text(text)),
            findsOneWidget);
        expect(find.widgetWithText(TextButton, 'Retry'),
            retry ? findsOneWidget : findsNothing);
        expect(find.byKey(_confirmed), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
        expect(api.calls('POST', _ack), hasLength(1));
        // It stays.
        await tester.pump(const Duration(seconds: 30));
        expect(find.byKey(_notice), findsOneWidget);
        final node = tester.getSemantics(find.text(text));
        expect(node.flagsCollection.isLiveRegion, isTrue);
      });
    }

    testWidgets('Retry sends the same count again and never the answer', (tester) async {
      var calls = 0;
      final api = _api(
          review: (_) => ++calls == 1
              ? const FakeHttpError(503)
              : {'alert': _alertJson(acknowledged: true)});
      await answer(tester, api);
      expect(tester.getSize(find.byKey(_action)).height, greaterThanOrEqualTo(48));
      await _tap(tester, find.byKey(_action));
      expect([for (final c in api.calls('POST', _ack)) c.body],
          [{'seenCount': 2}, {'seenCount': 2}]);
      expect(api.calls('POST', _feedback), hasLength(1));
      expect(find.byKey(_confirmed), findsOneWidget);
    });

    testWidgets('a changed answer removes the notice under the old one', (tester) async {
      final api = _api(review: (_) => const FakeHttpError(503));
      await answer(tester, api);
      expect(find.byKey(_notice), findsOneWidget);
      await _tap(tester, find.text('Clear vote'));
      expect(find.byKey(_notice), findsNothing);
      await _undoEnds(tester);
      expect(api.calls('POST', _ack), hasLength(1));
    });

    for (final (size, scale) in const [(Size(390, 844), 1.0), (Size(320, 568), 2.0)]) {
      testWidgets('another message at ${size.width.toInt()} px: the way to it, and an answer that clears the alert',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final api = _growingApi();
        await tester.pumpWidget(_app(api, textScale: scale));
        await _settle(tester);
        await _tap(tester, find.text('Concerning'));
        await _undoEnds(tester);

        // Mutant: the notice leaves the screen while the new message loads, and stays out of view.
        expect(_isInView(tester, find.text('Another message was flagged. Review it to clear this alert.')),
            isTrue);
        final controls = tester.widget<SocialVoteControls>(
            find.byType(SocialVoteControls, skipOffstage: false));
        expect(controls.eventId, 'ev-3');
        // No answer is chosen for the new message.
        expect(find.text('Clear vote', skipOffstage: false), findsNothing);

        // Mutant: no way from the notice to the message.
        final see = find.widgetWithText(TextButton, 'See message');
        expect(tester.getSize(see).height, greaterThanOrEqualTo(48));
        await _tap(tester, see);
        expect(_isInView(tester, find.text('Third line')), isTrue);
        expect(
            tester.getTopLeft(find.text('Third line')).dy,
            lessThan(tester
                .getTopLeft(find.text('Second line', skipOffstage: false))
                .dy));

        await _tap(tester, find.text('Not concerning'));
        // The notice belonged to the earlier answer.
        expect(find.byKey(_notice, skipOffstage: false), findsNothing);
        await _undoEnds(tester);
        expect([for (final c in api.calls('POST', _ack)) c.body],
            [{'seenCount': 2}, {'seenCount': 3}]);
        expect(find.byKey(_confirmed, skipOffstage: false), findsOneWidget);
      });
    }

    testWidgets('a parent who has scrolled up to read is not pulled back down', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final growing = _growingApi();
      await tester.pumpWidget(_app(growing, textScale: 2));
      await _settle(tester);
      await _tap(tester, find.text('Concerning'));
      // The buttons are just below the screen, so they still exist.
      final footer = find.byType(AlertReviewFooter, skipOffstage: false);
      final position = tester.state<ScrollableState>(find.byType(Scrollable).first).position;
      position.jumpTo(position.pixels - (568 - tester.getTopLeft(footer).dy) - 60);
      await _settle(tester);
      expect(tester.getTopLeft(footer).dy, greaterThan(568));
      final before = position.pixels;
      await _undoEnds(tester);
      expect(growing.calls('POST', _ack), hasLength(1));
      // Mutant: always scrolling to the notice.
      expect(position.pixels, lessThanOrEqualTo(before));
      expect(_isInView(tester, find.byKey(_notice, skipOffstage: false)), isFalse);
    });

    testWidgets('no "See message" before the new message is there', (tester) async {
      // The refresh still returns the old alert.
      final api = _api(
          review: (_) => FakeHttpError(409, {'error': 'alert_changed', 'alert': _alertJson(count: 3)}));
      await answer(tester, api);
      expect(find.byKey(_notice), findsOneWidget);
      // Mutant: a button that leads to the message the parent has just answered.
      expect(find.text('See message'), findsNothing);
    });

    testWidgets('after the screen is closed, a failure that can be retried is still told', (tester) async {
      var calls = 0;
      final api = _api(
          review: (_) => ++calls == 1
              ? const FakeHttpError(503)
              : {'alert': _alertJson(acknowledged: true)});
      await tester.pumpWidget(_app(api));
      await _settle(tester);
      await _tap(tester, find.text('Concerning'));
      await tester.tap(find.byType(BackButtonIcon));
      await _undoEnds(tester);
      expect(find.text('ALERTS'), findsOneWidget);
      // Mutant: relying on the closed screen's notice says nothing at all.
      expect(find.text("Couldn't mark as reviewed. Try again."), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await _settle(tester);
      expect(api.calls('POST', _ack), hasLength(2));
      expect(api.calls('POST', _feedback), hasLength(1));
    });

    testWidgets('after the screen is closed, a changed alert stays silent', (tester) async {
      final api = _api(
          review: (_) => FakeHttpError(409, {'error': 'alert_changed', 'alert': _alertJson(count: 3)}));
      await tester.pumpWidget(_app(api));
      await _settle(tester);
      await _tap(tester, find.text('Concerning'));
      await tester.tap(find.byType(BackButtonIcon));
      await _undoEnds(tester);
      expect(api.calls('POST', _ack), hasLength(1));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('the plain button waits for the server too', (tester) async {
      final reply = Completer<Object?>();
      final api = _api(
        events: (_) => {'items': <Object>[]},
        review: (_) => FakeDeferred(reply.future),
      );
      await tester.pumpWidget(_app(api));
      await _settle(tester);
      await _tap(tester, find.byKey(const ValueKey('p15MarkReviewed')));
      expect(find.text('Marking as reviewed…'), findsWidgets);
      expect(find.text('Reviewed'), findsNothing);
      await _undoEnds(tester);
      expect(find.text('Marking as reviewed…'), findsOneWidget);
      expect(find.text('Reviewed'), findsNothing);
      reply.complete({'alert': _alertJson(acknowledged: true)});
      await _settle(tester);
      expect(find.text('Reviewed'), findsOneWidget);
    });
  });

  group('an answer lands on the message that is on the screen', () {
    for (final p15 in [true, false]) {
      final page = p15 ? 'P-15' : 'the older page';

      testWidgets('$page: the answer goes to the newest message, which is shown', (tester) async {
        await tester.pumpWidget(_app(_api(), p15: p15));
        await _settle(tester);
        await tester.scrollUntilVisible(find.byType(SocialVoteControls), 150,
            scrollable: find.byType(Scrollable).first);
        expect(tester.widget<SocialVoteControls>(find.byType(SocialVoteControls)).eventId, 'ev-2');
      });

      for (final (name, items) in <(String, List<Map<String, dynamic>>)>[
        ('missing', [_event('ev-1', 'First line')]),
        ('without a text', [_event('ev-1', 'First line'), _event('ev-2', '')]),
      ]) {
        // Mutant: any loaded message of the alert enables the answer for the newest one.
        testWidgets('$page: newest message $name, no answer, "Mark as reviewed" instead', (tester) async {
          final api = _api(events: (_) => {'items': items});
          await tester.pumpWidget(_app(api, p15: p15));
          await _settle(tester);
          final mark = find.text('Mark as reviewed');
          await tester.scrollUntilVisible(mark, 150,
              scrollable: find.byType(Scrollable).first);
          expect(mark, findsOneWidget);
          expect(find.byType(SocialVoteControls), findsNothing);
          if (p15) {
            await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
            await _settle(tester);
            // The explanation takes the newest message's place, the older one stays below it.
            // Mutant: the older message moves up and passes for the newest.
            final gone = find.byType(PreviewUnavailableCard, skipOffstage: false);
            final older = find.text('First line', skipOffstage: false);
            expect(gone, findsOneWidget);
            expect(older, findsOneWidget);
            expect(tester.getTopLeft(gone).dy, lessThan(tester.getTopLeft(older).dy));
          }
        });
      }

      testWidgets('$page: no answer while loading, none after a failed load', (tester) async {
        final reply = Completer<Object?>();
        final api = _api(events: (_) => FakeDeferred(reply.future));
        await tester.pumpWidget(_app(api, p15: p15));
        await _settle(tester);
        expect(find.byType(SocialVoteControls, skipOffstage: false), findsNothing);
        reply.complete(const FakeHttpError(503));
        await _settle(tester);
        await tester.scrollUntilVisible(find.text('Mark as reviewed'), 150,
            scrollable: find.byType(Scrollable).first);
        expect(find.byType(SocialVoteControls), findsNothing);
      });
    }

    testWidgets('a general alert asks for its own message, not for the last page of the app', (tester) async {
      final api = _api();
      await tester.pumpWidget(_app(api,
          alert: Alert.fromJson(_alertJson(category: 'cyberbullying'))));
      await _settle(tester);
      await tester.scrollUntilVisible(find.byType(SocialVoteControls), 150,
          scrollable: find.byType(Scrollable).first);
      // Mutant: reading the child's latest 50 messages and matching the app name.
      expect(api.calls('GET', '/v1/social/events').single.query['eventId'], 'ev-2');
    });

    testWidgets('who wrote it stays open when the messages disagree or the newest is missing', (tester) async {
      Future<String> sender(List<Map<String, dynamic>> items) async {
        await tester.pumpWidget(_app(_api(events: (_) => {'items': items})));
        await _settle(tester);
        return tester.widget<Text>(find.byKey(const ValueKey('p15Sender'))).data!;
      }

      expect(await sender(_twoEvents), contains('From'));
      // Mutant: leaving out the message without a text.
      expect(await sender([_event('ev-1', '', direction: 'outbound'), _event('ev-2', 'Second line')]),
          contains('Chat with'));
      // Mutant: taking the older message's side for the whole alert.
      expect(await sender([_event('ev-1', 'First line')]), contains('Chat with'));
    });
  });

  group('Home "Mark all as reviewed"', () {
    Future<void> openHomeAndReview(WidgetTester tester, FakeApiClient api) async {
      final router = GoRouter(routes: [
        GoRoute(path: '/', builder: (_, __) => const DashboardScreen()),
      ]);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p07HomeEnabledProvider.overrideWithValue(true),
          clockProvider.overrideWithValue(() => _now),
        ],
        child: MaterialApp.router(
          theme: AppTheme.light,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          routerConfig: router,
        ),
      ));
      await _settle(tester);
      final button = find.byKey(const ValueKey('homeSafetyAlertsMarkReviewedButton'));
      await tester.scrollUntilVisible(button, 120,
          scrollable: find.descendant(
              of: find.byKey(const ValueKey('p07HomeList')), matching: find.byType(Scrollable)));
      await _settle(tester);
      await tester.tap(button);
      await _settle(tester);
    }

    testWidgets('a group that grows during Undo comes back at once and is not reviewed', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var count = 2;
      final api = FakeApiClient({
        ...standardRoutes(unacked: 1),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (_) => {
              'items': [_alertJson(count: count)], 'total': 1, 'page': 1, 'limit': 50, 'meta': {'total': 1}},
        'POST $_ack': (_) => {'ok': true},
      });
      await openHomeAndReview(tester, api);
      final card = find.byKey(const ValueKey('homeSafetyAlertsCard'));
      expect(card, findsNothing);
      count = 3;
      final scope = ProviderScope.containerOf(tester.element(find.byType(DashboardScreen)));
      scope.invalidate(unacknowledgedAlertsProvider);
      scope.invalidate(alertsProvider);
      await _settle(tester);
      // Mutant: hiding by id alone hides a message nobody has seen.
      expect(card, findsOneWidget);
      await _undoEnds(tester);
      expect(api.calls('POST', _ack), isEmpty);
      expect(card, findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
    });

    testWidgets('sends the counts on the card and keeps the group that grew', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var chatCount = 2;
      var tamperOpen = true;
      Map<String, dynamic> tamper() => {
            'id': 'tamper-1',
            'childId': 'child-1',
            'severity': 'warning',
            'category': 'tamper',
            'title': 'Location turned off',
            'body': '',
            'createdAt': _now.toIso8601String(),
            'acknowledged': false,
            'metadata': {'type': 'location_disabled'},
          };
      final api = FakeApiClient({
        ...standardRoutes(unacked: 2),
        'GET /v1/controls/children/child-1/status': (_) => {'paused': false},
        'GET /v1/controls/children/child-2/status': (_) => {'paused': false},
        'GET /v1/alerts': (_) {
          final items = [_alertJson(count: chatCount), if (tamperOpen) tamper()];
          return {'items': items, 'total': items.length, 'page': 1, 'limit': 50, 'meta': {'total': items.length}};
        },
        'POST $_ack': (_) {
          chatCount = 3;
          return FakeHttpError(409, {'error': 'alert_changed', 'alert': _alertJson(count: 3)});
        },
        'POST /v1/alerts/tamper-1/ack': (_) {
          tamperOpen = false;
          return {'ok': true};
        },
      });
      await openHomeAndReview(tester, api);
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsNothing);
      await _undoEnds(tester);
      // Mutant: no count closes the group with a message nobody has seen.
      expect(api.calls('POST', _ack).single.body, {'seenCount': 2});
      expect(api.calls('POST', '/v1/alerts/tamper-1/ack'), hasLength(1));
      expect(find.text('Another message was flagged. Review it to clear this alert.'), findsOneWidget);
      // Mutant: hiding by id alone keeps the grown group off Home.
      expect(find.byKey(const ValueKey('homeSafetyAlertsCard')), findsOneWidget);
      final scope = ProviderScope.containerOf(tester.element(find.byType(DashboardScreen)));
      expect(scope.read(alertsSeenProvider).seenVersions, isEmpty);
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
    });
  });

  group('every language, small phone, large text', () {
    final states = <(String, FakeRoute)>[
      ('pending', (_) => FakeDeferred(Completer<Object?>().future)),
      ('reviewed', (_) => {'alert': _alertJson(acknowledged: true)}),
      ('new-message', (_) => FakeHttpError(409, {'alert': _alertJson(count: 3)})),
      ('updated', (_) => FakeHttpError(409, {'alert': _alertJson()})),
      ('not-allowed', (_) => const FakeHttpError(403)),
      ('offline', (_) => const FakeNetworkError()),
      ('failed', (_) => const FakeHttpError(503)),
      ('too-many', (_) => const FakeHttpError(429)),
    ];
    for (final locale in AppLocalizations.supportedLocales) {
      testWidgets('$locale', (tester) async {
        addTearDown(tester.view.reset);
        final l10n = lookupAppLocalizations(locale);
        for (final (name, route) in states) {
          for (final (size, scale, mode) in const [
            (Size(390, 844), 1.0, ThemeMode.light),
            (Size(320, 568), 2.0, ThemeMode.dark),
          ]) {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1;
            await tester.pumpWidget(_app(
                name == 'new-message' ? _growingApi() : _api(review: route),
                locale: locale, mode: mode, textScale: scale));
            await _settle(tester);
            await _tap(tester, find.text(l10n.flagVoteConcerning));
            await _undoEnds(tester);
            final slot = find.byKey(switch (name) {
              'pending' => _pending,
              'reviewed' => _confirmed,
              _ => _notice,
            });
            expect(slot, findsOneWidget, reason: '$name $locale $size');
            await tester.ensureVisible(slot);
            await _settle(tester);
            expect(tester.takeException(), isNull, reason: '$name $locale $size');
            await maybeCaptureFrame(tester,
                '${locale.languageCode}-$name-${size.width.toInt()}-${mode.name}.png');
            if (name == 'new-message') {
              await _tap(tester, find.text(l10n.alertReviewSeeMessage));
              expect(_isInView(tester, find.text('Third line')), isTrue, reason: '$locale $size');
              expect(tester.takeException(), isNull, reason: '$name $locale $size');
              await maybeCaptureFrame(tester,
                  '${locale.languageCode}-new-message-opened-${size.width.toInt()}-${mode.name}.png');
            }
            if (name == 'pending') {
              // Leave with the request open: unmounting must not throw.
              await tester.pumpWidget(const SizedBox());
            }
          }
        }
      });
    }
  });
}
