import 'dart:async' show Timer, unawaited;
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
import '../../providers/clock_provider.dart';
import '../../theme/app_tokens.dart';
import 'child_location_view.dart';
import 'family_map_screen.dart' show fitCameraToChildren;
import 'map_engine.dart';

/// One device on the map. [name] is ready to show (direction marks included).
typedef DevicePin = ({String name, LocationPing ping});

/// Pins this close are at one place as far as a phone can tell.
const double kSamePlaceMeters = 30;

/// Devices at the same place share one pin with all their names, and so do those whose pins would cover each other
/// ([covers]) at the present zoom. The first one's position stands for the pin.
List<List<DevicePin>> pinsByPlace(List<DevicePin> pins, {bool Function(List<DevicePin>, List<DevicePin>)? covers}) {
  const distance = ll.Distance();
  final places = [for (final pin in pins) [pin]];
  bool together(List<DevicePin> a, List<DevicePin> b) =>
      distance.as(ll.LengthUnit.Meter, a.first.point, b.first.point) <= kSamePlaceMeters || (covers?.call(a, b) ?? false);
  // A joined pin has a taller label, which can reach the next one: begin again after each join.
  for (var i = 0; i < places.length; i++) {
    for (var j = i + 1; j < places.length; j++) {
      if (together(places[i], places[j])) {
        places[i].addAll(places.removeAt(j));
        i = -1;
        break;
      }
    }
  }
  return places;
}

extension on DevicePin {
  ll.LatLng get point => ll.LatLng(ping.lat, ping.lng);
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

  /// Google's zoom when the map last came to rest; null until then.
  double? _googleZoom;
  double _googleMoving = 0;

  /// Drawn pins for Google's map, which can't show a widget. Until one is there its place has a plain marker.
  final _drawn = <String, gm.BitmapDescriptor>{};
  final _drawing = <String>{};

  /// Fires when the next position becomes an old one, and its pin quiet.
  Timer? _tick;

