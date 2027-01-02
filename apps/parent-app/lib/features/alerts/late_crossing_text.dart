import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;
import '../../widgets/time_entry.dart' show phoneClockLabel;

DateTime? _lateEventTime(Alert alert, {required bool requireBodyKey}) {
  final key = alert.metadata['bodyKey'];
  final String? raw;
  if (alert.category == 'geofence') {
    if (key != 'alertBodyGeofenceEnter' && key != 'alertBodyGeofenceExit') {
      return null;
    }
    raw = alert.metadata['crossedAt']?.toString();
  } else if (alert.category == 'helpline_visit') {
    if (requireBodyKey &&
        key != 'alertBodyHelplineVisit' &&
        key != 'alertBodyHelplineVisitNoName') {
      return null;
    }
    raw = alert.metadata['happenedAt']?.toString();
  } else if (alert.category == 'install_request') {
    if (requireBodyKey &&
        key != 'alertBodyAppInstalled' &&
        key != 'alertBodyInstallNoName') {
      return null;
    }
    raw = alert.metadata['happenedAt']?.toString();
  } else {
    return null;
  }
  return DateTime.tryParse(raw ?? '')?.toLocal();
}

/// The localized sentence telling when a delayed event happened ("This was at 14:05." /
/// "This was on 27 Dec at 23:50."), or null when the alert arrived on time or carries no
/// server-computed event timestamp (#2325, #2687 follow-up).
String? lateEventSentence(BuildContext context, Alert alert, {DateTime? now}) {
  final at = _lateEventTime(alert, requireBodyKey: false);
  if (at == null) return null;
  return _formatLateEventSentence(context, at, now: now);
}

String _formatLateEventSentence(
  BuildContext context,
  DateTime at, {
  DateTime? now,
}) {
  final l10n = context.l10n;
  final today = (now ?? DateTime.now()).toLocal();
  final time = phoneClockLabel(context, at);
  if (at.year == today.year && at.month == today.month && at.day == today.day) {
    return l10n.alertCrossingWasAt(time);
  }
  final localeName = context.localeName;
  final rtl = isRtlLanguageCode(localeName);
  final pattern =
      '${rtl ? 'd MMMM' : 'd MMM'}${at.year == today.year ? '' : ' y'}';
  final locale =
      DateFormat.localeExists(localeName) ? localeName : (rtl ? 'ar' : 'en');
  return l10n.alertCrossingWasOn(
    normalizeDigits(DateFormat(pattern, locale).format(at)),
    time,
  );
}

/// [body] of a delayed alert (geofence crossing, help-service visit, or newly installed app),
/// with the time it happened when the notice came late (#2325, #2687 follow-up).
///
/// The server sends `crossedAt` (geofence) or `happenedAt` (help service / new app, > 1 h late)
/// only then: the phone had no connection and sent the report afterwards.
String withCrossingTime(
  BuildContext context,
  Alert alert,
  String body, {
  DateTime? now,
}) {
  // The server's own English sentence already says how long ago it was.
  if (body.isEmpty || body == alert.body) return body;
  final at = _lateEventTime(alert, requireBodyKey: true);
  if (at == null) return body;
  return '$body ${_formatLateEventSentence(context, at, now: now)}';
}
