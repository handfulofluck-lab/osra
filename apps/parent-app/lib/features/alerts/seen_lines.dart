import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// ADR-0088 (#1139): finds out which flagged lines were really on the screen, so that the ten-minute summary can
/// skip them for this parent. Opening the alert or building its list proves nothing: a line counts when both its top
/// and its bottom edge have stood inside the visible part of the list, each at two checks in a row, with this page
/// on top and the app in front. In any doubt it does not count, and the parent is notified.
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

/// One flagged line inside a [SeenLinesScope].
class SeenLine extends StatefulWidget {
  const SeenLine({super.key, required this.eventId, required this.child});

  final String eventId;
  final Widget child;

  @override
  State<SeenLine> createState() => _SeenLineState();
}

class _SeenLineState extends State<SeenLine> {
  _SeenLinesScopeState? _scope;
  final _top = _Edge();
  final _bottom = _Edge();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scope?._remove(this);
    _scope = context.dependOnInheritedWidgetOfExactType<_Scope>()?.state?.._add(this);
  }

  @override
  void didUpdateWidget(SeenLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.eventId != widget.eventId) {
      _top.reset();
      _bottom.reset();
    }
  }

  @override
  void dispose() {
    _scope?._remove(this);
    super.dispose();
  }

  bool check({required bool inFront}) {
    final box = context.findRenderObject();
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (!inFront ||
        box is! RenderBox ||
        !box.hasSize ||
        box.size.isEmpty ||
        viewport is! RenderBox ||
        !(viewport as RenderBox).hasSize) {
      _top.note(false);
      _bottom.note(false);
      return false;
    }
    final area = viewport as RenderBox;
    final visible = area.localToGlobal(Offset.zero) & area.size;
    final line = box.localToGlobal(Offset.zero) & box.size;
    _top.note(line.top >= visible.top && line.top < visible.bottom);
    _bottom.note(line.bottom > visible.top && line.bottom <= visible.bottom);
    return _top.seen && _bottom.seen;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Whether one edge of a line stood in view at two checks in a row, at any time.
class _Edge {
  int _inARow = 0;
  bool seen = false;

  void note(bool inView) {
    _inARow = inView ? _inARow + 1 : 0;
    if (_inARow >= 2) seen = true;
  }

  void reset() {
    _inARow = 0;
    seen = false;
  }
}
