import 'dart:async';
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../api/models.dart';
import '../features/alerts/alert_detail_screen.dart'
    show formatAppUninstalledBody;
import '../features/alerts/alerts_screen.dart'
    show formatAlertDetailTime;
import '../features/alerts/app_alert_presentation.dart' show isAccessRequestAlert;
import '../l10n/l10n.dart';
import '../providers/help_requests_provider.dart' show kHelpRequestCategory;
import '../providers/locale_provider.dart' show appLocaleFromName;
import 'alert_notification.dart';
import 'notification_tap.dart';
import 'restart_alert_text.dart';
import 'sos_fix_text.dart';
import 'sos_pressed_text.dart';

/// The visible half of an alert: what the parent reads on the lock screen.
///
/// Deliberately generic (#360 decision 3): the notification says an alert
/// exists and which *kind* it is, never the child's content. The server writes
/// its own titles in English — `YouTube video flagged: <video title>`,
/// `Social concern in <app>` — so showing `alert.title` verbatim would leak a
/// search query or a video title onto a locked screen, in English, to an Arabic
/// family (#395 review).
///
/// **The one exception is an SOS with a fix (#672)**: "Location from 3 min ago. Tap to see it on the map."
/// — from the app's own strings, because a parent who gets an SOS needs to know a place exists and the push
/// payload carries no text by #410. **No coordinates on a lock screen** (#672 UI/UX review): the numbers are
/// in the alert's detail, one tap away, where the parent opened it deliberately. [now] is a parameter so the
/// age is testable, and it rounds up — a fix is never presented as fresher than it is.
///
/// Every SOS starts with "SOS pressed at 14:05.": a repeat can arrive hours later and must not look like a
/// new SOS (#2027).
@immutable
class VisibleAlert {
  final String alertId;
  final String? deliveryId;
  final String title;
  final String body;

  /// Settings > Notifications "Silent": posted with no sound and no banner (Android low-importance
  /// channel, iOS passive interruption level), so it waits in the notification list.
  final bool quiet;

  /// Locale code used to localize Android notification channel names/descriptions (#1148).
  final String? localeCode;

  const VisibleAlert({
    required this.alertId,
    this.deliveryId,
    required this.title,
    required this.body,
    this.quiet = false,
    this.localeCode,
  });

  VisibleAlert withDeliveryId(String? id) => id == deliveryId
      ? this
      : VisibleAlert(
          alertId: alertId,
          deliveryId: id,
          title: title,
          body: body,
          quiet: quiet,
          localeCode: localeCode,
        );

  static const _unreadId = 'osra-unread';
  static const _unreadSosId = 'osra-unread-sos';

  /// This row announces a push whose alerts the phone could not read, so it belongs to no alert.
  bool get isUnreadNotice => alertId == _unreadId || alertId == _unreadSosId;

  /// osra#2088: the row a push gets when the phone cannot read the alerts behind it. The words are the
  /// ones the iPhone's own banner uses, or the SOS sentence when the push says it is an SOS; neither names
  /// a child. The SOS has a row of its own, so a later push can neither replace it nor repeat its words.
  factory VisibleAlert.unread({
    required AppLocalizations l10n,
    required bool sos,
  }) =>
      VisibleAlert(
        alertId: sos ? _unreadSosId : _unreadId,
        title: sos ? l10n.alertTitleSos : l10n.alertPushTitleGeneric,
        body: sos ? l10n.alertBodySos : l10n.alertPushBodyGeneric,
        localeCode: l10n.localeName,
      );

  /// The same row with [line] above its text.
  VisibleAlert withFirstLine(String? line) => line == null
      ? this
      : VisibleAlert(
          alertId: alertId,
          deliveryId: deliveryId,
          title: title,
          body: '$line\n$body',
          quiet: quiet,
          localeCode: localeCode,
        );

  VisibleAlert withQuiet(bool value) => value == quiet
      ? this
      : VisibleAlert(
          alertId: alertId,
          deliveryId: deliveryId,
          title: title,
          body: body,
          quiet: value,
          localeCode: localeCode,
        );

