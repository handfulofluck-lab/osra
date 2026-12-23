import 'dart:ui' show DartPluginRegistrant, PlatformDispatcher, Locale;

import 'package:dio/dio.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, visibleForTesting;
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/client_identity.dart';
import '../api/models.dart';
import '../api/session_token_store.dart';
import '../core/date_formatting.dart';
import '../l10n/l10n.dart';
import '../providers/help_requests_provider.dart'
    show helpRequestAsDelivery, parseHelpRequests;
import '../providers/locale_provider.dart'
    show appLocaleFromName, kAppLocaleKey;
import '../providers/notification_levels_provider.dart'
    show
        NotificationLevel,
        WakeNotificationLevels,
        notificationLevelFor,
        parseWakeNotificationLevels;
import '../providers/server_provider.dart'
    show effectiveServerUrl, kDefaultServerUrl, kServerUrlKey;
import 'alert_notification.dart';
import 'local_notifier.dart';
import 'notification_history.dart';

/// What a wake did. Every path returns one; none throws, because a background
/// isolate that throws is a wake the OS may stop scheduling.
enum WakeOutcome {
  /// No `jwt` stored: the parent is signed out, so nothing is shown and nothing
  /// is fetched.
  signedOut,

  /// The persisted session generation changed while this wake was in flight.
  superseded,

  /// `/v1/alerts` answered 401. Deliberately terminal: the handler does **not**
  /// refresh the token (#360). A refresh from a background isolate would race
  /// the foreground refresh and could rotate a token under a live session; the
  /// next foreground launch refreshes normally and the alert is still there.
  unauthorized,

  /// The fetch failed (offline, 5xx, timeout, no server URL). Nothing is shown,
  /// nothing is remembered, so the next wake tries again.
  failed,

  /// The page held nothing the parent has not already seen.
  nothingNew,

  /// Notifications were posted.
  shown,
}

/// The result of reading the alert page: a value, not an exception, because the
/// three outcomes mean genuinely different things to the parent.
@immutable
class AlertFetchOk {
  final List<Alert> alerts;
  const AlertFetchOk(this.alerts);
}

@immutable
class AlertFetchUnauthorized {
  const AlertFetchUnauthorized();
}

@immutable
class AlertFetchFailed {
  final String reason;
  const AlertFetchFailed(this.reason);
}

/// #1028: Coordinates in-flight notification claims across concurrent background
/// and foreground wake handlers so two handlers overlapping at `readShown()`
/// never present the same delivery twice, while releasing the claim on failure so
/// a failed post can still retry.
class AlertPresentationClaimer {
  AlertPresentationClaimer();

  /// Shared process-wide claimer used by default when neither handler injects one.
  static final AlertPresentationClaimer shared = AlertPresentationClaimer();

  final Set<String> _inFlight = <String>{};

  /// Atomically claims [alertId] for presentation; returns false if another
  /// handler already holds the claim.
  bool tryClaim(String alertId) => _inFlight.add(alertId);

  /// Releases a previously claimed [alertId] (called after persistence succeeds
  /// or immediately when presentation fails so retries are not blocked).
  void release(String alertId) => _inFlight.remove(alertId);

  /// Releases every id in [alertIds].
  void releaseAll(Iterable<String> alertIds) {
    for (final id in alertIds) {
      _inFlight.remove(id);
    }
  }
}

/// One background wake: read the session, read the alerts, show what is new.
///
/// Plan (§5 of the #360 decision):
/// 1. read `jwt` — no session, no fetch, no notification;
/// 2. `GET /v1/alerts?ack=false` — 401 ends the wake, never refreshes;
/// 3. [planNotifications] drops acked, duplicated and surplus rows;
/// 4. post one notification per delivery, then persist the keys.
///
/// Step 4 is after step 3 on purpose: a wake that shows nothing must not write,
/// or a failed post would silence a real alert forever.
Future<bool> _sessionAlwaysCurrent() async => true;

class BackgroundAlertWake {
  BackgroundAlertWake({
    required this.readJwt,
    required this.fetchAlerts,
    required this.notifier,
    required this.readShown,
    required this.writeShown,
    required this.toVisible,
    this.presentGroupedDeliveries = true,
    this.readLevels,
    this.isSessionCurrent = _sessionAlwaysCurrent,
    AlertPresentationClaimer? claimer,
  }) : claimer = claimer ?? AlertPresentationClaimer.shared;

