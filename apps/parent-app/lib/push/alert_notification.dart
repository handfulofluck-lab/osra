import 'package:flutter/foundation.dart';

import '../api/models.dart';
import '../providers/notification_levels_provider.dart' show kLockedNotificationCategories;

/// Keep explicit delivery IDs separate from the legacy alert IDs persisted by
/// earlier Parent builds. The alert ID still opens the alert's detail.
String pushNotificationKey(String alertId, String? deliveryId) =>
    deliveryId == null ? alertId : 'delivery:$alertId:$deliveryId';

@immutable
class NotificationDelivery {
  final Alert alert;
  final String? deliveryId;
  final DateTime? createdAt;
  final int sequence;

  const NotificationDelivery({
    required this.alert,
    this.deliveryId,
    this.createdAt,
    this.sequence = 0,
  });

  String get key => pushNotificationKey(alert.id, deliveryId);

  String get rememberKey =>
      sequence == 0 ? key : '$_deliveryProgressPrefix$sequence:${alert.id}';
}

/// What one authenticated alert wake should put on the lock screen.
@immutable
class NotificationPlan {
  /// Oldest first, so the newest delivery ends up on top.
  final List<NotificationDelivery> toShow;

  /// Keep claim identity separate from stored sequence progress, even for
  /// deliveries dropped by the display cap.
  final List<NotificationDelivery> fresh;

  List<String> get remember => List.unmodifiable(fresh.map((delivery) => delivery.rememberKey));

  const NotificationPlan({required this.toShow, required this.fresh});

  bool get isEmpty => toShow.isEmpty;
}

/// Identifies a grouped push already assigned to the native iOS presenter.
bool isNativeGroupedWakeData(Map<String, dynamic> data) => data['g'] == '1';

/// The content-free marker of an SOS push (`buildParentAlertMessage` in services/api).
bool isSosWakeData(Map<String, dynamic> data) =>
    data['s']?.toString().trim() == '1';

bool hasGroupedDeliveryMetadata(Alert alert) =>
    alert.metadata.containsKey('pushDeliveryId') ||
    alert.metadata.containsKey('pushDeliverySeq') ||
    alert.metadata.containsKey('pushDeliveries');

/// New grouped alerts carry a sequence even when no notification was sent.
/// Older alerts without delivery metadata keep one notification per alert.
Iterable<NotificationDelivery> _deliveriesFor(Alert alert) sync* {
  // Match shouldPush in services/api/src/lib/push/notify.ts (#889, #1010).
  // An unrelated wake reads the whole unread page. These feed-only events
  // must consume neither notification slots nor presentation history.
  if (alert.severity == 'info' &&
      (alert.category == 'device_restarted' ||
          (alert.category == 'tamper' && alert.metadata['type'] == 'replaced'))) {
    return;
  }
  // The API owns family-day expiry (#1602). Old servers may omit it.
  if (alert.timeRequestExpired && alert.requestedScreenTimeMinutes != null) return;
  final metadata = alert.metadata;
  final history = metadata['pushDeliveries'];
  final latestId = _nonEmptyString(metadata['pushDeliveryId']);
  if (metadata['pushDeliverySeq'] == 0) return;
  final latestSeq = _sequence(metadata['pushDeliverySeq']);
  if (history is List) {
    for (final entry in history) {
      if (entry is! Map) continue;
      final id = _nonEmptyString(entry['id']);
      final sequence = _sequence(entry['seq']);
      if (id == null || sequence == 0) continue;
      yield NotificationDelivery(
        alert: alert,
        deliveryId: id,
        createdAt:
            DateTime.tryParse(_nonEmptyString(entry['createdAt']) ?? '') ??
                alert.createdAt,
        sequence: sequence,
      );
    }
  }
  if (latestId != null) {
    yield NotificationDelivery(
      alert: alert,
      deliveryId: latestId,
      createdAt: alert.updatedAt ?? alert.createdAt,
      sequence: latestSeq,
    );
  } else if (!hasGroupedDeliveryMetadata(alert)) {
    yield NotificationDelivery(alert: alert, createdAt: alert.createdAt);
  }
}

