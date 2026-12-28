import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../providers/family_provider.dart';

/// A replaced PIN reset (#1108) is never sent again, so there is nothing left to wait for.
bool _inFlight(DeviceCommand c) =>
    c.supersededAt == null && (c.status == 'pending' || c.status == 'delivered');

/// Whether any durable command in [commands] is still awaiting device confirmation.
bool hasInFlightCommands(Iterable<DeviceCommand> commands) {
  for (final c in commands) {
    if (_inFlight(c)) return true;
  }
  return false;
}

/// #1305 Item 27: bounded fallback refresh while any watched device has an in-flight command
/// (`pending` or `delivered`) or rules behind (`rulesVersion > appliedRulesVersion`).
///
/// WebSocket `command_delivered` / `command_acked` / `rules_applied` frames remain the primary
/// fast path; this watcher closes the gap where a dropped/reconnecting WebSocket left a command
/// stuck on "Pending — waiting for the device" forever until manual pull-to-refresh.
///
/// Strictly bounded:
/// - Zero timer activity when all commands have settled and rules are caught up.
/// - Caps at [maxTicks] per in-flight burst (resetting when a newer in-flight command id appears).
/// - Also refreshes once when the app returns to foreground (`AppLifecycleState.resumed`).
class PendingCommandWatcher extends ConsumerStatefulWidget {
  final List<String> deviceIds;
  final bool rulesBehind;
  final Widget child;
  final Duration interval;
  final int maxTicks;

  const PendingCommandWatcher({
    super.key,
    required this.deviceIds,
    this.rulesBehind = false,
    required this.child,
    this.interval = const Duration(seconds: 4),
    this.maxTicks = 15,
  });

  @override
  ConsumerState<PendingCommandWatcher> createState() =>
      _PendingCommandWatcherState();
}

class _PendingCommandWatcherState extends ConsumerState<PendingCommandWatcher>
    with WidgetsBindingObserver {
  Timer? _timer;
  int _ticks = 0;
  String _lastSignature = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      _refreshNow(includeFamily: true);
    }
  }

  void _refreshNow({required bool includeFamily}) {
    for (final deviceId in widget.deviceIds) {
      ref.invalidate(deviceCommandHistoryProvider(deviceId));
    }
    if (includeFamily) {
      ref.invalidate(familyProvider);
    }
  }

  void _syncTimer({
    required bool active,
    required String signature,
  }) {
    if (!active) {
      _timer?.cancel();
      _timer = null;
      _ticks = 0;
      _lastSignature = '';
      return;
    }
    if (signature != _lastSignature) {
      _lastSignature = signature;
      _ticks = 0;
    }
    if (_ticks >= widget.maxTicks || _timer != null) return;
    _timer = Timer.periodic(widget.interval, (timer) {
      if (!mounted) {
        timer.cancel();
        _timer = null;
        return;
      }
      _ticks += 1;
      _refreshNow(includeFamily: widget.rulesBehind);
      if (_ticks >= widget.maxTicks) {
        timer.cancel();
        _timer = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final inFlightIds = <String>[];
    for (final deviceId in widget.deviceIds) {
      final commands =
          ref.watch(deviceCommandHistoryProvider(deviceId)).valueOrNull ??
              const <DeviceCommand>[];
      if (hasInFlightCommands(commands)) {
        final newest = commands.firstWhere(
          _inFlight,
        );
        inFlightIds.add('$deviceId:${newest.id}');
      }
    }
    final active = inFlightIds.isNotEmpty || widget.rulesBehind;
    final signature = '${inFlightIds.join(",")}|behind=${widget.rulesBehind}';
    _syncTimer(
      active: active,
      signature: signature,
    );
    return widget.child;
  }
}
