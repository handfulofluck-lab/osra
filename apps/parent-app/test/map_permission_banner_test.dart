import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/dashboard/dashboard_screen.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'fake_api_client.dart';
import 'test_app.dart';

class _FakeGoogleMapController extends Fake implements GoogleMapController {}

/// #406, Claude's ruling: a refused location or geofence read names the owner instead of looking like
/// "no location yet". The helper has its own rows; these check the dashboard and the map actually render it.

DioException refusal([String path = '/v1/location/child-1/latest']) => DioException(
      requestOptions: RequestOptions(path: path),
      response: Response(
        requestOptions: RequestOptions(path: path),
        statusCode: 403,
        data: {'error': 'permission_required', 'permission': 'location'},
      ),
    );

Future<void> pumpWith(WidgetTester tester, Widget home, List<Override> overrides) async {
  final api = FakeApiClient(standardRoutes());
  await tester.pumpWidget(ProviderScope(
    overrides: [apiClientProvider.overrideWithValue(api), ...overrides],
    child: MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: home,
    ),
  ));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  testWidgets('a refused location read says the owner can grant access, not "no location yet"', (tester) async {
    await pumpWith(tester, const DashboardScreen(), [
      locationProvider('child-1').overrideWith((ref) => throw refusal()),
    ]);
    // child-1 is refused and names the owner; child-2 is not refused, so it still says "no location yet".
    expect(find.text(l10n.readPermissionRequired), findsOneWidget);
    expect(find.text(l10n.noLocationYet), findsOneWidget);
  });

  group('family map banner', () {
    testWidgets('a refused geofence read on the second child shows the banner', (tester) async {
      await pumpWith(tester, const FamilyMapScreen(), [
        geofencesProvider('child-2').overrideWith((ref) => throw refusal('/v1/location/geofences')),
      ]);
      expect(find.text(l10n.readPermissionRequired), findsOneWidget);
    });

    testWidgets('every child refused still shows one banner, not one per child', (tester) async {
      await pumpWith(tester, const FamilyMapScreen(), [
        locationProvider('child-1').overrideWith((ref) => throw refusal()),
        locationProvider('child-2').overrideWith((ref) => throw refusal('/v1/location/child-2/latest')),
      ]);
      expect(find.text(l10n.readPermissionRequired), findsOneWidget);
    });

    testWidgets('nothing refused, no banner', (tester) async {
      await pumpWith(tester, const FamilyMapScreen(), const []);
      expect(find.text(l10n.readPermissionRequired), findsNothing);
    });
  });

