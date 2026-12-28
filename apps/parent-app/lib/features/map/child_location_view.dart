import 'dart:async';

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart' show EagerGestureRecognizer, OneSequenceGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geocoding/geocoding.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:latlong2/latlong.dart' as ll;
import 'package:url_launcher/url_launcher.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;
import '../../theme/app_tokens.dart';
import 'map_engine.dart';

/// Karim's 22 Nov test: the child card showed raw coordinates and the child profile showed a grey
/// "Map preview" box. A parent needs a place they recognise ("Al Barsha, Dubai"), how fresh it is
/// ("updated 4 min ago"), and a real map with the pin and its accuracy circle.
///
/// The place name comes from the phone's own reverse geocoder (Apple's on iOS, Google's on Android) —
/// no API key and nothing new on our servers. The map is Google's (see `map_engine.dart`).

/// Above this accuracy, in metres, the street the geocoder names is one of many the child may be in. A phone that
/// shares only an approximate location is about 2 km off.
const double kNoStreetNameAboveM = 500;

/// One reverse-geocoding lookup. Coordinates are rounded to ~11 m so a phone reporting the same spot
/// with tiny jitter reuses the cached answer instead of asking the geocoder again.
@immutable
class PlaceQuery {
  final double lat;
  final double lng;
  final String languageCode;

  /// The position is too rough for a street name.
  final bool rough;

  PlaceQuery(double lat, double lng, this.languageCode, {double accuracyM = 0})
      : rough = accuracyM > kNoStreetNameAboveM,
        lat = (lat * 10000).roundToDouble() / 10000,
        lng = (lng * 10000).roundToDouble() / 10000;

  @override
  bool operator ==(Object other) =>
      other is PlaceQuery &&
      other.lat == lat &&
      other.lng == lng &&
      other.languageCode == languageCode &&
      other.rough == rough;

  @override
  int get hashCode => Object.hash(lat, lng, languageCode, rough);
}

/// Test seam: widget tests replace the platform geocoder (there is none in the test environment).
typedef PlacemarkLookup = Future<List<Placemark>> Function(double lat, double lng, Locale locale);

final placemarkLookupProvider = Provider<PlacemarkLookup>(
  (ref) => (lat, lng, locale) => Geocoding(locale: locale).placemarkFromCoordinates(lat, lng),
);

/// A found place name is reused for this long, then looked up again (Codex on #1004: bounded cache).
const Duration kPlaceNameCacheFor = Duration(hours: 1);

/// A failed lookup is retried this often while the place line is on screen.
const Duration kPlaceNameRetryAfter = Duration(seconds: 30);

/// The readable place for a fix, or null when the phone's geocoder has no answer (offline, rate
/// limited, open sea). Never throws: a failed lookup falls back to "address not available".
///
/// Only a found name is cached, and only for [kPlaceNameCacheFor]. A failure is never cached: it is
/// retried every [kPlaceNameRetryAfter] while shown, and dropped as soon as nothing shows it, so a card
/// opened again after the phone is back online asks the geocoder afresh (Codex on #1004).
final placeNameProvider = FutureProvider.autoDispose.family<String?, PlaceQuery>((ref, q) async {
  String? name;
  try {
    final marks = await ref.read(placemarkLookupProvider)(q.lat, q.lng, Locale(q.languageCode));
    if (marks.isNotEmpty) {
      name = formatPlacemark(marks.first, separator: isRtlLanguageCode(q.languageCode) ? '، ' : ', ', rough: q.rough);
    }
  } catch (_) {
    name = null;
  }
  if (name != null) {
    final link = ref.keepAlive();
    final expiry = Timer(kPlaceNameCacheFor, link.close);
    ref.onDispose(expiry.cancel);
  } else {
    final retry = Timer(kPlaceNameRetryAfter, ref.invalidateSelf);
    ref.onDispose(retry.cancel);
  }
  return name;
});

/// "Street, Neighbourhood, City" with empty and repeated parts dropped, at most three parts. A [rough]
/// position gets no street, and no [Placemark.name] either: that can be a house or a shop.
String? formatPlacemark(Placemark p, {String separator = ', ', bool rough = false}) {
  final parts = <String>[];
  for (final part in [if (!rough) p.thoroughfare, p.subLocality, p.locality ?? p.subAdministrativeArea, p.administrativeArea]) {
    final v = part?.trim() ?? '';
    if (v.isEmpty || parts.contains(v)) continue;
    parts.add(v);
    if (parts.length == 3) break;
  }
  if (parts.isEmpty) {
    final name = rough ? '' : p.name?.trim() ?? '';
    return name.isEmpty ? null : name;
  }
  return parts.join(separator);
}