String? _nonEmptyString(Object? value) =>
    value is String && value.trim().isNotEmpty ? value.trim() : null;

int _sequence(Object? value) => value is int && value > 0 ? value : 0;

const _deliveryProgressPrefix = 'delivery-seq:';

({String alertId, Iterable<int> sequences})? _storedProgress(String key) {
  if (!key.startsWith(_deliveryProgressPrefix)) return null;
  final end = key.indexOf(':', _deliveryProgressPrefix.length);
  if (end < 0 || end == key.length - 1) return null;
  final sequences = key
      .substring(_deliveryProgressPrefix.length, end)
      .split(',')
      .map(int.tryParse)
      .whereType<int>()
      .where((sequence) => sequence > 0);
  return (alertId: key.substring(end + 1), sequences: sequences);
}

Map<String, Set<int>> _deliveryProgress(Iterable<String> keys) {
  final progress = <String, Set<int>>{};
  for (final key in keys) {
    final item = _storedProgress(key);
    if (item != null) {
      (progress[item.alertId] ??= {}).addAll(item.sequences);
    }
  }
  return progress;
}

/// History keys a wake needs. Older releases persisted delivery IDs as well
/// as plain alert IDs. New grouped deliveries are remembered by sequence.
Set<String> notificationHistoryKeys(Iterable<Alert> alerts) => {
      for (final alert in alerts)
        if (!alert.acknowledged)
          for (final delivery in _deliveriesFor(alert)) ...{
            delivery.key,
            delivery.rememberKey,
          },
    };

/// An alert this young is still being announced by the push that brought it.
const kSeenInAppAfter = Duration(minutes: 1);

/// osra#2088: the history keys of alerts the parent has just seen in the app, so a later wake does not ring for
/// them. An SOS keeps its own rules and always rings. A very new alert is left out: its own push may still be
/// on its way to the shade, and an open list on a phone nobody holds must not silence it.
Set<String> seenInAppKeys(Iterable<Alert> alerts, {DateTime? now}) {
  final reference = now ?? DateTime.now();
  return {
    for (final alert in alerts)
      if (!alert.acknowledged && alert.category != 'sos')
        for (final delivery in _deliveriesFor(alert))
          if (delivery.createdAt != null &&
              reference.difference(delivery.createdAt!) >= kSeenInAppAfter)
            delivery.rememberKey,
  };
}

int _compareDeliveries(NotificationDelivery a, NotificationDelivery b) {
  final at = a.createdAt;
  final bt = b.createdAt;
  if (at == null && bt != null) return -1;
  if (bt == null && at != null) return 1;
  if (at != null && bt != null) {
    final order = at.compareTo(bt);
    if (order != 0) return order;
  }
  final alertOrder = a.alert.id.compareTo(b.alert.id);
  if (alertOrder != 0) return alertOrder;
  final sequenceOrder = a.sequence.compareTo(b.sequence);
  return sequenceOrder == 0 ? a.key.compareTo(b.key) : sequenceOrder;
}

/// How far back an urgent alert still rings on a phone that was just signed in.
const kUrgentBeforeSignIn = Duration(hours: 24);

/// osra#2088: a phone that was just signed in has no history, so every unread alert of the family would ring on it.
/// What the server recorded before the sign-in waits in the list, unread. Three kinds ring all the same: an open
/// SOS, an urgent alert from the last [kUrgentBeforeSignIn] (nobody may have seen it while the phone was signed
/// out), and an alert without a time. Both times are the server's, so the phone's clock doesn't matter.
bool _isFromBeforeSignIn(NotificationDelivery delivery, DateTime? signedInAt) {
  final at = delivery.createdAt;
  if (signedInAt == null || at == null || delivery.alert.category == 'sos') return false;
  final urgent = delivery.alert.severity == 'critical';
  return at.isBefore(urgent ? signedInAt.subtract(kUrgentBeforeSignIn) : signedInAt);
}

/// How old an alert that only informs may be to ring.
const kInformationRingsFor = Duration(hours: 24);