  /// Settings > Notifications: this parent's `{category: level}` map, read **from the server** on every wake
  /// (Fable review: a cached copy can be stale after a change on another phone or a screen left early, and a
  /// stale "off" would silence an alert for good). `null`, or a failed read, means every category is
  /// "alert": a wake that cannot learn the choice notifies, it never stays silent.
  final Future<WakeNotificationLevels> Function(String jwt)? readLevels;
  final Future<bool> Function() isSessionCurrent;

  final Future<String?> Function() readJwt;
  final Future<Object> Function(String jwt) fetchAlerts;
  final LocalNotifier notifier;
  final Future<Set<String>> Function(Set<String> candidates) readShown;

  /// Adds presentation keys without replacing earlier history.
  final Future<void> Function(Set<String> keys) writeShown;
  final AlertPresentationClaimer claimer;
  final bool presentGroupedDeliveries;

  /// How an alert becomes a lock-screen row. A seam because the language comes
  /// from the parent's stored choice, resolved outside this class (#395 review).
  final VisibleAlert Function(Alert alert) toVisible;

  Future<bool> _current() async {
    try {
      return await isSessionCurrent();
    } catch (_) {
      return false;
    }
  }

  Future<WakeOutcome> run() async {
    String? jwt;
    try {
      jwt = await readJwt();
    } catch (_) {
      jwt = null;
    }
    if (jwt == null || jwt.isEmpty) return WakeOutcome.signedOut;
    if (!await _current()) return WakeOutcome.superseded;

    final Object fetched;
    try {
      fetched = await fetchAlerts(jwt);
    } catch (e) {
      return WakeOutcome.failed;
    }
    if (!await _current()) return WakeOutcome.superseded;

    final List<Alert> alerts;
    switch (fetched) {
      case AlertFetchOk(alerts: final page):
        alerts = page;
      case AlertFetchUnauthorized():
        return WakeOutcome.unauthorized;
      case AlertFetchFailed():
        return WakeOutcome.failed;
      case final Object other:
        throw ArgumentError('unexpected fetch result: $other');
    }

    final candidates = notificationHistoryKeys(alerts);
    final shown = await _tryReadHistory(candidates) ?? <String>{};
    NotificationPlan planFor(
            Set<String> history, WakeNotificationLevels settings) =>
        planNotifications(
          alerts: alerts,
          alreadyShown: history,
          presentGroupedDeliveries: presentGroupedDeliveries,
          inAppOnly: (delivery) =>
              notificationLevelFor(settings.levels, delivery.alert.category) ==
                  NotificationLevel.appOnly ||
              settings.decidedInAppOnly(
                  delivery.alert.category, delivery.createdAt),
        );

    // Avoid a settings request for an empty or already handled page.
    final initial = planFor(shown, WakeNotificationLevels.none);
    if (initial.isEmpty) return WakeOutcome.nothingNew;

    WakeNotificationLevels wakeLevels = WakeNotificationLevels.none;
    final reader = readLevels;
    if (reader != null) {
      try {
        wakeLevels = await reader(jwt);
      } catch (_) {
        wakeLevels = WakeNotificationLevels.none;
      }
    }
    if (!await _current()) return WakeOutcome.superseded;
    final levels = wakeLevels.levels;

    final plan = reader == null ? initial : planFor(shown, wakeLevels);

    // A surplus or app-only entry may be another presenter's pending post.
    // Claim it by delivery key before writing any sequence progress for it.
    final owned = plan.fresh
        .where((delivery) => claimer.tryClaim(delivery.key))
        .toList(growable: false);
    if (owned.isEmpty) return WakeOutcome.nothingNew;
    final claimedIds = owned.map((delivery) => delivery.key).toSet();
    final presented = <VisibleAlert>[];
    Future<void> dismissPresented() async {
      for (final visible in presented) {
        await notifier.dismiss(visible);
      }
    }

    try {
      final claimedToShow =
          plan.toShow.where((delivery) => claimedIds.contains(delivery.key));
      final toShowKeys = plan.toShow.map((delivery) => delivery.key).toSet();
      final handled = {
        for (final delivery in owned)
          if (!toShowKeys.contains(delivery.key)) delivery.rememberKey,
      };
      // A wake that was reading settings while another presenter posted may
      // acquire the claim after that presenter has released it. Check only the
      // current page again so a stale plan cannot post that delivery twice.
      final latest = await _tryReadHistory(candidates) ?? shown;
      if (!await _current()) return WakeOutcome.superseded;
      final stillFresh = planFor(latest, wakeLevels)
          .toShow
          .map((delivery) => delivery.key)
          .toSet();
      var didShow = false;
      for (final delivery in claimedToShow) {
        if (!stillFresh.contains(delivery.key)) continue;
        final quiet = notificationLevelFor(levels, delivery.alert.category) ==
            NotificationLevel.quiet;
        final visible = toVisible(delivery.alert)
            .withDeliveryId(delivery.deliveryId)
            .withQuiet(quiet);
        if (!await _current()) {
          await dismissPresented();
          return WakeOutcome.superseded;
        }
        await notifier.show(visible);
        presented.add(visible);
        if (!await _current()) {
          await dismissPresented();
          return WakeOutcome.superseded;
        }
        handled.add(delivery.rememberKey);
        didShow = true;
      }
      if (!await _current()) {
        await dismissPresented();
        return WakeOutcome.superseded;
      }
      if (handled.isNotEmpty) await writeShown(handled);
      if (!await _current()) {
        await dismissPresented();
        return WakeOutcome.superseded;
      }
      return didShow ? WakeOutcome.shown : WakeOutcome.nothingNew;
    } catch (_) {
      // A post failed. Releasing claims allows the next wake to retry.
      return WakeOutcome.failed;
    } finally {
      claimer.releaseAll(claimedIds);
    }
  }