  /// Timers stand still while the phone sleeps, so coming back to the app reads the clock again.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: () => setState(() {}));
  }

  /// Room for the names, which stand above and beside the points themselves.
  EdgeInsets _padding(BuildContext context) {
    // All names on one pin too: the parent may look from so far away that they join.
    final tallest = [
      _labelSize(context, widget.pins).height,
      for (final pin in widget.pins) _labelSize(context, [pin]).height,
    ].reduce(math.max);
    return EdgeInsets.fromLTRB(_labelWidth / 2, tallest + _pinSize + 8, _labelWidth / 2, 16);
  }

  /// Whether one of the two pins, or its name, would lie on the other.
  bool _covers(BuildContext context, List<DevicePin> a, List<DevicePin> b, double zoom) {
    Offset at(DevicePin pin) => const fm.Epsg3857().latLngToOffset(pin.point, zoom);
    List<Rect> parts(List<DevicePin> place) {
      final tip = at(place.first);
      final label = _labelSize(context, place);
      return [
        Rect.fromLTWH(tip.dx - _pinSize / 2, tip.dy - _pinSize, _pinSize, _pinSize),
        Rect.fromLTWH(tip.dx - label.width / 2, tip.dy - _pinSize - label.height, label.width, label.height),
      ];
    }

    return parts(a).any((mine) => parts(b).any(mine.overlaps));
  }

  List<List<DevicePin>> _placesAt(BuildContext context, double? zoom) => pinsByPlace(
        widget.pins,
        covers: zoom == null ? null : (a, b) => _covers(context, a, b, zoom),
      );

  @override
  void didUpdateWidget(DevicePinsMap old) {
    super.didUpdateWidget(old);
    if (widget.followRequest != old.followRequest || widget.pins.length != old.pins.length) _showAll();
  }

  bool get _onePlace => pinsByPlace(widget.pins).length == 1;

  void _showAll() {
    if (widget.pins.isEmpty) return;
    if (_osmReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _osmReady) _osm.fitCamera(_osmFit(context));
      });
    }
    final google = _google;
    if (google == null) return;
    if (_onePlace) {
      final ping = widget.pins.first.ping;
      unawaited(google
          .moveCamera(gm.CameraUpdate.newLatLngZoom(gm.LatLng(ping.lat, ping.lng), ChildLocationMap.zoomFor(ping.accuracyM)))
          .catchError((_) {}));
    } else {
      // The room for the names is the map's own padding.
      unawaited(fitCameraToChildren(
        google,
        [for (final pin in widget.pins) gm.LatLng(pin.ping.lat, pin.ping.lng)],
        padding: 0,
      ));
    }
  }

  fm.CameraFit _osmFit(BuildContext context) => fm.CameraFit.coordinates(
        coordinates: [for (final pin in widget.pins) pin.point],
        padding: _padding(context),
        maxZoom: _onePlace ? ChildLocationMap.zoomFor(widget.pins.first.ping.accuracyM) : 17,
      );

  @override
  void dispose() {
    _tick?.cancel();
    _lifecycle.dispose();
    _osm.dispose();
    super.dispose();
  }

  /// The colour of a pin: quiet when every position at it is an old one ([isStaleFix]), as the block says in words.
  Color _pinColor(BuildContext context, List<DevicePin> place, DateTime now) {
    final scheme = Theme.of(context).colorScheme;
    return place.every((pin) => isStaleFix(pin.ping.timestamp, now)) ? scheme.onSurfaceVariant : scheme.primary;
  }

  @override
  Widget build(BuildContext context) {
    final now = ref.watch(clockProvider)();
    _tick?.cancel();
    final untilOld = [
      for (final pin in widget.pins)
        if (!isStaleFix(pin.ping.timestamp, now))
          kStaleLocationAfter - now.difference(pin.ping.timestamp!.toLocal()) + const Duration(milliseconds: 1),
    ];
    _tick = untilOld.isEmpty ? null : Timer(untilOld.reduce((a, b) => a < b ? a : b), () => setState(() {}));
    final engine = ref.watch(mapEngineProvider)(Theme.of(context).platform);
    watchGoogleMapLoad(mounting: engine == MapEngine.google);
    if (engine != MapEngine.google) _google = null;
    if (engine != MapEngine.osmTest) _osmReady = false;
    // Every device's block has its own Directions button, so the sentence alone is enough here.
    if (engine == MapEngine.unavailable) return const MapUnavailable();
    return Semantics(
      container: true,
      label: '${context.l10n.locationMapSemantics(widget.childName)} ${widget.pins.map((p) => p.name).join(', ')}',
      child: engine == MapEngine.google ? _googleMap(context, now) : _osmMap(context, now),
    );
  }

  Widget _googleMap(BuildContext context, DateTime now) {
    final places = _placesAt(context, _googleZoom);
    final first = widget.pins.first.ping;
    return gm.GoogleMap(
      key: const ValueKey('p13DevicesGoogleMap'),
      initialCameraPosition: gm.CameraPosition(
        target: gm.LatLng(first.lat, first.lng),
        zoom: ChildLocationMap.zoomFor(first.accuracyM),
      ),
      padding: _padding(context),
      onCameraMove: (camera) => _googleMoving = camera.zoom,
      onCameraIdle: () {
        if (_googleMoving != 0 && _googleMoving != _googleZoom) setState(() => _googleZoom = _googleMoving);
      },
      onMapCreated: (controller) {
        googleMapIsReady();
        _google = controller;
        _showAll();
      },
      markers: {
        for (final (index, place) in places.indexed)
          gm.Marker(
            markerId: gm.MarkerId('device-$index'),
            position: gm.LatLng(place.first.ping.lat, place.first.ping.lng),
            icon: _pinFor(context, place, _pinColor(context, place, now)) ??
                gm.BitmapDescriptor.defaultMarkerWithHue(HSVColor.fromColor(_pinColor(context, place, now)).hue),
            infoWindow: gm.InfoWindow(title: place.map((p) => p.name).join(', ')),
          ),
      },
      circles: {
        for (final pin in widget.pins)
          if (pin.ping.accuracyM > 0)
            gm.Circle(
              circleId: gm.CircleId('accuracy-${pin.ping.deviceId}'),
              center: gm.LatLng(pin.ping.lat, pin.ping.lng),
              radius: pin.ping.accuracyM,
              fillColor: _pinColor(context, [pin], now).withValues(alpha: 0.15),
              strokeColor: _pinColor(context, [pin], now).withValues(alpha: 0.6),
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

  gm.BitmapDescriptor? _pinFor(BuildContext context, List<DevicePin> place, Color color) {
    final names = _labelNames(place);
    final style = _labelStyle(context);
    final pixelRatio = MediaQuery.devicePixelRatioOf(context);
    final scaler = _labelScaler(context);
    final scheme = Theme.of(context).colorScheme;
    final key = '${names.join('\n')}|${scaler.scale(100)}|$pixelRatio|${scheme.surface.toARGB32()}|${color.toARGB32()}';
    final ready = _drawn[key];
    if (ready == null && _drawing.add(key)) {
      unawaited(drawNamedPin(
        names,
        style: style,
        scaler: scaler,
        direction: Directionality.of(context),
        pin: color,
        box: scheme.surface,
        border: context.tokens.border,
        pixelRatio: pixelRatio,
      ).then((pin) {
        if (mounted) setState(() => _drawn[key] = pin);
      }).catchError((_) {}));
    }
    return ready;
  }

  Widget _osmMap(BuildContext context, DateTime now) {
    return fm.FlutterMap(
      key: const ValueKey('p13DevicesOsmMap'),
      mapController: _osm,
      options: fm.MapOptions(
        initialCameraFit: _osmFit(context),
        interactionOptions: const fm.InteractionOptions(
          flags: fm.InteractiveFlag.pinchZoom | fm.InteractiveFlag.drag | fm.InteractiveFlag.doubleTapZoom,
        ),
        onMapReady: () => _osmReady = true,
      ),
      children: [
        const OsmTestTiles(),
        fm.CircleLayer(circles: [
          for (final pin in widget.pins)
            if (pin.ping.accuracyM > 0)
              fm.CircleMarker(
                point: pin.point,
                radius: pin.ping.accuracyM,
                useRadiusInMeter: true,
                color: _pinColor(context, [pin], now).withValues(alpha: 0.15),
                borderColor: _pinColor(context, [pin], now).withValues(alpha: 0.6),
                borderStrokeWidth: 1.5,
              ),
        ]),
        // Reads the zoom, so that joined pins part again when the parent looks closer.
        Builder(
          builder: (context) => fm.MarkerLayer(markers: [
            for (final place in _placesAt(context, fm.MapCamera.of(context).zoom)) _osmMarker(context, place, now),
          ]),
        ),
        const OsmAttribution(),
      ],
    );
  }

  fm.Marker _osmMarker(BuildContext context, List<DevicePin> place, DateTime now) {
    final label = _labelSize(context, place);
    final names = _labelNames(place);
    return fm.Marker(
      point: place.first.point,
      width: math.max(label.width, _pinSize),
      height: label.height + _pinSize,
      alignment: Alignment.topCenter,
      child: Column(
        children: [
          Container(
            width: label.width,
            height: label.height,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: context.tokens.border),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final name in names)
                  Text(
                    name,
                    style: _labelStyle(context),
                    textScaler: _labelScaler(context),
                    textAlign: TextAlign.center,
                    maxLines: _linesPerName(names),
                    overflow: TextOverflow.ellipsis,
                  ),
              ],
            ),
          ),
          OutlinedPin(color: _pinColor(context, place, now), size: _pinSize),
        ],
      ),
    );
  }
}

