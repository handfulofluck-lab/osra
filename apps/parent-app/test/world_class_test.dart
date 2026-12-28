import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:familyshield_parent/api/models.dart'
    show LiveActivity, wellbeingColor;
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/children/child_apps_list.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/reports/reports_screen.dart';
import 'package:familyshield_parent/features/settings/digest_prefs_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/world_class_provider.dart';

import 'fake_api_client.dart';
import 'test_app.dart';
import 'insights_rows.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpScreen(
      WidgetTester tester, Widget home, FakeApiClient api) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api),
        // P-09 (#1179) ships behind `OSRA_UX_P09`; the Apps rows below test the new shape, where the row
        // itself opens the insight sheet.
        p09AppsEnabledProvider.overrideWithValue(true),
      ],
      child: localizedTestApp(home),
    ));
    await tester.pumpAndSettle();
  }

  /// Lets a fake-Dio request chain complete (see widget_screens_test.dart).
  Future<void> flushFakeHttp(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Map<String, dynamic> cannedSummary() => {
        'totalAppMinutes': 300,
        'topApps': [
          {'name': 'YouTube', 'minutes': 120},
          {'name': 'TikTok', 'minutes': 90},
          {'name': 'Game', 'minutes': 60},
        ],
        'urlVisits': 42,
        'topBlockedDomains': [
          {'domain': 'tiktok.com', 'count': 12},
          {'domain': 'snapchat.com', 'count': 3},
        ],
        'socialConcerns': 2,
        'calls': 7,
        'sms': 15,
      };

  group('ReportsScreen (Feature #4)', () {
    FakeApiClient reportApi({Map<String, dynamic>? summary}) => FakeApiClient({
          ...standardRoutes(),
          'GET /v1/reports/summary': (_) => summary ?? cannedSummary(),
        });

    testWidgets('renders usage chart, web stats, YouTube note and social chips',
        (tester) async {
      final api = reportApi();
      await pumpScreen(tester, const ReportsScreen(childId: 'child-1'), api);

      // Usage section: bar chart present + totals text.
      expect(find.byKey(const ValueKey('usageBarChart')), findsOneWidget);
      expect(find.textContaining('Total 300 min'), findsOneWidget);
      expect(find.textContaining('avg 43 min/day'), findsOneWidget);
      expect(api.calls('GET', '/v1/reports/summary').single.query['days'], 7);

      // Web section: visits, blocked domains and the #7 YouTube NOTE.
      final scrollable = find.byType(Scrollable).first;
      await tapInsightsRow(tester, insightsWebRow);
      await tester.scrollUntilVisible(
          find.text(ltrIsolateHost('tiktok.com')), 200,
          scrollable: scrollable);
      await tester.pumpAndSettle();
      // #830: the card counts sites once site names replace addresses.
      expect(find.textContaining('42 sites visited'), findsOneWidget);
      expect(find.text(ltrIsolateHost('tiktok.com')), findsOneWidget);
      expect(find.textContaining('12× blocked'), findsOneWidget);
      expect(find.textContaining('YouTube search is forced to SafeSearch'),
          findsOneWidget);
      expect(find.textContaining('Restricted Mode needs HTTPS inspection'),
          findsOneWidget);

      // Social section chips.
      await tapInsightsRow(tester, insightsSocialRow);
      Finder chip(String text) =>
          find.descendant(of: find.byType(Wrap), matching: find.text(text));
      expect(chip('2 social concerns'), findsOneWidget);
      expect(chip('7 calls'), findsOneWidget);
      expect(chip('15 SMS'), findsOneWidget);
      // The rows give the same numbers before they are opened.
      expect(find.text('2 social concerns'), findsNWidgets(2));
      expect(find.text('7 calls, 15 SMS'), findsOneWidget);
    });

    testWidgets('switching to 30 days refetches with days=30', (tester) async {
      final api = reportApi();
      await pumpScreen(tester, const ReportsScreen(childId: 'child-1'), api);
      expect(api.calls('GET', '/v1/reports/summary'), hasLength(1));

      await tester.tap(find.text('30 days'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      final calls = api.calls('GET', '/v1/reports/summary');
      expect(calls, hasLength(2));
      expect(calls.last.query['days'], 30);
    });

    testWidgets(
        'returning to a range reloads activity recorded since the first visit',
        (tester) async {
      var total = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/reports/summary': (_) => {'totalAppMinutes': total},
      });
      await pumpScreen(tester, const ReportsScreen(childId: 'child-1'), api);
      expect(find.textContaining('No activity recorded'), findsOneWidget);

      await tester.tap(find.text('30 days'));
      await tester.pumpAndSettle();
      total = 22;
      await tester.tap(find.text('7 days'));
      await tester.pumpAndSettle();

      // Mutant: retain the old seven-day provider after its last listener leaves.
      expect(
          api.calls('GET', '/v1/reports/summary').map((r) => r.query['days']),
          [7, 30, 7]);
      expect(find.textContaining('Total 22 min'), findsOneWidget);
    });

    testWidgets('refreshing the open report replaces an earlier empty response',
        (tester) async {
      var total = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/reports/summary': (_) => {'totalAppMinutes': total},
      });
      await pumpScreen(tester, const ReportsScreen(childId: 'child-1'), api);
      expect(find.textContaining('No activity recorded'), findsOneWidget);

      total = 22;
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();

      // Mutant: redraw the screen without refetching the selected window.
      expect(api.calls('GET', '/v1/reports/summary'), hasLength(2));
      expect(find.textContaining('Total 22 min'), findsOneWidget);
    });

    testWidgets(
        'recorded minutes with an empty app list keep the total and identify the missing breakdown',
        (tester) async {
      await pumpScreen(tester, const ReportsScreen(childId: 'child-1'),
          reportApi(summary: {'totalAppMinutes': 22, 'topApps': []}));

      // Mutant: test topApps.isEmpty alone and claim there was no usage.
      expect(find.textContaining('Total 22 min'), findsOneWidget);
      expect(find.text('Per-app usage is unavailable'), findsOneWidget);
      expect(find.text('No app usage recorded'), findsNothing);
    });

    testWidgets('empty summary shows the empty state', (tester) async {
      final api = reportApi(summary: const {});
      await pumpScreen(tester, const ReportsScreen(childId: 'child-1'), api);

      expect(
          find.text('No activity recorded in the last 7 days'), findsOneWidget);
      expect(find.byKey(const ValueKey('usageBarChart')), findsNothing);
    });
  });

  group('Wellbeing ring (Feature #28)', () {
    test('ring color thresholds: red < 50, amber < 75, green otherwise', () {
      expect(wellbeingColor(40), Colors.red);
      expect(wellbeingColor(60), Colors.amber);
      expect(wellbeingColor(85), Colors.green);
      expect(wellbeingColor(0), Colors.red);
      expect(wellbeingColor(50), Colors.amber);
      expect(wellbeingColor(75), Colors.green);
      expect(wellbeingColor(100), Colors.green);
    });

    testWidgets(
        'dashboard cards render a ring per child with the threshold color',
        (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/reports/wellbeing/child-1': (_) => {
              'childId': 'child-1',
              'week': '2026-W37',
              'score': 85,
              'breakdown': {'usage': 90, 'social': 80, 'safety': 85},
            },
        'GET /v1/reports/wellbeing/child-2': (_) => {
              'childId': 'child-2',
              'week': '2026-W37',
              'score': 40,
              'breakdown': {'usage': 45, 'social': 40, 'safety': 35},
            },
      });
      await pumpScreen(tester, const DashboardScreen(), api);

      expect(find.text('Wellbeing 85/100'), findsOneWidget);
      expect(find.text('Wellbeing 40/100'), findsOneWidget);
      final colors = tester
          .widgetList<CircularProgressIndicator>(
              find.byType(CircularProgressIndicator))
          .map((w) => w.color)
          .toList();
      expect(colors, containsAll([Colors.green, Colors.red]));
    });

    testWidgets(
        'dashboard refresh gets a new score and keeps a reported zero distinct from a missing score',
        (tester) async {
      var score = 0;
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/reports/wellbeing/child-1': (_) => {'score': score},
        'GET /v1/reports/wellbeing/child-2': (_) => {'childId': 'child-2'},
      });
      await pumpScreen(tester, const DashboardScreen(), api);

      // Mutant: substitute zero when the response omits the score.
      expect(find.text('Wellbeing 0/100'), findsOneWidget);
      score = 76;
      await tester.drag(find.byKey(const ValueKey('dashboardCardsList')),
          const Offset(0, 350));
      await tester.pumpAndSettle();

      // Mutant: refreshing the family alone keeps the initial score cached.
      expect(api.calls('GET', '/v1/reports/wellbeing/child-1'), hasLength(2));
      expect(find.text('Wellbeing 76/100'), findsOneWidget);
      expect(find.text('Wellbeing 0/100'), findsNothing);
    });

    testWidgets('ring is hidden while the score fails to load', (tester) async {
      // standardRoutes has no wellbeing routes → fake 404 → no ring, no crash.
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const DashboardScreen(), api);

      expect(find.textContaining('Wellbeing'), findsNothing);
      final exceptions = <Object>[];
      Object? e = tester.takeException();
      while (e != null) {
        exceptions.add(e);
        e = tester.takeException();
      }
      expect(exceptions, isEmpty);
    });
  });

  group('Live activity chip (Feature #29)', () {
    test('isFresh: entries newer than 2 minutes only', () {
      final now = DateTime(2026, 9, 16, 12, 0);
      expect(
          LiveActivity(
                  childId: 'c',
                  app: 'YouTube',
                  minutesToday: 5,
                  ts: now.subtract(const Duration(minutes: 1, seconds: 59)))
              .isFresh(now),
          isTrue);
      expect(
          LiveActivity(
                  childId: 'c',
                  app: 'YouTube',
                  minutesToday: 5,
                  ts: now.subtract(const Duration(minutes: 2, seconds: 1)))
              .isFresh(now),
          isFalse);
      expect(
          LiveActivity(childId: 'c', app: 'YouTube', minutesToday: 5)
              .isFresh(now),
          isFalse);
    });

    testWidgets(
        'chip appears when a live_activity update arrives and hides when stale',
        (tester) async {
      final api = FakeApiClient(standardRoutes());
      await pumpScreen(tester, const DashboardScreen(), api);
      expect(find.byKey(const ValueKey('liveChip-child-1')), findsNothing);

      // Inject the WS update the way wsProvider does on a live_activity event.
      final container = ProviderScope.containerOf(
          tester.element(find.byType(DashboardScreen)));
      container.read(liveActivityProvider.notifier).state = {
        'child-1': LiveActivity(
            childId: 'child-1',
            app: 'YouTube',
            minutesToday: 45,
            ts: DateTime.now()),
      };
      await tester.pump();
      expect(find.text('● YouTube · 45m today'), findsOneWidget);

      // A stale entry (> 2 min) must not render.
      container.read(liveActivityProvider.notifier).state = {
        'child-1': LiveActivity(
            childId: 'child-1',
            app: 'YouTube',
            minutesToday: 45,
            ts: DateTime.now().subtract(const Duration(minutes: 3))),
      };
      await tester.pump();
      expect(find.byKey(const ValueKey('liveChip-child-1')), findsNothing);
      expect(find.text('● YouTube · 45m today'), findsNothing);
    });
  });

  group('DigestPrefsScreen (Feature #5)', () {
    FakeApiClient digestApi() => FakeApiClient({
          ...standardRoutes(),
          'GET /v1/digests/prefs': (_) => {
                'dailyEmail': true,
                'weeklyEmail': false,
                'pushEnabled': true,
                'emails': ['qa@osratech.com'],
              },
          'PUT /v1/digests/prefs': (_) => {'ok': true},
          // ADR-0020 / #101: the screen loads the family zone and PATCHes a change.
          'GET /v1/family/me': (_) => {
                'family': {
                  'id': 'fam-1',
                  'name': 'Demo',
                  'region': 'US',
                  'timezone': 'UTC',
                  'children': []
                },
              },
          'PATCH /v1/family/me': (req) => {
                'family': {
                  'id': 'fam-1',
                  'timezone': req.body['timezone'],
                  'timezoneSource': 'parent'
                },
              },
          'POST /v1/digests/send-now': (_) => {
                'digests': [
                  {
                    'childId': 'child-1',
                    'displayName': 'Alex',
                    'markdown':
                        '# Weekly digest\n- Screen time: 45 min\n- 2 concerns',
                  },
                ],
              },
        });

    testWidgets(
        'timezone picker shows city + GMT offset, searches, and PATCHes IANA id (R-ID-3)',
        (tester) async {
      final api = digestApi();
      await pumpScreen(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      // The zone is loaded from /v1/family/me and shown as a city + offset, never raw IANA ids.
      await tester.scrollUntilVisible(
        find.byKey(const ValueKey('digestTimezone')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('digestTimezone')), findsOneWidget);
      expect(find.text('UTC (GMT+0)'), findsOneWidget);
      expect(find.text('18:00'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('digestTimezone')));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('digestTimezoneSearch')), 'Dubai');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dubai (GMT+4)').last);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      final patches = api.calls('PATCH', '/v1/family/me');
      expect(patches, hasLength(1));
      expect(patches.single.body['timezone'], 'Asia/Dubai');
      expect(find.textContaining('Digest timezone set to Dubai (GMT+4)'),
          findsOneWidget);
      expect(find.textContaining('Asia/Dubai'), findsNothing);
    });

    testWidgets(
        'a zone outside the curated list is pinned at top cleanly without IANA text (#108, R-ID-3)',
        (tester) async {
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/digests/prefs': (_) => {
              'dailyEmail': true,
              'weeklyEmail': false,
              'pushEnabled': true,
              'emails': <String>[],
            },
        'GET /v1/family/me': (_) => {
              'family': {
                'id': 'fam-1',
                'name': 'Demo',
                'region': 'US',
                'timezone': 'Asia/Tokyo',
                'children': []
              },
            },
      });
      await pumpScreen(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(find.text('Tokyo (GMT+9)'), findsOneWidget);
      expect(find.text('Asia/Tokyo'), findsNothing);
      expect(find.text('18:00'), findsOneWidget);
      // The displayed value matches the server: no PATCH was needed to correct it.
      expect(api.calls('PATCH', '/v1/family/me'), isEmpty);
    });

    testWidgets('loads server prefs; saving PUTs the switches and emails',
        (tester) async {
      final api = digestApi();
      await pumpScreen(tester, const DigestPrefsScreen(), api);

      final daily = find.widgetWithText(SwitchListTile, 'Daily email digest');
      final weekly = find.widgetWithText(SwitchListTile, 'Weekly email digest');
      expect(tester.widget<SwitchListTile>(daily).value, isTrue);
      expect(tester.widget<SwitchListTile>(weekly).value, isFalse);

      await tester.tap(weekly);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(weekly).value, isTrue);

      // The email chips/input push Save below the 600 px default surface.
      await tester.scrollUntilVisible(find.text('Save preferences'), 150,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save preferences'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      final puts = api.calls('PUT', '/v1/digests/prefs');
      expect(puts, hasLength(1));
      expect(puts.single.body['dailyEmail'], isTrue);
      expect(puts.single.body['weeklyEmail'], isTrue);
      expect(puts.single.body['pushEnabled'], isTrue);
      expect(puts.single.body['emails'], ['qa@osratech.com']);
      expect(find.text('Digest preferences saved'), findsOneWidget);
      // Run out the snackbar so no timer is left pending at test end.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets(
        'a pending recipient is marked "confirmation sent" after a save (roadmap 2.7)',
        (tester) async {
      // Roadmap 2.7 (osra-security#2): an address that is not a parent of the family gets nothing
      // until it confirms, so the screen must not let it look like an address that will be mailed.
      // Mutant: render the list without the `isPending` branch -> no "Confirmation sent" text.
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/digests/prefs': (_) => {
              'dailyEmail': true,
              'weeklyEmail': false,
              'pushEnabled': true,
              'emails': ['qa@osratech.com'],
              'recipients': [
                {'email': 'qa@osratech.com', 'status': 'confirmed'},
              ],
            },
        'PUT /v1/digests/prefs': (_) => {
              'ok': true,
              'recipients': [
                {'email': 'qa@osratech.com', 'status': 'confirmed'},
                {'email': 'grandma@example.com', 'status': 'pending'},
              ],
            },
        'GET /v1/family/me': (_) => {
              'family': {
                'id': 'fam-1',
                'name': 'Demo',
                'region': 'US',
                'timezone': 'UTC',
                'children': []
              },
            },
      });
      await pumpScreen(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();
      expect(find.textContaining('Confirmation sent'), findsNothing);
      expect(find.byKey(const ValueKey('digestRecipient-qa@osratech.com')),
          findsOneWidget);

      // Add grandma@example.com via the R-ID-10 single-email chip input while keeping the existing chip.
      await tester.enterText(find.byKey(const ValueKey('digestEmailAddInput')),
          'grandma@example.com');
      await tester.tap(find.byKey(const ValueKey('digestEmailAddButton')));
      await tester.pumpAndSettle();
      // The recipient rows push Save below the 600 px surface, so scroll it into view first.
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save preferences'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(api.calls('PUT', '/v1/digests/prefs').single.body['emails'],
          ['qa@osratech.com', 'grandma@example.com']);
      expect(find.byKey(const ValueKey('digestRecipient-grandma@example.com')),
          findsOneWidget);
      expect(find.textContaining('Confirmation sent'), findsOneWidget);
      // Run out the snackbar so no timer is left pending at test end.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets(
        'an unsent confirmation says to save again (roadmap 2.7, #354 review)',
        (tester) async {
      // The confirmation mail failed, so the address has no live link: the screen has to say the mail did
      // not go, not that it did. Mutant: treat `unsent` as `pending` on the screen -> it claims
      // "Confirmation sent" for a message the provider never accepted.
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/digests/prefs': (_) => {
              'dailyEmail': true,
              'weeklyEmail': false,
              'pushEnabled': true,
              'emails': ['grandma@example.com'],
              'recipients': [
                {'email': 'grandma@example.com', 'status': 'unsent'},
              ],
            },
        'GET /v1/family/me': (_) => {
              'family': {
                'id': 'fam-1',
                'name': 'Demo',
                'region': 'US',
                'timezone': 'UTC',
                'children': []
              },
            },
      });
      await pumpScreen(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(find.text('Not sent. Save again to retry.'), findsOneWidget);
      expect(find.textContaining('Confirmation sent'), findsNothing);
    });

    testWidgets(
        'a limited address says nothing was sent, not that it was (roadmap 2.7, #354 review)',
        (tester) async {
      // The family already has the maximum confirmations waiting, so this save mailed nothing and the API
      // says so with `limited: true`. The screen must not claim a mail it did not send.
      // Mutant: drop the `isLimited` branch -> the row falls through to "Confirmation sent".
      final api = FakeApiClient({
        ...standardRoutes(),
        'GET /v1/digests/prefs': (_) => {
              'dailyEmail': true,
              'weeklyEmail': false,
              'pushEnabled': true,
              'emails': ['grandma@example.com'],
              'recipients': [
                {
                  'email': 'grandma@example.com',
                  'status': 'pending',
                  'limited': true
                },
              ],
            },
        'GET /v1/family/me': (_) => {
              'family': {
                'id': 'fam-1',
                'name': 'Demo',
                'region': 'US',
                'timezone': 'UTC',
                'children': []
              },
            },
      });
      await pumpScreen(tester, const DigestPrefsScreen(), api);
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(
        find.text(
            'Not sent yet: too many confirmations are waiting. Try again tomorrow.'),
        findsOneWidget,
      );
      expect(find.textContaining('Confirmation sent'), findsNothing);
    });

    testWidgets('send-now POSTs and shows the returned markdown in a dialog',
        (tester) async {
      final api = digestApi();
      await pumpScreen(tester, const DigestPrefsScreen(), api);
      // The timezone section now has its own card, so the send-now button sits
      // below the fold and the lazy ListView builds it only after scrolling.
      await tester.drag(find.byType(ListView), const Offset(0, -300));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send test digest now'));
      await flushFakeHttp(tester);
      await tester.pumpAndSettle();

      expect(api.calls('POST', '/v1/digests/send-now'), hasLength(1));
      expect(find.byType(SelectableText), findsOneWidget);
      expect(find.textContaining('# Weekly digest'), findsOneWidget);
      expect(find.textContaining('Screen time: 45 min'), findsOneWidget);

      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Test digest'), findsNothing);
    });
  });

  group('App insights (Feature #12)', () {
    FakeApiClient insightsApi({bool known = true}) => FakeApiClient({
          ...standardRoutes(),
          if (known)
            'GET /v1/insights/apps': (req) =>
                req.query['packageId'] == 'com.example.game'
                    ? {
                        'packageId': 'com.example.game',
                        'appName': 'Game',
                        'ageRating': '13+',
                        'risks': ['In-app purchases', 'Chat with strangers'],
                        'alternatives': ['Toca Boca Kitchen'],
                      }
                    : const FakeHttpError(404),
        });

    Future<void> openAppsTab(WidgetTester tester, FakeApiClient api) async {
      await pumpScreen(
          tester, const ChildDetailScreen(childId: 'child-1'), api);
      await tester.tap(find.text('Apps'));
      await tester.pumpAndSettle();
    }

    testWidgets('tapping an app row shows risks, age rating and alternatives',
        (tester) async {
      final api = insightsApi();
      await openAppsTab(tester, api);

      await tester.tap(find.text('Game').first);
      await tester.pumpAndSettle();
      // P-09 (#1179): the row itself opens the insight sheet; the three rule words live on the row.
      await tester.pumpAndSettle();

      expect(api.calls('GET', '/v1/insights/apps').single.query['packageId'],
          'com.example.game');
      expect(find.text('Age rating: ${ltrIsolate('13+')}'), findsOneWidget);
      expect(find.text('In-app purchases'), findsOneWidget);
      expect(find.text('Chat with strangers'), findsOneWidget);
      expect(find.text('Toca Boca Kitchen'), findsOneWidget);

      // Dismiss the sheet via the modal barrier.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('Age rating: ${ltrIsolate('13+')}'), findsNothing);
    });

    testWidgets('unknown app shows the no-insights placeholder',
        (tester) async {
      // No insights route (or explicit 404) → the curated DB has no entry.
      final api = FakeApiClient(standardRoutes());
      await openAppsTab(tester, api);

      await tester.tap(find.text('Game').first);
      await tester.pumpAndSettle();
      // P-09 (#1179): the row itself opens the insight sheet; the three rule words live on the row.
      await tester.pumpAndSettle();

      expect(find.text('No insights for this app yet'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
    });
  });
}
