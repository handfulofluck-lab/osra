import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/children/child_detail_screen.dart';
import 'package:familyshield_parent/features/dashboard/child_location_row.dart';
import 'package:familyshield_parent/features/dashboard/home_p07_screen.dart';
import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
import 'package:familyshield_parent/providers/family_provider.dart';
import 'package:familyshield_parent/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geocoding/geocoding.dart';

import 'fake_api_client.dart';
import 'frame_capture.dart';
import 'test_app.dart';

/// #2230 part 1: a child with a phone and a tablet. The page says which device a position is from, and place, age,
/// battery and buttons belong to that device. Made-up family and places. With `OSRA_FRAME_DIR` set the pictures for
/// the Bureaus are written there.
void main() {
  final now = DateTime.utc(2026, 12, 25, 12);
  late String latestFrom;
  late List<String> sent;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    latestFrom = 'dev-tablet';
    sent = [];
  });

  Map<String, dynamic> family({List<String> devices = const ['dev-phone', 'dev-tablet'], String tabletName = 'Galaxy Tab', bool two = false}) {
    final base = familyMeTwoChildren();
    final sample = Map<String, dynamic>.from((base['devices'] as List).first as Map);
    Map<String, dynamic> device(String id, String model, int battery) =>
        {...sample, 'id': id, 'model': model, 'batteryPct': battery, 'lastSeen': now.toIso8601String()};
    final all = {'dev-phone': device('dev-phone', 'Pixel 7a', 71), 'dev-tablet': device('dev-tablet', tabletName, 34)};
    return {
      ...base,
      if (!two) 'children': [(base['children'] as List).first],
      'devices': [
        for (final id in devices) all[id],
        if (two) (base['devices'] as List).last,
      ],
    };
  }

  FakeApiClient api(Map<String, dynamic> family) => FakeApiClient({
        ...standardRoutes(),
        'GET /v1/family/me': (_) => family,
        'GET /v1/location/child-1/latest': (_) => {
              'latest': {
                'deviceId': latestFrom,
                'lat': 25.11,
                'lng': 55.2,
                'accuracyM': 18,
                'timestamp': now.subtract(const Duration(minutes: 5)).toIso8601String(),
              },
            },
        'GET /v1/location/child-1/history': (_) => {'pings': []},
        'GET /v1/location/geofences/child-1': (_) => {'geofences': []},
        for (final id in ['dev-phone', 'dev-tablet']) ...{
          'POST /v1/devices/$id/command': (req) {
            sent.add('$id ${(req.body as Map)['command']}');
            return {'ok': true};
          },
          'GET /v1/devices/$id/commands/history': (_) => {'items': <dynamic>[]},
        },
      });

  Future<ProviderContainer> show(WidgetTester tester, Map<String, dynamic> family, {Widget? screen, String language = 'en'}) async {
    await tester.pumpWidget(ProviderScope(
      overrides: [
        apiClientProvider.overrideWithValue(api(family)),
        clockProvider.overrideWithValue(() => now),
        p13LocationEnabledProvider.overrideWithValue(true),
        mapEngineProvider.overrideWithValue((_) => MapEngine.osmTest),
        placemarkLookupProvider.overrideWithValue((lat, lng, locale) async => [
              language == 'ar'
                  ? const Placemark(subLocality: 'البرشاء', locality: 'دبي')
                  : const Placemark(subLocality: 'Al Barsha', locality: 'Dubai'),
            ]),
      ],
      child: RepaintBoundary(
        key: const ValueKey('frameRoot'),
        child: localizedTestApp(screen ?? const FamilyMapScreen(), locale: Locale(language), theme: withFrameFonts(AppTheme.light)),
      ),
    ));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    return ProviderScope.containerOf(tester.element(find.byType(screen == null ? FamilyMapScreen : screen.runtimeType)));
  }

  /// The age line without the invisible direction marks and with plain spaces.
  String ageLine(WidgetTester tester, Finder within) => tester
      .widgetList<Text>(find.descendant(
          of: find.descendant(of: within, matching: find.byType(FreshnessLine)), matching: find.byType(Text)))
      .map((t) => t.data!.replaceAll(RegExp('[\u2066-\u2069]'), '').replaceAll(RegExp('[\u00a0\u202f]'), ' '))
      .single;

  String snack(WidgetTester tester) => tester
      .widget<Text>(find.descendant(of: find.byType(SnackBar), matching: find.byType(Text)).first)
      .data!
      .replaceAll(RegExp('[\u2066-\u2069]'), '');

  final card = find.byKey(const ValueKey('p13PlaceCard'));

  Future<void> press(WidgetTester tester, String key) async {
    await tester.ensureVisible(find.byKey(ValueKey(key)));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey(key)));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  // Mutants: no name; `devices.first` for the battery; `devices.first` for Refresh; no answer that names it.
  testWidgets('the card names the device that sent the place, and its battery and Refresh are of that device', (tester) async {
    await show(tester, family());
    expect(ageLine(tester, card), 'Galaxy Tab · Updated 5 min ago · ±18 m');
    expect(find.descendant(of: card, matching: find.textContaining('34%')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('71%')), findsNothing);
    await press(tester, 'p13RefreshButton');
    expect(sent, ['dev-tablet locate_now']);
    expect(snack(tester), startsWith('Locate now queued for Galaxy Tab'));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  // Mutant: let the ring button follow the position, and "Stop ringing" goes to the tablet while the phone rings.
  testWidgets('Stop ringing reaches the device that rings, also when another device sent a place meanwhile', (tester) async {
    latestFrom = 'dev-phone';
    final container = await show(tester, family());
    await press(tester, 'p13RingButton');
    expect(snack(tester), startsWith('Ring queued for Pixel 7a'));
    latestFrom = 'dev-tablet';
    container.invalidate(locationProvider('child-1'));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(ageLine(tester, card), startsWith('Galaxy Tab'));
    expect(find.text('Stop ringing'), findsOneWidget);
    await press(tester, 'p13RingButton');
    expect(sent, ['dev-phone ring', 'dev-phone stop_ring']);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  // Mutants: name the only device too; answer Refresh with its name although there is only one.
  testWidgets('with one device nothing changes', (tester) async {
    await show(tester, family(devices: ['dev-tablet']));
    expect(ageLine(tester, card), 'Updated 5 min ago · ±18 m');
    await press(tester, 'p13RefreshButton');
    expect(sent, ['dev-tablet locate_now']);
    expect(find.byType(SnackBar), findsNothing);
  });

  // Mutant: fall back to the first device's name, and the phone gets the place of a device that is gone.
  test('a place of a removed device gets no other device\'s name', () {
    final devices = FamilyOverview.fromJson(family()).devicesFor('child-1');
    LocationPing from(String id) => LocationPing(deviceId: id, lat: 1, lng: 2);
    expect(fixDeviceLabel(from('dev-gone'), devices), isNull);
    expect(fixDeviceLabel(from('dev-phone'), devices), contains('Pixel 7a'));
    expect(fixDeviceLabel(null, devices), isNull);
  });

  testWidgets('a new name shows at once', (tester) async {
    final container = await show(tester, family());
    container.read(deviceDisplayNameOverridesProvider.notifier).state = {'dev-tablet': 'Kitchen tablet'};
    await tester.pump();
    expect(ageLine(tester, card), startsWith('Kitchen tablet · '));
  });

  testWidgets('the tile of another child names the device too', (tester) async {
    final two = family(two: true);
    two['children'] = (two['children'] as List).reversed.toList();
    await show(tester, two);
    expect(ageLine(tester, find.byKey(const ValueKey('p13OtherChild-child-1'))), 'Galaxy Tab · Updated 5 min ago');
  });

  testWidgets('the child page names the device', (tester) async {
    await show(tester, family(), screen: const ChildDetailScreen(childId: 'child-1', initialTab: ChildDetailScreen.locationTab));
    expect(ageLine(tester, find.byType(ChildLocationCard)), 'Galaxy Tab · Updated 5 min ago · ±18 m');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  testWidgets('the row on Home names the device', (tester) async {
    tester.view.physicalSize = const Size(390, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await show(tester, family(), screen: const HomeP07Screen());
    expect(ageLine(tester, find.byType(ChildLocationRow)), 'Galaxy Tab · Updated 5 min ago');
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 1));
  });

  for (final language in ['en', 'ar']) {
    for (final narrow in [false, true]) {
      final size = narrow ? '320-200' : '390';
      testWidgets('a long name fits, $language $size', (tester) async {
        tester.view.physicalSize = narrow ? const Size(320, 1700) : const Size(390, 1000);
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
        await tester.runAsync(loadFrameFonts);
        // 30 characters, the longest name a parent can give.
        await show(tester, family(tabletName: language == 'ar' ? 'جهاز أحمد اللوحي في غرفة النوم' : "Alex's old tablet from Grandma"), language: language);
        expect(tester.takeException(), isNull);
        await maybeCaptureFrame(tester, 'device-name-$language-$size.png');
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
