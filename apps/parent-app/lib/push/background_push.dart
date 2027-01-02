import 'dart:io' show HttpDate, HttpHeaders;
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
import '../core/phone_clock.dart';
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

  /// `/v1/alerts` answered 401. The parent sees the unread notice (osra#2088). Terminal for the read: the handler does **not**
  /// refresh the token (#360). A refresh from a background isolate would race
  /// the foreground refresh and could rotate a token under a live session; the
  /// next foreground launch refreshes normally and the alert is still there.
  unauthorized,

  /// The fetch failed (offline, 5xx, timeout, no server URL). The parent sees the
  /// unread notice; nothing is remembered, so the next wake tries again.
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

  /// The server's clock when it answered. Null when the answer doesn't say.
  final DateTime? serverNow;

  /// #2031: the server has an "Ask for help" message for this parent, but its list could not be read.
  final bool helpUnread;
  const AlertFetchOk(this.alerts, {this.serverNow, this.helpUnread = false});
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
/// 1. read `jwt` — no session, no fetch, no notification. A storage that cannot
///    be read is not "no session": [unreadNotice] is posted;
/// 2. `GET /v1/alerts?ack=false` — 401 ends the read, never refreshes. When the
///    page cannot be read, [unreadNotice] is posted within [noticeAfter]: a push
///    to a signed-in phone is never silent (osra#2088);
/// 3. [planNotifications] drops acked, duplicated and surplus rows;
/// 4. post one notification per delivery, then persist the keys.
///
/// Step 4 is after step 3 on purpose: a wake that shows nothing must not write,
/// or a failed post would silence a real alert forever.
///
/// Times (osra#2088): the notice comes at the latest 10 seconds after the push. Starting the background
/// isolate takes part of that, so the read gets 6 seconds.
const kUnreadNoticeAfter = Duration(seconds: 6);
const kUnreadRepairWithin = Duration(seconds: 14);
const kWakeRetryPauses = [
  Duration(seconds: 1),
  Duration(seconds: 2),
  Duration(seconds: 2),
];
const kWakeLevelsTimeout = Duration(seconds: 3);
const kWakeStorageTimeout = Duration(seconds: 2);
const _settingsTimeout = Duration(seconds: 1);

