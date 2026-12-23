import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrint, immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/models.dart';
import '../api/session_token_store.dart';
import '../core/session_scope.dart';
import 'auth_provider.dart';

/// `shared_preferences` key for this device's own read and dismissed marks on alerts (epic #1305,
/// work item 9).
///
/// Why the marks live here and not on the server: `Alert` carries one state field, `acknowledged`
/// (`services/api/prisma/schema.prisma`), which the app reaches through `POST /v1/alerts/:id/ack`
/// (`services/api/src/routes/alerts.ts`). That route is one-way — no route un-acknowledges a row —
/// so an action built on it could not offer the Undo the screen promises, and every bulk tap would
/// also resolve the incident itself. "Mark as read" and "Dismiss all" are the parent's own reading
/// state, the same distinction #936 already draws for the bell: viewing the feed clears the badge
/// while server `acknowledged` stays for explicit incident acknowledgement.
const kAlertsBulkStateKey = 'alerts_bulk_state_v1';

/// Compile-time opt-in for #1349/A6 diagnosis (Claude's Wednesday B1 batch): a test build compiled
/// with `--dart-define=ALERTS_BULK_LOG=true` prints the read and dismissed {id: attemptCount} maps
/// after every bulk action, so the parent-side state can be read from logcat on a non-debuggable
/// release build. Ids and numbers only — never a title, body, contact or child name. With the define
/// absent, release builds compile the branch to a constant and print nothing.
const bool kAlertsBulkLog =
    bool.fromEnvironment('ALERTS_BULK_LOG', defaultValue: false);

/// The parent's read and dismissed marks on their alert feed, kept per device.
///
/// Each map is `alert id -> the attemptCount the parent acted on`. A grouped row that gains another
/// attempt (issue #227) is newer than the mark, so it comes back on its own — the same version rule
/// `AlertsSeenState.seenVersions` uses for the bell.
@immutable
class AlertsBulkState {
  final Map<String, int> readVersions;
  final Map<String, int> dismissedVersions;

  const AlertsBulkState({
    this.readVersions = const {},
    this.dismissedVersions = const {},
  });

  static const empty = AlertsBulkState();

  factory AlertsBulkState.fromJson(Map<String, dynamic> json) {
    Map<String, int> parseIntMap(Object? raw) {
      final out = <String, int>{};
      if (raw is Map) {
        for (final entry in raw.entries) {
          final v = entry.value;
          if (entry.key is String && v is num) {
            out[entry.key as String] = v.toInt();
          }
        }
      }
      return out;
    }

    return AlertsBulkState(
      readVersions: parseIntMap(json['r']),
      dismissedVersions: parseIntMap(json['d']),
    );
  }

  Map<String, dynamic> toJson() => {
        if (readVersions.isNotEmpty) 'r': readVersions,
        if (dismissedVersions.isNotEmpty) 'd': dismissedVersions,
      };

  /// The parent marked this alert read at its current attempt.
  bool isRead(Alert alert) => (readVersions[alert.id] ?? 0) >= alert.attemptCount;

  /// The parent dismissed this alert at its current attempt.
  bool isDismissed(Alert alert) =>
      (dismissedVersions[alert.id] ?? 0) >= alert.attemptCount;

  /// True when the parent's own marks take this alert off the bell badge: it is read or dismissed, and
  /// it is not an open SOS. A bulk read or dismiss never clears an open SOS from the bell; #936's
  /// feed-open behaviour is unchanged, so this rule applies to the marks, not to opening the feed
  /// (#1317 review, Codex).
  bool isCleared(Alert alert) =>
      !alert.isOpenSos && (isRead(alert) || isDismissed(alert));

  /// [alerts] minus the ones the parent dismissed. An open SOS is never hidden, whatever the marks
  /// say — a dismissal recorded before it turned open must not swallow it.
  List<Alert> visibleAlerts(Iterable<Alert> alerts) => [
        for (final alert in alerts)
          if (!isDismissed(alert) || alert.isOpenSos) alert,
      ];
}

class AlertsBulkNotifier extends StateNotifier<AlertsBulkState> {
  /// [logEnabled] exists so a test can exercise the diagnostic line without compiling with
  /// `--dart-define=ALERTS_BULK_LOG=true`; a released app keeps the compiled-in default.
  AlertsBulkNotifier({
    bool logEnabled = kAlertsBulkLog,
    SessionTokenStore? tokenStore,
    Future<SharedPreferences> Function()? preferencesLoader,
  })  : _logEnabled = logEnabled,
        _tokenStore = tokenStore ?? SessionTokenStore(),
        _ownerGeneration = tokenStore?.generation ?? 0,
        _preferencesLoader = preferencesLoader ?? SharedPreferences.getInstance,
        super(AlertsBulkState.empty);

