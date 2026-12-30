import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/reports/family_calendar.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/push/restart_alert_text.dart';

/// #1964/#1967 timezone correction: FamilyCalendar initialization first, then
/// restart-alert initialization must not reduce coverage for later calls.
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

  Family family(String zone) => Family(
        id: 'fam-1',
        name: 'Family',
        region: 'AE',
        timezone: zone,
        timezoneSource: 'parent',
      );

  test('FamilyCalendar first, then restart-alert formatting, preserves full timezone coverage', () {
    for (final entry in zones.entries) {
      final f = family(entry.key);
      expect(FamilyCalendar.nextMidnightAfter(entry.value.before, f).toUtc(),
          entry.value.midnight,
          reason: '${entry.key} initial calendar call');
    }
    for (final entry in zones.entries) {
      final text = RestartAlertText(
        model: 'Pixel 7a',
        bootedAt: entry.value.before,
        gapMinutes: 5,
        timeZone: entry.key,
      ).format(en,
          localeName: 'en', use24Hour: true, now: entry.value.midnight.add(const Duration(minutes: 5)));
      expect(text, contains('23:59'), reason: '${entry.key} restart local clock');
      expect(text, contains('yesterday'), reason: '${entry.key} restart local day');
    }
    for (final entry in zones.entries) {
      final f = family(entry.key);
      expect(FamilyCalendar.dayKeyAt(entry.value.midnight, f), '2026-12-18',
          reason: '${entry.key} calendar after restart-alert init');
      expect(FamilyCalendar.nextMidnightAfter(entry.value.before, f).toUtc(),
          entry.value.midnight,
          reason: '${entry.key} boundary after restart-alert init');
    }
  });
}
