import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// ADR-0098: on a phone where Android greyed the battery setting out, a parent opens it with the parent PIN. Every parent
/// is told, and reads when Device admin is on again.
void main() {
  final arrived = DateTime.utc(2026, 12, 27, 9, 0);

  Alert alert(String type, [Map<String, dynamic> more = const {}]) => Alert(
        id: 'a-1',
        childId: 'child-1',
        severity: 'warning',
        category: 'tamper',
        title: 'title from the server',
        body: 'body from the server',
        acknowledged: false,
        createdAt: arrived,
        metadata: {'type': type, ...more},
      );

  const codes = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];
  Iterable<String> inEveryLanguage(String Function(AppLocalizations l10n, String code) text) =>
      codes.map((code) => text(lookupAppLocalizations(Locale(code)), code));

  test('the alert has its own title and sentence in all 7 languages', () {
    final opened = alert('battery_setting_opened', {'bodyKey': 'alertBodyBatterySettingOpened'});
    final titles = inEveryLanguage((l10n, code) =>
        l10n.alertTitleFor('tamper', opened.title, isEnglish: code == 'en', tamperType: 'battery_setting_opened')).toSet();
    final bodies = inEveryLanguage((l10n, code) => formatGeneralAlertBody(opened, l10n: l10n, localeName: code)).toSet();
    expect(titles, hasLength(7));
    expect(bodies, hasLength(7));
    expect(titles, contains("OSRA's battery setting was opened"));
    expect(bodies, isNot(contains('body from the server')));
  });

  // Mutant: ignore `adminOnAgainAt` -> the parent goes on reading that the protection is off.
  test('it says when Device admin is on again', () {
    final before = alert('battery_setting_opened');
    final after = alert('battery_setting_opened', {'adminOnAgainAt': '2026-12-27T09:01:00.000Z'});
    for (final code in codes) {
      final l10n = lookupAppLocalizations(Locale(code));
      expect(formatGeneralAlertBody(before, l10n: l10n, localeName: code), l10n.alertBodyBatterySettingOpened, reason: code);
      expect(formatGeneralAlertBody(after, l10n: l10n, localeName: code), l10n.alertBodyBatterySettingOpenedAdminOn, reason: code);
      expect(l10n.alertBodyBatterySettingOpenedAdminOn, isNot(l10n.alertBodyBatterySettingOpened), reason: code);
    }
  });

  // Mutant: show the time of arrival -> a phone that was offline makes it look as if it happened later.
  test('it shows when the PIN was used, not when the alert arrived', () {
    expect(alertHappenedAt(alert('battery_setting_opened', {'openedAt': '2026-12-27T06:30:00.000Z'})), DateTime.utc(2026, 12, 27, 6, 30));
    expect(alertHappenedAt(alert('battery_setting_opened')), arrived);
    expect(alertHappenedAt(alert('battery_setting_opened', {'openedAt': 'not a time'})), arrived);
    expect(alertHappenedAt(alert('parent_pin_set', {'openedAt': '2026-12-27T06:30:00.000Z'})), arrived);
  });

  // Mutant: say it for every phone -> a parent looks for "Finish setup" on a phone that doesn't have it.
  test('the lost battery setting names "Finish setup" only for a phone that has it', () {
    for (final code in codes) {
      final l10n = lookupAppLocalizations(Locale(code));
      String body(Map<String, dynamic> more) =>
          formatGeneralAlertBody(alert('battery_exemption_lost', more), l10n: l10n, localeName: code);
      expect(body({'finishSetup': 'true'}), l10n.alertBodyBatteryExemptionLostSteps, reason: code);
      expect(body({}), l10n.alertBodyBatteryExemptionLost, reason: code);
      expect(body({'finishSetup': 'yes'}), l10n.alertBodyBatteryExemptionLost, reason: code);
      expect(l10n.alertBodyBatteryExemptionLostSteps, isNot(l10n.alertBodyBatteryExemptionLost), reason: code);
    }
  });
}