const double _labelWidth = 150;
const double _pinSize = 40;
const Size _labelInset = Size(14, 6);

TextStyle _labelStyle(BuildContext context) => Theme.of(context)
    .textTheme
    .labelMedium!
    .copyWith(color: Theme.of(context).colorScheme.onSurface, fontWeight: FontWeight.w600);

/// The name grows with the parent's text size, up to where two names still fit on the map. The blocks under the map
/// carry the same names at full size.
TextScaler _labelScaler(BuildContext context) => MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4);

/// What stands on a pin: one line a name when devices share it, two for a single one. More than three names would fill
/// a small phone's map; the blocks below it name every device.
List<String> _labelNames(List<DevicePin> place) => [
      for (final pin in place.length > 3 ? place.take(2) : place) pin.name,
      if (place.length > 3) '…',
    ];

int _linesPerName(List<String> names) => names.length == 1 ? 2 : 1;

List<TextPainter> _layOutLabel(List<String> names, TextStyle style, TextScaler scaler, TextDirection direction) => [
      for (final name in names)
        TextPainter(
          text: TextSpan(text: name, style: style),
          textAlign: TextAlign.center,
          textDirection: direction,
          textScaler: scaler,
          maxLines: _linesPerName(names),
          ellipsis: '…',
        )..layout(maxWidth: _labelWidth - _labelInset.width),
    ];

Size _boxOf(List<TextPainter> lines) => Size(
      lines.map((line) => line.width).fold(0.0, math.max).ceilToDouble() + _labelInset.width,
      lines.fold(0.0, (sum, line) => sum + line.height).ceilToDouble() + _labelInset.height,
    );

/// The size of the box with the names, on both maps.
Size _labelSize(BuildContext context, List<DevicePin> place) {
  final lines =
      _layOutLabel(_labelNames(place), _labelStyle(context), _labelScaler(context), Directionality.of(context));
  final size = _boxOf(lines);
  for (final line in lines) {
    line.dispose();
  }
  return size;
}

/// A pin with its device's name above it, as a picture for Google's map.
Future<gm.BitmapDescriptor> drawNamedPin(
  List<String> names, {
  required TextStyle style,
  required TextScaler scaler,
  required TextDirection direction,
  required Color pin,
  required Color box,
  required Color border,
  required double pixelRatio,
}) async {
  final lines = _layOutLabel(names, style, scaler, direction);
  final icon = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(Icons.location_on.codePoint),
      style: TextStyle(fontFamily: Icons.location_on.fontFamily, fontSize: _pinSize, height: 1, color: pin, shadows: kPinHalo),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final labelBox = _boxOf(lines);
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
  var top = _labelInset.height / 2;
  for (final line in lines) {
    line.paint(canvas, Offset((size.width - line.width) / 2, top));
    top += line.height;
    line.dispose();
  }
  icon.paint(canvas, Offset((size.width - icon.width) / 2, labelBox.height));
  final picture = recorder.endRecording();
  final image = await picture.toImage((size.width * pixelRatio).ceil(), (size.height * pixelRatio).ceil());
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  picture.dispose();
  image.dispose();
  icon.dispose();
  return gm.BitmapDescriptor.bytes(bytes!.buffer.asUint8List(), width: size.width, height: size.height);
}
