import 'dart:ui' show Locale;

import '../../core/digits.dart';
import '../../l10n/app_localizations.dart';
import '../../providers/locale_provider.dart' show appLocaleFromName;

/// Daylight-saving rule for curated cities whose UTC offset changes seasonally.
enum TimezoneDstRule { none, eu, us, egypt }

/// Normalizes Arabic text for search only: strips Arabic marks U+064B–U+0652,
/// U+0670, and tatweel U+0640, and maps alef variants (`أ إ آ ٱ` -> `ا`),
/// alef maqsura (`ى` -> `ي`), and taa marbuta (`ة` -> `ه`).
String normalizeArabicSearch(String value) {
  final buffer = StringBuffer();
  for (final rune in value.trim().toLowerCase().runes) {
    if ((rune >= 0x064B && rune <= 0x0652) || rune == 0x0670 || rune == 0x0640) {
      continue;
    }
    switch (rune) {
      case 0x0623:
      case 0x0625:
      case 0x0622:
      case 0x0671:
        buffer.writeCharCode(0x0627);
      case 0x0649:
        buffer.writeCharCode(0x064A);
      case 0x0629:
        buffer.writeCharCode(0x0647);
      default:
        buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// R-ID-3: human-readable time zones ("Dubai (GMT+4)" / "دبي (GMT+4)")
/// instead of raw IANA ids.
class TimezoneOption {
  final String id;
  final String city;
  final String cityAr;
  final int offsetMinutes;
  final TimezoneDstRule dstRule;

  const TimezoneOption({
    required this.id,
    required this.city,
    String? cityAr,
    required this.offsetMinutes,
    this.dstRule = TimezoneDstRule.none,
  }) : cityAr = cityAr ?? city;

  /// Current UTC offset in minutes at [utcNow] (defaulting to current UTC time).
  int effectiveOffsetMinutes([DateTime? utcNow]) {
    if (dstRule == TimezoneDstRule.none) return offsetMinutes;
    final utc = (utcNow ?? DateTime.now()).toUtc();
    return _isDstActive(utc, dstRule, offsetMinutes) ? offsetMinutes + 60 : offsetMinutes;
  }

  /// Localized city name for [languageCode] across all 7 shipped locales (#1148).
  String cityFor(String languageCode) {
    final l10n = lookupAppLocalizations(appLocaleFromName(languageCode) ?? const Locale('en'));
    return _localizedCity(id, l10n) ?? (languageCode.startsWith('ar') ? cityAr : city);
  }

  /// Localized city label (`Dubai (GMT+4)`, `دبي (GMT+4)`, `Dubaï (GMT+4)`, `دبئی (GMT+4)`).
  String labelFor(String languageCode, {DateTime? nowUtc}) {
    final name = cityFor(languageCode);
    return '$name (${formatGmtOffset(effectiveOffsetMinutes(nowUtc))})';
  }

  /// English formatted label (`City (GMT+4)`).
  String get label => labelFor('en');

  bool matches(String query, {DateTime? nowUtc, String? languageCode}) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return true;
    final qAscii = normalizeDigits(trimmed).toLowerCase();
    final qAr = normalizeArabicSearch(normalizeDigits(trimmed));
    final arName = cityFor('ar');
    final activeName = languageCode != null ? cityFor(languageCode) : null;
    return city.toLowerCase().contains(qAscii) ||
        (activeName != null &&
            (activeName.toLowerCase().contains(qAscii) ||
                (qAr.isNotEmpty && normalizeArabicSearch(activeName).contains(qAr)))) ||
        (qAr.isNotEmpty && normalizeArabicSearch(arName).contains(qAr)) ||
        formatGmtOffset(effectiveOffsetMinutes(nowUtc)).toLowerCase().contains(qAscii) ||
        id.toLowerCase().contains(qAscii);
  }
}

String? _localizedCity(String id, AppLocalizations l10n) => switch (id) {
      'UTC' => l10n.tzCityUtc,
      'Asia/Dubai' => l10n.tzCityDubai,
      'Asia/Riyadh' => l10n.tzCityRiyadh,
      'Asia/Kuwait' => l10n.tzCityKuwait,
      'Asia/Qatar' => l10n.tzCityDoha,
      'Asia/Bahrain' => l10n.tzCityManama,
      'Asia/Muscat' => l10n.tzCityMuscat,
      'Asia/Amman' => l10n.tzCityAmman,
      'Africa/Cairo' => l10n.tzCityCairo,
      'Europe/London' => l10n.tzCityLondon,
      'Europe/Berlin' => l10n.tzCityBerlin,
      'Europe/Paris' => l10n.tzCityParis,
      'Europe/Istanbul' => l10n.tzCityIstanbul,
      'Asia/Karachi' => l10n.tzCityKarachi,
      'Asia/Kolkata' => l10n.tzCityMumbai,
      'Asia/Jakarta' => l10n.tzCityJakarta,
      'Asia/Kuala_Lumpur' => l10n.tzCityKualaLumpur,
      'Asia/Singapore' => l10n.tzCitySingapore,
      'Asia/Tokyo' => l10n.tzCityTokyo,
      'America/New_York' => l10n.tzCityNewYork,
      'America/Chicago' => l10n.tzCityChicago,
      'America/Los_Angeles' => l10n.tzCityLosAngeles,
      'America/Argentina/Buenos_Aires' => l10n.tzCityBuenosAires,
      _ => null,
    };

bool _isDstActive(DateTime utc, TimezoneDstRule rule, int standardOffsetMinutes) {
  final year = utc.year;
  switch (rule) {
    case TimezoneDstRule.none:
      return false;
    case TimezoneDstRule.eu:
      // EU DST: last Sunday of March 01:00 UTC to last Sunday of October 01:00 UTC.
      final start = _lastWeekdayOfMonth(year, DateTime.march, DateTime.sunday).add(const Duration(hours: 1));
      final end = _lastWeekdayOfMonth(year, DateTime.october, DateTime.sunday).add(const Duration(hours: 1));
      return !utc.isBefore(start) && utc.isBefore(end);
    case TimezoneDstRule.us:
      // US DST: second Sunday of March 02:00 standard time to first Sunday of November 01:00 standard time.
      final stdHours = standardOffsetMinutes ~/ 60;
      final start = _nthWeekdayOfMonth(year, DateTime.march, DateTime.sunday, 2)
          .add(Duration(hours: 2 - stdHours));
      final end = _nthWeekdayOfMonth(year, DateTime.november, DateTime.sunday, 1)
          .add(Duration(hours: 1 - stdHours));
      return !utc.isBefore(start) && utc.isBefore(end);
    case TimezoneDstRule.egypt:
      // Egypt DST: 00:00 EET (22:00 UTC Thu) on last Friday of April to 24:00 EEST (21:00 UTC) on last Thursday of October.
      final start = _lastWeekdayOfMonth(year, DateTime.april, DateTime.friday).subtract(const Duration(hours: 2));
      final end = _lastWeekdayOfMonth(year, DateTime.october, DateTime.thursday).add(const Duration(hours: 21));
      return !utc.isBefore(start) && utc.isBefore(end);
  }
}

DateTime _lastWeekdayOfMonth(int year, int month, int weekday) {
  final nextMonth = month == 12 ? DateTime.utc(year + 1, 1, 1) : DateTime.utc(year, month + 1, 1);
  var day = nextMonth.subtract(const Duration(days: 1));
  while (day.weekday != weekday) {
    day = day.subtract(const Duration(days: 1));
  }
  return day;
}

DateTime _nthWeekdayOfMonth(int year, int month, int weekday, int n) {
  var day = DateTime.utc(year, month, 1);
  while (day.weekday != weekday) {
    day = day.add(const Duration(days: 1));
  }
  return day.add(Duration(days: (n - 1) * 7));
}

/// Curated launch-market zones sent as IANA ids to `PATCH /v1/family/me`.
/// Localized city names for all 7 shipped languages live in `lib/l10n/app_*.arb` (`tzCity*`).
const kCuratedTimezones = <TimezoneOption>[
  TimezoneOption(id: 'UTC', city: 'UTC', offsetMinutes: 0),
  TimezoneOption(id: 'Asia/Dubai', city: 'Dubai', offsetMinutes: 240),
  TimezoneOption(id: 'Asia/Riyadh', city: 'Riyadh', offsetMinutes: 180),
  TimezoneOption(id: 'Asia/Kuwait', city: 'Kuwait', offsetMinutes: 180),
  TimezoneOption(id: 'Asia/Qatar', city: 'Doha', offsetMinutes: 180),
  TimezoneOption(id: 'Asia/Bahrain', city: 'Manama', offsetMinutes: 180),
  TimezoneOption(id: 'Asia/Muscat', city: 'Muscat', offsetMinutes: 240),
  TimezoneOption(id: 'Asia/Amman', city: 'Amman', offsetMinutes: 180),
  TimezoneOption(id: 'Africa/Cairo', city: 'Cairo', offsetMinutes: 120, dstRule: TimezoneDstRule.egypt),
  TimezoneOption(id: 'Europe/London', city: 'London', offsetMinutes: 0, dstRule: TimezoneDstRule.eu),
  TimezoneOption(id: 'Europe/Berlin', city: 'Berlin', offsetMinutes: 60, dstRule: TimezoneDstRule.eu),
  TimezoneOption(id: 'Europe/Paris', city: 'Paris', offsetMinutes: 60, dstRule: TimezoneDstRule.eu),
  TimezoneOption(id: 'Europe/Istanbul', city: 'Istanbul', offsetMinutes: 180),
  TimezoneOption(id: 'Asia/Karachi', city: 'Karachi', offsetMinutes: 300),
  TimezoneOption(id: 'Asia/Kolkata', city: 'Mumbai', offsetMinutes: 330),
  TimezoneOption(id: 'Asia/Jakarta', city: 'Jakarta', offsetMinutes: 420),
  TimezoneOption(id: 'Asia/Kuala_Lumpur', city: 'Kuala Lumpur', offsetMinutes: 480),
  TimezoneOption(id: 'Asia/Singapore', city: 'Singapore', offsetMinutes: 480),
  TimezoneOption(id: 'Asia/Tokyo', city: 'Tokyo', offsetMinutes: 540),
  TimezoneOption(id: 'America/New_York', city: 'New York', offsetMinutes: -300, dstRule: TimezoneDstRule.us),
  TimezoneOption(id: 'America/Chicago', city: 'Chicago', offsetMinutes: -360, dstRule: TimezoneDstRule.us),
  TimezoneOption(id: 'America/Los_Angeles', city: 'Los Angeles', offsetMinutes: -480, dstRule: TimezoneDstRule.us),
  TimezoneOption(id: 'America/Argentina/Buenos_Aires', city: 'Buenos Aires', offsetMinutes: -180),
];

final Map<String, TimezoneOption> _byId = {
  for (final tz in kCuratedTimezones) tz.id: tz,
};

/// Returns the curated timezone entry for [id], or `null` when [id] is outside [kCuratedTimezones].
TimezoneOption? findKnownTimezone(String id) => _byId[id.trim()];

String formatGmtOffset(int offsetMinutes) {
  if (offsetMinutes == 0) return 'GMT+0';
  final sign = offsetMinutes > 0 ? '+' : '-';
  final abs = offsetMinutes.abs();
  final hours = abs ~/ 60;
  final mins = abs % 60;
  if (mins == 0) return 'GMT$sign$hours';
  return 'GMT$sign$hours:${mins.toString().padLeft(2, '0')}';
}

/// Converts any IANA id (including server-returned values outside [kCuratedTimezones])
/// into a human-friendly label without slashes or underscores.
TimezoneOption timezoneOptionFor(String id) {
  final known = _byId[id];
  if (known != null) return known;
  final trimmed = id.trim();
  if (trimmed.isEmpty) return kCuratedTimezones.first;
  final segment = trimmed.split('/').last.replaceAll('_', ' ');
  return TimezoneOption(id: trimmed, city: segment, cityAr: segment, offsetMinutes: 0);
}

String formatTimezoneLabel(String id, {String languageCode = 'en', DateTime? nowUtc}) {
  final known = _byId[id];
  if (known != null) return known.labelFor(languageCode, nowUtc: nowUtc);
  final trimmed = id.trim();
  if (trimmed.isEmpty) return kCuratedTimezones.first.labelFor(languageCode, nowUtc: nowUtc);
  return trimmed.split('/').last.replaceAll('_', ' ');
}

/// Picks the closest curated IANA zone for [offset] (defaulting to [DateTime.now().timeZoneOffset]).
String defaultDeviceTimezone([Duration? offset, DateTime? nowUtc]) {
  final target = (offset ?? DateTime.now().timeZoneOffset).inMinutes;
  TimezoneOption? best;
  int? bestDelta;
  for (final tz in kCuratedTimezones) {
    final delta = (tz.effectiveOffsetMinutes(nowUtc) - target).abs();
    if (bestDelta == null || delta < bestDelta) {
      best = tz;
      bestDelta = delta;
      if (delta == 0 && tz.id != 'UTC') break;
    }
  }
  return (best ?? kCuratedTimezones.first).id;
}

/// Returns all options with [currentId] pinned first when set.
List<TimezoneOption> orderedTimezones(String? currentId) {
  if (currentId == null || currentId.trim().isEmpty) {
    return kCuratedTimezones;
  }
  final current = timezoneOptionFor(currentId);
  return [
    current,
    for (final tz in kCuratedTimezones)
      if (tz.id != current.id) tz,
  ];
}
