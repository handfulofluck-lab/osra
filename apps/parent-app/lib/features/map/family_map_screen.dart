import 'dart:async' show Timer, unawaited;
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:google_maps_flutter/google_maps_flutter.dart';
import 'package:latlong2/latlong.dart' as ll;
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../api/models.dart';
import '../../core/command_in_flight.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../theme/app_tokens.dart';
import '../../api/permission_errors.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/fitting_text.dart';
import '../children/command_messages.dart';
import '../children/command_queued_snack.dart';
import 'child_location_view.dart';
import 'location_p13_screen.dart';

/// Marker hue per device status.
double _statusHue(String status) => switch (status) {
      'online' => BitmapDescriptor.hueGreen,
      'locked' => BitmapDescriptor.hueOrange,
      'sos' => BitmapDescriptor.hueRed,
      _ => BitmapDescriptor.hueAzure,
    };

/// Family map: one marker per child (colored by status), geofence circles,
/// and a tap-through bottom sheet with Ring/Lock device commands. Live
/// updates arrive over [wsProvider]. A '+' app-bar button (or a map long-press)
/// opens the create-geofence dialog (#23).
/// #598: on iOS the Google Maps SDK aborts in `checkServicePreconditions` when `GMSServices.provideAPIKey`
/// was never called, and the parent app has no iOS key plumbing yet — opening the map crashed the app.
///
/// The key is compiled in (`--dart-define=MAPS_API_KEY=…`, which CI supplies from a secret and which the iOS
/// `AppDelegate` reads from the same value via `Info.plist`). When it is absent there is nothing to draw, so
/// the screen falls back instead of constructing a `GoogleMap` and aborting (iOS) or rendering blank (Android).
const String kMapsApiKey = String.fromEnvironment('MAPS_API_KEY');

/// Non-secret compile-time flag set by Android builds when `MAPS_API_KEY` is injected into `AndroidManifest.xml`,
/// so Dart knows a real Maps key is present without embedding the secret in Dart code (#1812).
const bool kMapsApiKeyConfigured = bool.fromEnvironment('MAPS_API_KEY_CONFIGURED');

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
/// rejected key). Once set, map taps open the system map app and in-app map screens render OpenStreetMap (#1812).
final mapLoadFailedProvider = StateProvider<bool>((ref) => false);

/// Runtime availability check combining build-time key presence with runtime load health (#1812).
final mapAvailableProvider = Provider<bool Function(TargetPlatform)>((ref) {
  final failed = ref.watch(mapLoadFailedProvider);
  return (platform) => !failed && mapIsAvailable(platform);
});

/// Test seam for opening a pin in the device's system map app (`geo:` on Android, Apple Maps on iOS).
typedef ExternalMapLauncher = Future<bool> Function(Uri uri);

final externalMapLauncherProvider = Provider<ExternalMapLauncher>(
  (ref) => (uri) => launchUrl(uri, mode: LaunchMode.externalApplication),
);

/// Watchdog timeout before treating a `GoogleMap` that never invokes `onMapCreated` as a map load error (#1812).
/// Tests that intentionally mount `GoogleMap` without a native platform view can override this to `null`.
final googleMapLoadTimeoutProvider = Provider<Duration?>(
  (ref) => const Duration(seconds: 6),
);

/// Open the system map at an explicit point when the family map cannot render.
Uri platformMapPinUri(TargetPlatform platform, {required double lat, required double lng, required String label}) {
  final point = '$lat,$lng';
  final encodedLabel = Uri.encodeComponent(label);
  return platform == TargetPlatform.android
      ? Uri.parse('geo:$point?q=$point($encodedLabel)')
      : Uri.parse('https://maps.apple.com/?ll=$point&q=$encodedLabel');
}

/// A location the family map was opened for.
@immutable
class MapFocus {
  final LatLng position;

  /// The marker's caption — "SOS, 3m ago" — so a parent who forgot which tap brought them here can still
  /// read it, and so the pin says what it is rather than opening an empty bubble (#672 UI/UX review).
  final String label;

  /// The fix's horizontal accuracy in metres, when the phone reported one: drawn as the accuracy circle
  /// the child pins already draw. Null means the circle is not drawn — never a guessed radius.
  final double? accuracyM;

