import 'dart:async';
import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';

/// The signed privacy text names Google Maps only: a build families install draws Google's map or says that
/// the map can't load. It never loads map pictures from anywhere else.

class _RecordingController extends Fake implements GoogleMapController {
  final moves = <Object>[];

  @override
  Future<void> moveCamera(CameraUpdate cameraUpdate) async => moves.add(cameraUpdate.toJson());
}

final _now = DateTime(2026, 12, 24, 12);

LocationPing _ping(double lat, double lng, {String device = 'dev-1', double accuracyM = 60}) => LocationPing(
      deviceId: device,
      lat: lat,
      lng: lng,
      accuracyM: accuracyM,
      timestamp: _now.subtract(const Duration(minutes: 4)),
    );

final _alex = _ping(25.11318, 55.20034);
final _sam = _ping(25.2048, 55.2708, device: 'dev-2');

/// What a store build does: a key is present, and Google's map may still fail while running.
Override _storeBuild() => mapAvailableProvider.overrideWith((ref) {
      final failed = ref.watch(mapLoadFailedProvider);
      return (_) => !failed;
    });

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  List<Override> extra = const [],
  Locale locale = const Locale('en'),
  bool dark = false,
  Size size = const Size(390, 844),
  double textScale = 1,
  List<Uri>? launched,
}) async {
  // The phone draws Google's map in a native view; here it never answers, so the map stays an empty box.
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform_views, (_) => Completer<Object?>().future);
  addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform_views, null));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(ProviderScope(
    key: UniqueKey(),
    overrides: [
      apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
      clockProvider.overrideWithValue(() => _now),
      placemarkLookupProvider.overrideWithValue(
        (_, __, ___) async => const [Placemark(subLocality: 'Al Barsha', locality: 'Dubai')],
      ),
      locationProvider('child-1').overrideWith((_) async => _alex),
      locationProvider('child-2').overrideWith((_) async => _sam),
      geofencesProvider('child-1').overrideWith((_) async => const []),
      geofencesProvider('child-2').overrideWith((_) async => const []),
      googleMapLoadTimeoutProvider.overrideWithValue(null),
      externalMapLauncherProvider.overrideWithValue((uri) async {
        launched?.add(uri);
        return true;
      }),
      ...extra,
    ],
    child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: withFrameFonts(dark ? AppTheme.dark : AppTheme.light),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    )),
  ));
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Widget _card(LocationPing ping, {int followRequest = 0}) => Scaffold(
      body: ListView(children: [
        ChildLocationCard(ping: ping, childName: 'Alex', followRequest: followRequest),
      ]),
    );

