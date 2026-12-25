import 'dart:async' show Completer;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/device_pins_map.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:latlong2/latlong.dart' show LatLng;

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #2230 part 2 (Karim, 25 Dec 2026: "All devices, side by side"). Made-up family and places. With `OSRA_FRAME_DIR`
/// set the pictures for the Bureaus are written there.
void main() {
  final start = DateTime.utc(2026, 12, 25, 12);
  late DateTime now;

  /// Minutes since each device's newest position, and where it was. A device that is missing here has none.
  late Map<String, (int, double, double)> places;
  late bool oldServer;
  late List<String> sent;
  late Map<String, Object> answers;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    places = {'dev-phone': (5, 25.1100, 55.2000), 'dev-tablet': (1, 25.1160, 55.2070)};
    oldServer = false;
    now = start;
    sent = [];
    answers = {};
  });

  Map<String, dynamic> family({
    List<String> devices = const ['dev-phone', 'dev-tablet', 'dev-watch'],
    Map<String, String> names = const {},
    bool two = false,
  }) {
    final base = familyMeTwoChildren();
    final sample = Map<String, dynamic>.from((base['devices'] as List).first as Map);
    Map<String, dynamic> device(String id, String model, int battery) => {
          ...sample,
          'id': id,
          'model': names[id] ?? model,
          'batteryPct': battery,
          'lastSeen': now.toIso8601String(),
        };
    final all = {
      'dev-phone': device('dev-phone', 'Pixel 7a', 71),
      'dev-tablet': device('dev-tablet', 'Galaxy Tab', 34),
      'dev-watch': device('dev-watch', 'Old Redmi', 12),
    };
    return {
      ...base,
      if (!two) 'children': [(base['children'] as List).first],
      'devices': [for (final id in devices) all[id], if (two) (base['devices'] as List).last],
    };
  }

  Map<String, dynamic> pingOf(String id, [int? minutes]) {
    final (age, lat, lng) = places[id]!;
    return {
      'deviceId': id,
      'lat': lat,
      'lng': lng,
      'accuracyM': 18,
      'timestamp': start.subtract(Duration(minutes: minutes ?? age)).toIso8601String(),
    };
  }

  FakeApiClient api(Map<String, dynamic> family) => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => family,
        'GET /v1/location/child-1/latest': (_) {
          final newestFirst = places.keys.toList()..sort((a, b) => places[a]!.$1.compareTo(places[b]!.$1));
          return {
            'latest': newestFirst.isEmpty ? null : pingOf(newestFirst.first),
            // In the server's own order, which is not the page's.
            if (!oldServer) 'latestByDevice': [for (final id in newestFirst.reversed) pingOf(id)],
          };
        },
        'GET /v1/location/child-1/history': (_) => {
              'pings': [
                for (final (id, minutes) in [('dev-tablet', 40), ('dev-phone', 90)])
                  if (places.containsKey(id)) pingOf(id, minutes),
              ],
            },
        'GET /v1/location/geofences/child-1': (_) => {'geofences': []},
        for (final id in ['dev-phone', 'dev-tablet', 'dev-watch']) ...{
          'POST /v1/devices/$id/command': (req) {
            sent.add('$id ${(req.body as Map)['command']}');
            return answers[id] ?? {'ok': true};
          },
          'GET /v1/devices/$id/commands/history': (_) => {'items': <dynamic>[]},
        },
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<ProviderContainer> show(
    WidgetTester tester,
    Map<String, dynamic> family, {
    String language = 'en',
    ThemeData? theme,
    MapEngine engine = MapEngine.osmTest,
    Widget screen = const FamilyMapScreen(),
  }) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api(family)),
        clockProvider.overrideWithValue(() => now),
        p13LocationEnabledProvider.overrideWithValue(true),
        mapEngineProvider.overrideWithValue((_) => engine),
        placemarkLookupProvider.overrideWithValue((lat, lng, locale) async => [
              if (lat < 25.113)
                language == 'ar'
                    ? const Placemark(subLocality: 'مدرسة التل الأخضر', locality: 'هيلتاون')
                    : const Placemark(subLocality: 'Green Hill School', locality: 'Hilltown')
              else
                language == 'ar'
                    ? const Placemark(subLocality: 'شارع البلوط', locality: 'هيلتاون')
                    : const Placemark(subLocality: 'Oak Street', locality: 'Hilltown'),
            ]),
      ],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: localizedTestApp(screen,
            locale: Locale(language), theme: withFrameFonts(theme ?? AppTheme.light)),
      ),
    ));
    await settle(tester);
    return ProviderScope.containerOf(tester.element(find.byType(screen.runtimeType)));
  }

  /// Leaves the page and lets the timers of the snackbars run out.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  }

  String plain(String s) =>
      s.replaceAll(RegExp('[\u2066-\u2069]'), '').replaceAll(RegExp('[\u00a0\u202f]'), ' ');

  Finder block(String id) => find.byKey(ValueKey('p13Device-$id'));

  List<String> texts(WidgetTester tester, Finder within) => tester
      .widgetList<Text>(find.descendant(of: within, matching: find.byType(Text)))
      .map((t) => plain(t.data ?? ''))
      .toList();

  /// The ids of the blocks from top to bottom.
  List<String> order(WidgetTester tester) {
    final ids = ['dev-phone', 'dev-tablet', 'dev-watch'].where((id) => block(id).evaluate().isNotEmpty).toList();
    return ids..sort((a, b) => tester.getTopLeft(block(a)).dy.compareTo(tester.getTopLeft(block(b)).dy));
  }

  Future<void> press(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey(key)));
    await settle(tester);
  }

  // Mutants: the newest position for every block; the first device's battery; leave out a device without a position;
  // keep the family's order.
  testWidgets('every device has its own block, the newest position first', (tester) async {
    await show(tester, family());
    expect(order(tester), ['dev-tablet', 'dev-phone', 'dev-watch']);
    expect(texts(tester, block('dev-tablet')),
        ['Galaxy Tab', 'Oak Street, Hilltown', 'Updated 1 min ago · ±18 m', '34%', 'Refresh', 'Directions', 'Ring']);
    expect(texts(tester, block('dev-phone')), [
      'Pixel 7a', 'Green Hill School, Hilltown', 'Updated 5 min ago · ±18 m', '71%', 'Refresh', 'Directions', 'Ring', //
    ]);
    expect(texts(tester, block('dev-watch')), ['Old Redmi', 'No location reported yet.', '12%', 'Refresh', 'Directions', 'Ring']);
    final directions =
        tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('p13DirectionsButton-dev-watch')));
    expect(directions.onPressed, isNull);
    // The child's own card names no device and has no place: nothing says which device is the child.
    expect(find.descendant(of: find.byKey(const ValueKey('p13PlaceCard')), matching: find.byType(PlaceNameText)), findsNothing);
    expect(find.byKey(const ValueKey('p13RefreshButton')), findsNothing);
  });

  // Mutants: sort on every build; never sort again.
  testWidgets('the order stays while the parent looks and is made anew by Refresh', (tester) async {
    final container = await show(tester, family());
    places['dev-phone'] = (0, 25.1100, 55.2000);
    container.invalidate(locationProvider('child-1'));
    await settle(tester);
    expect(texts(tester, block('dev-phone')), contains('Updated just now · ±18 m'));
    expect(order(tester), ['dev-tablet', 'dev-phone', 'dev-watch']);
    await press(tester, 'p13RefreshButton-dev-watch');
    expect(sent, ['dev-watch locate_now']);
    expect(order(tester), ['dev-phone', 'dev-tablet', 'dev-watch']);
    await leave(tester);
  });

  // Mutants: one ringing device at a time; the first device for every button.
  testWidgets('each block rings and stops its own device', (tester) async {
    await show(tester, family());
    await press(tester, 'p13RingButton-dev-phone');
    await press(tester, 'p13RingButton-dev-tablet');
    expect(texts(tester, block('dev-phone')), contains('Stop ringing'));
    expect(texts(tester, block('dev-tablet')), contains('Stop ringing'));
    expect(texts(tester, block('dev-watch')), contains('Ring'));
    await press(tester, 'p13RingButton-dev-phone');
    expect(sent, ['dev-phone ring', 'dev-tablet ring', 'dev-phone stop_ring']);
    expect(texts(tester, block('dev-phone')), contains('Ring'));
    expect(texts(tester, block('dev-tablet')), contains('Stop ringing'));
    await leave(tester);
  });

  // Mutants: ask only the first device; three answers one after the other for one pull.
  testWidgets('pulling the page down asks every device and speaks only of a refusal', (tester) async {
    Future<void> pull() async {
      sent.clear();
      await tester.fling(find.byKey(const ValueKey('p13PlaceCard')), const Offset(0, 400), 1000);
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(sent..sort(), ['dev-phone locate_now', 'dev-tablet locate_now', 'dev-watch locate_now']);
    }

    await show(tester, family());
    await pull();
    expect(find.byType(SnackBar), findsNothing);
    answers['dev-phone'] = {'ok': false, 'status': 'failed', 'reason': 'location_services_disabled'};
    await pull();
    expect(texts(tester, find.byType(SnackBar)).first, contains('Pixel 7a'));
    await leave(tester);
  });

  // Mutants: one pin; no names; show only the newest place.
  testWidgets('every device with a position has a named pin inside the map', (tester) async {
    await show(tester, family());
    final map = find.byKey(const ValueKey('p13DevicesOsmMap'));
    final frame = tester.getRect(map);
    for (final name in ['Pixel 7a', 'Galaxy Tab']) {
      final label = find.descendant(of: map, matching: find.textContaining(name));
      expect(label, findsOneWidget);
      final at = tester.getRect(label);
      expect(frame.contains(at.topLeft) && frame.contains(at.bottomRight), isTrue, reason: '$name $at in $frame');
    }
    expect(find.descendant(of: map, matching: find.byType(OutlinedPin)), findsNWidgets(2));
    expect(find.descendant(of: map, matching: find.textContaining('Old Redmi')), findsNothing);
    await leave(tester);
  });

  // Mutant: forget to show all pins again.
  testWidgets('Refresh brings all pins back after the parent moved the map', (tester) async {
    await show(tester, family());
    final map = find.byKey(const ValueKey('p13DevicesOsmMap'));
    fm.MapCamera camera() => fm.MapCamera.of(tester.element(find.descendant(of: map, matching: find.byType(OutlinedPin)).first));
    final before = camera().center;
    tester.widget<fm.FlutterMap>(map).mapController!.move(const LatLng(20, 40), 12);
    await tester.pump();
    expect(find.descendant(of: map, matching: find.byType(OutlinedPin)), findsNothing);
    await press(tester, 'p13RefreshButton-dev-tablet');
    expect(camera().center.latitude, closeTo(before.latitude, 0.0001));
    expect(camera().center.longitude, closeTo(before.longitude, 0.0001));
    await leave(tester);
  });

  // Mutant: one pin each, and the upper name hides the lower one.
  test('devices at the same place share one pin with all names', () {
    DevicePin pin(String name, double lat) => (name: name, ping: LocationPing(deviceId: name, lat: lat, lng: 55.2));
    final places = pinsByPlace([pin('Phone', 25.11), pin('Tablet', 25.1101), pin('Watch', 25.12)]);
    expect([for (final p in places) [for (final pin in p) pin.name]], [
      ['Phone', 'Tablet'],
      ['Watch'],
    ]);
  });

  Finder onMap(String name) => find.descendant(
      of: find.byKey(const ValueKey('p13DevicesOsmMap')), matching: find.textContaining(name));

  /// The pin that carries [name]: the innermost column with a pin in it.
  Finder pinOf(String name) => find
      .ancestor(
        of: onMap(name),
        matching: find.byWidgetPredicate((w) => w is Column && w.children.any((c) => c is OutlinedPin)),
      )
      .first;

  // Mutants: the main colour for every pin; quiet when one device of a shared pin is old; no timer.
  testWidgets('an old position has a quiet pin, also when it becomes old while the page is open', (tester) async {
    places['dev-phone'] = (3 * 24 * 60, 25.1100, 55.2000);
    places['dev-watch'] = (3 * 24 * 60, 25.1160, 55.2070); // At the tablet's place, which has a new position.
    await show(tester, family());
    final scheme = Theme.of(tester.element(find.byType(DevicePinsMap))).colorScheme;
    Color colorOf(String name) => tester
        .widget<OutlinedPin>(find.descendant(
            of: pinOf(name), matching: find.byType(OutlinedPin)))
        .color;
    expect(colorOf('Pixel 7a'), scheme.onSurfaceVariant);
    expect(pinOf('Galaxy Tab').evaluate().single, pinOf('Old Redmi').evaluate().single, reason: 'one shared pin');
    expect(colorOf('Galaxy Tab'), scheme.primary);
    now = start.add(const Duration(minutes: 29, seconds: 1)); // The tablet's position is 30 min and 1 s old.
    await tester.pump(const Duration(minutes: 29, seconds: 1));
    await tester.pump();
    expect(colorOf('Galaxy Tab'), scheme.onSurfaceVariant);
    await leave(tester);
  });

  // Mutants: no label on the group; buttons that don't say whose they are.
  testWidgets('a screen reader hears whose block and whose button it is', (tester) async {
    final handle = tester.ensureSemantics();
    await show(tester, family());
    for (final name in ['Galaxy Tab', 'Pixel 7a', 'Old Redmi']) {
      final own = RegExp('^.?$name.?\$');
      expect(find.bySemanticsLabel(own), findsOneWidget, reason: 'the group $name');
      expect(find.bySemanticsLabel(RegExp(name)), findsNWidgets(name == 'Old Redmi' ? 4 : 5),
          reason: '$name: the group, its three buttons and the map, and not once more');
      for (final button in ['Refresh', 'Directions', 'Ring']) {
        expect(find.bySemanticsLabel(RegExp('^$button, .?$name')), findsOneWidget, reason: '$button of $name');
      }
    }
    handle.dispose();
    await leave(tester);
  });

  // Mutant: leave the line to the page's direction.
  testWidgets("the map's source line runs left to right in Arabic too", (tester) async {
    await show(tester, family(), language: 'ar');
    expect(tester.widget<Text>(find.text('© OpenStreetMap contributors')).textDirection, TextDirection.ltr);
    await leave(tester);
  });

  // Mutants: join only by metres (names lie on each other); never part again.
  testWidgets('pins that would cover each other are joined, and part when the parent looks closer', (tester) async {
    places['dev-watch'] = (9, 25.1163, 55.2075); // Some 60 m from the tablet, while the phone is far away.
    await show(tester, family());
    expect(find.descendant(of: find.byType(DevicePinsMap), matching: find.byType(OutlinedPin)), findsNWidgets(2));
    expect(pinOf('Galaxy Tab').evaluate().single, pinOf('Old Redmi').evaluate().single);
    tester
        .widget<fm.FlutterMap>(find.byKey(const ValueKey('p13DevicesOsmMap')))
        .mapController!
        .move(const LatLng(25.1161, 55.2072), 19);
    await tester.pump();
    expect(pinOf('Galaxy Tab').evaluate().single, isNot(pinOf('Old Redmi').evaluate().single));
    await leave(tester);
  });

  // The UI/UX Bureau's question. Mutants: padding for one line only; Ring outside the page.
  for (final language in ['en', 'ar']) {
    testWidgets('three devices, a very long name, the smallest window, $language', (tester) async {
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      places['dev-watch'] = (9, 25.1130, 55.2140);
      const long = "Alex's extraordinarily old tablet from Grandma and Grandpa";
      await show(tester, family(names: const {'dev-tablet': long}), language: language);
      expect(tester.takeException(), isNull);
      final map = find.byKey(const ValueKey('p13DevicesOsmMap'));
      final frame = tester.getRect(map);
      final labels = [
        for (final e in find.descendant(of: map, matching: find.byType(OutlinedPin)).evaluate())
          tester.getRect(find.ancestor(of: find.byWidget(e.widget), matching: find.byType(Column)).first),
      ];
      expect(labels, isNotEmpty);
      for (final (i, a) in labels.indexed) {
        expect(frame.contains(a.topLeft) && frame.contains(a.bottomRight - const Offset(1, 1)), isTrue, reason: '$a in $frame');
        for (final b in labels.skip(i + 1)) {
          expect(a.deflate(0.5).overlaps(b.deflate(0.5)), isFalse, reason: '$a on $b');
        }
      }
      for (final id in ['dev-phone', 'dev-tablet', 'dev-watch']) {
        await press(tester, 'p13RingButton-$id');
        // The answer lies over the lower part for a few seconds; at this size that can be the next button.
        for (var i = 0; i < 60 && find.byType(SnackBar).evaluate().isNotEmpty; i++) {
          await tester.pump(const Duration(seconds: 1));
        }
      }
      expect(sent, ['dev-phone ring', 'dev-tablet ring', 'dev-watch ring']);
      await leave(tester);
    });
  }

  // Mutants: never draw the names; one marker; no room for the names at the map's edge.
  testWidgets("Google's map gets one marker per place, with the name drawn on it", (tester) async {
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform_views, (call) async => call.method == 'create' ? Completer<Object?>().future : null);
    addTearDown(() =>
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform_views, null));
    await show(tester, family(), engine: MapEngine.google);
    gm.GoogleMap map() => tester.widget<gm.GoogleMap>(find.byKey(const ValueKey('p13DevicesGoogleMap')));
    expect({for (final m in map().markers) plain(m.infoWindow.title!)}, {'Galaxy Tab', 'Pixel 7a'});
    expect({for (final m in map().markers) m.position.latitude}, {25.1160, 25.1100});
    expect(map().padding.top, greaterThan(64), reason: 'a pin of 40 and a name above it');
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pump();
    expect(map().markers.map((m) => m.icon), everyElement(isA<gm.BytesMapBitmap>()));
    // Mutant: don't hear that the map came to rest.
    for (final (zoom, pins) in [(5.0, 1), (18.0, 2)]) {
      map().onCameraMove!(gm.CameraPosition(target: const gm.LatLng(25.113, 55.2), zoom: zoom));
      map().onCameraIdle!();
      await tester.pump();
      expect(map().markers, hasLength(pins), reason: 'zoom $zoom');
    }
    await leave(tester);
  });

  // Mutant: draw the pin without its name (the picture then has the size of the bare pin).
  testWidgets('the pin for Google has the name on it and is as sharp as the screen', (tester) async {
    await tester.runAsync(() async {
      Future<ui.Image> drawn(List<String> names, double ratio) async {
        final pin = await drawNamedPin(names,
            style: const TextStyle(fontSize: 12),
            scaler: TextScaler.noScaling,
            direction: TextDirection.ltr,
            pin: Colors.teal,
            box: Colors.white,
            border: Colors.grey,
            pixelRatio: ratio);
        final data = (pin.toJson() as List).last as Map;
        final codec = await ui.instantiateImageCodec(data['byteData'] as Uint8List);
        return (await codec.getNextFrame()).image;
      }

      final short = await drawn(['Tab'], 1);
      final long = await drawn(['Galaxy Tab'], 1);
      final two = await drawn(['Galaxy Tab', 'Pixel 7a'], 1);
      final sharp = await drawn(['Galaxy Tab'], 3);
      expect(long.width, greaterThan(short.width));
      expect(two.height, greaterThan(long.height));
      expect(sharp.width, long.width * 3);
    });
  });

  // Mutant: read a missing list as "no device has a position".
  testWidgets('an older server keeps the page as it was', (tester) async {
    oldServer = true;
    await show(tester, family());
    expect(order(tester), isEmpty);
    expect(texts(tester, find.byKey(const ValueKey('p13PlaceCard'))), contains('Galaxy Tab · Updated 1 min ago · ±18 m'));
    expect(find.byKey(const ValueKey('p13RefreshButton')), findsOneWidget);
    await leave(tester);
  });

  // Mutant: blocks for one device too.
  testWidgets('with one device nothing changes', (tester) async {
    places.remove('dev-phone');
    await show(tester, family(devices: ['dev-tablet']));
    expect(order(tester), isEmpty);
    expect(find.byType(DevicePinsMap), findsNothing);
    expect(texts(tester, find.byKey(const ValueKey('p13PlaceCard'))), contains('Updated 1 min ago · ±18 m'));
    await press(tester, 'p13EarlierTodayRow');
    expect(find.text('Galaxy Tab'), findsNothing);
    await leave(tester);
  });

  // Mutant: wait for a position before the blocks appear.
  testWidgets('no device has a position yet: each one says so', (tester) async {
    places.clear();
    await show(tester, family());
    expect(order(tester), hasLength(3));
    for (final id in ['dev-phone', 'dev-tablet', 'dev-watch']) {
      expect(texts(tester, block(id)), contains('No location reported yet.'));
    }
    expect(find.byType(DevicePinsMap), findsNothing);
    await leave(tester);
  });

  // Mutant: show a block for each position instead of for each device.
  testWidgets('a removed device is not shown', (tester) async {
    await show(tester, family(devices: ['dev-tablet', 'dev-watch']));
    expect(order(tester), ['dev-tablet', 'dev-watch']);
    expect(find.textContaining('Green Hill School'), findsNothing);
    expect(find.byType(OutlinedPin), findsOneWidget);
    await leave(tester);
  });

  // Mutant: drop the device's id from the day's list, as before.
  testWidgets('Earlier today names the device on each line', (tester) async {
    await show(tester, family());
    await press(tester, 'p13EarlierTodayRow');
    final lines = tester.widgetList<ListTile>(find.descendant(of: find.byType(BottomSheet), matching: find.byType(ListTile)));
    expect([for (final l in lines) if (l.subtitle case final Text t) plain(t.data!)], ['Galaxy Tab', 'Pixel 7a']);
    await leave(tester);
  });

  // Mutant: leave the child page's route as it was, and its places jump between two devices without a word.
  testWidgets("Today's route on the child's page names the device", (tester) async {
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(tester, family(), screen: const ChildDetailScreen(childId: 'child-1', initialTab: ChildDetailScreen.locationTab));
    final route = find.ancestor(of: find.byType(Slider), matching: find.byType(Card));
    expect(texts(tester, route).last, matches(RegExp(r'^(Galaxy Tab|Pixel 7a) · \d\d:\d\d · ±18 m$')));
    await leave(tester);
  });

  // Mutant: leave the blocks' Directions out when the map can't be shown.
  testWidgets('without a map the blocks still say everything', (tester) async {
    await show(tester, family(), engine: MapEngine.unavailable);
    expect(find.byType(MapUnavailable), findsOneWidget);
    expect(order(tester), hasLength(3));
    expect(tester.widget<ButtonStyleButton>(find.byKey(const ValueKey('p13DirectionsButton-dev-phone'))).onPressed, isNotNull);
    await leave(tester);
  });

  for (final (name, language, dark, narrow) in [
    ('light', 'en', false, false),
    ('dark', 'en', true, false),
    ('old-position', 'en', false, false),
    ('arabic', 'ar', false, false),
    ('large-text', 'en', false, true),
    ('arabic-large-text', 'ar', true, true),
  ]) {
    testWidgets('the page fits, $name', (tester) async {
      tester.view.physicalSize = narrow ? const Size(320, 2700) : const Size(390, 1150);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
      addTearDown(() {
        tester.view.reset();
        tester.platformDispatcher.clearTextScaleFactorTestValue();
      });
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => Directory.systemTemp.path,
      );
      if (name == 'old-position') places['dev-phone'] = (3 * 24 * 60, 25.1100, 55.2000);
      await tester.runAsync(loadFrameFonts);
      await show(
        tester,
        family(
          devices: ['dev-phone', 'dev-tablet'],
          names: narrow ? const {'dev-tablet': "Alex's old tablet from Grandma"} : const {},
        ),
        language: language,
        theme: dark ? AppTheme.dark : AppTheme.light,
      );
      expect(tester.takeException(), isNull);
      await maybeCaptureFrame(tester, 'side-by-side-$name.png');
      await leave(tester);
    });
  }
}