  /// The one shape every producer uses, from one [Alert].
  ///
  /// The background isolate has no `BuildContext`, so the caller resolves the
  /// parent's stored locale and passes the matching [l10n] in. The title is the
  /// app's own translated **category** title ([alertTitleFor]), never the
  /// server's text, and the body is one generic sentence: the details are one
  /// tap away in the app, where the content is already behind the parent's PIN.
  /// [use24Hour] is the phone's clock as the app last saw it ([savedPhoneUses24Hour]).
  factory VisibleAlert.from(Alert alert,
      {required AppLocalizations l10n,
      required bool isEnglish,
      bool use24Hour = true,
      DateTime? now}) {
    // #2031: that a child wrote, never who else can read it or what it says.
    if (alert.category == kHelpRequestCategory) {
      return VisibleAlert(
        alertId: alert.id,
        title: l10n.helpRequestPushTitle,
        body: l10n.helpRequestPushBody,
        localeCode: l10n.localeName,
      );
    }
    final fix = alert.category == 'sos' ? alert.location : null;
    // #672 UI/UX review: the lock screen says a location exists and how old it is — **no coordinates**.
    // #889 UI/UX & Arabic Bureau: a warning restart notification uses the localized restart sentence
    // (which carries only device model + time/gap, never the server's English).
    String body;
    if (fix != null) {
      body = SosFixText.of(alert, fix, now ?? DateTime.now())
          .notificationBody(l10n);
    } else if (alert.category == 'device_restarted') {
      body = RestartAlertText.tryFormat(
            alert,
            l10n: l10n,
            localeName: l10n.localeName,
            use24Hour: use24Hour,
            now: now,
          ) ??
          l10n.alertPushBodyGeneric;
    } else if (alert.category == 'tamper' &&
        alert.metadata['type'] == 'app_uninstalled') {
      body = formatAppUninstalledBody(alert, l10n: l10n) ??
          l10n.alertPushBodyGeneric;
    } else if (alert.category == 'tamper' &&
        alert.metadata['type'] == 'protection_removed_for_uninstall') {
      body = l10n.alertBodyProtectionRemovedForUninstall;
    } else if (alert.category == 'update_declined' &&
        alert.metadata['type'] == 'update_blocked') {
      body = l10n.blockedUpdateBody(
        alert.metadata['reason'],
        targetBuild: alert.metadata['targetBuild'],
      );
    } else {
      body = l10n.alertPushBodyGeneric;
    }
    try {
      final pressed = sosPressedBanner(alert, l10n: l10n, use24Hour: use24Hour, now: now);
      if (pressed != null) body = '$pressed $body';
    } catch (_) {
      // An SOS without its time is better than no SOS: dates need locale data that may not be loaded.
    }
    final title = alert.requestedScreenTimeMinutes != null
        ? l10n.alertTitleTimeRequest
        : l10n.alertTitleFor(
            alert.category,
            alert.title,
            isEnglish: isEnglish,
            tamperType: alert.metadata['type']?.toString(),
            childName: (alert.metadata['bodyParams'] as Map?)?['childName']
                ?.toString(),
          );
    return VisibleAlert(
      alertId: alert.id,
      title: title,
      body: body,
      localeCode: l10n.localeName,
    );
  }
}

/// How old an alert is before its notification says when it happened.
const kLateAlertAfter = Duration(minutes: 10);

/// osra#2088: when a notification comes late, the sentence that says when the alert was recorded, the same one
/// the opened alert shows. Null for a prompt alert, for an SOS (it has its own time rules) and for a restart,
/// whose text already carries its time.
String? lateAlertLine(
  NotificationDelivery delivery, {
  required AppLocalizations l10n,
  bool use24Hour = true,
  DateTime? now,
}) {
  final alert = delivery.alert;
  final at = delivery.createdAt ?? alert.createdAt;
  if (at == null ||
      alert.category == 'sos' ||
      alert.category == 'device_restarted') {
    return null;
  }
  final reference = now ?? DateTime.now();
  if (reference.difference(at) <= kLateAlertAfter) return null;
  final when = formatAlertDetailTime(
    at,
    l10n: l10n,
    localeName: l10n.localeName,
    use24Hour: use24Hour,
    now: reference,
  );
  return isAccessRequestAlert(alert) || alert.requestedScreenTimeMinutes != null
      ? l10n.alertDetailSent(when)
      : l10n.alertDetailRecorded(when);
}

