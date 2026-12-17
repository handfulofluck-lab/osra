import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../api/models.dart';

/// Family-local calendar helpers for the Reports refresh clock (#1964).
///
/// Mirrors the server's `familyUsageCalendar` rule: a family whose timezone is
/// still the default is treated as UTC; otherwise the family's IANA zone from
/// `/v1/family/me` decides the local day and the next local midnight. No
/// handset clock or offset is used, and DST transitions follow the zone rules.
class FamilyCalendar {
  FamilyCalendar._();

  static bool _timeZonesInitialized = false;

  static tz.Location? _location(Family? family) {
    if (family == null) return null;
    final source = (family.timezoneSource ?? '').trim();
    final rawZone =
        source == 'default' ? 'UTC' : (family.timezone ?? '').trim();
    final zone = rawZone.isEmpty ? 'UTC' : rawZone;
    if (!_timeZonesInitialized) {
      tz_data.initializeTimeZones();
      _timeZonesInitialized = true;
    }
    try {
      return tz.getLocation(zone);
    } catch (_) {
      return null;
    }
  }

  static String calendarKey(Family? family) =>
      '${family?.timezoneSource ?? ''}|${family?.timezone ?? ''}';

  /// `YYYY-MM-DD` of [instant] in the family calendar (UTC fallback).
  static String dayKeyAt(DateTime instant, Family? family) {
    final location = _location(family);
    final utc = instant.toUtc();
    final local = location == null ? utc : tz.TZDateTime.from(utc, location);
    return '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
  }

  /// UTC instant of the family-local midnight after [instant].
  static DateTime nextMidnightAfter(DateTime instant, Family? family) {
    final location = _location(family);
    final utc = instant.toUtc();
    if (location == null) {
      return DateTime.utc(utc.year, utc.month, utc.day + 1);
    }
    final local = tz.TZDateTime.from(utc, location);
    return tz.TZDateTime(location, local.year, local.month, local.day + 1)
        .toUtc();
  }
}
