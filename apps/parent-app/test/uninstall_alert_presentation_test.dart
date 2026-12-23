import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1305 Item 23 (Batch B4): prompt critical device-unreachable / uninstall-risk alert presentation
/// on Parent app (Android + iOS). Wording is the settled osra-security#213 text (Claude lead
/// 7986473843, owner confirmation 7987995695): "OSRA Kids may have been removed" /
/// "Check OSRA Kids on {childName}'s {model}. Protection may have stopped. Open the app on that
/// device to check."; Arabic applied verbatim from the Arabic Bureau text in the same comment.
///
/// Mutants covered:
/// - M-P1: omitting `'app_uninstalled'` in `l10n.alertTitleFor` falls back to generic tamper title
///         ("Protection tampered with") instead of "OSRA Kids may have been removed".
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
        title: 'OSRA Kids may have been removed',
        body: "Check OSRA Kids on $childName's $model. Protection may have stopped. "
            'Open the app on that device to check.',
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

  test('EN & AR alert titles match the settled osra-security#213 wording byte for byte', () {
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

    expect(enTitle, 'OSRA Kids may have been removed');
    expect(enTitle, isNot(en.alertTitleTamper));
    expect(arTitle, 'ربما أُزيل تطبيق أسرة للأطفال');
    expect(arTitle, isNot(ar.alertTitleTamper));
  });

  test('formatGeneralAlertBody localizes alertBodyAppUninstalled in EN & AR with zero English leak in AR', () {
    final alert = makeAlert();
    final enBody = formatGeneralAlertBody(alert, l10n: en, localeName: 'en');
    final arBody = formatGeneralAlertBody(alert, l10n: ar, localeName: 'ar');

    expect(enBody, contains('Check OSRA Kids on'));
    expect(enBody, contains('Protection may have stopped. Open the app on that device to check.'));
    expect(enBody, contains('Lina'));
    expect(enBody, contains('Redmi Note 13'));

    expect(arBody, contains('تحقّق من تطبيق أسرة للأطفال على جهاز'));
    expect(arBody, contains('ربما توقفت الحماية. افتح التطبيق على ذلك الجهاز للتأكد.'));
    expect(arBody, isNot(contains('OSRA Kids')));
    expect(arBody, isNot(contains('Protection may have stopped')));
    expect(arBody, contains('Lina'));
    expect(arBody, contains('Redmi Note 13'));
  });

  test('VisibleAlert.from renders explicit critical title and body on parent lock screen in EN & AR', () {
    final alert = makeAlert();
    final enVisible = VisibleAlert.from(alert, l10n: en, isEnglish: true);
    final arVisible = VisibleAlert.from(alert, l10n: ar, isEnglish: false);

    expect(enVisible.title, 'OSRA Kids may have been removed');
    expect(enVisible.body, contains('Check OSRA Kids on'));
    expect(enVisible.body, contains('Lina'));
    expect(enVisible.body, contains('Redmi Note 13'));

    expect(arVisible.title, 'ربما أُزيل تطبيق أسرة للأطفال');
    expect(arVisible.body, isNot(ar.alertPushBodyGeneric));
    expect(arVisible.body, isNot(contains('OSRA Kids')));
    expect(arVisible.body, contains('ربما توقفت الحماية.'));
    expect(arVisible.body, contains('Redmi Note 13'));
  });

  test('French settlement and every shipped locale keep both placeholders for alertBodyAppUninstalled', () async {
    final fr = await AppLocalizations.delegate.load(const Locale('fr'));
    expect(fr.alertTitleAppUninstalled, 'OSRA Kids a peut-être été supprimé');
    expect(
      fr.alertBodyAppUninstalled('Lina', 'Redmi Note 13'),
      'Vérifiez OSRA Kids sur l’appareil Redmi Note 13 de Lina. '
      'La protection s’est peut-être arrêtée. Ouvrez l’application sur cet appareil pour vous en assurer.',
    );
    for (final code in kSupportedLanguageCodes) {
      final l10n = await AppLocalizations.delegate.load(Locale(code));
      expect(l10n.alertTitleAppUninstalled.trim(), isNotEmpty, reason: code);
      final body = l10n.alertBodyAppUninstalled('Lina', 'Redmi Note 13');
      expect(body, contains('Lina'), reason: code);
      expect(body, contains('Redmi Note 13'), reason: code);
      expect(body.trim(), isNotEmpty, reason: code);
    }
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
    const arTitle = 'أُوقفت حماية تطبيق أسرة';
    const arBody = 'استُخدم رمز PIN للوالدين لإيقاف حماية تطبيق أسرة على جهاز طفلك، ويمكن الآن إلغاء تثبيت التطبيق. '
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
