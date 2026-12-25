import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart' show EagerGestureRecognizer, OneSequenceGestureRecognizer;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart' as fm;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart' as gm;
import 'package:latlong2/latlong.dart' as ll;

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import 'child_location_view.dart';
import 'family_map_screen.dart' show fitCameraToChildren;
import 'map_engine.dart';

/// One device on the map. [name] is ready to show (direction marks included).
typedef DevicePin = ({String name, LocationPing ping});

/// Pins this close would lie on top of each other and hide a name.
const double kSamePlaceMeters = 30;

/// Devices at the same place share one pin with all their names; the first one's position stands for it.
List<({List<String> names, LocationPing ping})> pinsByPlace(List<DevicePin> pins) {
  const distance = ll.Distance();
  final places = <({List<String> names, LocationPing ping})>[];
  for (final pin in pins) {
    final here = ll.LatLng(pin.ping.lat, pin.ping.lng);
    final near = places
        .where((p) => distance.as(ll.LengthUnit.Meter, ll.LatLng(p.ping.lat, p.ping.lng), here) <= kSamePlaceMeters)
        .firstOrNull;
    if (near == null) {
      places.add((names: [pin.name], ping: pin.ping));
    } else {
      near.names.add(pin.name);
    }
  }
  return places;
}

/// #2230 part 2, Karim's choice of 25 Dec 2026: every device of one child on the map, told apart by its name. Nothing
/// here says which device is the child.
class DevicePinsMap extends ConsumerStatefulWidget {
  final List<DevicePin> pins;
  final String childName;

  /// Incremented by the page's Refresh: shows all pins again after the parent moved the map.
  final int followRequest;
  const DevicePinsMap({super.key, required this.pins, required this.childName, this.followRequest = 0});

  @override
  ConsumerState<DevicePinsMap> createState() => _DevicePinsMapState();
}

class _DevicePinsMapState extends ConsumerState<DevicePinsMap> with GoogleMapWatchdog {
  gm.GoogleMapController? _google;
  final _osm = fm.MapController();
  bool _osmReady = false;

  /// Drawn pins for Google's map, which can't show a widget. Until one is there its place has a plain marker.
  final _drawn = <String, gm.BitmapDescriptor>{};
  final _drawing = <String>{};

  /// Room for the names, which stand above and beside the points themselves.
  static const _padding = EdgeInsets.fromLTRB(72, 96, 72, 24);

  List<({List<String> names, LocationPing ping})> get _places => pinsByPlace(widget.pins);

  @override
  void didUpdateWidget(DevicePinsMap old) {
    super.didUpdateWidget(old);
    if (widget.followRequest != old.followRequest || widget.pins.length != old.pins.length) _showAll();
  }