  final bool isAlert;
  final String? childId;

  const MapFocus({required this.position, this.label = '', this.accuracyM, this.isAlert = true, this.childId});

  /// From the fix an alert carried. The one conversion the alerts screen needs, so it never imports
  /// `google_maps_flutter` to open the map.
  factory MapFocus.fromFix(AlertFix fix, {String label = '', double? accuracyM}) =>
      MapFocus(position: LatLng(fix.lat, fix.lng), label: label, accuracyM: accuracyM ?? fix.accuracyM);

  factory MapFocus.fromPing(LocationPing fix, {required String childId, required String label}) =>
      MapFocus(position: LatLng(fix.lat, fix.lng), label: label, accuracyM: fix.accuracyM, isAlert: false, childId: childId);
}

/// Where a map visit starts, and how close: the alert's fix when the map was opened for one, else the first
/// child's latest ping, else the world. Pure so the rule is held without a Google Map (#672).
({LatLng target, double zoom}) initialCameraFor(MapFocus? focus, LatLng? firstPing) {
  if (focus != null) return (target: focus.position, zoom: 16);
  if (firstPing != null) return (target: firstPing, zoom: 14);
  return (target: const LatLng(0, 0), zoom: 2);
}

class FamilyMapScreen extends ConsumerWidget {
  const FamilyMapScreen({super.key, this.focus});

  /// Set when the map opens on a specific fix. Absent for the tab.
  final MapFocus? focus;

  /// Center for a new fence: the first child's latest ping, else 0,0 — a
  /// long-press on the map overrides this with the tapped point.
  LatLng _initialFenceCenter(WidgetRef ref, FamilyOverview overview) {
    for (final child in overview.children) {
      final ping = ref.read(locationProvider(child.id)).valueOrNull;
      if (ping != null) return LatLng(ping.lat, ping.lng);
    }
    return const LatLng(0, 0);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // #1179 P-13 Location behind switch (old FamilyMapScreen stays as fallback;
    // SOS-focused map opens keep legacy focus behavior unless P-13 is off).
    if (focus == null && ref.watch(p13LocationEnabledProvider)) {
      return const LocationP13Screen();
    }
    ref.watch(wsProvider); // keep the live channel subscribed while on this screen
    final family = ref.watch(familyProvider);
    final overview = family.valueOrNull;
    return Scaffold(
      appBar: fittingAppBar(
        context,
        title: context.l10n.familyMapTitle,
        actions: [
          IconButton(
            tooltip: context.l10n.familyMapAddGeofence,
            icon: const Icon(Icons.add),
            onPressed: overview == null || overview.children.isEmpty
                ? null
                : () => showGeofenceCreateDialog(
                      context,
                      children: overview.children,
                      initialCenter: _initialFenceCenter(ref, overview),
                    ),
          ),
        ],
      ),
      body: family.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorRetryView(
          message: friendlyErrorText(context.l10n, e, () => context.l10n.familyLoadFailed),
          onRetry: () => ref.invalidate(familyProvider),
        ),
        data: (overview) => _MapBody(overview: overview, focus: focus),
      ),
    );
  }
}

