import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../core/phone_clock.dart';
import '../../core/timezone_data.dart';
import '../../l10n/l10n.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;

/// Once after a restore from a backup, every parent gets an email and this alert with the same words.
const afterRestoreCategory = 'after_restore';

/// What may be missing and what to look at, or `null` when the server's times can't be read.
String? afterRestoreBody(Map<String, dynamic> params, AppLocalizations l10n, String localeName, {required bool use24Hour}) {
  final from = DateTime.tryParse(params['from']?.toString() ?? '');
  final to = DateTime.tryParse(params['to']?.toString() ?? '');
  if (from == null || to == null) return null;
  // Both parents read the same times, and the same as in the email: the family's, with the zone named.
  // Only 12 or 24 hours follows this parent's own phone (#1613).
  final zone = familyZone(params['timeZone']);
  String when(DateTime at) => l10n.alertAfterRestoreTime(_dateAndClock(tz.TZDateTime.from(at, zone), localeName, use24Hour), ltrIsolate(zone.name));
  return [
    l10n.alertBodyAfterRestoreCheckSettings(when(from), when(to)),
    l10n.alertAfterRestoreRules,
    if (params['notifications'] != false) l10n.alertAfterRestoreNotifications,
    if (params['datesOfBirth'] != false) l10n.alertAfterRestoreBirthDates,
    l10n.alertAfterRestoreDevices,
  ].join('\n\n');
}

/// The family's time zone as the server sends it, or UTC.
tz.Location familyZone(Object? name) {
  ensureTimeZoneDatabaseInitialized();
  try {
    return tz.getLocation(name.toString());
  } on tz.LocationNotFoundException {
    return tz.getLocation('UTC');
  }
}

String _dateAndClock(tz.TZDateTime at, String localeName, bool use24Hour) {
  // The Arabic sentence says "day" before each time, so the name of the day has to follow.
  final pattern = localeName.startsWith('ar') ? 'EEEE d MMMM y' : (isRtlLanguageCode(localeName) ? 'd MMMM y' : 'd MMM y');
  final locale = DateFormat.localeExists(localeName) ? localeName : 'en';
  // In Arabic the word "at", as in the email: a comma would cut the sentence in two.
  final between = localeName.startsWith('ar') ? ' في' : (isRtlLanguageCode(localeName) ? '،' : ',');
  final clock = phoneClockText(at, localeName: localeName, use24Hour: use24Hour);
  return '${normalizeDigits(DateFormat(pattern, locale).format(at))}$between $clock';
}