  Future<Set<String>?> _tryReadHistory(Set<String> candidates) async {
    try {
      return await readShown(candidates);
    } catch (_) {
      // Notification history is best effort. A repeat is preferable to a missed alert.
      return null;
    }
  }
}

/// Which language a lock-screen row speaks (#395 review, #1148 7-locale rollout).
///
/// The parent's stored choice wins when it is one of the seven shipped locales;
/// `system` or an unknown value follows the device when supported, and falls
/// back to English otherwise so an unsupported locale never breaks rendering.
String resolveAlertLanguage(String? stored, Locale deviceLocale) {
  final storedLocale = appLocaleFromName(stored);
  if (storedLocale != null) return storedLocale.languageCode;
  final deviceSupported = appLocaleFromName(deviceLocale.languageCode);
  return deviceSupported?.languageCode ?? 'en';
}

/// The base URL a wake talks to (#395 review).
///
/// The parent types their server at first launch and it is persisted under
/// [kServerUrlKey]; `kDefaultServerUrl` is blank on purpose. A wake that used
/// only the compile-time define therefore had no base URL on every tester
/// build, and every wake returned `failed`. Persisted first, then the define,
/// and `null` when neither is usable — which the fetcher turns into a failure
/// **without making a request**. osra-security#8 F3: a build with the server built in uses it, whatever was
/// persisted ([effectiveServerUrl]).
String? resolveBackgroundBaseUrl(String? persisted,
    {String builtIn = kDefaultServerUrl}) {
  final url = effectiveServerUrl(saved: persisted, builtIn: builtIn);
  return url.isEmpty ? null : url;
}

Future<int?> readPersistedSessionGeneration({
  Future<int?> Function()? read,
}) =>
    readNotificationSessionGeneration(readCommitted: read);

Future<bool> isPersistedSessionGenerationCurrent(
  int captured, {
  Future<int?> Function()? read,
}) async {
  final current = await readPersistedSessionGeneration(read: read);
  return current != null && current == captured;
}

/// The FCM background entry point (#360). Must be a top-level function with
/// `@pragma('vm:entry-point')`, or the release build tree-shakes it and wakes
/// stop arriving in production while working perfectly in debug.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await configureDateFormatting();
  WidgetsFlutterBinding.ensureInitialized();
  // Before any plugin is touched: the background isolate starts with no plugin
  // registrations, so secure storage and shared preferences would both fail.
  DartPluginRegistrant.ensureInitialized();

  // iOS already presents the native banner for a grouped push. The generic
  // background callback is only needed for locally presented alerts.
  if (defaultTargetPlatform == TargetPlatform.iOS &&
      isNativeGroupedWakeData(message.data)) return;

  await (await buildWake()).run();
}