final _unavailable = find.byKey(const ValueKey('mapUnavailable'));
final _recentre = find.byKey(const ValueKey('recentreMap'));

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  setUpAll(loadFrameFonts);

  group('which map a build draws', () {
    MapEngine engine({required bool key, bool failed = false, bool osm = false}) {
      final container = ProviderContainer(overrides: [
        mapAvailableProvider.overrideWithValue((_) => key && !failed),
        mapLoadFailedProvider.overrideWith((_) => failed),
        osmTestMapsProvider.overrideWithValue(osm),
      ]);
      addTearDown(container.dispose);
      return container.read(mapEngineProvider)(TargetPlatform.android);
    }

    test('Google with a key; nothing without one; OpenStreetMap only in a test build without a key', () {
      expect(engine(key: true), MapEngine.google);
      expect(engine(key: true, osm: true), MapEngine.google);
      expect(engine(key: false), MapEngine.unavailable);
      expect(engine(key: false, osm: true), MapEngine.osmTest);
    });

    /// Mutant: drop `!failed` from [mapEngineProvider] -> a failed Google map turns into OpenStreetMap.
    test("Google's map that fails never turns into another map", () {
      expect(engine(key: true, failed: true), MapEngine.unavailable);
      expect(engine(key: true, failed: true, osm: true), MapEngine.unavailable);
    });

    test('the OpenStreetMap switch is off unless a build asks for it', () => expect(kOsmTestMaps, isFalse));

    /// Mutant: name the address without asking the switch -> it stands in the store build's file (build 3308).
    test("without the switch the build doesn't hold OpenStreetMap's address", () => expect(kOsmTestTileUrl, isEmpty));
  });

  test('no map ID, which would cost money per load, and one place that names the OpenStreetMap server', () {
    final mapId = <String>[];
    final osm = <String>[];
    for (final file in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      final source = file.readAsStringSync();
      if (RegExp(r'\b(cloudMapId|mapId)\s*:').hasMatch(source)) mapId.add(file.path);
      if (source.contains('openstreetmap.org')) osm.add(file.path.replaceAll(r'\', '/'));
    }
    expect(mapId, isEmpty);
    expect(osm, ['lib/features/map/map_engine.dart']);
  });

  group("the child's own map", () {
    testWidgets('is Google with the pin and the accuracy circle, and no map ID', (tester) async {
      await _pump(tester, _card(_alex), extra: [_storeBuild()]);
      final map = tester.widget<GoogleMap>(find.byType(GoogleMap));
      expect(map.markers.single.position, LatLng(_alex.lat, _alex.lng));
      expect(map.circles.single.center, LatLng(_alex.lat, _alex.lng));
      expect(map.circles.single.radius, 60);
      expect(map.initialCameraPosition.zoom, 15);
      expect(map.cloudMapId, isNull);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(find.bySemanticsLabel(en.locationMapSemantics('Alex')), findsOneWidget);
    });

    /// Mutants: `_touched` never set -> the parent's pan is undone by the next fix; `_touched` not cleared in
    /// `_recentre` -> our own move after a tap counts as a pan; `_following` not set by a follow request.
    testWidgets('follows the child until the parent moves the map, and again on request', (tester) async {
      final controller = _RecordingController();
      GoogleMap map() => tester.widget<GoogleMap>(find.byType(GoogleMap));
      final shown = ValueNotifier((ping: _alex, request: 0));
      addTearDown(shown.dispose);
      await _pump(
        tester,
        ValueListenableBuilder(
          valueListenable: shown,
          builder: (_, value, __) => _card(value.ping, followRequest: value.request),
        ),
        extra: [_storeBuild()],
      );
      map().onMapCreated!(controller);
      controller.moves.clear();

      List<Object> to(LocationPing p) =>
          [CameraUpdate.newLatLngZoom(LatLng(p.lat, p.lng), ChildLocationMap.zoomFor(p.accuracyM)).toJson()];

      // A tap moves nothing. The new fix does, and that move is ours.
      await tester.tap(find.byType(GoogleMap));
      shown.value = (ping: _sam, request: 0);
      await tester.pump();
      expect(controller.moves, to(_sam));
      map().onCameraMoveStarted!();
      await tester.pump();
      expect(_recentre, findsNothing);

      // The parent's finger moves the map: following pauses.
      controller.moves.clear();
      await tester.drag(find.byType(GoogleMap), const Offset(40, 20));
      map().onCameraMoveStarted!();
      await tester.pump();
      expect(_recentre, findsOneWidget);
      shown.value = (ping: _alex, request: 0);
      await tester.pump();
      expect(controller.moves, isEmpty);

      // The button brings the latest fix back.
      await tester.tap(_recentre);
      await tester.pump();
      expect(controller.moves, to(_alex));
      expect(_recentre, findsNothing);

      // So does "Locate now" (#1529).
      controller.moves.clear();
      await tester.drag(find.byType(GoogleMap), const Offset(40, 20));
      map().onCameraMoveStarted!();
      await tester.pump();
      shown.value = (ping: _alex, request: 1);
      await tester.pump();
      expect(controller.moves, to(_alex));
      expect(_recentre, findsNothing);
    });

    testWidgets("that doesn't load says so once, above the card's one Open in Maps button", (tester) async {
      await _pump(tester, _card(_alex), extra: [
        _storeBuild(),
        googleMapLoadTimeoutProvider.overrideWithValue(const Duration(seconds: 6)),
      ]);
      expect(find.byType(GoogleMap), findsOneWidget);
      await tester.pump(const Duration(seconds: 7));
      await tester.pump();
      expect(find.byType(GoogleMap), findsNothing);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(find.text(en.mapLoadFailed), findsOneWidget);
      expect(find.text(en.alertOpenInMaps), findsOneWidget);
    });
  });

  testWidgets('the Location page names the child on every button and opens that child', (tester) async {
    final launched = <Uri>[];
    await _pump(tester, const LocationP13Screen(), launched: launched);
    expect(find.descendant(of: _unavailable, matching: find.text(en.alertOpenInMaps)), findsNothing);
    await tester.tap(find.descendant(of: _unavailable, matching: find.textContaining('Sam')));
    await tester.pump();
    expect(launched.single.queryParameters['q'], startsWith('25.2048,55.2708('));

    // One child: one button, no name needed.
    launched.clear();
    await tester.tap(find.byKey(const ValueKey('p13Chip-child-1')));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.descendant(of: _unavailable, matching: find.text(en.alertOpenInMaps)));
    await tester.pump();
    expect(launched.single.queryParameters['q'], startsWith('25.11318,55.20034('));
  });

  /// Mutant: remove `autoDispose` from [mapLoadFailedProvider] -> one slow start hides the map until the app restarts.
  testWidgets("Google's map is tried again on the next visit", (tester) async {
    final show = ValueNotifier(true);
    addTearDown(show.dispose);
    await _pump(
      tester,
      ValueListenableBuilder(
        valueListenable: show,
        builder: (_, on, __) => on ? _card(_alex) : const Scaffold(),
      ),
      extra: [
        _storeBuild(),
        googleMapLoadTimeoutProvider.overrideWithValue(const Duration(seconds: 1)),
      ],
    );
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(_unavailable, findsOneWidget);
    show.value = false;
    await tester.pump();
    await tester.pump();
    show.value = true;
    await tester.pump();
    expect(find.byType(GoogleMap), findsOneWidget);
  });

  // Every map screen in the "can't load" state, and the frame around Google's map (which a test can't draw).
  for (final cfg in [
    (name: 'en-light', locale: const Locale('en'), dark: false, size: const Size(390, 844), scale: 1.0),
    (name: 'en-dark', locale: const Locale('en'), dark: true, size: const Size(390, 844), scale: 1.0),
    (name: 'ar-light', locale: const Locale('ar'), dark: false, size: const Size(390, 844), scale: 1.0),
    (name: 'ar-dark', locale: const Locale('ar'), dark: true, size: const Size(390, 844), scale: 1.0),
    (name: 'en-320-200', locale: const Locale('en'), dark: false, size: const Size(320, 640), scale: 2.0),
    (name: 'ar-320-200', locale: const Locale('ar'), dark: true, size: const Size(320, 640), scale: 2.0),
    (name: 'fr-320-200', locale: const Locale('fr'), dark: false, size: const Size(320, 640), scale: 2.0),
  ]) {
    testWidgets('all four map screens fit [${cfg.name}]', (tester) async {
      final focus = MapFocus.fromPing(_alex, childId: 'child-1', label: 'Alex');
      final legacy = p13LocationEnabledProvider.overrideWithValue(false);
      for (final (name, home, extra) in [
        ('child-card', _card(_alex), <Override>[]),
        ('location-page', const LocationP13Screen(), <Override>[]),
        ('family-map', const FamilyMapScreen(), <Override>[legacy]),
        ('one-place', FamilyMapScreen(focus: focus), <Override>[legacy]),
      ]) {
        for (final google in [false, true]) {
          await _pump(
            tester,
            home,
            extra: [...extra, if (google) _storeBuild()],
            locale: cfg.locale,
            dark: cfg.dark,
            size: cfg.size,
            textScale: cfg.scale,
          );
          expect(tester.takeException(), isNull, reason: name);
          expect(_unavailable, google ? findsNothing : findsOneWidget, reason: name);
          expect(find.byType(GoogleMap), google ? findsOneWidget : findsNothing, reason: name);
          await maybeCaptureFrame(tester, '$name-${google ? 'google' : 'cannot-load'}-${cfg.name}.png');
        }
      }
    });
  }
}
