import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;
import '../../widgets/time_entry.dart' show phoneClockLabel;

/// [body] of an arrival or departure, with the time it happened when the notice came late (#2325).
///
/// The server sends `crossedAt` only then: the phone had no connection and sent its positions afterwards.
String withCrossingTime(BuildContext context, Alert alert, String body, {DateTime? now}) {
  final key = alert.metadata['bodyKey'];
  if (alert.category != 'geofence' || (key != 'alertBodyGeofenceEnter' && key != 'alertBodyGeofenceExit')) return body;
  // The server's own English sentence already says how long ago it was.
  if (body.isEmpty || body == alert.body) return body;
  final at = DateTime.tryParse(alert.metadata['crossedAt']?.toString() ?? '')?.toLocal();
  if (at == null) return body;
  final l10n = context.l10n;
  final today = (now ?? DateTime.now()).toLocal();
  final time = phoneClockLabel(context, at);
  if (at.year == today.year && at.month == today.month && at.day == today.day) {
    return '$body ${l10n.alertCrossingWasAt(time)}';
  }
  final localeName = context.localeName;
  final rtl = isRtlLanguageCode(localeName);
  final pattern = '${rtl ? 'd MMMM' : 'd MMM'}${at.year == today.year ? '' : ' y'}';
  final locale = DateFormat.localeExists(localeName) ? localeName : (rtl ? 'ar' : 'en');
  return '$body ${l10n.alertCrossingWasOn(normalizeDigits(DateFormat(pattern, locale).format(at)), time)}';
}