/// osra#2088: the alerts that only inform, with nothing for a parent to do. This is the one list: an alert that is
/// not named here rings however old it is, so a new type can't go silent by accident. Blocked apps and sites are
/// left out because a child's open request comes in the same categories.
const kOnlyInforms = {
  'screen_time_exceeded',
  'geofence',
  'install_request', // "New app installed": nothing waits for an answer
  'app_first_used',
  'ring',
};

/// The same for protection messages (category `tamper`), by `metadata.type`: good news only.
const kProtectionOnlyInforms = {'setup_complete', 'replaced', 'location_restored', 'accessibility_restored'};

/// A restart is split by its severity: `info` is an ordinary one, anything else needs a look.
bool alertOnlyInforms(Alert alert) =>
    alert.severity != 'critical' &&
    (kOnlyInforms.contains(alert.category) ||
        (alert.category == 'device_restarted' && alert.severity == 'info') ||
        (alert.category == 'tamper' && kProtectionOnlyInforms.contains(alert.metadata['type'])));

/// An alert that only informs waits in the list, unread, once it is more than a day old. Everything else still
/// rings once: a parent whose phone was off for two days must not find a danger only by scrolling. [serverNow] is
/// the server's clock, like the alert's own time; without it nothing is held back.
bool _isOldInformation(NotificationDelivery delivery, DateTime? serverNow) {
  final at = delivery.createdAt;
  if (serverNow == null || at == null || !alertOnlyInforms(delivery.alert)) return false;
  return at.isBefore(serverNow.subtract(kInformationRingsFor));
}

/// Plan notifications from one authenticated snapshot. Acknowledged alerts
/// stay quiet. Repeated wakes and silent updates to a grouped alert must not
/// replay a delivery. The history lets one coalesced wake recover several
/// deliveries from the same alert without making several alert cards.
NotificationPlan planNotifications({
  required List<Alert> alerts,
  required Set<String> alreadyShown,
  bool presentGroupedDeliveries = true,
  bool Function(NotificationDelivery)? inAppOnly,
  DateTime? signedInAt,
  DateTime? serverNow,
  int max = 5,
}) {
  final fresh = <NotificationDelivery>[];
  final progress = _deliveryProgress(alreadyShown);
  final seen = <String>{};
  for (final alert in alerts) {
    if (alert.acknowledged ||
        (!presentGroupedDeliveries && hasGroupedDeliveryMetadata(alert))) {
      continue;
    }
    for (final delivery in _deliveriesFor(alert)) {
      if (alreadyShown.contains(delivery.key) ||
          (progress[alert.id]?.contains(delivery.sequence) ?? false) ||
          _isFromBeforeSignIn(delivery, signedInAt) ||
          _isOldInformation(delivery, serverNow) ||
          !seen.add(delivery.key)) {
        continue;
      }
      fresh.add(delivery);
    }
  }
  fresh.sort(_compareDeliveries);

  // In-app deliveries stay in history even after preferences change, but
  // only eligible deliveries compete for the limited notification slots.
  final eligible = inAppOnly == null ? fresh : fresh.where((item) => !inAppOnly(item)).toList();
  final keep = eligible.length <= max ? eligible : _selectNotifications(eligible, max);
  return NotificationPlan(
    toShow: List.unmodifiable(keep),
    fresh: List.unmodifiable(fresh),
  );
}

/// Who gets a slot first when there are more than fit: SOS, then urgent alerts, then the locked categories, then the
/// rest. Among urgent ones a locked category goes first, so a removed protection never loses its slot to a chat.
int _slotRank(Alert alert) {
  final urgent = alert.severity == 'critical';
  final locked = kLockedNotificationCategories.contains(alert.category);
  if (alert.category == 'sos') return 0;
  if (urgent) return locked ? 1 : 2;
  return locked ? 3 : 4;
}

/// Within each rank take the newest first, but post the selected set in chronological order.
List<NotificationDelivery> _selectNotifications(List<NotificationDelivery> eligible, int max) {
  final newest = eligible.reversed;
  final selected = {
    for (var rank = 0; rank <= 4; rank++) ...newest.where((d) => _slotRank(d.alert) == rank),
  }.take(max).toSet();
  return eligible.where(selected.contains).toList();
}