/// "Updated just now" / "Updated 4 min ago" / "Updated 2 hours ago" / "Updated 3 days ago".
String locationFreshness(BuildContext context, DateTime? timestamp, DateTime now) {
  final l10n = context.l10n;
  if (timestamp == null) return l10n.locationUpdatedUnknown;
  final age = now.difference(timestamp.toLocal());
  if (age.inMinutes < 1) return l10n.locationUpdatedJustNow;
  if (age.inMinutes < 60) return l10n.locationUpdatedMinutes(age.inMinutes);
  if (age.inHours < 24) return l10n.locationUpdatedHours(age.inHours);
  return l10n.locationUpdatedDays(age.inDays);
}

/// Bureau #1004: a fix older than this is flagged, so a parent does not read an old place as "now".
const Duration kStaleLocationAfter = Duration(minutes: 30);

bool isStaleFix(DateTime? timestamp, DateTime now) =>
    timestamp == null || now.difference(timestamp.toLocal()) > kStaleLocationAfter;

/// The freshness line: plain when recent; warning colour with a clock icon when stale (Bureau #1004).
class FreshnessLine extends ConsumerWidget {
  final DateTime? timestamp;
  final TextStyle? style;

  /// Text appended after the freshness (the accuracy on the profile card), kept in the same line.
  final String? suffix;
  const FreshnessLine({super.key, required this.timestamp, this.style, this.suffix});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(clockProvider)();
    final stale = isStaleFix(timestamp, now);
    final theme = Theme.of(context);
    final color = stale ? context.tokens.severityWarningText : theme.colorScheme.onSurfaceVariant;
    final text = [locationFreshness(context, timestamp, now), if (suffix != null) suffix!].join(' · ');
    return Row(
      key: ValueKey(stale ? 'freshness-stale' : 'freshness-fresh'),
      mainAxisSize: MainAxisSize.min,
      children: [
        if (stale) ...[
          Icon(Icons.schedule, size: (style?.fontSize ?? 14) + 2, color: color),
          const SizedBox(width: AppSpace.xs),
        ],
        Flexible(child: Text(text, style: style?.copyWith(color: color) ?? TextStyle(color: color))),
      ],
    );
  }
}

/// The place line for a fix: the place name once known, "Finding address…" while the lookup runs,
/// and "Address not available" when it fails. Never coordinates.
class PlaceNameText extends ConsumerWidget {
  final LocationPing ping;
  final TextStyle? style;
  final int maxLines;
  final String? unavailableText;
  const PlaceNameText({super.key, required this.ping, this.style, this.maxLines = 2, this.unavailableText});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final lang = Localizations.localeOf(context).languageCode;
    final place = ref.watch(placeNameProvider(PlaceQuery(ping.lat, ping.lng, lang, accuracyM: ping.accuracyM)));
    final unavailable = unavailableText ?? l10n.locationAddressUnavailable;
    final text = place.when(
      data: (name) => name ?? unavailable,
      loading: () => l10n.locationFindingAddress,
      error: (_, __) => unavailable,
    );
    return Text(text, style: style, maxLines: maxLines, overflow: TextOverflow.ellipsis);
  }
}

/// The child card's place block: "Al Barsha, Dubai" over "Updated 4 min ago". Tapping it opens the child's
/// map (Bureau #1004), so the map is one tap from the dashboard even when the address is not available.
class PlaceSummaryLine extends StatelessWidget {
  final LocationPing ping;
  final TextStyle? style;
  final VoidCallback? onTap;
  const PlaceSummaryLine({super.key, required this.ping, this.style, this.onTap});

  @override
  Widget build(BuildContext context) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        PlaceNameText(ping: ping, style: style, maxLines: 1),
        FreshnessLine(timestamp: ping.timestamp, style: style),
      ],
    );
    if (onTap == null) return body;
    return Semantics(
      button: true,
      child: InkWell(
        key: const ValueKey('placeLine'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: ConstrainedBox(constraints: const BoxConstraints(minHeight: 48), child: body),
      ),
    );
  }
}

/// Rough positions for this long, and none that says more, are the phone's setting and no longer a bad moment.
const Duration kRoughLocationAfter = Duration(hours: 3);

/// How far before the newest position [roughLocationProvider] looks. A phone can be silent for a night.
const Duration _roughLocationLookBack = Duration(hours: 24);

