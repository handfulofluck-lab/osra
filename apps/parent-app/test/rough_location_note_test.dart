import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_api_client.dart';
import 'test_app.dart';

/// The line that tells a parent why place alerts may not come (#1867): only after 3 hours of rough positions, gone
/// with the first clear one.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  final now = DateTime.now().toUtc();
  LocationPing at(int minutesAgo, double accuracyM, {String device = 'dev-1'}) => LocationPing(
        deviceId: device,
        lat: 25.1,
        lng: 55.2,
        accuracyM: accuracyM,
        timestamp: now.subtract(Duration(minutes: minutesAgo)),
      );

  group('sharesOnlyRoughLocation', () {
    // Mutants: one rough position is enough; the limit is not 3 hours; the limit itself doesn't count.
    test('needs 3 hours of rough positions', () {
      expect(sharesOnlyRoughLocation(const []), isFalse);
      expect(sharesOnlyRoughLocation([at(5, 2000)]), isFalse);
      expect(sharesOnlyRoughLocation([at(5, 2000), at(184, 2000)]), isFalse);
      expect(sharesOnlyRoughLocation([at(5, 2000), at(185, 2000)]), isTrue);
    });

    // Mutants: only the newest and the oldest are looked at; 500 m counts as rough; an unknown accuracy counts as rough.
    test('one clear position in between starts the 3 hours again', () {
      for (final clear in [18.0, 500.0, 0.0]) {
        expect(sharesOnlyRoughLocation([at(5, 2000), at(100, clear), at(400, 2000)]), isFalse, reason: '$clear m');
      }
      expect(sharesOnlyRoughLocation([at(5, 501), at(100, 501), at(200, 501), at(210, 18)]), isTrue);
    });

    // Mutant: drop the sort.
    test('reads the positions by their time, in whatever order they come', () {
      expect(sharesOnlyRoughLocation([at(200, 2000), at(5, 18), at(300, 2000)]), isFalse);
      expect(sharesOnlyRoughLocation([at(300, 18), at(5, 2000), at(200, 2000)]), isTrue);
    });

    // Mutant: all devices in one list.
    test('a tablet that knows its place does not hide the phone, and two short times are not one long one', () {
      expect(sharesOnlyRoughLocation([at(1, 18, device: 'tab'), at(5, 2000), at(200, 2000)]), isTrue);
      expect(sharesOnlyRoughLocation([at(5, 2000), at(200, 2000, device: 'tab')]), isFalse);
    });
  });

  group('on the pages', () {
    late List<LocationPing> pings;
    late bool historyFails;
    late FakeApiClient api;
    setUp(() => historyFails = false);

    const line = "\u2068Alex\u2069's phone shares only a rough location. You may not get alerts when \u2068Alex\u2069 "
        'arrives or leaves. On that phone, turn on precise location for OSRA Kids.';

    Map<String, dynamic> json(LocationPing p) => {
          'deviceId': p.deviceId,
          'lat': p.lat,
          'lng': p.lng,
          'accuracyM': p.accuracyM,
          'timestamp': p.timestamp!.toIso8601String(),
        };

    Future<ProviderContainer> open(WidgetTester tester, Widget page, {Map<String, dynamic>? familyMe}) async {
      api = FakeApiClient({
        ...standardRoutes(familyMe: familyMe),
        'GET /v1/location/child-1/latest': (_) => {'latest': json(pings.first)},
        'GET /v1/location/child-1/history': (_) =>
            historyFails ? throw FakeNetworkError() : {'pings': [for (final p in pings) json(p)]},
      });
      // A phone held upright: the note is below the map and is only built when it is near the screen.
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(api),
          p13LocationEnabledProvider.overrideWithValue(true),
          placemarkLookupProvider.overrideWithValue((lat, lng, locale) async => const []),
          mapAvailableProvider.overrideWithValue((_) => false),
        ],
        child: localizedTestApp(page),
      ));
      await tester.pumpAndSettle();
      return ProviderScope.containerOf(tester.element(find.byType(page.runtimeType)));
    }

    const childPage = ChildDetailScreen(childId: 'child-1', initialTab: ChildDetailScreen.locationTab);

    /// Requests of the note itself: "today's route" on the child's page asks with `to`, the note without.
    int asked() => api.calls('GET', '/v1/location/child-1/history').where((c) => !c.query.containsKey('to')).length;

    // Mutant: leave the note out of the Location page.
    testWidgets('the Location page says it above the saved places', (tester) async {
      pings = [at(4, 2000), at(200, 2000)];
      await open(tester, const FamilyMapScreen());
      await tester.scrollUntilVisible(find.text(line), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text(line), findsOneWidget);
      final note = tester.getTopLeft(find.byKey(const ValueKey('roughLocationNote'))).dy;
      expect(note, greaterThan(tester.getTopLeft(find.byKey(const ValueKey('p13AddPlaceButton'))).dy));
    });

    // Mutants: leave the note out of the child's page; keep the first answer when a new position comes.
    testWidgets("the child's page says it, and the first clear position takes it away", (tester) async {
      pings = [at(4, 2000), at(200, 2000)];
      final container = await open(tester, childPage);
      expect(find.text(line), findsOneWidget);

      pings = [at(1, 18), ...pings];
      container.invalidate(locationProvider('child-1'));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('roughLocationNote')), findsNothing);
    });

    // Mutant: show it when the history can't be read.
    testWidgets('without an answer it says nothing', (tester) async {
      pings = [at(4, 2000), at(200, 2000)];
      historyFails = true;
      await open(tester, childPage);
      expect(asked(), greaterThan(0));
      expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing);
    });

    // Mutants: always ask for the history; look at the newest position only, also with two devices; send local time.
    testWidgets('a clear position needs no history, unless the child has a second device', (tester) async {
      pings = [at(4, 18), at(5, 2000, device: 'dev-9'), at(200, 2000, device: 'dev-9')];
      await open(tester, childPage);
      expect(asked(), 0);

      final me = familyMeTwoChildren();
      final phone = (me['devices'] as List).cast<Map<String, dynamic>>().firstWhere((d) => d['childId'] == 'child-1');
      me['devices'] = [...me['devices'] as List, {...phone, 'id': 'dev-9'}];
      await tester.pumpWidget(const SizedBox());
      await open(tester, childPage, familyMe: me);
      final from = api.calls('GET', '/v1/location/child-1/history').firstWhere((c) => !c.query.containsKey('to')).query['from'];
      expect(from, endsWith('Z'), reason: 'the server refuses a local time');
      expect(DateTime.parse(from as String), pings.first.timestamp!.subtract(const Duration(hours: 24)));
      expect(find.text(line), findsOneWidget);
    });

    /// The family with child-1's own device on [first] and a second one, dev-9, on [second]. [precise] is what the first
    /// one says about its precise location, [more] whatever else the server sends for it.
    Map<String, dynamic> family(String first, {String? second, Object? precise, Map<String, dynamic> more = const {}}) {
      final me = familyMeTwoChildren();
      final devices = (me['devices'] as List).cast<Map<String, dynamic>>();
      final own = devices.firstWhere((d) => d['childId'] == 'child-1');
      me['devices'] = [
        for (final d in devices) 
          identical(d, own)
              ? {
                  ...d,
                  'platform': first,
                  'setup': {'reportedAt': now.toIso8601String(), if (precise != null) 'preciseLocation': precise},
                  ...more,
                }
              : d,
        if (second != null) {...own, 'id': 'dev-9', 'platform': second},
      ];
      return me;
    }

    // Mutants: count an iPhone's positions; ask for the history although nobody is counted.
    testWidgets("an iPhone's rough positions say nothing about its setting", (tester) async {
      pings = [at(4, 2000), at(200, 2000)];
      await open(tester, childPage, familyMe: family('ios'));
      expect(asked(), 0);
      expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing);
    });

    // Mutants: leave the child out as soon as one device is an iPhone; look only at the newest device; count dev-1 too.
    testWidgets('next to an iPhone only the other phone counts', (tester) async {
      pings = [at(1, 18), at(4, 2000, device: 'dev-9'), at(200, 2000, device: 'dev-9')];
      await open(tester, childPage, familyMe: family('ios', second: 'android'));
      expect(find.text(line), findsOneWidget);

      pings = [at(1, 2000), at(4, 18, device: 'dev-9'), at(200, 2000)];
      await tester.pumpWidget(const SizedBox());
      await open(tester, childPage, familyMe: family('ios', second: 'android'));
      expect(asked(), greaterThan(0));
      expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing);
    });

    // Mutants: leave the iPhone's answer out; take a missing answer, or one that isn't yes or no, for "off".
    testWidgets('an iPhone says itself whether precise location is on', (tester) async {
      for (final (said, shown) in [(false, true), (true, false), (null, false), ('off', false)]) {
        pings = [at(4, 18)];
        await tester.pumpWidget(const SizedBox());
        await open(tester, childPage, familyMe: family('ios', precise: said));
        expect(find.text(line), shown ? findsOneWidget : findsNothing, reason: '$said');
        expect(asked(), 0, reason: '$said');
      }
    });

    // Mutant: keep the first answer when a new report comes.
    testWidgets("the line goes with the iPhone's next report", (tester) async {
      pings = [at(4, 2000)];
      final me = family('ios', precise: false);
      final container = await open(tester, childPage, familyMe: me);
      expect(find.text(line), findsOneWidget);

      me['devices'] = family('ios', precise: true)['devices'];
      container.invalidate(familyProvider);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing);
    });

    // Mutants: an iPhone with the switch on hides the other phone's line; only a child with iPhones alone gets the answer.
    testWidgets('with an iPhone and an Android phone one rough one is enough', (tester) async {
      pings = [at(1, 18), at(4, 2000, device: 'dev-9'), at(200, 2000, device: 'dev-9')];
      await open(tester, childPage, familyMe: family('ios', second: 'android', precise: true));
      expect(find.text(line), findsOneWidget, reason: 'the Android phone is rough');

      pings = [at(1, 18), at(4, 18, device: 'dev-9')];
      await tester.pumpWidget(const SizedBox());
      await open(tester, childPage, familyMe: family('ios', second: 'android', precise: false));
      expect(find.text(line), findsOneWidget, reason: 'the iPhone is rough');

      await tester.pumpWidget(const SizedBox());
      await open(tester, childPage, familyMe: family('ios', second: 'android', precise: true));
      expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing, reason: 'neither is');
    });

    // Mutants: believe an Android phone's field; go on after a parent took the protection off.
    testWidgets('only an iPhone that is still protected is believed', (tester) async {
      for (final me in [
        family('android', precise: false),
        family('ios', precise: false, more: {'protectionRemovedAt': now.toIso8601String()}),
      ]) {
        pings = [at(4, 18)];
        await tester.pumpWidget(const SizedBox());
        await open(tester, childPage, familyMe: me);
        expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing);
      }
    });

    // Mutant: count every device that isn't an iPhone, also one the child no longer has.
    testWidgets('a phone that is no longer paired does not count', (tester) async {
      pings = [at(4, 2000, device: 'gone'), at(200, 2000, device: 'gone')];
      await open(tester, childPage);
      expect(asked(), greaterThan(0));
      expect(find.byKey(const ValueKey('roughLocationNote'), skipOffstage: false), findsNothing);
    });
  });
}