/// Marker bottom sheet for one child: name, last update, coordinates, device
/// battery (feature #15) and Ring/Lock device commands.
class ChildMapSheet extends ConsumerWidget {
  final Child child;
  final LocationPing ping;
  final Device? device;
  const ChildMapSheet({super.key, required this.child, required this.ping, this.device});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(AppSpace.xl, 0, AppSpace.xl, AppSpace.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(child.displayName, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: AppSpace.sm),
            Text(context.l10n.familyMapLastUpdate(
              ping.timestamp == null
                  ? context.l10n.familyMapLastUpdateUnknown
                  : DateFormat.yMMMd(context.localeName).add_Hms().format(ping.timestamp!.toLocal()),
            )),
            const SizedBox(height: AppSpace.xs),
            // Karim 22 Nov: the phone's own reverse geocoder names the place; never raw coordinates.
            PlaceNameText(ping: ping),
            if (device != null && device!.batteryPct > 0) ...[
              const SizedBox(height: AppSpace.xs),
              Text(context.l10n.familyMapBattery(device!.batteryPct)),
            ],
            const SizedBox(height: AppSpace.lg),
            Wrap(
              spacing: AppSpace.md,
              runSpacing: AppSpace.sm,
              children: [
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.volume_up),
                  label: Text(context.l10n.familyMapRing),
                  onPressed: device == null ? null : () => _sendCommand(context, ref, device!, 'ring'),
                ),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.notifications_off_outlined),
                  label: Text(context.l10n.commandStopRing),
                  onPressed: device == null
                      ? null
                      : () async {
                          final target = device!;
                          final ringId = await ringStopTarget(ref, target.id);
                          if (!context.mounted) return;
                          await _sendCommand(context, ref, target, 'stop_ring',
                              ringId: ringId);
                        },
                ),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.lock),
                  label: Text(context.l10n.familyMapLock),
                  onPressed: device == null ? null : () => _sendCommand(context, ref, device!, 'lock'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendCommand(
    BuildContext context,
    WidgetRef ref,
    Device device,
    String command, {
    String? ringId,
  }) async {
    // Issue #221 / ADR-0034 decision 3: the server answers a command it will not queue with
    // `{status: "failed", reason}`. The map used to report "queued" for those, so a parent whose
    // ring or lock was refused up front was told it had been sent. Both refusals now read the same
    // mapping as child detail (`commandRefusalText`), so one command never has two stories.
    // PA06 (#738): a second tap on the same command while this POST is outstanding sends nothing, and
    // the guard is shared with child detail — tapping Ring here and then there is still one ring.
    if (!beginCommandSend(device.id, command)) return;
    try {
      await _postCommand(context, ref, device, command, ringId: ringId);
    } finally {
      endCommandSend(device.id, command);
    }
  }

  Future<void> _postCommand(
    BuildContext context,
    WidgetRef ref,
    Device device,
    String command, {
    String? ringId,
  }) async {
    final l10n = context.l10n;
    try {
      final response = await ref.read(apiClientProvider).raw.post(
        '/v1/devices/${device.id}/command',
        data: {
          'command': command,
          if (ringId != null) 'payload': {'ringId': ringId},
        },
      );
      ref.invalidate(deviceCommandHistoryProvider(device.id));
      if (!context.mounted) return;
      final body = response.data;
      final label = device.effectiveName;
      if (body is Map && body['status'] == 'failed') {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(commandRefusalText(
            l10n, command, label, body['reason'], devicePlatform: device.platform,
          ))),
        );
        return;
      }
      final queued = switch (command) {
        'lock' => l10n.familyMapLockQueued(label),
        'ring' => l10n.familyMapRingQueued(label),
        _ => l10n.commandQueued(l10n.commandType(command), label),
      };
      // #1293: the snackbar follows this command; it stops saying "not confirmed" once the phone acks.
      showCommandQueuedSnackBar(context, deviceId: device.id, responseBody: body, queuedText: queued);
    } on DioException catch (e) {
      if (context.mounted) {
        // #434: the keys are the shapes the routes actually send — a `permission_required` 403,
        // a Fastify 429, an agent reason, or a code nobody knows (kept verbatim).
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(commandErrorText(
            l10n, command, device.effectiveName, e, devicePlatform: device.platform,
          ))),
        );
      }
    }
  }
}

class _MapBody extends ConsumerStatefulWidget {
  final FamilyOverview overview;
  const _MapBody({required this.overview, this.focus});

  /// Issue #672: the alert's fix this visit is about, when there is one.
  final MapFocus? focus;

  @override
  ConsumerState<_MapBody> createState() => _MapBodyState();
}

class _MapBodyState extends ConsumerState<_MapBody> {
  GoogleMapController? _controller;
  Timer? _loadWatchdog;
  bool _googleMapReady = false;
  bool _fallbackLaunched = false;

  /// Child marker positions from the last build; fed to [fitCameraToChildren].
  List<LatLng> _points = const [];

  /// The bounds fit runs once per screen visit (locations stream in async).
  bool _fitDone = false;

  @override
  void dispose() {
    _loadWatchdog?.cancel();
    super.dispose();
  }

