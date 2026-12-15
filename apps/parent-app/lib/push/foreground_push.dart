import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart'
    show
        Listenable,
        TargetPlatform,
        ValueNotifier,
        defaultTargetPlatform,
        visibleForTesting;

import '../api/models.dart';
import 'alert_notification.dart';
import 'background_push.dart';
import 'notification_history.dart';
import 'notification_tap.dart';

final _foregroundAlertWakes = ValueNotifier(0);

int _defaultNativeSessionGeneration() => 0;

/// A foreground notification indicates the authenticated activity cache may be stale.
Listenable get foregroundAlertWakes => _foregroundAlertWakes;

/// #1028: Returns true when iOS itself will render a visible foreground banner
/// and sound for this push payload, so the client must NOT post a second local
/// notification for the same alert.
bool isPresentedNativelyInForeground({
  required bool isApplePlatform,
  required bool nativeForegroundPresentationEnabled,
  required bool hasNotificationPayload,
}) =>
    isApplePlatform &&
    nativeForegroundPresentationEnabled &&
    hasNotificationPayload;

/// #1028: Returns true when [data] matches the shipping generic parent wake shape
/// (`services/api/src/lib/push/notify.ts`: `{ w: "1" }`) or came from a visible
/// native alert notification without a specific `alertId`.
bool isGenericAlertWakeData(
  Map<String, dynamic> data, {
  bool hasNotificationPayload = false,
}) =>
    data['w']?.toString().trim() == '1' || hasNotificationPayload;

/// #1028: Synchronously routes a tap on a native FCM/APNs notification into
/// [NotificationTapController]. Without an authenticated alert snapshot, both
/// an explicit `alertId` and the generic wake payload (`{ w: "1" }`) can only
/// route to `/alerts`; [handleFcmNotificationTap] validates detail routes.
void recordFcmNotificationTap(
  Map<String, dynamic> data, [
  NotificationTapController? controller,
  bool hasNotificationPayload = false,
]) {
  final target = controller ?? notificationTapController;
  final alertId = data['alertId']?.toString().trim();
  if (alertId != null && alertId.isNotEmpty) {
    target.recordAlertsFeedTap();
    return;
  }
  if (isGenericAlertWakeData(data,
      hasNotificationPayload: hasNotificationPayload)) {
    target.recordAlertsFeedTap();
  }
}

/// #1028: Resolves a native FCM/APNs notification tap against the authenticated
/// alerts feed when the shipping server wake payload (`{ w: "1" }`) carries no
/// `alertId`:
/// - If `data['alertId']` is present in a non-null authenticated alert snapshot,
///   routes to `/alerts/:id`.
/// - Otherwise, fetches `/v1/alerts` with the stored session; if there is
///   exactly one unacknowledged alert, routes to `/alerts/:id`.
/// - If unauthenticated, errored, empty, or ambiguous (2+ unacknowledged alerts),
///   routes to `/alerts` so the parent can select the right card. An explicit
///   alert ID absent from a valid snapshot is rejected without a destination.
Future<void> handleFcmNotificationTap(
  Map<String, dynamic> data, {
  bool hasNotificationPayload = false,
  NotificationTapController? controller,
  Future<List<Alert>?> Function()? fetchAlerts,
}) async {
  final target = controller ?? notificationTapController;
  final epoch = target.epoch;
  final alertId = data['alertId']?.toString().trim();
  if (alertId != null && alertId.isNotEmpty) {
    try {
      final alerts = await (fetchAlerts ?? _defaultFetchAlertsForTap)();
      if (target.epoch != epoch) return;
      if (alerts == null) {
        target.recordAlertsFeedTap();
        return;
      }
      if (!alerts.any((alert) => alert.id == alertId)) return;
    } catch (_) {
      if (target.epoch == epoch) target.recordAlertsFeedTap();
      return;
    }
    target.recordTap(alertId);
    return;
  }
  if (!isGenericAlertWakeData(data,
      hasNotificationPayload: hasNotificationPayload)) {
    return;
  }
  try {
    final alerts = await (fetchAlerts ?? _defaultFetchAlertsForTap)();
    if (target.epoch != epoch) return;
    if (alerts != null) {
      final unacked =
          alerts.where((a) => !a.acknowledged).toList(growable: false);
      if (unacked.length == 1) {
        target.recordTap(unacked.single.id);
        return;
      }
    }
  } catch (_) {
    // Fall back to the alerts list on any network/auth error.
  }
  if (target.epoch != epoch) return;
  target.recordAlertsFeedTap();
}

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

