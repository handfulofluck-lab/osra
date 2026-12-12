import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/children/command_messages.dart';
import 'package:familyshield_parent/l10n/app_localizations_ar.dart';
import 'package:familyshield_parent/l10n/app_localizations_en.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

Alert _tamperAlert(String type, {required String title, required String body}) {
  return Alert(
    id: 'a-$type',
    childId: 'child-1',
    severity: type == 'location_restored' ? 'info' : 'critical',
    category: 'tamper',
    title: title,
    body: body,
    acknowledged: false,
    createdAt: DateTime.utc(2026, 12, 3, 12, 0),
    metadata: {'type': type},
  );
}

void main() {
  final en = AppLocalizationsEn();
  final ar = AppLocalizationsAr();

  test('#1438: location_disabled and location_restored tamper alerts localize title and body in EN and AR', () {
    final offAlert = _tamperAlert(
      'location_disabled',
      title: 'Location was turned off',
      body: 'raw fallback',
    );
    final onAlert = _tamperAlert(
      'location_restored',
      title: 'Location was turned back on',
      body: 'raw fallback',
    );

    expect(
      en.alertTitleFor('tamper', offAlert.title, isEnglish: true, tamperType: 'location_disabled'),
      en.alertTitleLocationDisabled,
    );
    expect(
      ar.alertTitleFor('tamper', offAlert.title, isEnglish: false, tamperType: 'location_disabled'),
      ar.alertTitleLocationDisabled,
    );
    expect(
      formatGeneralAlertBody(offAlert, l10n: en, localeName: 'en'),
      en.alertBodyLocationDisabled,
    );
    expect(
      formatGeneralAlertBody(offAlert, l10n: ar, localeName: 'ar'),
      ar.alertBodyLocationDisabled,
    );

    expect(
      en.alertTitleFor('tamper', onAlert.title, isEnglish: true, tamperType: 'location_restored'),
      en.alertTitleLocationRestored,
    );
    expect(
      ar.alertTitleFor('tamper', onAlert.title, isEnglish: false, tamperType: 'location_restored'),
      ar.alertTitleLocationRestored,
    );
    expect(
      formatGeneralAlertBody(onAlert, l10n: en, localeName: 'en'),
      en.alertBodyLocationRestored,
    );
    expect(
      formatGeneralAlertBody(onAlert, l10n: ar, localeName: 'ar'),
      ar.alertBodyLocationRestored,
    );
  });

  test('#1454 item 2: location_services_disabled command refusal localizes in EN and AR', () {
    final enMsg = commandRefusalText(en, 'locate_now', 'Redmi Note 13', 'location_services_disabled');
    final arMsg = commandRefusalText(ar, 'locate_now', 'Redmi Note 13', 'location_services_disabled');

    expect(enMsg, contains('Location is turned off'));
    expect(enMsg, contains('Redmi Note 13'));
    expect(enMsg, isNot(en.commandFailed));

    expect(arMsg, contains('الموقع متوقفة'));
    expect(arMsg, contains('Redmi Note 13'));
    expect(arMsg, isNot(ar.commandFailed));
  });
}