  void _showAll() {
    final places = _places;
    if (places.isEmpty) return;
    if (_osmReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _osmReady) _osm.fitCamera(_osmFit(places));
      });
    }
    final google = _google;
    if (google == null) return;
    if (places.length > 1) {
      // The room for the names is the map's own padding.
      unawaited(fitCameraToChildren(
        google,
        [for (final p in places) gm.LatLng(p.ping.lat, p.ping.lng)],
        padding: 0,
      ));
    } else {
      final ping = places.single.ping;
      unawaited(google
          .moveCamera(gm.CameraUpdate.newLatLngZoom(gm.LatLng(ping.lat, ping.lng), ChildLocationMap.zoomFor(ping.accuracyM)))
          .catchError((_) {}));
    }
  }

  fm.CameraFit _osmFit(List<({List<String> names, LocationPing ping})> places) => fm.CameraFit.coordinates(
        coordinates: [for (final p in places) ll.LatLng(p.ping.lat, p.ping.lng)],
        padding: _padding,
        maxZoom: places.length > 1 ? 17 : ChildLocationMap.zoomFor(places.single.ping.accuracyM),
      );

  @override
  void dispose() {
    _osm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final places = _places;
    final engine = ref.watch(mapEngineProvider)(Theme.of(context).platform);
    watchGoogleMapLoad(mounting: engine == MapEngine.google);
    if (engine != MapEngine.google) _google = null;
    if (engine != MapEngine.osmTest) _osmReady = false;
    // Every device's block has its own Directions button, so the sentence alone is enough here.
    if (engine == MapEngine.unavailable) return const MapUnavailable();
    return Semantics(
      container: true,
      label: '${context.l10n.locationMapSemantics(widget.childName)} ${places.expand((p) => p.names).join(', ')}',
      child: engine == MapEngine.google ? _googleMap(context, places) : _osmMap(context, places),
    );
  }

  Widget _googleMap(BuildContext context, List<({List<String> names, LocationPing ping})> places) {
    final color = Theme.of(context).colorScheme.primary;
    final first = places.first.ping;
    return gm.GoogleMap(
      key: const ValueKey('p13DevicesGoogleMap'),
      initialCameraPosition: gm.CameraPosition(
        target: gm.LatLng(first.lat, first.lng),
        zoom: ChildLocationMap.zoomFor(first.accuracyM),
      ),
      padding: _padding,
      onMapCreated: (controller) {
        googleMapIsReady();
        _google = controller;
        _showAll();
      },
      markers: {
        for (final (index, place) in places.indexed)
          gm.Marker(
            markerId: gm.MarkerId('device-$index'),
            position: gm.LatLng(place.ping.lat, place.ping.lng),
            icon: _pinFor(context, place.names) ??
                gm.BitmapDescriptor.defaultMarkerWithHue(HSVColor.fromColor(color).hue),
            infoWindow: gm.InfoWindow(title: place.names.join(', ')),
          ),
      },
      circles: {
        for (final (index, place) in places.indexed)
          if (place.ping.accuracyM > 0)
            gm.Circle(
              circleId: gm.CircleId('accuracy-$index'),
              center: gm.LatLng(place.ping.lat, place.ping.lng),
              radius: place.ping.accuracyM,
              fillColor: color.withValues(alpha: 0.15),
              strokeColor: color.withValues(alpha: 0.6),
              strokeWidth: 2,
            ),
      },
      gestureRecognizers: {Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new)},
      rotateGesturesEnabled: false,
      tiltGesturesEnabled: false,
      myLocationButtonEnabled: false,
      zoomControlsEnabled: false,
      mapToolbarEnabled: false,
    );
  }

  gm.BitmapDescriptor? _pinFor(BuildContext context, List<String> names) {
    final label = names.join('\n');
    final style = _labelStyle(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final scaler = _labelScaler(context);
    final scheme = Theme.of(context).colorScheme;
    final key = '$label|${scaler.scale(100)}|$pixelRatio|${scheme.surface.toARGB32()}';
    final ready = _drawn[key];
    if (ready == null && _drawing.add(key)) {
      unawaited(drawNamedPin(
        label,
        style: style,
        scaler: scaler,
        direction: Directionality.of(context),
        pin: scheme.primary,
        box: scheme.surface,
        border: context.tokens.border,
        pixelRatio: pixelRatio,
      ).then((pin) {
        if (mounted) setState(() => _drawn[key] = pin);
      }).catchError((_) {}));
    }
    return ready;
  }

  Widget _osmMap(BuildContext context, List<({List<String> names, LocationPing ping})> places) {
    final scheme = Theme.of(context).colorScheme;
    return fm.FlutterMap(
      key: const ValueKey('p13DevicesOsmMap'),
      mapController: _osm,
      options: fm.MapOptions(
        initialCameraFit: _osmFit(places),
        interactionOptions: const fm.InteractionOptions(
          flags: fm.InteractiveFlag.pinchZoom | fm.InteractiveFlag.drag | fm.InteractiveFlag.doubleTapZoom,
        ),
        onMapReady: () => _osmReady = true,
      ),
      children: [
        const OsmTestTiles(),
        fm.CircleLayer(circles: [
          for (final place in places)
            if (place.ping.accuracyM > 0)
              fm.CircleMarker(
                point: ll.LatLng(place.ping.lat, place.ping.lng),
                radius: place.ping.accuracyM,
                useRadiusInMeter: true,
                color: scheme.primary.withValues(alpha: 0.15),
                borderColor: scheme.primary.withValues(alpha: 0.6),
                borderStrokeWidth: 1.5,
              ),
        ]),
        fm.MarkerLayer(markers: [
          for (final place in places)
            fm.Marker(
              point: ll.LatLng(place.ping.lat, place.ping.lng),
              width: _labelWidth,
              height: 160,
              alignment: Alignment.topCenter,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Flexible(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(color: context.tokens.border),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        child: Text(
                          place.names.join('\n'),
                          style: _labelStyle(context),
                          textScaler: _labelScaler(context),
                          textAlign: TextAlign.center,
                          maxLines: place.names.length * 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                  ),
                  OutlinedPin(color: scheme.primary, size: _pinSize),
                ],
              ),
            ),
        ]),
        const OsmAttribution(),
      ],
    );
  }
}

const double _labelWidth = 150;
const double _pinSize = 40;

TextStyle _labelStyle(BuildContext context) => Theme.of(context)
    .textTheme
    .labelMedium!
    .copyWith(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600);

/// The name grows with the parent's text size, up to where two names still fit on the map. The blocks under the map
/// carry the same names at full size.
TextScaler _labelScaler(BuildContext context) => MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);

/// A pin with its device's name above it, as a picture for Google's map.
Future<gm.BitmapDescriptor> drawNamedPin(
  String label, {
  required TextStyle style,
  required TextScaler scaler,
  required TextDirection direction,
  required Color pin,
  required Color box,
  required Color border,
  required double pixelRatio,
}) async {
  final text = TextPainter(
    text: TextSpan(text: label, style: style),
    textAlign: TextAlign.center,
    textDirection: direction,
    textScaler: scaler,
    maxLines: label.split('\n').length * 2,
    ellipsis: '…',
  )..layout(maxWidth: _labelWidth - 14);
  final icon = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(Icons.location_on.codePoint),
      style: TextStyle(fontFamily: Icons.location_on.fontFamily, fontSize: _pinSize, height: 1, color: pin),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final labelBox = Size(text.width + 14, text.height + 6);
  final size = Size(math.max(labelBox.width, icon.width).ceilToDouble(), (labelBox.height + icon.height).ceilToDouble());
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(pixelRatio);
  final frame = RRect.fromRectAndRadius(
    Rect.fromLTWH((size.width - labelBox.width) / 2 + 0.5, 0.5, labelBox.width - 1, labelBox.height - 1),
    const Radius.circular(6),
  );
  canvas
    ..drawRRect(frame, Paint()..color = box)
    ..drawRRect(
      frame,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke,
    );
  text.paint(canvas, Offset((size.width - text.width) / 2, 3));
  icon.paint(canvas, Offset((size.width - icon.width) / 2, labelBox.height));
  final picture = recorder.endRecording();
  final image = await picture.toImage((size.width * pixelRatio).ceil(), (size.height * pixelRatio).ceil());
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  picture.dispose();
  image.dispose();
  text.dispose();
  icon.dispose();
  return gm.BitmapDescriptor.bytes(bytes!.buffer.asUint8List(), width: size.width, height: size.height);
}