/// #1028: Coordinates foreground FCM wakes through the exact same
/// [BackgroundAlertWake] pipeline (`toVisible` -> `LocalNotifier.show` ->
/// `writeShown` with shared [AlertPresentationClaimer]) used by the background
/// handler, while selecting a single presenter on iOS when the server already
/// sent a visible APNs alert (`fcm.ts`).
class ForegroundPushBridge {
  ForegroundPushBridge({
    required Future<WakeOutcome> Function() runWake,
    this.isApplePlatform = false,
    this.nativeForegroundPresentationEnabled = false,
    Future<void> Function(String alertId)? markAlertIdShown,
    int? Function()? readSessionGeneration,
  })  : _runWake = runWake,
        _markAlertIdShown = markAlertIdShown,
        _readSessionGeneration =
            readSessionGeneration ?? _defaultNativeSessionGeneration;

  final Future<WakeOutcome> Function() _runWake;
  final bool isApplePlatform;
  final bool nativeForegroundPresentationEnabled;
  final Future<void> Function(String alertId)? _markAlertIdShown;
  final int? Function() _readSessionGeneration;
  Future<WakeOutcome> _queue =
      Future<WakeOutcome>.value(WakeOutcome.nothingNew);

  /// Handles one foreground push event. Never throws, matching [BackgroundAlertWake.run].
  Future<WakeOutcome> handleMessage({
    bool hasNotificationPayload = false,
    Map<String, dynamic> data = const {},
  }) {
    final presentedNatively = isPresentedNativelyInForeground(
      isApplePlatform: isApplePlatform,
      nativeForegroundPresentationEnabled: nativeForegroundPresentationEnabled,
      hasNotificationPayload:
          hasNotificationPayload || isNativeGroupedWakeData(data),
    );
    final alertId =
        presentedNatively ? data['alertId']?.toString().trim() ?? '' : '';
    int? nativeGeneration;
    if (presentedNatively && alertId.isNotEmpty && _markAlertIdShown == null) {
      try {
        nativeGeneration = _readSessionGeneration();
      } catch (_) {
        nativeGeneration = null;
      }
    }
    final next = _queue.then((_) async {
      try {
        if (presentedNatively) {
          // Single presenter on iOS: APNs already shows the foreground banner & sound.
          // Record the alert id so a subsequent background wake does not duplicate it.
          if (alertId.isNotEmpty) {
            final markShown = _markAlertIdShown;
            if (markShown != null) {
              await markShown(alertId);
            } else if (!await _persistShownAlertId(
              alertId,
              nativeGeneration,
            )) {
              return WakeOutcome.superseded;
            }
          }
          return WakeOutcome.shown;
        }
        return await _runWake();
      } catch (_) {
        return WakeOutcome.failed;
      }
    });
    _queue = next;
    return next;
  }

  static Future<bool> _persistShownAlertId(
    String alertId,
    int? generation,
  ) async {
    if (generation == null ||
        await readNotificationSessionGeneration() != generation) {
      return false;
    }
    try {
      await NotificationHistory(generation: generation).record({alertId});
    } catch (_) {
      // Best-effort persistence.
    }
    return true;
  }
}