  void _armLoadWatchdog(TargetPlatform platform) {
    if (_googleMapReady || _loadWatchdog != null) return;
    final timeout = ref.read(googleMapLoadTimeoutProvider);
    if (timeout == null) return;
    _loadWatchdog = Timer(timeout, () {
      if (!mounted || _googleMapReady) return;
      _handleGoogleMapLoadFailure(platform);
    });
  }

  void _handleGoogleMapLoadFailure(TargetPlatform platform) {
    _loadWatchdog?.cancel();
    _loadWatchdog = null;
    ref.read(mapLoadFailedProvider.notifier).state = true;
    final focus = widget.focus;
    // #1812 (Ahmed R3 review 7666379910): never launch an external map app automatically
    // if the parent has already navigated away from the map route.
    final isCurrentRoute = ModalRoute.of(context)?.isCurrent ?? true;
    if (focus == null || _fallbackLaunched || !isCurrentRoute) return;
    _fallbackLaunched = true;
    unawaited(_openExternalOrFallback(platform, focus.position));
  }

  Future<void> _openExternalOrFallback(
    TargetPlatform platform,
    LatLng target,
  ) async {
    final uri = platformMapPinUri(
      platform,
      lat: target.latitude,
      lng: target.longitude,
      label: context.l10n.mapPreview,
    );
    var opened = false;
    try {
      opened = await ref.read(externalMapLauncherProvider)(uri);
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      ref.read(mapLoadFailedProvider.notifier).state = true;
    }
  }

  /// Feature #21: fit the camera so every child marker is visible. Runs once,
  /// only when there is more than one child with a ping.
  ///
  /// #672: skipped when the map was opened on an alert's fix — the parent asked for that pin, not for the
  /// whole family, and fitting would zoom out until it disappeared among the others.
  void _maybeFit() {
    if (widget.focus != null) return;
    if (_fitDone || _points.length < 2) return;
    _fitDone = true;
    unawaited(fitCameraToChildren(_controller, _points));
  }

  @override
  Widget build(BuildContext context) {
    final markers = <Marker>{};
    final circles = <Circle>{};
    final fenceColor = context.tokens.primary;
    LatLng? firstPing;
    final points = <LatLng>[];
    // Karim 22 Nov: the same pins and fences for the OpenStreetMap view an iPhone build without a Google key draws.
    final osmPins = <({Child child, LocationPing ping})>[];
    final osmFences = <Geofence>[];

    for (final child in widget.overview.children) {
      final ping = ref.watch(locationProvider(child.id)).valueOrNull;
      final device = widget.overview.devicesFor(child.id).firstOrNull;
      if (ping != null && firstPing == null) firstPing = LatLng(ping.lat, ping.lng);
      if (ping != null) {
        points.add(LatLng(ping.lat, ping.lng));
        osmPins.add((child: child, ping: ping));
        markers.add(Marker(
          markerId: MarkerId(child.id),
          position: LatLng(ping.lat, ping.lng),
          icon: BitmapDescriptor.defaultMarkerWithHue(_statusHue(device?.status ?? 'offline')),
          infoWindow: InfoWindow(title: child.displayName),
          onTap: () => _showChildSheet(context, ref, child, ping),
        ));
      }
      for (final fence in ref.watch(geofencesProvider(child.id)).valueOrNull ?? const <Geofence>[]) {
        osmFences.add(fence);
        circles.add(Circle(
          circleId: CircleId(fence.id),
          center: LatLng(fence.lat, fence.lng),
          radius: fence.radiusM,
          fillColor: fenceColor.withValues(alpha: 0.15),
          strokeColor: fenceColor,
          strokeWidth: 1,
        ));
      }
    }
    _points = points;
    _maybeFit();

    // #672: the alert's fix is drawn whatever the children's pings say — the whole point of the visit is a
    // point in the past, and a child whose last ping is elsewhere must not hide it.
    final focus = widget.focus;
    final focusColor = focus?.isAlert == false ? context.tokens.primary : context.tokens.danger;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);
    final useExistingPin = focus != null && markers.any(
      (marker) => marker.markerId.value == focus.childId && marker.position == focus.position,
    );
    if (focus != null) {
      final focusId = focus.isAlert ? 'alert-fix' : 'child-card-fix';
      if (!useExistingPin) {
        markers.add(Marker(
          markerId: MarkerId(focusId),
          position: focus.position,
          icon: BitmapDescriptor.defaultMarkerWithHue(focus.isAlert ? BitmapDescriptor.hueRed : BitmapDescriptor.hueAzure),
          infoWindow: InfoWindow(title: focus.label),
        ));
      }
      // The accuracy circle the child pins already draw: a parent deciding whether the point is a house or
      // a street needs to know how sure the fix is (#672 UI/UX review).
      final accuracy = focus.accuracyM;
      if (accuracy != null && accuracy > 0) {
        circles.add(Circle(
          circleId: CircleId('$focusId-accuracy'),
          center: focus.position,
          radius: accuracy,
          fillColor: focusColor.withValues(alpha: 0.12),
          strokeColor: focusColor,
          strokeWidth: 1,
        ));
      }
    }
    final camera = initialCameraFor(focus, firstPing);

