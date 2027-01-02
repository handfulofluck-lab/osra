import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// Which map this build draws, for every map screen.
///
/// The privacy text names Google Maps only, so a build families install never loads map pictures from
/// anywhere else. When Google's map can't load, the screen says so and offers "Open in Maps"
/// ([MapUnavailable]); nothing switches to another map by itself.

/// #598: on iOS the Google Maps SDK aborts in `checkServicePreconditions` when `GMSServices.provideAPIKey`
/// was never called.
///
/// The key is compiled in (`--dart-define=MAPS_API_KEY=…`, which CI supplies from a secret and which the iOS
/// `AppDelegate` reads from the same value via `Info.plist`). When it is absent there is nothing to draw, so
/// no screen constructs a `GoogleMap`: it would abort (iOS) or render blank (Android).
const String kMapsApiKey = String.fromEnvironment('MAPS_API_KEY');

/// Non-secret compile-time flag set by Android builds when `MAPS_API_KEY` is injected into `AndroidManifest.xml`,
/// so Dart knows a real Maps key is present without embedding the secret in Dart code (#1812).
const bool kMapsApiKeyConfigured = bool.fromEnvironment('MAPS_API_KEY_CONFIGURED');

/// Test builds without a Google key may draw OpenStreetMap with `--dart-define=OSRA_TEST_OSM_MAPS=true`.
/// Off by default. `android/app/build.gradle.kts` and `ios/build-with-maps.sh` refuse it in a store build.
const bool kOsmTestMaps = bool.fromEnvironment('OSRA_TEST_OSM_MAPS');

/// True when this build has a Google Maps key configured for [platform].
///
/// #598: iOS aborts if `GoogleMap` is constructed without a key.
/// #1812: Android renders a blank grey map with no pin when no key is configured, so Android also requires a
/// non-empty key (or explicit [configured] flag from the Android build).
bool mapIsAvailable(
  TargetPlatform platform, {
  String key = kMapsApiKey,
  bool configured = kMapsApiKeyConfigured,
}) {
  if (platform == TargetPlatform.iOS) return key.trim().isNotEmpty;
  if (platform == TargetPlatform.android) {
    return key.trim().isNotEmpty || configured;
  }
  return true;
}

/// Flipped to `true` when `GoogleMap` fails to initialize on this device (e.g. missing Play Services or a
/// rejected key). It is forgotten once no screen uses a map, so the next visit tries Google's map again.
final mapLoadFailedProvider = StateProvider.autoDispose<bool>((ref) => false);

/// Runtime availability check combining build-time key presence with runtime load health (#1812).
final mapAvailableProvider = Provider.autoDispose<bool Function(TargetPlatform)>((ref) {
  final failed = ref.watch(mapLoadFailedProvider);
  return (platform) => !failed && mapIsAvailable(platform);
});

/// [kOsmTestMaps], as a test seam.
final osmTestMapsProvider = Provider<bool>((ref) => kOsmTestMaps);

enum MapEngine { google, osmTest, unavailable }

/// The one decision every map screen follows.
final mapEngineProvider = Provider.autoDispose<MapEngine Function(TargetPlatform)>((ref) {
  final googleAvailable = ref.watch(mapAvailableProvider);
  final failed = ref.watch(mapLoadFailedProvider);
  final osmTest = ref.watch(osmTestMapsProvider);
  return (platform) {
    if (googleAvailable(platform)) return MapEngine.google;
    // A Google map that failed never turns into another map, not even in a test build.
    return osmTest && !failed ? MapEngine.osmTest : MapEngine.unavailable;
  };
});

/// Watchdog timeout before treating a `GoogleMap` that never invokes `onMapCreated` as a map load error (#1812).
/// Tests that intentionally mount `GoogleMap` without a native platform view can override this to `null`.
final googleMapLoadTimeoutProvider = Provider<Duration?>(
  (ref) => const Duration(seconds: 6),
);

/// Marks Google's map as failed when it is not ready within [googleMapLoadTimeoutProvider].
mixin GoogleMapWatchdog<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  Timer? _loadWatchdog;
  bool _googleMapReady = false;

  /// Call from `build` with whether this build mounts a `GoogleMap`.
  void watchGoogleMapLoad({required bool mounting}) {
    if (!mounting) {
      _loadWatchdog?.cancel();
      _loadWatchdog = null;
      _googleMapReady = false;
      return;
    }
    if (_googleMapReady || _loadWatchdog != null) return;
    final timeout = ref.read(googleMapLoadTimeoutProvider);
    if (timeout == null) return;
    _loadWatchdog = Timer(timeout, () {
      _loadWatchdog = null;
      if (!mounted || _googleMapReady) return;
      ref.read(mapLoadFailedProvider.notifier).state = true;
    });
  }

  /// Call from `onMapCreated`.
  void googleMapIsReady() {
    _googleMapReady = true;
    _loadWatchdog?.cancel();
    _loadWatchdog = null;
  }

  @override
  void dispose() {
    _loadWatchdog?.cancel();
    super.dispose();
  }
}

