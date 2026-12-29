import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/clock_provider.dart';
import '../../theme/app_tokens.dart';
import '../map/child_location_view.dart';
import '../map/family_map_screen.dart';

const _placeLabelMaxAge = Duration(minutes: 15);
const _nearPlaceMeters = 100.0;

bool _validPosition(double lat, double lng) =>
    lat.isFinite && lng.isFinite && lat.abs() <= 90 && lng.abs() <= 180;

double _distanceMeters(
    double lat, double lng, double otherLat, double otherLng) {
  const toRadians = math.pi / 180;
  const earthRadius = 6371000;
  final sinLat = math.sin((otherLat - lat) * toRadians / 2);
  final sinLng = math.sin((otherLng - lng) * toRadians / 2);
  final a = sinLat * sinLat +
      math.cos(lat * toRadians) *
          math.cos(otherLat * toRadians) *
          sinLng *
          sinLng;
  return 2 * earthRadius * math.asin(math.sqrt(a.clamp(0.0, 1.0)));
}

/// Use the reported accuracy circle to avoid saying "at" when the fix could
/// be outside a saved place. More specific contained places win on overlap.
({String name, bool at})? savedPlaceForFix(
  LocationPing fix,
  Iterable<Geofence> places,
  DateTime now,
) {
  final timestamp = fix.timestamp;
  if (timestamp == null || !_validPosition(fix.lat, fix.lng)) return null;
  final age = now.difference(timestamp);
  if (age.isNegative || age >= _placeLabelMaxAge) return null;
  if (!fix.accuracyM.isFinite || fix.accuracyM <= 0) return null;

  ({String name, bool at})? best;
  var bestRank = double.infinity;
  for (final place in places) {
    final name = place.label.trim();
    if (name.isEmpty ||
        !place.radiusM.isFinite ||
        place.radiusM <= 0 ||
        !_validPosition(place.lat, place.lng)) {
      continue;
    }
    final farEdge =
        _distanceMeters(fix.lat, fix.lng, place.lat, place.lng) + fix.accuracyM;
    final outside = farEdge - place.radiusM;
    if (outside > _nearPlaceMeters) continue;
    final at = outside <= 0;
    final rank = at ? place.radiusM : outside;
    if ((best?.at == true && !at) || (best?.at == at && rank >= bestRank))
      continue;
    best = (name: name, at: at);
    bestRank = rank;
  }
  return best;
}

class ChildLocationRow extends ConsumerStatefulWidget {
  const ChildLocationRow({
    super.key,
    required this.child,
    required this.fix,
    required this.places,
    required this.refused,
    this.devices = const [],
  });

  final Child child;
  final LocationPing? fix;
  final List<Geofence> places;
  final bool refused;

  /// The child's devices, so the row can say which one the position is from ([fixDeviceLabel]).
  final List<Device> devices;

  @override
  ConsumerState<ChildLocationRow> createState() => _ChildLocationRowState();
}

class _ChildLocationRowState extends ConsumerState<ChildLocationRow> {
  Timer? _expiryTimer;
  DateTime? _scheduledExpiry;

  void _scheduleExpiry(DateTime? expiry, DateTime now) {
    if (expiry == _scheduledExpiry) return;
    _expiryTimer?.cancel();
    _scheduledExpiry = expiry;
    _expiryTimer = expiry == null
        ? null
        : Timer(expiry.difference(now), () {
            _scheduledExpiry = null;
            setState(() {});
          });
  }

  @override
  void dispose() {
    _expiryTimer?.cancel();
    super.dispose();
  }

  Future<void> _openMap(BuildContext context, LocationPing location) async {
    final platform = Theme.of(context).platform;
    final childName = widget.child.displayName;
    if (!ref.read(mapAvailableProvider)(platform)) {
      final uri = platformMapPinUri(
        platform,
        lat: location.lat,
        lng: location.lng,
        label: context.l10n.mapPreview,
      );
      try {
        if (await ref.read(externalMapLauncherProvider)(uri)) return;
      } catch (_) {
        // No map app on this phone: the map screen says what happened and opens the web page instead.
      }
      if (!context.mounted) return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => FamilyMapScreen(
            focus: MapFocus.fromPing(location, childId: widget.child.id, label: childName)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final latest = widget.fix;
    final refused = widget.refused;
    final now = ref.watch(clockProvider)();
    final location =
        !refused && latest != null && _validPosition(latest.lat, latest.lng)
            ? latest
            : null;
    final place = location == null
        ? null
        : savedPlaceForFix(location, widget.places, now);
    _scheduleExpiry(
        place == null ? null : location?.timestamp?.add(_placeLabelMaxAge),
        now);
    final label = switch (place) {
      (name: final name, at: true) => l10n.childLocationAtPlace(firstStrongIsolate(name)),
      (name: final name, at: false) => l10n.childLocationNearPlace(firstStrongIsolate(name)),
      null => refused
          ? l10n.readPermissionRequired
          : location == null
              ? l10n.noLocationYet
              : l10n.locationAddressUnavailable,
    };
    final style = theme.textTheme.bodySmall;
    if (location == null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            Icons.location_on_outlined,
            size: 18,
            color: theme.colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpace.xs),
          Expanded(child: Text(label, style: style)),
        ],
      );
    }

    final placeAndFreshness = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (place == null)
          PlaceNameText(ping: location, style: style, unavailableText: label)
        else
          Text(label, style: style),
        FreshnessLine(
          timestamp: location.timestamp,
          style: style,
          device: fixDeviceLabel(location, widget.devices),
        ),
      ],
    );

    Widget buildShowOnMapAffordance({required bool allowFlexText}) => Row(
          key: ValueKey('child-location-show-on-map-${widget.child.id}'),
          mainAxisSize: MainAxisSize.min,
          children: [
            if (allowFlexText)
              Flexible(
                child: Text(
                  l10n.alertShowOnMap,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else
              Text(
                l10n.alertShowOnMap,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.primary,
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            const SizedBox(width: AppSpace.xxs),
            Icon(
              Icons.open_in_new,
              size: 18,
              color: theme.colorScheme.primary,
            ),
          ],
        );

    final stackAffordance = MediaQuery.sizeOf(context).width < 420 ||
        MediaQuery.textScalerOf(context).scale(14) > 20;

    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey('child-location-map-${widget.child.id}'),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        onTap: () => _openMap(context, location),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight: kMinInteractiveDimension,
            minWidth: double.infinity,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
            child: stackAffordance
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(
                          Icons.location_on_outlined,
                          size: 18,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: AppSpace.xs),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            placeAndFreshness,
                            const SizedBox(height: AppSpace.xxs),
                            buildShowOnMapAffordance(allowFlexText: true),
                          ],
                        ),
                      ),
                    ],
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        Icons.location_on_outlined,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: AppSpace.xs),
                      Expanded(child: placeAndFreshness),
                      const SizedBox(width: AppSpace.sm),
                      buildShowOnMapAffordance(allowFlexText: false),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
