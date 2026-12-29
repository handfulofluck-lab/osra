import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart'
    show
        Listenable,
        TargetPlatform,
        ValueNotifier,
        defaultTargetPlatform,
        visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../api/models.dart';
import '../providers/locale_provider.dart' show kAppLocaleKey;
import 'alert_notification.dart';
import 'background_push.dart';
import 'local_notifier.dart';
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

/// Server FCM/APNs payloads are unbound until the server adds a session-bound
/// routing contract. Open normally and refresh independently; never navigate.
void recordFcmNotificationTap(
  Map<String, dynamic> data, [
  NotificationTapController? controller,
  bool hasNotificationPayload = false,
]) {
  (controller ?? notificationTapController).recordUnboundTap();
}

Future<void> handleFcmNotificationTap(
  Map<String, dynamic> data, {
  bool hasNotificationPayload = false,
  NotificationTapController? controller,
  Future<List<Alert>?> Function()? fetchAlerts,
}) async {
  (controller ?? notificationTapController).recordUnboundTap();
}

/// #1028: Coordinates foreground FCM wakes through the exact same
/// [BackgroundAlertWake] pipeline (`toVisible` -> `LocalNotifier.show` ->
/// `writeShown` with shared [AlertPresentationClaimer]) used by the background
/// handler, while selecting a single presenter on iOS when the server already
/// sent a visible APNs alert (`fcm.ts`).
class ForegroundPushBridge {
  ForegroundPushBridge({
    required Future<WakeOutcome> Function() runWake,
    Future<WakeOutcome> Function()? runSosWake,
    this.isApplePlatform = false,
    this.nativeForegroundPresentationEnabled = false,
    Future<void> Function(String alertId)? markAlertIdShown,
    int? Function()? readSessionGeneration,
  })  : _runWake = runWake,
        _runSosWake = runSosWake ?? runWake,
        _markAlertIdShown = markAlertIdShown,
        _readSessionGeneration =
            readSessionGeneration ?? _defaultNativeSessionGeneration;

  final Future<WakeOutcome> Function() _runWake;
  final Future<WakeOutcome> Function() _runSosWake;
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
        return await (isSosWakeData(data) ? _runSosWake() : _runWake());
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

Future<void> _showAccountMessage(String title, String body) async {
  final prefs = await SharedPreferences.getInstance();
  // The language names the notification channel; the text itself is finished.
  final language = resolveAlertLanguage(
      prefs.getString(kAppLocaleKey), PlatformDispatcher.instance.locale);
  await FlutterLocalNotifier()
      .showAccountMessage(title, body, localeCode: language);
}

/// The title and text of an account message (#2397), or null for every push about alerts: those carry `w` or an
/// alert id, and their words are never finished text.
({String title, String body})? accountTextOf(RemoteMessage message) {
  final title = message.notification?.title;
  final body = message.notification?.body;
  if (title == null || body == null || message.data.isNotEmpty) return null;
  return (title: title, body: body);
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
  @visibleForTesting
  Future<void> Function(String title, String body)? showAccountMessage,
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

  // Native APNs/FCM taps are unbound: they refresh account data without adding
  // an alert destination. Only app-posted local notifications may route.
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

  Future<WakeOutcome> wake({bool sos = false}) async => (await buildWake(
        presentGroupedDeliveries: !apple || !nativePresentationEnabled,
        appRenewsSignIn: true,
      ))
          .run(sos: sos);
  final bridge = ForegroundPushBridge(
    runWake: runWake ?? wake,
    runSosWake: runWake ?? () => wake(sos: true),
    isApplePlatform: apple,
    nativeForegroundPresentationEnabled: nativePresentationEnabled,
    markAlertIdShown: markAlertIdShown,
    readSessionGeneration: readSessionGeneration,
  );
  final stream =
      foregroundMessages ?? (FirebaseMessaging.onMessage as Stream<T>);
  final showText = showAccountMessage ?? _showAccountMessage;
  return stream.listen((msg) {
    // #2397: a finished text from the server, not a wake. iOS shows it over the open app; Android doesn't, so
    // the app does. There is no alert behind it to read.
    final text = msg is RemoteMessage ? accountTextOf(msg) : null;
    if (text != null) {
      if (!apple || !nativePresentationEnabled) {
        unawaited(showText(text.title, text.body).catchError((_) {}));
      }
      return;
    }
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