/// Test seam for opening a pin in the device's system map app (`geo:` on Android, Apple Maps on iOS).
typedef ExternalMapLauncher = Future<bool> Function(Uri uri);

final externalMapLauncherProvider = Provider<ExternalMapLauncher>(
  (ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Open the system map at an explicit point when the family map cannot render.
Uri platformMapPinUri(TargetPlatform platform, {required double lat, required double lng, required String label}) {
  final point = '$lat,$lng';
  final encodedLabel = Uri.encodeComponent(label);
  return platform == TargetPlatform.android
      ? Uri.parse('geo:$point?q=$point($encodedLabel)')
      : Uri.parse('https://maps.apple.com/?ll=$point&q=$encodedLabel');
}

/// The web page of a point: Apple Maps on iOS, Google Maps elsewhere. The installed app opens it when present.
Uri webMapPinUri(TargetPlatform platform, {required double lat, required double lng}) {
  final point = '$lat,$lng';
  return platform == TargetPlatform.iOS
      ? Uri.parse('https://maps.apple.com/?ll=$point&q=$point')
      : Uri.parse('https://www.google.com/maps/search/?api=1&query=$point');
}

/// "Open in Maps": the phone's own map app, or the web page when the phone has no map app.
Future<void> openPinInMaps(
  ExternalMapLauncher launch,
  TargetPlatform platform, {
  required double lat,
  required double lng,
  required String label,
}) async {
  for (final uri in [
    platformMapPinUri(platform, lat: lat, lng: lng, label: label),
    webMapPinUri(platform, lat: lat, lng: lng),
  ]) {
    try {
      if (await launch(uri)) return;
    } catch (_) {
      // No app takes this link: try the next one.
    }
  }
}

/// A place the parent can open in the phone's map app. [name] is set when several children are listed.
typedef MapPlace = ({String? name, double lat, double lng});

/// Shown in the map's place when Google's map can't load: one sentence and "Open in Maps".
///
/// #1812 (Ahmed R3 review 7666379910): never one unnamed button for an arbitrary child. With several
/// children, every button carries its child's name.
class MapUnavailable extends ConsumerWidget {
  final List<MapPlace> places;
  const MapUnavailable({super.key, this.places = const []});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final platform = Theme.of(context).platform;
    return Padding(
      key: const ValueKey('mapUnavailable'),
      padding: const EdgeInsets.all(AppSpace.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.map_outlined, size: 32, color: tokens.onSurfaceVariant),
          const SizedBox(height: AppSpace.sm),
          Text(
            l10n.mapLoadFailed,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: tokens.onSurface),
          ),
          for (final (index, place) in places.indexed) ...[
            SizedBox(height: index == 0 ? AppSpace.md : AppSpace.sm),
            FilledButton.tonalIcon(
              key: ValueKey('mapUnavailableOpen-$index'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(kMinInteractiveDimension, kMinInteractiveDimension),
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
              ),
              icon: const Icon(Icons.open_in_new, size: 18),
              label: Text(
                [if (place.name case final name?) firstStrongIsolate(name), l10n.alertOpenInMaps].join(' · '),
                textAlign: TextAlign.center,
              ),
              onPressed: () => openPinInMaps(
                ref.read(externalMapLauncherProvider),
                platform,
                lat: place.lat,
                lng: place.lng,
                label: l10n.mapPreview,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A map inside a card. A drawn map has the shape [aspectRatio]; [MapUnavailable] fills the same space and
/// grows past it when large text needs more room.
class MapCardFrame extends ConsumerWidget {
  final double aspectRatio;
  final Widget child;
  const MapCardFrame({super.key, required this.aspectRatio, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final engine = ref.watch(mapEngineProvider)(Theme.of(context).platform);
    if (engine != MapEngine.unavailable) return AspectRatio(aspectRatio: aspectRatio, child: child);
    return LayoutBuilder(
      builder: (context, constraints) => ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxWidth / aspectRatio),
        child: Center(heightFactor: 1, child: child),
      ),
    );
  }
}

/// The only place that names OpenStreetMap's server. A constant, so the address isn't even in the file of a build
/// without [kOsmTestMaps]: a switch read through a provider is not removed by the compiler.
const String kOsmTestTileUrl = kOsmTestMaps ? 'https://tile.openstreetmap.org/{z}/{x}/{y}.png' : '';

/// OpenStreetMap pictures, for test builds only ([kOsmTestMaps]).
class OsmTestTiles extends StatelessWidget {
  const OsmTestTiles({super.key});

  @override
  Widget build(BuildContext context) => fm.TileLayer(
        urlTemplate: kOsmTestTileUrl,
        userAgentPackageName: 'com.osratech.osraparent',
      );
}