bool hasHelpRequests(Object? alertsPage) {
  final meta = alertsPage is Map ? alertsPage['meta'] : null;
  return meta is Map && meta['helpRequests'] == true;
}

/// #2031: "Ask for help" messages have no alert row, so a wake reads their list too. Whatever goes wrong here,
/// the alerts are still shown.
@visibleForTesting
Future<List<Alert>> fetchHelpRequestDeliveries(Dio dio, String jwt) async {
  try {
    final res = await dio.get(
      '/v1/help-requests',
      options: Options(headers: {'Authorization': 'Bearer $jwt'}),
    );
    return [
      for (final item in parseHelpRequests(res.data).take(20))
        helpRequestAsDelivery(item),
    ];
  } catch (_) {
    return const [];
  }
}

/// The real seams, in one place so [firebaseMessagingBackgroundHandler] stays a
/// three-line entry point and a test can build the same object.
Future<BackgroundAlertWake> buildWake({
  bool? presentGroupedDeliveries,
  HttpClientAdapter? httpClientAdapter,
  Future<int?> Function()? readSessionGeneration,
}) async {
  const storage = FlutterSecureStorage();
  final prefs = await SharedPreferences.getInstance();
  final sessionGeneration = await readPersistedSessionGeneration(
    read: readSessionGeneration,
  );
  final history = NotificationHistory(generation: sessionGeneration);

  final base = resolveBackgroundBaseUrl(prefs.getString(kServerUrlKey));
  final language = resolveAlertLanguage(
      prefs.getString(kAppLocaleKey), PlatformDispatcher.instance.locale);
  final l10n = lookupAppLocalizations(Locale(language));
  final dio = base == null ? null : createParentDio(base);
  if (dio != null && httpClientAdapter != null) {
    dio.httpClientAdapter = httpClientAdapter;
  }

  return BackgroundAlertWake(
    isSessionCurrent: () async =>
        sessionGeneration != null &&
        await isPersistedSessionGenerationCurrent(
          sessionGeneration,
          read: readSessionGeneration,
        ),
    presentGroupedDeliveries: presentGroupedDeliveries ??
        (defaultTargetPlatform != TargetPlatform.iOS),
    readLevels: (jwt) async {
      if (dio == null) return WakeNotificationLevels.none;
      try {
        final res = await dio.get(
          '/v1/me/notification-levels',
          options: Options(headers: {'Authorization': 'Bearer $jwt'}),
        );
        return parseWakeNotificationLevels(res.data);
      } catch (_) {
        return WakeNotificationLevels.none;
      }
    },
    readJwt: () => readSessionAccessToken(
      storage,
      expectedGeneration: sessionGeneration,
    ),
    fetchAlerts: (jwt) async {
      // No server to ask: fail without a request, so the reason is visible in
      // the outcome rather than as a DNS error.
      if (dio == null) return const AlertFetchFailed('no_server');
      try {
        final res = await dio.get(
          '/v1/alerts',
          queryParameters: {'ack': 'false', 'limit': 20},
          options: Options(headers: {'Authorization': 'Bearer $jwt'}),
        );
        return AlertFetchOk([
          ...AlertsPage.fromJson(res.data).items,
          // Only when the server says there is one: otherwise a wake stays one request.
          if (hasHelpRequests(res.data)) ...await fetchHelpRequestDeliveries(dio, jwt),
        ]);
      } on DioException catch (e) {
        if (e.response?.statusCode == 401)
          return const AlertFetchUnauthorized();
        return AlertFetchFailed(e.type.name);
      } catch (e) {
        return AlertFetchFailed(e.toString());
      }
    },
    notifier: FlutterLocalNotifier(sessionGeneration: sessionGeneration),
    readShown: history.read,
    writeShown: history.record,
    toVisible: (alert) =>
        VisibleAlert.from(alert, l10n: l10n, isEnglish: language == 'en'),
  );
}