/// The time in the server's answer, by the server's clock.
DateTime? _serverTime(Headers headers) {
  try {
    return HttpDate.parse(headers.value(HttpHeaders.dateHeader)!);
  } catch (_) {
    return null;
  }
}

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
    this.readSignedInAt,
    this.isSessionCurrent = _sessionAlwaysCurrent,
    this.unreadNotice,
    this.lateLine,
    this.appRenewsSignIn = false,
    this.retryPauses = kWakeRetryPauses,
    this.noticeAfter = kUnreadNoticeAfter,
    this.repairWithin = kUnreadRepairWithin,
    AlertPresentationClaimer? claimer,
  }) : claimer = claimer ?? AlertPresentationClaimer.shared;

  /// Settings > Notifications: this parent's `{category: level}` map, read **from the server** on every wake
  /// (Fable review: a cached copy can be stale after a change on another phone or a screen left early, and a
  /// stale "off" would silence an alert for good). `null`, or a failed read, means every category is
  /// "alert": a wake that cannot learn the choice notifies, it never stays silent.
  final Future<WakeNotificationLevels> Function(String jwt)? readLevels;
  final Future<bool> Function() isSessionCurrent;

  /// When the parent signed in on this phone, by the server's clock. Null, or a failed read, means that every
  /// alert counts as new.
  final Future<DateTime?> Function()? readSignedInAt;

  /// The row for a push whose alerts cannot be read. Null where the system has already shown one of its own
  /// (the iPhone): then a failed read stays a single quiet attempt.
  final VisibleAlert Function({required bool sos})? unreadNotice;

  /// The sentence above a late alert's text, or null when it is on time.
  final String? Function(NotificationDelivery delivery)? lateLine;

  /// The app is open and renews an expired sign-in by itself, so a 401 is worth waiting out. False in the
  /// background, where nothing renews it.
  final bool appRenewsSignIn;

  final List<Duration> retryPauses;
  final Duration noticeAfter;
  final Duration repairWithin;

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

  Future<Object> _fetchOnce(String jwt) async {
    try {
      return await fetchAlerts(jwt);
    } catch (e) {
      return AlertFetchFailed(e.toString());
    }
  }

  /// Reads the page, and tries again for a few seconds when that can help.
  Future<({String jwt, Object page})> _read(String jwt) async {
    var token = jwt;
    var page = await _fetchOnce(token);
    if (unreadNotice == null) return (jwt: token, page: page);
    for (final pause in retryPauses) {
      final refused = page is AlertFetchUnauthorized;
      if (page is AlertFetchOk || (refused && !appRenewsSignIn)) break;
      await Future<void>.delayed(pause);
      if (!await _current()) break;
      if (refused) {
        final String? stored;
        try {
          stored = await readJwt();
        } catch (_) {
          continue;
        }
        if (stored == null || stored.isEmpty) break;
        if (stored == token) continue;
        token = stored;
      }
      page = await _fetchOnce(token);
    }
    return (jwt: token, page: page);
  }

  /// Posts the unread notice, unless the parent signed out while the read was running.
  Future<void> _postUnreadNotice(bool sos) async {
    final notice = unreadNotice;
    if (notice == null) return;
    try {
      final stored = await _storedSignIn();
      if (stored.signedOut || !await _current()) return;
      final row = notice(sos: sos);
      await notifier.show(row);
      if (!await _current()) await notifier.dismiss(row);
    } catch (_) {
      // The plugin refused; there is no other way to reach the parent from here.
    }
  }

  /// The stored sign-in. `jwt` null with `signedOut` false means that the storage could not be read.
  Future<({String? jwt, bool signedOut})> _storedSignIn() async {
    try {
      final jwt = await readJwt().timeout(kWakeStorageTimeout);
      return jwt == null || jwt.isEmpty
          ? (jwt: null, signedOut: true)
          : (jwt: jwt, signedOut: false);
    } catch (_) {
      return (jwt: null, signedOut: false);
    }
  }

  Future<void> _dismissUnreadNotices() async {
    final notice = unreadNotice;
    if (notice == null) return;
    for (final sos in [false, true]) {
      try {
        await notifier.dismiss(notice(sos: sos));
      } catch (_) {}
    }
  }

  /// [sos]: the push says it is an SOS (`s: "1"`), which picks the words of the unread notice.
  Future<WakeOutcome> run({bool sos = false}) async {
    var stored = await _storedSignIn();
    if (stored.jwt == null && !stored.signedOut && unreadNotice != null) {
      await Future<void>.delayed(const Duration(seconds: 1));
      stored = await _storedSignIn();
    }
    if (stored.signedOut) return WakeOutcome.signedOut;
    if (!await _current()) return WakeOutcome.superseded;
    final jwt = stored.jwt;
    if (jwt == null) {
      await _postUnreadNotice(sos);
      return WakeOutcome.failed;
    }

    final reading = _read(jwt);
    var announced = false;
    ({String jwt, Object page})? read;
    if (unreadNotice == null) {
      read = await reading;
    } else {
      read = await _within(reading, noticeAfter);
      if (read == null) {
        // Notice first, repair after: the parent hears the push now, and a slow answer may still bring the
        // real alert.
        await _postUnreadNotice(sos);
        announced = true;
        read = await _within(reading, repairWithin);
      }
    }
    if (!await _current()) return WakeOutcome.superseded;
    if (read == null) return WakeOutcome.failed;
    final fetched = read.page;
    if (fetched is! AlertFetchOk && !announced) await _postUnreadNotice(sos);

    final outcome = await _present(read.jwt, fetched);
    if (fetched is AlertFetchOk && fetched.helpUnread && outcome == WakeOutcome.nothingNew) {
      // This push may be the child's message, so the parent hears that something is there.
      if (!announced) await _postUnreadNotice(sos);
      return outcome;
    }
    // Only now: until the real alerts are in the shade the notice is all the parent has.
    if (outcome == WakeOutcome.shown || outcome == WakeOutcome.nothingNew) {
      await _dismissUnreadNotices();
    }
    return outcome;
  }

  static Future<T?> _within<T>(Future<T> work, Duration limit) =>
      Future.any<T?>([work, Future<T?>.delayed(limit)]);

  Future<WakeOutcome> _present(String jwt, Object fetched) async {

    final List<Alert> alerts;
    final DateTime? serverNow;
    switch (fetched) {
      case AlertFetchOk(alerts: final page, serverNow: final time):
        alerts = page;
        serverNow = time;
      case AlertFetchUnauthorized():
        return WakeOutcome.unauthorized;
      case AlertFetchFailed():
        return WakeOutcome.failed;
      case final Object other:
        throw ArgumentError('unexpected fetch result: $other');
    }

    final candidates = notificationHistoryKeys(alerts);
    final shown = await _tryReadHistory(candidates) ?? <String>{};
    DateTime? signedInAt;
    try {
      signedInAt = await readSignedInAt?.call().timeout(kWakeStorageTimeout);
    } catch (_) {
      // Unknown: a repeat is preferable to a missed alert.
    }
    NotificationPlan planFor(
            Set<String> history, WakeNotificationLevels settings) =>
        planNotifications(
          alerts: alerts,
          alreadyShown: history,
          presentGroupedDeliveries: presentGroupedDeliveries,
          signedInAt: signedInAt,
          serverNow: serverNow,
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
        // The alert is waiting for this answer, so it gets a few seconds and no more.
        wakeLevels = await reader(jwt).timeout(kWakeLevelsTimeout);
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
      var canNote = true;
      for (final delivery in claimedToShow) {
        if (!stillFresh.contains(delivery.key)) continue;
        final quiet = notificationLevelFor(levels, delivery.alert.category) ==
            NotificationLevel.quiet;
        final visible = toVisible(delivery.alert)
            .withDeliveryId(delivery.deliveryId)
            .withQuiet(quiet)
            .withFirstLine(_lateLineFor(delivery));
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
        didShow = true;
        // Noted at once: Android may stop the app before the last one is up, and all of them would ring again.
        // A note that can't be written never holds up the next alert; it is tried again at the end.
        final key = delivery.rememberKey;
        if (canNote) {
          try {
            await writeShown({key}).timeout(kWakeStorageTimeout);
            continue;
          } catch (_) {
            canNote = false;
          }
        }
        handled.add(key);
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

  /// The line is an extra: a wrong date format must never cost the parent the alert itself.
  String? _lateLineFor(NotificationDelivery delivery) {
    try {
      return lateLine?.call(delivery);
    } catch (_) {
      return null;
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

  await (await buildWake()).run(sos: isSosWakeData(message.data));
}

/// The app's settings file, or null when it can't be opened. The background wake starts with a fresh read, so one
/// failure is tried again.
Future<SharedPreferences?> _openSettings() async {
  for (var attempt = 0; attempt < 2; attempt++) {
    if (attempt > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    try {
      final prefs =
          await SharedPreferences.getInstance().timeout(_settingsTimeout);
      await prefs.reload().timeout(_settingsTimeout);
      return prefs;
    } catch (_) {
      // Tried once more, then the caller goes on without the settings.
    }
  }
  return null;
}

/// The wake for a phone whose settings file can't be opened (osra#2088). The file holds the number of the current
/// session and the parent's server, so the alert itself can't be fetched. Unless the phone is signed out, the notice
/// is posted: it says nothing about the family.
BackgroundAlertWake _wakeWithoutSettings(FlutterSecureStorage storage) {
  final l10n = lookupAppLocalizations(
      Locale(resolveAlertLanguage(null, PlatformDispatcher.instance.locale)));
  return BackgroundAlertWake(
    readJwt: () => readSessionAccessToken(storage),
    fetchAlerts: (_) async => const AlertFetchFailed('no_settings'),
    retryPauses: const [],
    unreadNotice: defaultTargetPlatform == TargetPlatform.iOS
        ? null
        : ({required bool sos}) => VisibleAlert.unread(l10n: l10n, sos: sos),
    // A session number, because the notifier would otherwise look it up in the same file.
    notifier: FlutterLocalNotifier(sessionGeneration: 0),
    readShown: (_) async => {},
    writeShown: (_) async {},
    toVisible: (alert) => VisibleAlert.from(alert, l10n: l10n, isEnglish: false),
  );
}

bool hasHelpRequests(Object? alertsPage) {
  final meta = alertsPage is Map ? alertsPage['meta'] : null;
  return meta is Map && meta['helpRequests'] == true;
}

/// #2031: "Ask for help" messages have no alert row, so a wake reads their list too. Null when it can't be read:
/// the alerts are still shown.
@visibleForTesting
Future<List<Alert>?> fetchHelpRequestDeliveries(Dio dio, String jwt) async {
  try {
    final res = await dio.get(
      '/v1/help-requests',
      options: Options(headers: {'Authorization': 'Bearer $jwt'}),
    );
    if (res.data is! Map || (res.data as Map)['items'] is! List) return null;
    return [
      for (final item in parseHelpRequests(res.data).take(20))
        helpRequestAsDelivery(item),
    ];
  } catch (_) {
    return null;
  }
}

/// The real seams, in one place so [firebaseMessagingBackgroundHandler] stays a
/// three-line entry point and a test can build the same object.
Future<BackgroundAlertWake> buildWake({
  bool appRenewsSignIn = false,
  bool? presentGroupedDeliveries,
  HttpClientAdapter? httpClientAdapter,
  Future<int?> Function()? readSessionGeneration,
}) async {
  const storage = FlutterSecureStorage();
  final prefs = await _openSettings();
  if (prefs == null) return _wakeWithoutSettings(storage);
  final sessionGeneration = await readPersistedSessionGeneration(
    read: readSessionGeneration,
  );
  final history = NotificationHistory(generation: sessionGeneration);

  final base = resolveBackgroundBaseUrl(prefs.getString(kServerUrlKey));
  final language = resolveAlertLanguage(
      prefs.getString(kAppLocaleKey), PlatformDispatcher.instance.locale);
  final l10n = lookupAppLocalizations(Locale(language));
  final use24Hour = savedPhoneUses24Hour(prefs);
  final dio = base == null ? null : createParentDio(base);
  dio?.options
    ?..connectTimeout = const Duration(seconds: 10)
    ..receiveTimeout = const Duration(seconds: 15);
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
    // The iPhone shows its own banner for every push, with the same words.
    unreadNotice: defaultTargetPlatform == TargetPlatform.iOS
        ? null
        : ({required bool sos}) => VisibleAlert.unread(l10n: l10n, sos: sos),
    lateLine: (delivery) => lateAlertLine(delivery, l10n: l10n, use24Hour: use24Hour),
    appRenewsSignIn: appRenewsSignIn,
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
    readSignedInAt: () => readSessionSignedInAt(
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
        // Only when the server says there is one: otherwise a wake stays one request.
        final help = hasHelpRequests(res.data)
            ? await fetchHelpRequestDeliveries(dio, jwt)
            : const <Alert>[];
        return AlertFetchOk(
          [...AlertsPage.fromJson(res.data).items, ...?help],
          serverNow: _serverTime(res.headers),
          helpUnread: help == null,
        );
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
        VisibleAlert.from(alert, l10n: l10n, isEnglish: language == 'en', use24Hour: use24Hour),
  );
}
