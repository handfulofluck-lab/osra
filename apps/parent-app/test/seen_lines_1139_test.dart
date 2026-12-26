import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_p15.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/seen_lines.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// ADR-0088 (#1139): the Parent app reports the flagged lines that were really on the screen, and nothing else.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> wait(WidgetTester tester, [int checks = 3]) async {
    for (var i = 0; i < checks; i++) {
      await tester.pump(SeenLinesScope.checkEvery);
    }
  }

  group('what counts as seen', () {
    late List<String> seen;
    late ScrollController scroll;
    final navigator = GlobalKey<NavigatorState>();

    /// A list 400 high with one line per entry of [heights].
    Future<void> pumpLines(WidgetTester tester, List<double> heights, {bool enabled = true}) async {
      seen = [];
      scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(MaterialApp(
        navigatorKey: navigator,
        home: Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: 400,
            child: TickerMode(
              enabled: enabled,
              child: SeenLinesScope(
                onSeen: seen.addAll,
                child: ListView(
                  controller: scroll,
                  children: [
                    for (var i = 0; i < heights.length; i++)
                      SeenLine(eventId: 'l$i', rowHeight: 40, child: SizedBox(height: heights[i])),
                  ],
                ),
              ),
            ),
          ),
        ),
      ));
    }

    // Mutants: report every line that is built (the list builds more than it shows), or one half in view.
    testWidgets('a line below the edge or cut by it is not seen until it is scrolled in', (tester) async {
      await pumpLines(tester, [150, 150, 150, 150]);
      await wait(tester);
      expect(seen, ['l0', 'l1']);
      scroll.jumpTo(200);
      await wait(tester);
      expect(seen, ['l0', 'l1', 'l2', 'l3']);
      await wait(tester);
      expect(seen, hasLength(4), reason: 'each line once');
    });

    // Mutant: one check is enough.
    testWidgets('a line that only flies past is not seen', (tester) async {
      await pumpLines(tester, [390, 390, 390]);
      scroll.jumpTo(390);
      await wait(tester, 1);
      scroll.jumpTo(780);
      await wait(tester);
      expect(seen, ['l2']);
    });

    // Mutants: the top edge alone is enough; or the whole line must fit at once, so a long one never counts.
    testWidgets('a line longer than the screen is seen once its end was in view too', (tester) async {
      await pumpLines(tester, [900]);
      await wait(tester);
      expect(seen, isEmpty);
      scroll.jumpTo(250);
      await wait(tester);
      expect(seen, isEmpty);
      scroll.jumpTo(500);
      await wait(tester);
      expect(seen, ['l0']);
    });

    // Mutant: the bottom edge alone is enough.
    testWidgets('a line whose beginning was never in view is not seen', (tester) async {
      await pumpLines(tester, [900]);
      scroll.jumpTo(500);
      await wait(tester);
      expect(seen, isEmpty);
    });

    // Mutant: both edges are enough, whatever was between them.
    testWidgets('a long line whose middle was skipped is not seen', (tester) async {
      await pumpLines(tester, [1300]);
      await wait(tester);
      scroll.jumpTo(900);
      await wait(tester);
      expect(seen, isEmpty);
      scroll.jumpTo(300);
      await wait(tester);
      scroll.jumpTo(600);
      await wait(tester);
      expect(seen, ['l0']);
    });

    // Mutant: parts that only touch are joined, although the row at the seam was cut in two both times.
    testWidgets('the parts of a long line must overlap by a row', (tester) async {
      await pumpLines(tester, [770]);
      await wait(tester);
      scroll.jumpTo(370);
      await wait(tester);
      expect(seen, isEmpty);
      scroll.jumpTo(350);
      await wait(tester);
      expect(seen, ['l0']);
    });

    // Mutant: keep the parts of the old layout after the text has wrapped differently.
    testWidgets('a line that changes its size starts again', (tester) async {
      await pumpLines(tester, [700]);
      await wait(tester);
      await pumpLines(tester, [760]);
      scroll.jumpTo(360);
      await wait(tester);
      expect(seen, isEmpty);
    });

    // Mutant: leave out the system bars or the keyboard.
    testWidgets('a line under the system bar or the keyboard is not seen', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(800, 800);
      tester.view.viewPadding = const FakeViewPadding(bottom: 100);
      addTearDown(tester.view.reset);
      await pumpLines(tester, [340, 60]);
      await wait(tester);
      expect(seen, ['l0']);
      tester.view.viewPadding = FakeViewPadding.zero;
      tester.view.viewInsets = const FakeViewPadding(bottom: 100);
      await wait(tester);
      expect(seen, ['l0']);
      tester.view.viewInsets = FakeViewPadding.zero;
      await wait(tester);
      expect(seen, ['l0', 'l1']);
    });

    // Mutants: drop the route check, the lifecycle check or the ticker check.
    testWidgets('nothing is seen behind a dialog, in the background or on a hidden tab', (tester) async {
      await pumpLines(tester, [100]);
      showDialog<void>(context: navigator.currentContext!, builder: (_) => const SizedBox());
      await tester.pump();
      await wait(tester);
      expect(seen, isEmpty);
      navigator.currentState!.pop();
      await tester.pump();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await wait(tester);
      expect(seen, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await wait(tester);
      expect(seen, ['l0']);

      await tester.pumpWidget(const SizedBox());
      await pumpLines(tester, [100], enabled: false);
      await wait(tester);
      expect(seen, isEmpty);
    });
  });

  group('alert details', () {
    const path = '/v1/alerts/a1/seen-lines';
    Map<String, dynamic> event(String id, int minute) => {
          'id': id, 'childId': 'child-1', 'app': 'whatsapp', 'contact': 'Jay', 'severity': 'warning',
          'preview': 'Made-up line $id', 'concernTypes': ['cyberbullying'], 'flaggedDirection': 'inbound',
          'createdAt': '2026-11-26T11:$minute:00Z',
        };

    Future<FakeApiClient> open(WidgetTester tester, Object? Function() events, {Size size = const Size(400, 2400)}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/alerts': (_) => {'items': <dynamic>[], 'total': 0, 'page': 1, 'limit': 50},
        'GET /v1/social/events': (_) => events(),
        'POST $path': (_) => null,
      });
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p15AlertDetailEnabledProvider.overrideWithValue(true),
        ],
        child: localizedTestApp(AlertDetailScreen(
          alertId: 'a1',
          initialAlert: Alert(
            id: 'a1', childId: 'child-1', severity: 'warning', category: 'social_concern', title: 'Concern', body: '',
            createdAt: DateTime.utc(2026, 11, 26, 11, 42),
            metadata: const {
              'app': 'whatsapp', 'contact': 'Jay', 'concernTypes': ['cyberbullying'],
              'sourceEventIds': ['e1', 'e2'], 'primarySocialEventId': 'e1', 'latestSourceEventId': 'e2', 'flaggedCount': 2,
            },
          ),
        )),
      ));
      await tester.pumpAndSettle();
      await wait(tester);
      return api;
    }

    // Mutant: leave out the older lines, or send one request for each check.
    testWidgets('both lines on the screen are reported, once, and the alert is not reviewed', (tester) async {
      final api = await open(tester, () => {'items': [event('e1', 40), event('e2', 41)]});
      await wait(tester, 6);
      final calls = api.calls('POST', path);
      expect(calls, hasLength(1));
      expect((calls.single.body['eventIds'] as List).toSet(), {'e1', 'e2'});
      expect(api.requests.where((r) => r.path.endsWith('/ack')), isEmpty);
    });

    // Mutant: report the lines of the alert instead of those on the screen.
    testWidgets('on a small screen the older line is reported only after scrolling to it', (tester) async {
      final api = await open(tester, () => {'items': [event('e1', 40), event('e2', 41)]}, size: const Size(400, 480));
      Set<Object?> reported() => {for (final c in api.calls('POST', path)) ...(c.body['eventIds'] as List)};
      expect(reported(), isNot(contains('e1')));
      await tester.scrollUntilVisible(find.text('Made-up line e1'), 60,
          scrollable: find.byType(Scrollable).first);
      await Scrollable.ensureVisible(tester.element(find.text('Made-up line e1')), alignment: 0.5);
      await tester.pump();
      await wait(tester);
      expect(reported(), contains('e1'));
    });

    // Mutants: watch the whole conversation instead of the flagged text, on the newest or on the older line.
    for (final (which, id) in [('newest', 'e2'), ('older', 'e1')]) {
      final around = List.filled(60, 'made-up words').join(' ');
      Map<String, dynamic> long(String e, int minute) => {
            ...event(e, minute),
            if (e == id) 'contextBefore': [for (var i = 0; i < 3; i++) {'text': around, 'direction': 'inbound'}],
            if (e == id) 'contextAfter': [for (var i = 0; i < 3; i++) {'text': around, 'direction': 'inbound'}],
          };
      testWidgets('long messages around the $which line do not count for it', (tester) async {
        final api = await open(tester, () => {'items': [long('e1', 40), long('e2', 41)]}, size: const Size(400, 480));
        Set<Object?> reported() => {for (final c in api.calls('POST', path)) ...(c.body['eventIds'] as List)};
        final line = find.text('Made-up line $id', skipOffstage: false);
        final thread = find.ancestor(of: line, matching: find.byKey(const ValueKey('socialContextThread'), skipOffstage: false));
        final position = Scrollable.of(tester.element(line)).position;
        double at(Finder f, double alignment) =>
            RenderAbstractViewport.of(tester.renderObject(f)).getOffsetToReveal(tester.renderObject(f), alignment).offset;
        // The beginning of the conversation, then its end: the flagged line between them is never in view.
        for (final offset in [at(thread, 0), at(thread, 1)]) {
          position.jumpTo(offset);
          await tester.pump();
          expect(line.hitTestable(), findsNothing);
          await wait(tester);
        }
        expect(reported(), isNot(contains(id)));
        // The line alone in the middle, with both ends of the conversation out of view.
        position.jumpTo(at(line, 0.5));
        await tester.pump();
        await wait(tester);
        expect(reported(), contains(id));
      });
    }

    // Mutant: report on opening.
    testWidgets('a failed load reports nothing', (tester) async {
      final api = await open(tester, () => const FakeHttpError(500));
      await wait(tester, 6);
      expect(api.calls('POST', path), isEmpty);
    });
  });
}