/// True when one device has sent only rough positions for [kRoughLocationAfter], counted back from its newest one.
/// Each device counts on its own: a tablet that knows its place says nothing about the phone.
bool sharesOnlyRoughLocation(List<LocationPing> pings) {
  final byDevice = <String, List<LocationPing>>{};
  for (final p in pings) {
    if (p.timestamp != null) (byDevice[p.deviceId] ??= []).add(p);
  }
  return byDevice.values.any((own) {
    own.sort((a, b) => b.timestamp!.compareTo(a.timestamp!));
    final rough = own.takeWhile((p) => p.accuracyM > kNoStreetNameAboveM);
    return rough.isNotEmpty && rough.first.timestamp!.difference(rough.last.timestamp!) >= kRoughLocationAfter;
  });
}

/// Whether the parent has to know that place alerts may not come (#1867). Asked again with every new position. Without
/// an answer from the server it is an error, and [RoughLocationNote] says nothing.
///
/// An iPhone's positions don't count: it reports only after a large movement, and such a position can be rough with precise
/// location on. It says itself whether the switch is on (#2100). A device that is no longer the child's doesn't count.
final roughLocationProvider = FutureProvider.autoDispose.family<bool, String>((ref, childId) async {
  // The ids as one string, because `select` compares by value.
  final (count: devices, asked: askedIds, :switchedOff) = ref.watch(familyProvider.select((f) {
    final own = f.valueOrNull?.devicesFor(childId) ?? const <Device>[];
    bool isIphone(Device d) => d.platform.toLowerCase() == 'ios';
    return (
      count: own.length,
      asked: own.where((d) => !isIphone(d)).map((d) => d.id).join(','),
      switchedOff: own.any((d) => isIphone(d) && !d.protectionRemoved && d.setup?.preciseLocation == false),
    );
  }));
  if (switchedOff) return true;
  if (askedIds.isEmpty) return false;
  final newest = await ref.watch(locationProvider(childId).future);
  final at = newest?.timestamp;
  if (newest == null || at == null) return false;
  // With one device the newest position already answers it, so most families never ask for the history.
  if (devices < 2 && newest.accuracyM <= kNoStreetNameAboveM) return false;
  final res = await ref.watch(apiClientProvider).raw.get('/v1/location/$childId/history', queryParameters: {
    'from': at.subtract(_roughLocationLookBack).toUtc().toIso8601String(),
  });
  final pings = res.data is Map ? (res.data as Map)['pings'] : null;
  final counted = askedIds.split(',').toSet();
  return sharesOnlyRoughLocation([
    for (final p in pings is List ? pings : const [])
      if (p is Map) LocationPing.fromJson(Map<String, dynamic>.from(p)),
  ].where((p) => counted.contains(p.deviceId)).toList());
});

/// Tells the parent why place alerts may not come, and what to change on the child's phone. Nothing while the phone
/// shares a precise location.
class RoughLocationNote extends ConsumerWidget {
  final String childId;
  final String childName;
  const RoughLocationNote({super.key, required this.childId, required this.childName});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(roughLocationProvider(childId)).valueOrNull != true) return const SizedBox.shrink();
    return Card(
      key: const ValueKey('roughLocationNote'),
      child: ListTile(
        leading: Icon(Icons.info_outline, color: context.tokens.onSurfaceVariant),
        title: Text(
          context.l10n.roughLocationNote(firstStrongIsolate(childName)),
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    );
  }
}

/// The child profile's location card: a real map with the pin and the accuracy circle, the place
/// name, freshness, accuracy, and an "Open in Maps" hand-off for directions.
class ChildLocationCard extends ConsumerWidget {
  final LocationPing ping;
  final String childName;

