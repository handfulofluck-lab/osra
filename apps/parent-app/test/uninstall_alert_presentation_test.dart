import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1305 Item 23 (Batch B4): prompt critical device-unreachable / uninstall-risk alert presentation
/// on Parent app (Android + iOS), using honest observed-state wording (Codex 7315246535).
///
/// Mutants covered:
/// - M-P1: omitting `'app_uninstalled'` in `l10n.alertTitleFor` falls back to generic tamper title
///         ("Protection tampered with") instead of "OSRA can no longer reach device".
/// - M-P2: omitting `'alertBodyAppUninstalled'` in `formatGeneralAlertBody` leaks English body on
///         Arabic screens or drops bidi isolation around childName/model.
/// - M-P3: omitting `app_uninstalled` handling in `VisibleAlert.from` shows generic "Open OSRA to
///         review" on the lock screen instead of the explicit critical alert title & body.
void main() {
  final en = AppLocalizationsEn();
  final ar = AppLocalizationsAr();

  Alert makeAlert({String childName = 'Lina', String model = 'Redmi Note 13'}) => Alert(
        id: 'alert-u-1',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'critical',
        category: 'tamper',
        title: 'OSRA can no longer reach device',
        body:
            "OSRA can no longer reach $childName's $model. Protection may have been removed, or the app may have been reset or uninstalled. Check the device.",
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

  test('EN & AR alert titles name the observed unreachable state honestly (not generic tamper)', () {
    final alert = makeAlert();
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

    expect(enTitle, 'OSRA can no longer reach device');
    expect(enTitle, isNot(en.alertTitleTamper));
    expect(enTitle, isNot('OSRA was uninstalled'));
    expect(arTitle, isNot(ar.alertTitleTamper));
    expect(arTitle, contains('OSRA'));
  });

  test('formatGeneralAlertBody localizes alertBodyAppUninstalled in EN & AR with zero English leak in AR', () {
    final alert = makeAlert();
    final enBody = formatGeneralAlertBody(alert, l10n: en, localeName: 'en');
    final arBody = formatGeneralAlertBody(alert, l10n: ar, localeName: 'ar');

    expect(enBody, contains('OSRA can no longer reach'));
    expect(enBody, contains('may have been reset or uninstalled'));
    expect(enBody, isNot(contains('OSRA was uninstalled')));
    expect(enBody, contains('Lina'));
    expect(enBody, contains('Redmi Note 13'));

    expect(arBody, isNotEmpty);
    expect(arBody, isNot(contains('OSRA can no longer reach')));
    expect(arBody, contains('Lina'));
    expect(arBody, contains('Redmi Note 13'));
  });

  test('VisibleAlert.from renders explicit critical title and body on parent lock screen in EN & AR', () {
    final alert = makeAlert();
    final enVisible = VisibleAlert.from(alert, l10n: en, isEnglish: true);
    final arVisible = VisibleAlert.from(alert, l10n: ar, isEnglish: false);

    expect(enVisible.title, 'OSRA can no longer reach device');
    expect(enVisible.body, contains('OSRA can no longer reach'));
    expect(enVisible.body, contains('Lina'));
    expect(enVisible.body, contains('Redmi Note 13'));

    expect(arVisible.title, isNot(ar.alertTitleTamper));
    expect(arVisible.body, isNot(ar.alertPushBodyGeneric));
    expect(arVisible.body, isNot(contains('OSRA can no longer reach')));
    expect(arVisible.body, contains('Redmi Note 13'));
  });
}