  final bool _logEnabled;
  final SessionTokenStore _tokenStore;
  final int _ownerGeneration;
  final Future<SharedPreferences> Function() _preferencesLoader;
  bool _disposed = false;
  bool _userUpdated = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(kAlertsBulkStateKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final saved = AlertsBulkState.fromJson(Map<String, dynamic>.from(decoded));
      if (!_disposed && !_userUpdated) state = saved;
    } catch (_) {
      // Missing prefs mock in isolated tests falls back to in-memory state.
    }
  }

  Future<void> _persist(AlertsBulkState next) async {
    final generation = _ownerGeneration;
    try {
      final prefs = await _preferencesLoader();
      await _tokenStore.writePreferences(
        generation,
        () => prefs.setString(kAlertsBulkStateKey, jsonEncode(next.toJson())),
      );
    } catch (_) {
      // Best-effort persistence; in-memory state already reflects the action.
    }
  }

  /// Marks [alerts] read. Rows keep their severity and place in the feed; only the bell stops
  /// counting them.
  Future<void> markRead(Iterable<Alert> alerts) async {
    final versions = Map<String, int>.from(state.readVersions);
    _bump(versions, alerts);
    _userUpdated = true;
    final next = AlertsBulkState(
      readVersions: versions,
      dismissedVersions: state.dismissedVersions,
    );
    state = next;
    // Log the snapshot that is about to be persisted, before the await: reading `state` after a
    // disposal throws, and two overlapping actions would otherwise be labelled with each other's counts.
    _logState('markRead', next);
    await _persist(next);
  }

  /// Undo for [markRead]: [ids] ring the bell again.
  Future<void> restoreRead(Iterable<String> ids) async {
    final versions = Map<String, int>.from(state.readVersions)
      ..removeWhere((id, _) => ids.contains(id));
    _userUpdated = true;
    final next = AlertsBulkState(
      readVersions: versions,
      dismissedVersions: state.dismissedVersions,
    );
    state = next;
    _logState('restoreRead', next);
    await _persist(next);
  }

  /// Hides [alerts] from the feed and the bell. An open SOS is skipped here as well as in
  /// [AlertsBulkState.visibleAlerts], so no caller can dismiss one by accident.
  Future<void> dismiss(Iterable<Alert> alerts) async {
    final versions = Map<String, int>.from(state.dismissedVersions);
    _bump(versions, alerts.where((alert) => !alert.isOpenSos));
    _userUpdated = true;
    final next = AlertsBulkState(
      readVersions: state.readVersions,
      dismissedVersions: versions,
    );
    state = next;
    _logState('dismiss', next);
    await _persist(next);
  }

  /// Undo for [dismiss]: [ids] come back to the feed.
  Future<void> restoreDismissed(Iterable<String> ids) async {
    final versions = Map<String, int>.from(state.dismissedVersions)
      ..removeWhere((id, _) => ids.contains(id));
    _userUpdated = true;
    final next = AlertsBulkState(
      readVersions: state.readVersions,
      dismissedVersions: versions,
    );
    state = next;
    _logState('restoreDismissed', next);
    await _persist(next);
  }

  Future<void> clear() async {
    _userUpdated = true;
    state = AlertsBulkState.empty;
    final generation = _ownerGeneration;
    try {
      final prefs = await SharedPreferences.getInstance();
      await _tokenStore.writePreferences(
        generation,
        () => prefs.remove(kAlertsBulkStateKey),
      );
    } catch (_) {}
  }

  void _logState(String action, AlertsBulkState snapshot) {
    if (!_logEnabled || _disposed) return;
    debugPrint(bulkLogLine(action, snapshot));
  }

  void _bump(Map<String, int> versions, Iterable<Alert> alerts) {
    for (final alert in alerts) {
      if (alert.attemptCount > (versions[alert.id] ?? 0)) {
        versions[alert.id] = alert.attemptCount;
      }
    }
  }
}

/// The exact diagnostic line for [action] and [snapshot], in one pure place so a test can assert its
/// shape without a log reader. Ids and numbers only — a title, body, contact or child name never
/// reaches this string, because [AlertsBulkState] does not hold any of them.
String bulkLogLine(String action, AlertsBulkState snapshot) =>
    'OSRA-BULK $action read=${snapshot.readVersions.length} '
    'dismissed=${snapshot.dismissedVersions.length} '
    '${jsonEncode(snapshot.toJson())}';

final alertsBulkProvider =
    StateNotifierProvider<AlertsBulkNotifier, AlertsBulkState>((ref) {
  final notifier = AlertsBulkNotifier(
    tokenStore: ref.watch(sessionScopeControllerProvider).tokenStore,
  );
  notifier.load();
  ref.listen(authProvider, (prev, next) {
    if ((prev?.isAuthenticated ?? false) && !next.isAuthenticated) {
      notifier.clear();
    }
  });
  return notifier;
});