  /// Incremented by the parent screen (e.g. "Locate now") to re-enable follow and re-centre the map.
  final int followRequest;
  const ChildLocationCard({
    super.key,
    required this.ping,
    required this.childName,
    this.followRequest = 0,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final accuracy = ping.accuracyM > 0 ? ping.accuracyM.round() : null;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MapCardFrame(
            aspectRatio: 4 / 3,
            child: ChildLocationMap(
              ping: ping,
              childName: childName,
              followRequest: followRequest,
              // This card has its own "Open in Maps" button right under the map.
              offerOpenInMaps: false,
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                PlaceNameText(ping: ping, style: theme.textTheme.titleMedium),
                const SizedBox(height: AppSpace.xs),
                FreshnessLine(
                  timestamp: ping.timestamp,
                  style: theme.textTheme.bodyMedium,
                  suffix: accuracy != null ? l10n.accuracyShort(accuracy) : null,
                ),
                const SizedBox(height: AppSpace.md),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const ValueKey('openInMaps'),
                    icon: const Icon(Icons.directions_outlined, size: 18),
                    label: Text(l10n.alertOpenInMaps),
                    onPressed: () => openInMaps(ping, theme.platform),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Apple Maps on iOS, Google Maps elsewhere (both open the installed app when present, else the web).
Future<void> openInMaps(LocationPing ping, TargetPlatform platform) async {
  await launchUrl(webMapPinUri(platform, lat: ping.lat, lng: ping.lng), mode: LaunchMode.externalApplication);
}

/// The map itself.
///
/// It follows the child: a new fix recentres the map (Codex on #1004). Once the parent pans or zooms by
/// hand, following pauses and a recentre button appears; tapping it centres the latest fix and resumes.
class ChildLocationMap extends ConsumerStatefulWidget {
  final LocationPing ping;
  final String childName;

  /// Incrementing this counter re-enables follow mode and re-centres immediately on [ping] (#1529).
  final int followRequest;

  /// Whether the "map can't load" state carries its own "Open in Maps" button.
  final bool offerOpenInMaps;
  const ChildLocationMap({
    super.key,
    required this.ping,
    required this.childName,
    this.followRequest = 0,
    this.offerOpenInMaps = true,
  });

  /// Zoom so the accuracy circle stays readable: street level for a precise fix, wider for a rough one.
  static double zoomFor(double accuracyM) {
    if (accuracyM <= 0 || accuracyM <= 50) return 16;
    if (accuracyM <= 200) return 15;
    if (accuracyM <= 1000) return 13.5;
    return 12;
  }

  @override
  ConsumerState<ChildLocationMap> createState() => _ChildLocationMapState();
}

class _ChildLocationMapState extends ConsumerState<ChildLocationMap> with GoogleMapWatchdog {
  gm.GoogleMapController? _google;
  final _osm = fm.MapController();
  bool _osmReady = false;
  bool _following = true;

  /// Google's map reports that the camera moved, not who moved it. A finger on the map since our own last
  /// move means the parent did.
  bool _touched = false;

  LocationPing get ping => widget.ping;

  @override
  void didUpdateWidget(ChildLocationMap old) {
    super.didUpdateWidget(old);
    if (widget.followRequest != old.followRequest) {
      _following = true;
      _recentre();
      return;
    }
    final moved = old.ping.lat != ping.lat || old.ping.lng != ping.lng || old.ping.accuracyM != ping.accuracyM;
    if (moved && _following) _recentre();
  }

  void _recentre() {
    _touched = false;
    final zoom = ChildLocationMap.zoomFor(ping.accuracyM);
    if (_osmReady) _osm.move(ll.LatLng(ping.lat, ping.lng), zoom);
    unawaited(_moveGoogle(gm.CameraUpdate.newLatLngZoom(gm.LatLng(ping.lat, ping.lng), zoom)));
  }

  Future<void> _moveGoogle(gm.CameraUpdate update) async {
    try {
      await _google?.moveCamera(update);
    } catch (_) {
      // The platform view went away while the move was on its way.
    }
  }

  void _pauseFollowing() {
    if (_following) setState(() => _following = false);
  }

  @override
  void dispose() {
    _osm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final engine = ref.watch(mapEngineProvider)(Theme.of(context).platform);
    watchGoogleMapLoad(mounting: engine == MapEngine.google);
    if (engine != MapEngine.google) _google = null;
    if (engine != MapEngine.osmTest) _osmReady = false;
    if (engine == MapEngine.unavailable) {
      return MapUnavailable(places: [
        if (widget.offerOpenInMaps) (name: null, lat: ping.lat, lng: ping.lng),
      ]);
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        Semantics(
          container: true,
          label: l10n.locationMapSemantics(widget.childName),
          child: engine == MapEngine.google ? _googleMap(context) : _osmMap(context),
        ),
        if (!_following)
          Align(
            alignment: AlignmentDirectional.topEnd,
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.sm),
              child: IconButton.filledTonal(
                key: const ValueKey('recentreMap'),
                tooltip: l10n.locationRecentre,
                icon: const Icon(Icons.my_location),
                onPressed: () {
                  setState(() => _following = true);
                  _recentre();
                },
              ),
            ),
          ),
      ],
    );
  }

  Widget _googleMap(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final point = gm.LatLng(ping.lat, ping.lng);
    return Listener(
      onPointerDown: (_) => _touched = true,
      child: gm.GoogleMap(
        key: const ValueKey('childLocationGoogleMap'),
        initialCameraPosition: gm.CameraPosition(target: point, zoom: ChildLocationMap.zoomFor(ping.accuracyM)),
        onMapCreated: (controller) {
          googleMapIsReady();
          _google = controller;
          // A newer fix may have arrived while the map was loading.
          if (_following) _recentre();
        },
        onCameraMoveStarted: () {
          if (_touched) _pauseFollowing();
        },
        markers: {
          gm.Marker(
            markerId: const gm.MarkerId('child'),
            position: point,
            icon: gm.BitmapDescriptor.defaultMarkerWithHue(HSVColor.fromColor(color).hue),
            // A tap on the pin would move the camera and look like the parent panned.
            consumeTapEvents: true,
          ),
        },
        circles: {
          if (ping.accuracyM > 0)
            gm.Circle(
              circleId: const gm.CircleId('accuracy'),
              center: point,
              radius: ping.accuracyM,
              fillColor: color.withValues(alpha: 0.15),
              strokeColor: color.withValues(alpha: 0.6),
              strokeWidth: 2,
            ),
        },
        // The card sits in a scrolling page: a finger on the map moves the map, not the page.
        gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
        rotateGesturesEnabled: false,
        tiltGesturesEnabled: false,
        myLocationButtonEnabled: false,
        zoomControlsEnabled: false,
        mapToolbarEnabled: false,
      ),
    );
  }

  Widget _osmMap(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final point = ll.LatLng(ping.lat, ping.lng);
    return fm.FlutterMap(
      mapController: _osm,
      options: fm.MapOptions(
        initialCenter: point,
        initialZoom: ChildLocationMap.zoomFor(ping.accuracyM),
        interactionOptions: const fm.InteractionOptions(
          flags: fm.InteractiveFlag.pinchZoom | fm.InteractiveFlag.drag | fm.InteractiveFlag.doubleTapZoom,
        ),
        onMapReady: () => _osmReady = true,
        onPositionChanged: (camera, hasGesture) {
          if (hasGesture) _pauseFollowing();
        },
      ),
      children: [
        const OsmTestTiles(),
        if (ping.accuracyM > 0)
          fm.CircleLayer(circles: [
            fm.CircleMarker(
              point: point,
              radius: ping.accuracyM,
              useRadiusInMeter: true,
              color: color.withValues(alpha: 0.15),
              borderColor: color.withValues(alpha: 0.6),
              borderStrokeWidth: 1.5,
            ),
          ]),
        fm.MarkerLayer(markers: [
          fm.Marker(
            point: point,
            width: 44,
            height: 44,
            alignment: Alignment.topCenter,
            child: OutlinedPin(color: color, size: 44),
          ),
        ]),
        const OsmAttribution(),
      ],
    );
  }
}

/// The OpenStreetMap credit line. flutter_map's SimpleAttributionWidget lays its text out in a Row that
/// cannot shrink, so it overflowed the map at 200% text (UI/UX on #1004). This one stays at 1x text
/// size, fits the map's width, and ellipsizes if the map is ever narrower than the line.
class OsmAttribution extends StatelessWidget {
  const OsmAttribution({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Align(
      alignment: AlignmentDirectional.bottomEnd,
      child: MediaQuery.withNoTextScaling(
        child: ColoredBox(
          color: theme.colorScheme.surface.withValues(alpha: 0.85),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Text(
              '© OpenStreetMap contributors',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onSurface),
            ),
          ),
        ),
      ),
    );
  }
}

/// Bureau #1004: the pin keeps a white outline, so it reads on light map tiles in the dark theme too.
class OutlinedPin extends StatelessWidget {
  final Color color;
  final double size;
  const OutlinedPin({super.key, required this.color, this.size = 40});

  @override
  Widget build(BuildContext context) => Icon(
        Icons.location_on,
        size: size,
        color: color,
        // A white halo traced by eight offset shadows: an outline that stays on the glyph's own shape.
        shadows: [
          for (final o in const [
            Offset(1.5, 0),
            Offset(-1.5, 0),
            Offset(0, 1.5),
            Offset(0, -1.5),
            Offset(1.1, 1.1),
            Offset(-1.1, 1.1),
            Offset(1.1, -1.1),
            Offset(-1.1, -1.1)
          ])
            Shadow(color: Colors.white, offset: o, blurRadius: 0.5),
        ],
      );
}