/// #598 / #1812: neither iOS nor Android may claim Google Maps is available without a key.
/// Mutant: restore `platform != TargetPlatform.iOS || key.isNotEmpty` -> the Android no-key row fails.
  test("a build with no maps key reports map unavailable on both iOS and Android", () {
    expect(mapIsAvailable(TargetPlatform.iOS, key: ""), isFalse);
    expect(mapIsAvailable(TargetPlatform.iOS, key: "   "), isFalse);
    expect(mapIsAvailable(TargetPlatform.iOS, key: "a-real-key"), isTrue);
    expect(mapIsAvailable(TargetPlatform.android, key: ""), isFalse);
    expect(mapIsAvailable(TargetPlatform.android, key: "   "), isFalse);
    expect(mapIsAvailable(TargetPlatform.android, key: "a-real-key"), isTrue);
    expect(mapIsAvailable(TargetPlatform.android, key: "", configured: true), isTrue);
  });

  testWidgets("on iOS with no key compiled in, the map screen says so instead of constructing a GoogleMap", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      await pumpWith(tester, const FamilyMapScreen(), const []);
      // No GoogleMap is constructed, which is what crashed (#598), and no other map takes its place.
      expect(find.byType(GoogleMap), findsNothing);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(find.byKey(const ValueKey('mapUnavailable')), findsOneWidget);
      expect(find.text('Not available'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  /// Mutant: keep Android returning `true` from `mapIsAvailable` with no key -> `GoogleMap` mounts.
  testWidgets("on Android with no key compiled in, the map screen says so instead of a blank GoogleMap", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpWith(tester, const FamilyMapScreen(), const []);
      expect(find.byType(GoogleMap), findsNothing);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(find.byKey(const ValueKey('mapUnavailable')), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  /// Mutants: remove the watchdog -> `GoogleMap` stays blank; open the map app by itself -> `launched` is not empty.
  testWidgets("a GoogleMap load error on Android says so and opens the exact pin only when asked", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final launched = <Uri>[];
    try {
      const focus = MapFocus(
        position: LatLng(25.1121357, 55.1921357),
        label: 'Alex',
        accuracyM: 12,
        isAlert: false,
        childId: 'child-1',
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
          p13LocationEnabledProvider.overrideWithValue(false),
          locationProvider('child-1').overrideWith((_) async => null),
          geofencesProvider('child-1').overrideWith((_) async => const []),
          locationProvider('child-2').overrideWith((_) async => null),
          geofencesProvider('child-2').overrideWith((_) async => const []),
          mapAvailableProvider.overrideWith((ref) {
            final failed = ref.watch(mapLoadFailedProvider);
            return (_) => !failed;
          }),
          googleMapLoadTimeoutProvider.overrideWithValue(const Duration(milliseconds: 50)),
          externalMapLauncherProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return true;
          }),
        ],
        child: localizedTestApp(const FamilyMapScreen(focus: focus)),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.byType(GoogleMap), findsOneWidget);
      expect(launched, isEmpty);

      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      expect(find.byType(GoogleMap), findsNothing);
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(find.byKey(const ValueKey('mapUnavailable')), findsOneWidget);
      expect(find.text(l10n.mapLoadFailed), findsOneWidget);
      expect(launched, isEmpty, reason: 'nothing opens by itself');
      await tester.tap(find.text(l10n.alertOpenInMaps));
      await tester.pump();
      expect(launched, hasLength(1));
      expect(launched.single.scheme, 'geo');
      // Ahmed R3 review #1822 (non-blocking #3): exact `q` check catches any child-name leak.
      expect(launched.single.queryParameters['q'], '25.1121357,55.1921357(Map preview)');
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  /// #1812 (Codex review 7660706040): controller creation (`onMapCreated` / `onMapReady`) can fire on
  /// Android even when tiles stay blank (e.g. bad SHA-1 key). Keep an explicit >= 48 dp "Open in Maps"
  /// action reachable in that state; without a map app on the phone it opens Google Maps' web page.
  /// Mutant: remove `family-map-open-external` from `_MapBodyState` -> finder returns 0 widgets and fails.
  testWidgets("#1812: after GoogleMap controller creation with blank tiles, Open in Maps stays reachable and opens geo: or the web page", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final launched = <Uri>[];
    var launcherResult = true;
    try {
      const focus = MapFocus(
        position: LatLng(25.1121357, 55.1921357),
        label: 'Alex',
        accuracyM: 12,
        isAlert: false,
        childId: 'child-1',
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
          p13LocationEnabledProvider.overrideWithValue(false),
          locationProvider('child-1').overrideWith((_) async => null),
          geofencesProvider('child-1').overrideWith((_) async => const []),
          locationProvider('child-2').overrideWith((_) async => null),
          geofencesProvider('child-2').overrideWith((_) async => const []),
          mapAvailableProvider.overrideWith((ref) {
            final failed = ref.watch(mapLoadFailedProvider);
            return (_) => !failed;
          }),
          googleMapLoadTimeoutProvider.overrideWithValue(const Duration(milliseconds: 50)),
          externalMapLauncherProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return launcherResult;
          }),
        ],
        child: localizedTestApp(const FamilyMapScreen(focus: focus)),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));

      // Simulate Android `onMapReady` delivering a controller even though tiles never render.
      final googleMap = tester.widget<GoogleMap>(find.byType(GoogleMap));
      googleMap.onMapCreated?.call(_FakeGoogleMapController());
      await tester.pump(const Duration(milliseconds: 80));

      // Watchdog was cancelled, GoogleMap is still mounted, and Open in Maps remains >= 48 dp & reachable.
      expect(find.byType(GoogleMap), findsOneWidget);
      final mapRect = tester.getRect(find.byType(GoogleMap));
      final action = find.byKey(const ValueKey('family-map-open-external'));
      expect(action, findsOneWidget);
      final actionRect = tester.getRect(action);
      expect(actionRect.height, greaterThanOrEqualTo(48));
      expect(actionRect.left, greaterThanOrEqualTo(mapRect.left));
      expect(actionRect.right, lessThanOrEqualTo(mapRect.right));
      // UI/UX Bureau #1812 (7662502463): GoogleMap bottom padding keeps Google logo above the button.
      // Mutant: dropping `padding:` on GoogleMap (default EdgeInsets.zero) fails this assertion.
      expect(
        googleMap.padding.bottom,
        greaterThanOrEqualTo((mapRect.bottom - actionRect.top) + 4),
      );

      await tester.tap(action);
      await tester.pump();
      expect(launched, hasLength(1));
      expect(launched.single.scheme, 'geo');
      expect(launched.single.queryParameters['q'], '25.1121357,55.1921357(Map preview)');

      // No app handles `geo:`: the web page of the same point is next, and the map stays.
      launched.clear();
      launcherResult = false;
      await tester.tap(action);
      await tester.pump();
      expect(launched.map((u) => u.scheme), ['geo', 'https']);
      expect(launched.last.host, 'www.google.com');
      expect(launched.last.queryParameters['query'], '25.1121357,55.1921357');
      expect(find.byType(GoogleMap), findsOneWidget);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  /// #1812 (Ahmed R3 review 7666379910): in an unfocused multi-child Family map, withhold
  /// "Open in Maps" so the parent can never be sent to an unlabelled arbitrary first child's pin;
  /// when focused on the second child, open that exact child's coordinates (never the first child's).
  /// Mutant: reverting `externalTarget` to `focus?.position ?? firstPing` fails the unfocused check.
  testWidgets('#1812: unfocused 2-child Family map withholds Open in Maps; focused 2nd child opens 2nd child coords', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final launched = <Uri>[];
    final ping1 = LocationPing(
      deviceId: 'dev-1',
      lat: 10.1111,
      lng: 20.2222,
      accuracyM: 15,
      timestamp: DateTime.utc(2026, 12, 13, 8, 0),
    );
    final ping2 = LocationPing(
      deviceId: 'dev-2',
      lat: 30.1234,
      lng: 40.5678,
      accuracyM: 20,
      timestamp: DateTime.utc(2026, 12, 13, 8, 5),
    );
    try {
      // 1. Unfocused 2-child FamilyMapScreen: button withheld, zero GoogleMap padding, watchdog does not launch.
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
          p13LocationEnabledProvider.overrideWithValue(false),
          locationProvider('child-1').overrideWith((_) async => ping1),
          geofencesProvider('child-1').overrideWith((_) async => const []),
          locationProvider('child-2').overrideWith((_) async => ping2),
          geofencesProvider('child-2').overrideWith((_) async => const []),
          mapAvailableProvider.overrideWith((ref) {
            final failed = ref.watch(mapLoadFailedProvider);
            return (_) => !failed;
          }),
          googleMapLoadTimeoutProvider.overrideWithValue(const Duration(milliseconds: 50)),
          externalMapLauncherProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return true;
          }),
        ],
        child: localizedTestApp(const FamilyMapScreen()),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();

      final unfocusedMap = tester.widget<GoogleMap>(find.byType(GoogleMap));
      // Precondition (Codex 7667479773): confirm both children's async pings have landed as markers
      // so `firstPing` is non-null when asserting the unfocused map withholds "Open in Maps".
      expect(
        unfocusedMap.markers.map((m) => m.markerId.value).toSet(),
        containsAll(<String>['child-1', 'child-2']),
      );
      expect(find.byKey(const ValueKey('family-map-open-external')), findsNothing);
      expect(unfocusedMap.padding, EdgeInsets.zero);

      // After the timeout every child has a button with their own name, and nothing opens by itself.
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pump();
      expect(find.byType(fm.FlutterMap), findsNothing);
      expect(find.byKey(const ValueKey('mapUnavailable')), findsOneWidget);
      expect(launched, isEmpty);
      expect(find.text(l10n.alertOpenInMaps), findsNothing);
      await tester.tap(find.textContaining('Sam'));
      await tester.pump();
      expect(launched.single.queryParameters['q'], '30.1234,40.5678(Map preview)');
      launched.clear();

      // 2. Focused on child-2 in the same 2-child family: opens child-2's exact coords, never child-1's.
      const focusChild2 = MapFocus(
        position: LatLng(30.1234, 40.5678),
        label: 'Sam',
        accuracyM: 20,
        isAlert: false,
        childId: 'child-2',
      );
      await tester.pumpWidget(ProviderScope(
        key: const ValueKey('focused-child-2'),
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
          p13LocationEnabledProvider.overrideWithValue(false),
          locationProvider('child-1').overrideWith((_) async => ping1),
          geofencesProvider('child-1').overrideWith((_) async => const []),
          locationProvider('child-2').overrideWith((_) async => ping2),
          geofencesProvider('child-2').overrideWith((_) async => const []),
          mapAvailableProvider.overrideWith((ref) {
            final failed = ref.watch(mapLoadFailedProvider);
            return (_) => !failed;
          }),
          googleMapLoadTimeoutProvider.overrideWithValue(const Duration(milliseconds: 50)),
          externalMapLauncherProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return true;
          }),
        ],
        child: localizedTestApp(const FamilyMapScreen(focus: focusChild2)),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));

      final focusedMap = tester.widget<GoogleMap>(find.byType(GoogleMap));
      focusedMap.onMapCreated?.call(_FakeGoogleMapController());
      await tester.pump(const Duration(milliseconds: 80));

      final action = find.byKey(const ValueKey('family-map-open-external'));
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pump();
      expect(launched, hasLength(1));
      expect(launched.single.scheme, 'geo');
      expect(launched.single.queryParameters['q'], '30.1234,40.5678(Map preview)');
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  /// #1812 (Ahmed R3 review 7666379910, should-fix): if the parent navigates away before the
  /// 6-second watchdog fires, do not auto-launch an external map app in the background.
  /// Mutant: removing `ModalRoute.of(context)?.isCurrent` check causes `launched` to be non-empty.
  testWidgets('#1812: watchdog does not auto-launch external Maps after parent leaves the map route', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final launched = <Uri>[];
    final navKey = GlobalKey<NavigatorState>();
    try {
      const focus = MapFocus(
        position: LatLng(25.1121357, 55.1921357),
        label: 'Alex',
        accuracyM: 12,
        isAlert: false,
        childId: 'child-1',
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          apiClientProvider.overrideWithValue(FakeApiClient(standardRoutes())),
          p13LocationEnabledProvider.overrideWithValue(false),
          locationProvider('child-1').overrideWith((_) async => null),
          geofencesProvider('child-1').overrideWith((_) async => const []),
          locationProvider('child-2').overrideWith((_) async => null),
          geofencesProvider('child-2').overrideWith((_) async => const []),
          mapAvailableProvider.overrideWith((ref) {
            final failed = ref.watch(mapLoadFailedProvider);
            return (_) => !failed;
          }),
          googleMapLoadTimeoutProvider.overrideWithValue(const Duration(milliseconds: 50)),
          externalMapLauncherProvider.overrideWithValue((uri) async {
            launched.add(uri);
            return true;
          }),
        ],
        child: MaterialApp(
          navigatorKey: navKey,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const FamilyMapScreen(focus: focus),
        ),
      ));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(find.byType(GoogleMap), findsOneWidget);

      // Push another screen on top of the map before the watchdog expires.
      navKey.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Other screen'))),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(find.text('Other screen'), findsOneWidget);
      expect(launched, isEmpty);
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