/// Posts a notification. A seam, so the wake's decisions are testable without a
/// platform channel and so a build without the plugin reports nothing.
abstract class LocalNotifier {
  Future<void> show(VisibleAlert alert);
  Future<void> dismiss(VisibleAlert alert) async {}
}

/// Nothing is shown. Used where the plugin cannot post (a unit test, a target
/// with no notification support) so [planNotifications] can still be exercised.
class UnavailableNotifier implements LocalNotifier {
  const UnavailableNotifier();

  @override
  Future<void> show(VisibleAlert alert) async {}

  @override
  Future<void> dismiss(VisibleAlert alert) async {}
}

/// `flutter_local_notifications`, one channel for alerts.
///
/// A stable notification id per delivery ([_idFor]) matters: a redelivered wake
/// replaces the existing notification instead of stacking a second copy, so the
/// duplicate rule in `planNotifications` is not the only thing standing between
/// the parent and a wall of identical rows.
class FlutterLocalNotifier implements LocalNotifier {
  FlutterLocalNotifier({
    FlutterLocalNotificationsPlugin? plugin,
    int? sessionGeneration,
  })  : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
        _sessionGeneration = sessionGeneration;

  final int? _sessionGeneration;

  static const channelId = 'osra_alerts';

  /// Settings > Notifications "Silent": a separate low-importance channel (no sound, no heads-up), because
  /// Android fixes a channel's importance when it is created.
  static const quietChannelId = 'osra_alerts_quiet';

  static Future<void> cancelAll() =>
      FlutterLocalNotificationsPlugin().cancelAll();

  /// Takes down the notices for alerts the phone could not read (osra#2088), once the open app has read them.
  static Future<void> dismissUnreadNotices({
    FlutterLocalNotificationsPlugin? plugin,
  }) async {
    final p = plugin ?? FlutterLocalNotificationsPlugin();
    for (final id in [VisibleAlert._unreadId, VisibleAlert._unreadSosId]) {
      try {
        await p.cancel(id: _idFor(id));
      } catch (_) {
        // No plugin in this build or test: there is no notice either.
      }
    }
  }

  static AppLocalizations _l10nFor(String? localeCode) =>
      lookupAppLocalizations(
          appLocaleFromName(localeCode) ?? const Locale('en'));

  static String channelNameFor(String? localeCode) =>
      _l10nFor(localeCode).notificationChannelAlertsName;
  static String channelDescriptionFor(String? localeCode) =>
      _l10nFor(localeCode).notificationChannelAlertsDesc;
  static String quietChannelNameFor(String? localeCode) =>
      _l10nFor(localeCode).notificationChannelQuietName;
  static String quietChannelDescriptionFor(String? localeCode) =>
      _l10nFor(localeCode).notificationChannelQuietDesc;

  /// Builds localized Android/iOS notification channel details for [alert] (#1148).
  static NotificationDetails notificationDetailsFor(VisibleAlert alert) {
    final l10n = _l10nFor(alert.localeCode);
    if (alert.quiet) {
      return NotificationDetails(
        android: AndroidNotificationDetails(
          quietChannelId,
          l10n.notificationChannelQuietName,
          channelDescription: l10n.notificationChannelQuietDesc,
          styleInformation: BigTextStyleInformation(alert.body),
          importance: Importance.low,
          priority: Priority.low,
          playSound: false,
          enableVibration: false,
          visibility: NotificationVisibility.private,
        ),
        iOS: _quietIosDetails,
      );
    }
    return NotificationDetails(
      android: AndroidNotificationDetails(
        channelId,
        l10n.notificationChannelAlertsName,
        channelDescription: l10n.notificationChannelAlertsDesc,
        importance: Importance.high,
        priority: Priority.high,
        // No content on a locked screen: the alert title can name a category,
        // and the OS draws that even when the device is locked (#395 review).
        visibility: NotificationVisibility.private,
        // The text can be two sentences or two lines; without this Android cuts it after the first.
        styleInformation: BigTextStyleInformation(alert.body),
      ),
      iOS: _alertIosDetails,
    );
  }

