import 'package:intl/intl.dart';
import 'package:timezone/timezone.dart' as tz;

import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import 'after_restore_text.dart' show familyZone;

/// #1372: some days before a child without the family owner's consent is deleted. Every parent reads it, and gets an
/// email as well when they can consent.
const consentWaitCategory = 'consent_wait';

/// The child, the day and what to do, or `null` when the server's day can't be read.
String? consentWaitBody(Map<String, dynamic> params, AppLocalizations l10n, String localeName) {
  final child = params['child']?.toString().trim() ?? '';
  final at = DateTime.tryParse(params['deletedOn']?.toString() ?? '');
  if (child.isEmpty || at == null) return null;
  // The same day as in the email: the family's, with the zone named.
  final zone = familyZone(params['timeZone']);
  final locale = DateFormat.localeExists(localeName) ? localeName : 'en';
  final day = normalizeDigits(DateFormat('d MMMM y', locale).format(tz.TZDateTime.from(at, zone)));
  return l10n.alertBodyConsentWait(firstStrongIsolate(child), l10n.alertAfterRestoreTime(day, ltrIsolate(zone.name)));
}
