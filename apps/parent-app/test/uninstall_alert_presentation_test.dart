import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1305 Item 23 (Batch B4): prompt critical device-unreachable / uninstall-risk alert presentation
/// on Parent app (Android + iOS), using Claude's wording ruling (7318672427).
///
/// Mutants covered:
/// - M-P1: omitting `'app_uninstalled'` in `l10n.alertTitleFor` falls back to generic tamper title
///         ("Protection tampered with") instead of "OSRA may have been uninstalled".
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
        title: 'OSRA may have been uninstalled',
        body:
            "OSRA can no longer reach $childName's $model. The app may have been uninstalled or reset, or its protection removed. Check the device.",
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

  test('EN & AR alert titles match Claude 7318672427 ruling byte for byte', () {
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

    expect(enTitle, 'OSRA may have been uninstalled');
    expect(enTitle, isNot(en.alertTitleTamper));
    expect(enTitle, isNot('OSRA was uninstalled'));
    expect(arTitle, 'ربما أُزيل تطبيق OSRA');
    expect(arTitle, isNot(ar.alertTitleTamper));
  });

  test('formatGeneralAlertBody localizes alertBodyAppUninstalled in EN & AR with zero English leak in AR', () {
    final alert = makeAlert();
    final enBody = formatGeneralAlertBody(alert, l10n: en, localeName: 'en');
    final arBody = formatGeneralAlertBody(alert, l10n: ar, localeName: 'ar');

    expect(enBody, contains('OSRA can no longer reach'));
    expect(enBody, contains('The app may have been uninstalled or reset, or its protection removed. Check the device.'));
    expect(enBody, isNot(contains('OSRA was uninstalled')));
    expect(enBody, contains('Lina'));
    expect(enBody, contains('Redmi Note 13'));

    expect(arBody, contains('تعذّر على OSRA الوصول إلى جهاز'));
    expect(arBody, contains('ربما أُزيل التطبيق أو أُعيد ضبطه أو أُزيلت الحماية. تحقّق من الجهاز.'));
    expect(arBody, isNot(contains('OSRA can no longer reach')));
    expect(arBody, contains('Lina'));
    expect(arBody, contains('Redmi Note 13'));
  });

  test('VisibleAlert.from renders explicit critical title and body on parent lock screen in EN & AR', () {
    final alert = makeAlert();
    final enVisible = VisibleAlert.from(alert, l10n: en, isEnglish: true);
    final arVisible = VisibleAlert.from(alert, l10n: ar, isEnglish: false);

    expect(enVisible.title, 'OSRA may have been uninstalled');
    expect(enVisible.body, contains('OSRA can no longer reach'));
    expect(enVisible.body, contains('Lina'));
    expect(enVisible.body, contains('Redmi Note 13'));

    expect(arVisible.title, 'ربما أُزيل تطبيق OSRA');
    expect(arVisible.body, isNot(ar.alertPushBodyGeneric));
    expect(arVisible.body, isNot(contains('OSRA can no longer reach')));
    expect(arVisible.body, contains('Redmi Note 13'));
  });

  test('protection removal uses the approved title and body in each locale', () {
    // Mutant: omitting the precursor type mapping makes the title generic or leaks the English body.
    final alert = Alert(
      id: 'precursor-1',
      childId: 'child-1',
      deviceId: 'dev-1',
      category: 'tamper',
      severity: 'critical',
      title: 'English title fallback',
      body: 'English body fallback',
      metadata: {
        'type': 'protection_removed_for_uninstall',
        'titleKey': 'alertTitleProtectionRemovedForUninstall',
        'bodyKey': 'alertBodyProtectionRemovedForUninstall',
      },
      createdAt: DateTime.utc(2026, 12, 1),
      acknowledged: false,
    );
    const enTitle = 'OSRA protection turned off';
    const enBody = "The parent PIN was used to turn off OSRA's protection on your child's device, "
        "so the app can now be uninstalled. If you or another parent didn't do this, check the device.";
    const arTitle = 'أُوقفت حماية OSRA';
    const arBody = 'استُخدم رمز PIN للوالدين لإيقاف حماية OSRA على جهاز طفلك، ويمكن الآن إلغاء تثبيت التطبيق. '
        'إن لم يكن ذلك منك أو من وليّ أمر آخر، فتحقّق من الجهاز.';

    expect(formatGeneralAlertBody(alert, l10n: en, localeName: 'en'), enBody);
    expect(formatGeneralAlertBody(alert, l10n: ar, localeName: 'ar'), arBody);
    final enVisible = VisibleAlert.from(alert, l10n: en, isEnglish: true);
    final arVisible = VisibleAlert.from(alert, l10n: ar, isEnglish: false);
    expect(enVisible.title, enTitle);
    expect(enVisible.body, enBody);
    expect(arVisible.title, arTitle);
    expect(arVisible.body, arBody);
  });
}
