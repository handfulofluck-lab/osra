import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../features/children/internet_state.dart';
import 'auth_provider.dart';

/// Optimistic pause-the-internet overrides keyed by childId, applied while the
/// pause/resume POST is in flight (Feature #11).
final _pauseOverridesProvider = StateProvider<Map<String, bool>>((ref) => const {});

/// Share in-flight state across the dashboard and Screen Time. A queued
/// request on the server can be reversed once the POST has completed.
final internetPostingProvider = Provider.autoDispose.family<bool, String>((ref, childId) {
  return ref.watch(_pauseOverridesProvider.select((m) => m.containsKey(childId)));
});

class ChildInternetStatus {
  const ChildInternetStatus({
    this.action,
    this.requestId,
    this.receipts = const {},
    this.excludedDevices = const {},
    this.hasServerRequest = false,
  });

  factory ChildInternetStatus.fromResponse(Object? response) {
    if (response is! Map) return const ChildInternetStatus();
    final request = response['internetRequest'];
    if (request is Map && (request['action'] == 'pause' || request['action'] == 'resume')) {
      final devices = request['devices'];
      final receipts = <String, String>{};
      final excluded = <String>{};
      if (devices is List) {
        for (final device in devices) {
          if (device is! Map) continue;
          final id = device['deviceId'];
          if (id is! String || id.isEmpty) continue;
          final command = device['commandId'];
          final status = device['status'];
          if (receipts.containsKey(id)) {
            receipts[id] = 'unknown';
            excluded.remove(id);
          } else if (command is String && command.isNotEmpty && status is String) {
            receipts[id] = status;
          } else {
            receipts[id] = 'unknown';
            if (device.containsKey('commandId') && command == null && status == 'unknown') {
              excluded.add(id);
            }
          }
        }
      }
      return ChildInternetStatus(
        action: request['action'] as String,
        requestId: request['id'] is String ? request['id'] as String : null,
        hasServerRequest: true,
        receipts: receipts,
        excludedDevices: excluded,
      );
    }
    // Older staging servers carry the requested pause Boolean and no evidence of delivery.
    return ChildInternetStatus(action: response['paused'] == true ? 'pause' : null);
  }

  final String? action;
  final String? requestId;
  final Map<String, String> receipts;
  final Set<String> excludedDevices;
  List<String> get deviceStatuses => receipts.values.toList(growable: false);

  // The server retains removed targets as unknown. An excluded device is
  // paired but has no command in this request. Compare both sets separately.
  Set<String> get _knownTargets => {
    for (final row in receipts.entries)
      if (row.value != 'unknown') row.key,
  };

  /// Compare the dialog's visible scope to both independently refreshed lists.
  /// Neither the request ID nor the number of devices identifies that scope.
  bool canRepeatOn(ChildInternetStatus latest, Set<String> paired) =>
      requestId != null && requestId == latest.requestId && action == latest.action &&
      setEquals(receipts.keys.toSet(), paired) &&
      latest.receipts.keys.toSet().containsAll(paired) &&
      setEquals(excludedDevices, latest.excludedDevices) &&
      setEquals(_knownTargets, latest._knownTargets) &&
      latest.forDevices(paired).state == InternetState.partial;

  // The family and command responses can arrive in either order. Never grant
  // a newly paired device an older device's receipt or count removed targets.
  ChildInternetStatus forDevices(Iterable<String> ids) {
    if (!hasServerRequest) return this;
    final current = ids.toSet();
    return ChildInternetStatus(
      action: action,
      requestId: requestId,
      hasServerRequest: true,
      receipts: {for (final id in current) id: receipts[id] ?? 'unknown'},
      excludedDevices: excludedDevices.intersection(current),
    );
  }

  final bool hasServerRequest;

  bool get paused => action == 'pause';
  bool get hasAcknowledgedDevice => deviceStatuses.contains('acked');
  InternetState get state => internetStateFor(
    action: action,
    deviceStatuses: deviceStatuses,
    hasServerRequest: hasServerRequest,
  );
}

// Keep the schedule across status refreshes, scoped to this child's visible
// controls. A new request starts at 15s even if the previous one was offline.
final _internetPollProvider = Provider.autoDispose.family<_InternetPoll, String>((ref, _) => _InternetPoll());

class _InternetPoll {
  String? _requestId;
  int _seconds = 15;

  Duration next(String? requestId) {
    if (_requestId != requestId) {
      _requestId = requestId;
      _seconds = 15;
    }
    final delay = Duration(seconds: _seconds);
    _seconds = (_seconds * 2).clamp(15, 300);
    return delay;
  }
}

/// Reads the latest child-wide request and each device's result for that request.
final childInternetStatusProvider = FutureProvider.autoDispose.family<ChildInternetStatus, String>((ref, childId) async {
  final poll = ref.watch(_internetPollProvider(childId));
  final override = ref.watch(_pauseOverridesProvider)[childId];
  if (override != null) return ChildInternetStatus(action: override ? 'pause' : 'resume');
  final api = ref.watch(apiClientProvider);
  Timer? refresh;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    refresh?.cancel();
  });
  try {
    final res = await api.raw.get('/v1/controls/children/$childId/status');
    final status = ChildInternetStatus.fromResponse(res.data);
    if (!disposed && status.deviceStatuses.any((device) => device == 'pending' || device == 'delivered')) {
      // Refresh server expiry even when an offline handset cannot send an acknowledgement.
      refresh = Timer(poll.next(status.requestId), ref.invalidateSelf);
    }
    return status;
  } on DioException catch (e) {
    if (e.response?.statusCode == 404) return const ChildInternetStatus();
    rethrow;
  }
});

/// Queues `pause_internet` for every device of [childId]; the pill flips
/// optimistically and reverts when the POST fails.
Future<void> pauseInternet(WidgetRef ref, String childId) => _setPaused(ref, childId, true);

/// Queues `resume_internet` for every device of [childId]; same optimistic
/// semantics as [pauseInternet].
Future<void> resumeInternet(WidgetRef ref, String childId) => _setPaused(ref, childId, false);

/// Posts the pause/resume endpoint, flipping [childInternetStatusProvider]
/// optimistically and reverting to the server value on failure.
Future<void> _setPaused(WidgetRef ref, String childId, bool paused) async {
  final overrides = ref.read(_pauseOverridesProvider.notifier);
  overrides.update((m) => {...m, childId: paused});
  try {
    await ref.read(apiClientProvider).raw.post('/v1/controls/children/$childId/${paused ? 'pause' : 'resume'}');
  } catch (e) {
    overrides.update((m) => {...m}..remove(childId));
    // #437 A2: a refused write keeps its shape so the screen can say why.
    if (e is DioException) throw ControlsRefusal(e);
    rethrow;
  }
  overrides.update((m) => {...m}..remove(childId));
  if (ref.context.mounted) ref.invalidate(childInternetStatusProvider(childId));
}

/// Issue #437 A2: a pause/resume the server refused, with the original exception intact.
///
/// The provider used to `rethrow` and every caller then did `commandFailed('$e')` — which stringifies a
/// `DioException` and loses the very thing the screen needs: the status and the body's `error`. A typed
/// wrapper keeps the contract small while letting the caller map one refusal, one sentence
/// (`readErrorText`), and leave everything else as it was.
class ControlsRefusal implements Exception {
  final DioException error;
  const ControlsRefusal(this.error);

  @override
  String toString() => 'ControlsRefusal(${error.response?.statusCode})';
}
