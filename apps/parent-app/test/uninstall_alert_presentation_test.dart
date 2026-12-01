import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1305 Item 23 (Batch B3): explicit uninstall alert presentation on Parent app (Android + iOS).
///
/// Mutants covered:
/// - M-P1: omitting `'app_uninstalled'` in `l10n.alertTitleFor` falls back to generic tamper title
///         ("Protection tampered with") instead of "OSRA was uninstalled".
/// - M-P2: omitting `'alertBodyAppUninstalled'` in `formatGeneralAlertBody` leaks English body on
///         Arabic screens or drops bidi isolation around childName/model.
/// - M-P3: omitting `app_uninstalled` handling in `VisibleAlert.from` shows generic "Open OSRA to
///         review" on the lock screen instead of explicitly stating OSRA was uninstalled.
void main() {
  final en = AppLocalizationsEn();
  final ar = AppLocalizationsAr();

  Alert makeUninstallAlert({String childName = 'Lina', String model = 'Redmi Note 13'}) => Alert(
        id: 'alert-u-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'tamper',
        title: 'OSRA was uninstalled',
        body: "OSRA was uninstalled from $childName's $model.",
        metadata: {
          'type': 'app_uninstalled',
          'signal': 'push_unregistered',
          'model': model,
          'bodyKey': 'alertBodyAppUninstalled',
          'bodyParams': {'childName': childName, 'model': model},
        },
        createdAt: DateTime.utc(2026, 12, 1, 8, 0),
        acknowledged: false,
      );

  test('EN & AR alert titles explicitly state OSRA was uninstalled (not generic tamper)', () {
    final alert = makeUninstallAlert();
    final enTitle = en.alertTitleFor(
      alert.category,
      alert.title,
      isEnglish: true,
      tamperType: alert.metadata['type']?.toString(),
    );
    final arTitle = ar.alertTitleFor(
      alert.category,
      alert.title,
      isEnglish: false,
      tamperType: alert.metadata['type']?.toString(),
    );

    expect(enTitle, 'OSRA was uninstalled');
    expect(enTitle, isNot(en.alertTitleTamper));
    expect(arTitle, isNot(ar.alertTitleTamper));
    expect(arTitle, isNot(contains('OSRA')));
  });

  test('formatGeneralAlertBody localizes alertBodyAppUninstalled in EN & AR with zero English leak in AR', () {
    final alert = makeUninstallAlert();
    final enBody = formatGeneralAlertBody(alert, l10n: en, localeName: 'en');
    final arBody = formatGeneralAlertBody(alert, l10n: ar, localeName: 'ar');

    expect(enBody, contains('OSRA was uninstalled'));
    expect(enBody, contains('Lina'));
    expect(enBody, contains('Redmi Note 13'));

    expect(arBody, isNotEmpty);
    expect(arBody, isNot(contains('OSRA was uninstalled')));
    expect(arBody, contains('Lina'));
    expect(arBody, contains('Redmi Note 13'));
  });

  test('VisibleAlert.from renders explicit uninstall title and body on parent lock screen in EN & AR', () {
    final alert = makeUninstallAlert();
    final enVisible = VisibleAlert.from(alert, l10n: en, isEnglish: true);
    final arVisible = VisibleAlert.from(alert, l10n: ar, isEnglish: false);

    expect(enVisible.title, 'OSRA was uninstalled');
    expect(enVisible.body, contains('OSRA was uninstalled'));
    expect(enVisible.body, contains('Lina'));
    expect(enVisible.body, contains('Redmi Note 13'));

    expect(arVisible.title, isNot(ar.alertTitleTamper));
    expect(arVisible.body, isNot(ar.alertPushBodyGeneric));
    expect(arVisible.body, isNot(contains('OSRA was uninstalled')));
    expect(arVisible.body, contains('Redmi Note 13'));
  });
}