/// Wires FCM background + foreground alert delivery and native notification tap
/// routing when this build has a working Firebase configuration (#360, #1028).
///
/// Follows the #317 three-shape rule: when Firebase is absent (no
/// `google-services.json` / `GoogleService-Info.plist`, or an unsupported
/// platform), initialization fails and this returns `null` silently without
/// registering any background handler, iOS presentation options, or listeners.
Future<StreamSubscription<T>?> enablePushAlerts<T>({
  @visibleForTesting Future<void> Function()? ensureFirebaseInitialized,
  @visibleForTesting void Function()? registerBackgroundHandler,
  @visibleForTesting Future<void> Function()? configureForegroundPresentation,
  @visibleForTesting Stream<T>? foregroundMessages,
  @visibleForTesting Stream<Map<String, dynamic>>? openedMessageData,
  @visibleForTesting
  Future<Map<String, dynamic>?> Function()? readInitialMessageData,
  @visibleForTesting bool? isApplePlatform,
  @visibleForTesting bool Function(T message)? hasNotificationPayload,
  @visibleForTesting Map<String, dynamic> Function(T message)? extractData,
  @visibleForTesting Future<void> Function(String alertId)? markAlertIdShown,
  int? Function()? readSessionGeneration,
  @visibleForTesting NotificationTapController? tapController,
  @visibleForTesting Future<List<Alert>?> Function()? fetchAlertsForTap,
  @visibleForTesting Future<WakeOutcome> Function()? runWake,
}) async {
  try {
    if (ensureFirebaseInitialized != null) {
      await ensureFirebaseInitialized();
    } else if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp();
    }
  } catch (_) {
    // Absent (#317): no Firebase config or unsupported platform. Register nothing.
    return null;
  }

  if (registerBackgroundHandler != null) {
    registerBackgroundHandler();
  } else {
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
  }

  final apple =
      isApplePlatform ?? (defaultTargetPlatform == TargetPlatform.iOS);
  var nativePresentationEnabled = false;

  // #1028: On iPhone, enable native foreground presentation options so visible
  // APNs alert payloads render cleanly as a single native banner + sound.
  try {
    if (configureForegroundPresentation != null) {
      await configureForegroundPresentation();
      nativePresentationEnabled = true;
    } else if (apple) {
      await FirebaseMessaging.instance
          .setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
      nativePresentationEnabled = true;
    }
  } catch (_) {
    // Best-effort on platforms where presentation options are unsupported;
    // fall back to local presentation via onMessage.
    nativePresentationEnabled = false;
  }

  // #1028: Route taps on native APNs/FCM banners into NotificationTapController.
  // Supports both explicit `alertId` and the shipping generic wake (`{ w: "1" }`),
  // resolving a single unacknowledged alert to `/alerts/:id` or falling back to `/alerts`.
  if (openedMessageData != null) {
    openedMessageData.listen(
      (data) => unawaited(handleFcmNotificationTap(
        data,
        controller: tapController,
        fetchAlerts: fetchAlertsForTap,
      )),
    );
  } else {
    FirebaseMessaging.onMessageOpenedApp.listen(
      (msg) => unawaited(handleFcmNotificationTap(
        msg.data,
        hasNotificationPayload: msg.notification != null,
        controller: tapController,
        fetchAlerts: fetchAlertsForTap,
      )),
    );
  }
  unawaited(() async {
    try {
      if (readInitialMessageData != null) {
        final initialData = await readInitialMessageData();
        if (initialData != null) {
          await handleFcmNotificationTap(
            initialData,
            controller: tapController,
            fetchAlerts: fetchAlertsForTap,
          );
        }
      } else {
        final initialMsg = await FirebaseMessaging.instance.getInitialMessage();
        if (initialMsg != null) {
          await handleFcmNotificationTap(
            initialMsg.data,
            hasNotificationPayload: initialMsg.notification != null,
            controller: tapController,
            fetchAlerts: fetchAlertsForTap,
          );
        }
      }
    } catch (_) {}
  }());

  final bridge = ForegroundPushBridge(
    runWake: runWake ??
        () async => (await buildWake(
              presentGroupedDeliveries: !apple || !nativePresentationEnabled,
            ))
                .run(),
    isApplePlatform: apple,
    nativeForegroundPresentationEnabled: nativePresentationEnabled,
    markAlertIdShown: markAlertIdShown,
    readSessionGeneration: readSessionGeneration,
  );
  final stream =
      foregroundMessages ?? (FirebaseMessaging.onMessage as Stream<T>);
  return stream.listen((msg) {
    final hasNotif = hasNotificationPayload != null
        ? hasNotificationPayload(msg)
        : (msg is RemoteMessage && msg.notification != null);
    final data = extractData != null
        ? extractData(msg)
        : (msg is RemoteMessage ? msg.data : const <String, dynamic>{});
    if (isGenericAlertWakeData(data, hasNotificationPayload: hasNotif) ||
        (data['alertId']?.toString().trim().isNotEmpty ?? false)) {
      _foregroundAlertWakes.value++;
    }
    unawaited(
        bridge.handleMessage(hasNotificationPayload: hasNotif, data: data));
  });
}
