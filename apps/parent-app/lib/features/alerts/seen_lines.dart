import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// ADR-0088 (#1139): finds out which flagged lines were really on the screen, so that the ten-minute summary can
/// skip them for this parent. Opening the alert or building its list proves nothing: a line counts when every part of
/// its own text has stood inside the visible part of the list at two checks in a row, with this page on top and the
/// app in front. The messages around it say nothing about it. In any doubt it does not count, and the parent is
/// notified.
class SeenLinesScope extends StatefulWidget {
  const SeenLinesScope({super.key, required this.onSeen, required this.child});

  /// Called once for each line, with all lines that were seen at the same check.
  final ValueChanged<List<String>> onSeen;
  final Widget child;

  /// The time between two checks.
  static const checkEvery = Duration(milliseconds: 500);

  @override
  State<SeenLinesScope> createState() => _SeenLinesScopeState();
}

class _SeenLinesScopeState extends State<SeenLinesScope> {
  final _lines = <_SeenLineState>{};
  final _seen = <String>{};
  ModalRoute<dynamic>? _route;
  bool _shown = true;
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
    _shown = TickerMode.valuesOf(context).enabled;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _add(_SeenLineState line) {
    _lines.add(line);
    _timer ??= Timer.periodic(SeenLinesScope.checkEvery, (_) => _check());
  }

  void _remove(_SeenLineState line) => _lines.remove(line);

  void _check() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    final inFront = _shown &&
        (_route?.isCurrent ?? true) &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed);
    final now = <String>[
      for (final line in _lines)
        if (!_seen.contains(line.widget.eventId) && line.check(inFront: inFront)) line.widget.eventId,
    ];
    if (now.isEmpty) return;
    _seen.addAll(now);
    widget.onSeen(now);
  }

  @override
  Widget build(BuildContext context) => _Scope(state: this, child: widget.child);
}

class _Scope extends InheritedWidget {
  const _Scope({required this.state, required super.child});

  final _SeenLinesScopeState state;

  @override
  bool updateShouldNotify(_Scope oldWidget) => oldWidget.state != state;
}

/// The text of one flagged line inside a [SeenLinesScope]. Without a scope it only shows [child].
class SeenLine extends StatefulWidget {
  const SeenLine({super.key, required this.eventId, required this.rowHeight, required this.child});

  final String eventId;

  /// At least the height of one row of the text. When a long text is seen in parts, the parts must overlap by this
  /// much, so that no row was only ever seen cut in two.
  final double rowHeight;

  /// The flagged text alone, without the messages around it.
  final Widget child;

  @override
  State<SeenLine> createState() => _SeenLineState();
}

class _SeenLineState extends State<SeenLine> {
  _SeenLinesScopeState? _scope;

  /// The parts seen so far, from the top of the text, in order and joined where they overlap enough.
  var _parts = <_Part>[];
  _Part? _lastInView;
  Size? _size;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scope?._remove(this);
    _scope = context.dependOnInheritedWidgetOfExactType<_Scope>()?.state?.._add(this);
  }

  @override
  void didUpdateWidget(SeenLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.eventId != widget.eventId) _forget();
  }

  @override
  void dispose() {
    _scope?._remove(this);
    super.dispose();
  }

  void _forget() {
    _parts = [];
    _lastInView = null;
  }

  bool check({required bool inFront}) {
    final now = inFront ? _inView() : null;
    final before = _lastInView;
    _lastInView = now;
    if (now == null || before == null) return false;
    final stood = (top: math.max(now.top, before.top), bottom: math.min(now.bottom, before.bottom));
    if (stood.bottom <= stood.top) return false;
    _add(stood);
    return _parts.any((p) => p.top <= 0 && p.bottom >= _size!.height);
  }

  /// The part of the text that is in view now, or null.
  _Part? _inView() {
    final box = context.findRenderObject();
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (box is! RenderBox || !box.hasSize || box.size.isEmpty || viewport is! RenderBox) return null;
    final area = viewport as RenderBox;
    if (!area.hasSize) return null;
    if (_size != box.size) {
      // Turned phone or another text size: the parts no longer mean the same rows.
      _forget();
      _size = box.size;
    }
    final view = View.of(context);
    final screen = Offset.zero & (view.physicalSize / view.devicePixelRatio);
    // What the system bars or the keyboard cover is not in view.
    final top = math.max(area.localToGlobal(Offset.zero).dy, view.viewPadding.top / view.devicePixelRatio);
    final bottom = math.min(
      area.localToGlobal(Offset(0, area.size.height)).dy,
      screen.bottom - math.max(view.viewPadding.bottom, view.viewInsets.bottom) / view.devicePixelRatio,
    );
    final start = box.localToGlobal(Offset.zero).dy;
    final part = (top: math.max(0.0, top - start), bottom: math.min(box.size.height, bottom - start));
    return part.bottom > part.top ? part : null;
  }

  void _add(_Part part) {
    final all = [..._parts, part]..sort((a, b) => a.top.compareTo(b.top));
    _parts = [];
    for (final next in all) {
      final last = _parts.lastOrNull;
      if (last != null && (next.bottom <= last.bottom || last.bottom - next.top >= widget.rowHeight)) {
        _parts.last = (top: last.top, bottom: math.max(last.bottom, next.bottom));
      } else {
        _parts.add(next);
      }
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

typedef _Part = ({double top, double bottom});