    // #406 / Claude's ruling: a refused location or geofence read shows ONE banner over the map, not an error
    // screen and not one per child. The map, its markers and the long-press stay exactly as they are; other
    // errors keep today's silent behaviour.
    final refused = anyReadRefused([
      for (final c in widget.overview.children) ...[
        ref.watch(locationProvider(c.id)),
        ref.watch(geofencesProvider(c.id)),
      ],
    ]);

    // #598 / #1812: without a configured key (or after a map load error), never leave a blank GoogleMap.
    // OpenStreetMap draws the same pins and fences in-app while location taps open the system map app.
    final platform = Theme.of(context).platform;
    final useGoogle = ref.watch(mapAvailableProvider)(platform);
    if (useGoogle) {
      _armLoadWatchdog(platform);
    } else {
      _loadWatchdog?.cancel();
      _loadWatchdog = null;
    }

    // #1812 (Ahmed R3 review 7666379910): never launch an arbitrary first child's pin from an
    // unfocused multi-child map. Only expose "Open in Maps" when a child/alert is focused or
    // the family has a single child.
    final LatLng? externalTarget = focus?.position ??
        (widget.overview.children.length == 1 ? firstPing : null);
    // #1812 (UI/UX Bureau 7662502463): reserve bottom GoogleMap padding above the
    // "Open in Maps" button so the Google logo and attribution never sit under it.
    final openInMapsButtonHeight = math.max(
      kMinInteractiveDimension,
      MediaQuery.textScalerOf(context).scale(22) + AppSpace.lg,
    );
    final googleMapBottomPadding = externalTarget != null
        ? MediaQuery.paddingOf(context).bottom +
            AppSpace.xl +
            openInMapsButtonHeight +
            AppSpace.sm
        : 0.0;
    return Stack(
      children: [
        if (useGoogle)
          GoogleMap(
            initialCameraPosition: CameraPosition(target: camera.target, zoom: camera.zoom),
            padding: EdgeInsets.only(bottom: googleMapBottomPadding),
            markers: markers,
            circles: circles,
            onMapCreated: (c) {
              _googleMapReady = true;
              _loadWatchdog?.cancel();
              _loadWatchdog = null;
              _controller = c;
              _maybeFit();
            },
            // Feature #23: long-press drops a new geofence at the tapped point.
            onLongPress: widget.overview.children.isEmpty
                ? null
                : (latLng) => showGeofenceCreateDialog(
                      context,
                      children: widget.overview.children,
                      initialCenter: latLng,
                    ),
          ),
        // #1812 (Codex review 7660706040): on Android, GoogleMap's `onMapReady` (`onMapCreated`) can fire
        // even when tiles never render (e.g. unauthorized/SHA-1-mismatched key). Keep an explicit >= 48 dp
        // "Open in Maps" action reachable while GoogleMap is mounted so the parent is never stranded on a
        // blank canvas; if no external map handler exists, tapping it switches the in-app map to OpenStreetMap.
        if (useGoogle && externalTarget != null)
          Positioned.directional(
            textDirection: Directionality.of(context),
            start: AppSpace.md,
            end: AppSpace.md,
            bottom: AppSpace.xl,
            child: SafeArea(
              child: Align(
                alignment: AlignmentDirectional.bottomStart,
                child: FilledButton.tonalIcon(
                  key: const ValueKey('family-map-open-external'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, kMinInteractiveDimension),
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
                  ),
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(context.l10n.alertOpenInMaps, maxLines: 1, softWrap: false),
                  ),
                  onPressed: () => _openExternalOrFallback(platform, externalTarget),
                ),
              ),
            ),
          ),
        if (!useGoogle)
          fm.FlutterMap(
            options: fm.MapOptions(
              initialCenter: ll.LatLng(camera.target.latitude, camera.target.longitude),
              initialZoom: camera.zoom,
              initialCameraFit: focus == null && points.length > 1
                  ? fm.CameraFit.coordinates(
                      coordinates: [for (final p in points) ll.LatLng(p.latitude, p.longitude)],
                      padding: const EdgeInsets.all(64),
                    )
                  : null,
            ),
            children: [
              fm.TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.osratech.parent',
              ),
              fm.CircleLayer(circles: [
                for (final fence in osmFences)
                  fm.CircleMarker(
                    point: ll.LatLng(fence.lat, fence.lng),
                    radius: fence.radiusM,
                    useRadiusInMeter: true,
                    color: fenceColor.withValues(alpha: 0.15),
                    borderColor: fenceColor,
                    borderStrokeWidth: 1,
                  ),
                if (focus != null && (focus.accuracyM ?? 0) > 0)
                  fm.CircleMarker(
                    point: ll.LatLng(focus.position.latitude, focus.position.longitude),
                    radius: focus.accuracyM!,
                    useRadiusInMeter: true,
                    color: focusColor.withValues(alpha: 0.12),
                    borderColor: focusColor,
                    borderStrokeWidth: 1,
                  ),
              ]),
              fm.MarkerLayer(markers: [
                for (final pin in osmPins)
                  fm.Marker(
                    point: ll.LatLng(pin.ping.lat, pin.ping.lng),
                    width: (140 * textScale).clamp(140.0, 220.0),
                    height: (72 * textScale).clamp(72.0, 144.0),
                    alignment: Alignment.topCenter,
                    child: Semantics(
                      button: true,
                      child: GestureDetector(
                        key: ValueKey('osmPin-${pin.child.id}'),
                        onTap: () => _showChildSheet(context, ref, pin.child, pin.ping),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Material(
                              elevation: 1,
                              borderRadius: BorderRadius.circular(8),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                child: Text(pin.child.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                            OutlinedPin(color: context.tokens.primary),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (focus != null && !useExistingPin)
                  fm.Marker(
                    point: ll.LatLng(focus.position.latitude, focus.position.longitude),
                    width: 40,
                    height: 40,
                    alignment: Alignment.topCenter,
                    child: OutlinedPin(color: focusColor),
                  ),
              ]),
              const OsmAttribution(),
            ],
          ),
        if (widget.overview.children.isEmpty)
          Center(
            child: Card(
              child: Padding(padding: const EdgeInsets.all(AppSpace.lg), child: Text(context.l10n.familyMapNoChildren)),
            ),
          ),
        if (refused)
          SafeArea(
            child: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.md),
                child: Material(
                  elevation: 2,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.lock_outline, size: 18),
                        const SizedBox(width: AppSpace.sm),
                        Flexible(child: Text(context.l10n.readPermissionRequired)),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  void _showChildSheet(BuildContext context, WidgetRef ref, Child child, LocationPing ping) {
    final device = widget.overview.devicesFor(child.id).firstOrNull;
    showChildMapSheet(context, child: child, ping: ping, device: device);
  }
}

/// Opens the child location marker bottom sheet using the production sheet
/// configuration (`isScrollControlled: true`, drag handle).
Future<void> showChildMapSheet(
  BuildContext context, {
  required Child child,
  required LocationPing ping,
  Device? device,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => ChildMapSheet(child: child, ping: ping, device: device),
    );

/// Feature #21: fit the camera so all [points] are visible. No-ops without a
/// controller or with fewer than two points; animateCamera failures are
/// swallowed — NOTE: GoogleMap is unavailable in the widget-test environment,
/// so the controller may be missing or the platform view unready.
Future<void> fitCameraToChildren(GoogleMapController? controller, List<LatLng> points) async {
  if (controller == null || points.length < 2) return;
  try {
    var south = points.first.latitude;
    var north = points.first.latitude;
    var west = points.first.longitude;
    var east = points.first.longitude;
    for (final p in points) {
      south = math.min(south, p.latitude);
      north = math.max(north, p.latitude);
      west = math.min(west, p.longitude);
      east = math.max(east, p.longitude);
    }
    final bounds = LatLngBounds(southwest: LatLng(south, west), northeast: LatLng(north, east));
    await controller.animateCamera(CameraUpdate.newLatLngBounds(bounds, 48));
  } catch (_) {
    // NOTE: no-op — see doc comment.
  }
}

/// Opens the feature #23 create-geofence dialog for [children], centered on
/// [initialCenter] (the '+' button uses the first child's ping; a map
/// long-press uses the tapped point).
Future<void> showGeofenceCreateDialog(
  BuildContext context, {
  required List<Child> children,
  required LatLng initialCenter,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => GeofenceCreateDialog(children: children, initialCenter: initialCenter),
  );
}

/// Create-geofence dialog (feature #23): label and radius.
///
/// Issue #245: a "Apply school routine when here" switch used to sit here and stored `routineId`.
/// It had no effect — nothing carries fence state to the agent, whose school rule is time-only — so
/// the control is gone rather than left promising a behaviour that does not exist. The API still
/// accepts `routineId` so existing fences keep working; `docs/SPEC.md` says it has no effect until
/// location-conditioned routines exist.
class GeofenceCreateDialog extends ConsumerStatefulWidget {
  final List<Child> children;
  final LatLng initialCenter;
  const GeofenceCreateDialog({super.key, required this.children, required this.initialCenter});

  @override
  ConsumerState<GeofenceCreateDialog> createState() => _GeofenceCreateDialogState();
}

class _GeofenceCreateDialogState extends ConsumerState<GeofenceCreateDialog> {
  final _label = TextEditingController();
  late String _childId = widget.children.first.id;
  double _radiusM = 250;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final label = _label.text.trim();
    if (label.isEmpty) {
      setState(() => _error = context.l10n.familyMapEnterLabel);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(apiClientProvider).raw.post('/v1/location/geofences', data: {
        'childId': _childId,
        'label': label,
        'lat': widget.initialCenter.latitude,
        'lng': widget.initialCenter.longitude,
        'radiusM': _radiusM.round(),
      });
      ref.invalidate(geofencesProvider(_childId));
      if (!mounted) return;
      // Read the copy before the pop: the dialog's context is gone with it.
      final added = context.l10n.familyMapGeofenceAdded(label);
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(added)));
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        // #434 review: this route is gated by `requirePermission("location")`, so a refusal here is
        // the same `permission_required` 403 every gated read uses — one sentence, no new copy.
        _error = friendlyErrorText(
          context.l10n,
          e,
          () => context.l10n.saveFailed,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(context.l10n.familyMapAddGeofence),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.children.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.md),
              child: FittingDropdown<String>(
                label: context.l10n.familyMapChild,
                value: _childId,
                items: [for (final c in widget.children) DropdownMenuItem(value: c.id, child: Text(c.displayName))],
                onChanged: (v) => setState(() => _childId = v ?? widget.children.first.id),
              ),
            ),
          FittingLabel(
            label: context.l10n.familyMapLabelField,
            width: FittingLabel.dialogFieldWidth(context),
            builder: (context, label) => TextField(
              controller: _label,
              decoration:
                  InputDecoration(labelText: label, border: const OutlineInputBorder()),
            ),
          ),
          const SizedBox(height: AppSpace.md),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(context.l10n.familyMapRadius(_radiusM.round())),
          ),
          Slider(
            value: _radiusM,
            min: 100,
            max: 1000,
            divisions: 18,
            label: context.l10n.familyMapMeters(_radiusM.round()),
            onChanged: (v) => setState(() => _radiusM = v),
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpace.sm),
            Text(_error!, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.tokens.danger)),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: _saving ? null : () => Navigator.of(context).pop(), child: Text(context.l10n.cancel)),
        FilledButton(
          onPressed: _saving ? null : _create,
          child: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : Text(context.l10n.familyMapCreate),
        ),
      ],
    );
  }
}