  final FlutterLocalNotificationsPlugin _plugin;
  bool _ready = false;

  Future<void> _ensureInitialised() async {
    if (_ready) return;
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(
          // The token registration already asked for permission (#360, #391).
          // Asking again here would be a second prompt from a background
          // isolate, where no UI exists to answer it.
          requestAlertPermission: false,
          requestBadgePermission: false,
          requestSoundPermission: false,
        ),
      ),
      onDidReceiveNotificationResponse: (response) {
        unawaited(notificationTapController.recordLocalTap(response.payload));
      },
    );
    _ready = true;
  }

  /// #972: wires foreground/warm notification taps and captures a cold-start launch tap
  /// so GoRouter opens `/alerts/:id` once authentication finishes.
  static Future<void> registerTapHandlers({
    FlutterLocalNotificationsPlugin? plugin,
    NotificationTapController? controller,
  }) async {
    final p = plugin ?? FlutterLocalNotificationsPlugin();
    final tapController = controller ?? notificationTapController;
    final epoch = tapController.epoch;
    try {
      await p.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: DarwinInitializationSettings(
            requestAlertPermission: false,
            requestBadgePermission: false,
            requestSoundPermission: false,
          ),
        ),
        onDidReceiveNotificationResponse: (response) {
          unawaited(tapController.recordLocalTap(response.payload));
        },
      );
      final launch = await p.getNotificationAppLaunchDetails();
      if (tapController.epoch == epoch &&
          launch != null &&
          launch.didNotificationLaunchApp) {
        await tapController
            .recordLocalTap(launch.notificationResponse?.payload);
      }
    } catch (_) {
      // Headless test environments or unsupported desktop platforms have no plugin channel.
    }
  }

  @override
  Future<void> show(VisibleAlert alert) async {
    await _ensureInitialised();
    final generation =
        _sessionGeneration ?? await readNotificationSessionGeneration() ?? 0;
    await _plugin.show(
      id: _idFor(pushNotificationKey(alert.alertId, alert.deliveryId)),
      title: alert.title,
      body: alert.body,
      notificationDetails: notificationDetailsFor(alert),
      // An unread notice belongs to no alert: tapping it opens the app, which reads the list.
      payload: alert.isUnreadNotice
          ? null
          : 'v1:$generation:${alert.alertId}',
    );
  }

  /// A finished text from the server about the account itself (#2397): it belongs to no alert, so a tap only opens
  /// the app. One id, so a later one takes the place of the one before.
  Future<void> showAccountMessage(
    String title,
    String body, {
    String? localeCode,
  }) async {
    await _ensureInitialised();
    await _plugin.show(
      id: _idFor('osra-account'),
      title: title,
      body: body,
      notificationDetails: notificationDetailsFor(
        VisibleAlert(
          alertId: 'osra-account',
          title: title,
          body: body,
          localeCode: localeCode,
        ),
      ),
    );
  }

  @override
  Future<void> dismiss(VisibleAlert alert) async {
    await _plugin.cancel(
      id: _idFor(pushNotificationKey(alert.alertId, alert.deliveryId)),
    );
  }

  static const _quietIosDetails = DarwinNotificationDetails(
    presentAlert: false,
    presentBanner: false,
    presentList: true,
    presentSound: false,
    interruptionLevel: InterruptionLevel.passive,
  );

  static const _alertIosDetails = DarwinNotificationDetails(
    presentAlert: true,
    presentBanner: true,
    presentList: true,
    presentSound: true,
  );

  /// A stable 31-bit platform id from the delivery key.
  static int _idFor(String key) {
    var hash = 0;
    for (final unit in key.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return hash;
  }
}
