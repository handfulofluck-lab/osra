import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/reports/family_calendar.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/push/restart_alert_text.dart';

/// #1964/#1967 timezone correction: restart-alert initialization first, then
/// FamilyCalendar must still resolve every selectable IANA zone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppLocalizations en;

  setUpAll(() async {
    await initializeDateFormatting('en');
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  final zones = <String, ({DateTime before, DateTime midnight})>{
    'Asia/Kuwait': (
      before: DateTime.utc(2026, 12, 17, 20, 59, 59),
      midnight: DateTime.utc(2026, 12, 17, 21),
    ),
    'Asia/Bahrain': (
      before: DateTime.utc(2026, 12, 17, 20, 59, 59),
      midnight: DateTime.utc(2026, 12, 17, 21),
    ),
    'Asia/Muscat': (
      before: DateTime.utc(2026, 12, 17, 19, 59, 59),
      midnight: DateTime.utc(2026, 12, 17, 20),
    ),
    'Asia/Kuala_Lumpur': (
      before: DateTime.utc(2026, 12, 17, 15, 59, 59),
      midnight: DateTime.utc(2026, 12, 17, 16),
    ),
  };

  Family family(String zone, {String source = 'parent'}) => Family(
        id: 'fam-1',
        name: 'Family',
        region: 'AE',
        timezone: zone,
        timezoneSource: source,
      );

  String restartText(String zone, DateTime before, DateTime midnight) {
    final text = RestartAlertText(
      model: 'Pixel 7a',
      bootedAt: before,
      gapMinutes: 5,
      timeZone: zone,
    );
    return text.format(en, localeName: 'en', use24Hour: true, now: midnight.add(const Duration(minutes: 5)));
  }

  test('restart-alert formatting first, then FamilyCalendar resolves the four selectable zones', () {
    for (final entry in zones.entries) {
      final text = restartText(entry.key, entry.value.before, entry.value.midnight);
      expect(text, contains('23:59'), reason: '${entry.key} local clock');
      expect(text, contains('yesterday'), reason: '${entry.key} local day rollover');
    }
    for (final entry in zones.entries) {
      final f = family(entry.key);
      expect(FamilyCalendar.dayKeyAt(entry.value.before, f), '2026-12-17',
          reason: '${entry.key} day before local midnight');
      expect(FamilyCalendar.nextMidnightAfter(entry.value.before, f).toUtc(),
          entry.value.midnight,
          reason: '${entry.key} next local midnight');
      expect(
          FamilyCalendar.dayKeyAt(
              entry.value.midnight.subtract(const Duration(seconds: 1)), f),
          '2026-12-17',
          reason: '${entry.key} one second before local midnight');
      expect(FamilyCalendar.dayKeyAt(entry.value.midnight, f), '2026-12-18',
          reason: '${entry.key} local day at midnight');
    }
  });

  test('default timezoneSource uses UTC even when timezone names another zone', () {
    final f = family('Asia/Kuala_Lumpur', source: 'default');
    final before = DateTime.utc(2026, 12, 17, 23, 59, 59);
    expect(FamilyCalendar.dayKeyAt(before, f), '2026-12-17');
    expect(FamilyCalendar.nextMidnightAfter(before, f).toUtc(),
        DateTime.utc(2026, 12, 18));
    expect(FamilyCalendar.dayKeyAt(DateTime.utc(2026, 12, 18), f), '2026-12-18');
  });
}
