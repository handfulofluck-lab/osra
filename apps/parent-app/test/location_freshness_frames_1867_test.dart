import 'dart:io';

import 'package:familyshield_parent/features/map/child_location_view.dart';
import 'package:familyshield_parent/features/map/family_map_screen.dart';
import 'package:familyshield_parent/features/map/location_p13_screen.dart';
import 'package:familyshield_parent/providers/auth_provider.dart';
import 'package:familyshield_parent/providers/clock_provider.dart';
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

/// Pictures for the UI/UX and Arabic Bureaus (#1867, #1357): the age of a position on the Location page.
/// With `OSRA_FRAME_DIR` set the frames are written there. Made-up family, made-up places.
void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  final now = DateTime.utc(2026, 12, 24, 12);

  for (final language in ['en', 'ar']) {
    for (final narrow in [false, true]) {
      for (final (state, age) in [('fresh', Duration.zero), ('old', const Duration(minutes: 31))]) {
        final size = narrow ? '320-200' : '390';
        testWidgets('location page $state $language $size', (tester) async {
          tester.view.physicalSize = narrow ? const Size(320, 1700) : const Size(390, 1100);
          tester.view.devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = narrow ? 2 : 1;
          addTearDown(() {
            tester.view.reset();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
          });
          // The map's tile cache asks for a folder; without an answer the first captured frame fails.
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => Directory.systemTemp.path,
          );
          await tester.runAsync(loadFrameFonts);
          Map<String, Object?> latest(String device, double lat, Duration age) => {
                'latest': {
                  'deviceId': device,
                  'lat': lat,
                  'lng': 55.2,
                  'accuracyM': 18,
                  'timestamp': now.subtract(age).toIso8601String(),
                },
              };
          final api = FakeApiClient({
            ...standardRoutes(),
            'GET /v1/family/me': (_) => familyMeTwoChildren(),
            'GET /v1/location/child-1/latest': (_) => latest('dev-1', 25.11, age),
            'GET /v1/location/child-2/latest': (_) => latest('dev-2', 25.2, const Duration(hours: 3)),
            'GET /v1/location/child-1/history': (_) => {'pings': []},
            'GET /v1/location/geofences/child-1': (_) => {'geofences': []},
          });
          await tester.pumpWidget(ProviderScope(
            overrides: [
              apiClientProvider.overrideWithValue(api),
              clockProvider.overrideWithValue(() => now),
              p13LocationEnabledProvider.overrideWithValue(true),
              placemarkLookupProvider.overrideWithValue((lat, lng, locale) async => [
                    language == 'ar'
                        ? const Placemark(subLocality: 'البرشاء', locality: 'دبي')
                        : const Placemark(subLocality: 'Al Barsha', locality: 'Dubai'),
                  ]),
            ],
            child: RepaintBoundary(
              key: const ValueKey('frameRoot'),
              child: localizedTestApp(
                const FamilyMapScreen(),
                locale: Locale(language),
                theme: withFrameFonts(AppTheme.light),
              ),
            ),
          ));
          for (var i = 0; i < 10; i++) {
            await tester.pump(const Duration(milliseconds: 50));
          }
          // The age of the shown child, then the age on the other child's tile.
          final tile = find.byKey(const ValueKey('p13OtherChild-child-2'));
          expect(find.byKey(ValueKey(state == 'fresh' ? 'freshness-fresh' : 'freshness-stale')), findsWidgets);
          expect(find.descendant(of: tile, matching: find.byKey(const ValueKey('freshness-stale'))), findsOneWidget);
          expect(tester.takeException(), isNull);
          await maybeCaptureFrame(tester, 'location-$state-$language-$size.png');
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
  }
}
