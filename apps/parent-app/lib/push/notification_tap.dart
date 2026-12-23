import 'package:flutter/foundation.dart';

import '../api/models.dart';
import '../providers/help_requests_provider.dart'
    show kHelpRequestNotificationPrefix;
import '../providers/onboarding_provider.dart';
import 'background_push.dart';
import 'notification_history.dart';

export 'notification_history.dart' show readNotificationSessionGeneration;

/// #972, #1028: holds an app-posted local alert destination tapped from an OS notification
/// (cold start or warm start) until authentication and startup checks finish, then hands it
/// to [GoRouter] to open `/alerts/:id`. Unbound taps only request an independent refresh.
class NotificationTapController extends ChangeNotifier {
  String? _pendingAlertId;
  bool _pendingAlertsFeed = false;
  int _epoch = 0;

  int get epoch => _epoch;

  String? get pendingAlertId => _pendingAlertId;
  bool get pendingAlertsFeed => _pendingAlertsFeed;

  /// The queued route destination (`/alerts/:id` or `/alerts`), or `null` if none.
  String? get pendingDestination {
    final id = _pendingAlertId;
    if (id != null) return _destinationFor(id);
    if (_pendingAlertsFeed) return '/alerts';
    return null;
  }

  /// Records a notification tap payload. Rejects empty values or route-control characters
  /// so a malformed payload can never steer navigation outside `/alerts/:id`.
  void recordTap(String? payload) {
    final trimmed = payload?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    if (trimmed.contains('/') || trimmed.contains('?') || trimmed.contains('#'))
      return;
    _pendingAlertId = trimmed;
    _pendingAlertsFeed = false;
    notifyListeners();
  }

  Future<void> recordLocalTap(
    String? payload, {
    Future<List<Alert>?> Function()? fetchAlerts,
    Future<int?> Function()? readGeneration,
  }) async {
    final callbackEpoch = _epoch;
    void unbound() {
      if (callbackEpoch == _epoch) recordUnboundTap();
    }

    final trimmed = payload?.trim();
    if (trimmed == null) {
      unbound();
      return;
    }
    final parts = trimmed.split(':');
    final alertId = parts.length == 3 ? parts[2].trim() : '';
    if (parts.length != 3 ||
        parts[0] != 'v1' ||
        alertId.isEmpty ||
        alertId.contains('/') ||
        alertId.contains('?') ||
        alertId.contains('#')) {
      unbound();
      return;
    }
    final payloadGeneration = int.tryParse(parts[1]);
    if (payloadGeneration == null) {
      unbound();
      return;
    }
    final readCurrentGeneration =
        readGeneration ?? readNotificationSessionGeneration;
    final int? currentGeneration;
    try {
      currentGeneration = await readCurrentGeneration();
    } catch (_) {
      unbound();
      return;
    }
    if (callbackEpoch != _epoch) return;
    if (currentGeneration != payloadGeneration) {
      unbound();
      return;
    }

    final List<Alert>? alerts;
    try {
      alerts = await (fetchAlerts ?? _defaultFetchAlertsForTap)();
    } catch (_) {
      unbound();
      return;
    }
    if (callbackEpoch != _epoch) return;
    final int? generationAfterRead;
    try {
      generationAfterRead = await readCurrentGeneration();
    } catch (_) {
      unbound();
      return;
    }
    if (callbackEpoch != _epoch) return;
    if (generationAfterRead != payloadGeneration ||
        alerts == null ||
        !alerts.any((alert) => alert.id == alertId)) {
      unbound();
      return;
    }
    recordTap(alertId);
  }

  /// Opens the app without adding a destination. The existing listener refreshes
  /// account data independently of notification navigation.
  void recordUnboundTap() {
    notifyListeners();
  }

  /// Records an explicit feed destination. Unbound OS taps never use this method.
  void recordAlertsFeedTap() {
    _pendingAlertId = null;
    _pendingAlertsFeed = true;
    notifyListeners();
  }

  /// Returns and clears the queued alert id once navigation consumes it.
  String? consumePendingAlertId() {
    final id = _pendingAlertId;
    _pendingAlertId = null;
    return id;
  }

  /// Returns and clears the queued route destination (`/alerts/:id` or `/alerts`).
  String? consumePendingDestination() {
    final id = _pendingAlertId;
    if (id != null) {
      _pendingAlertId = null;
      _pendingAlertsFeed = false;
      return _destinationFor(id);
    }
    if (_pendingAlertsFeed) {
      _pendingAlertsFeed = false;
      return '/alerts';
    }
    return null;
  }

  /// Clears any queued destination (used in tests and sign-out cleanup).
  void clear() {
    _epoch++;
    _pendingAlertId = null;
    _pendingAlertsFeed = false;
  }
}

/// #2031: a help message has its own page; everything else is an alert.
String _destinationFor(String id) => id.startsWith(kHelpRequestNotificationPrefix)
    ? '/help-requests/${Uri.encodeComponent(id.substring(kHelpRequestNotificationPrefix.length))}'
    : '/alerts/${Uri.encodeComponent(id)}';

/// Global notification-tap queue observed by the root [GoRouter] in `app.dart`.
final notificationTapController = NotificationTapController();

Future<List<Alert>?> _defaultFetchAlertsForTap() async {
  final wake = await buildWake();
  final jwt = await wake.readJwt();
  if (jwt == null || jwt.isEmpty) return null;
  final res = await wake.fetchAlerts(jwt);
  return switch (res) {
    AlertFetchOk(:final alerts) => alerts,
    _ => null,
  };
}

/// Computes the post-authentication redirect target for a queued notification tap.
///
/// Never consumes [controller.pendingDestination] before authentication finishes, so a valid
/// cold-start local tap while signed out survives `/starting` -> `/login` and opens `/alerts/:id`
/// right after sign-in.
String? resolveNotificationAlertRedirect({
  required bool authenticated,
  required bool onboardingComplete,
  required OnboardingStep onboardingStep,
  required NotificationTapController controller,
}) {
  if (!authenticated) return null;
  if (!onboardingComplete && onboardingStep != OnboardingStep.none) return null;
  return controller.consumePendingDestination();
}
