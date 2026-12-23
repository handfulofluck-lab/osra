import 'package:dio/dio.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/api/permission_errors.dart';
import 'package:familyshield_parent/features/children/command_messages.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

/// #2024: what a parent reads when the server refuses something during a pause, and the alert that announces one.
/// Mutants: drop `servicePausedText` from one of the three; take any 409; drop `service_pause` from the alert words.
void main() {
  DioException refused(int status, String error) {
    final request = RequestOptions(path: '/x');
    return DioException(
      requestOptions: request,
      type: DioExceptionType.badResponse,
      response: Response<Object?>(requestOptions: request, statusCode: status, data: {'error': error}),
    );
  }

  for (final locale in AppLocalizations.supportedLocales) {
    test('says why in $locale', () {
      final t = lookupAppLocalizations(locale);
      final paused = refused(409, 'service_paused');
      expect(friendlyErrorText(t, paused, () => 'x'), t.servicePausedRefusal);
      expect(saveErrorText(t, paused), t.servicePausedRefusal);
      expect(commandErrorText(t, 'lock', 'Tab A9', paused), t.servicePausedRefusal);
      expect(friendlyErrorText(t, refused(409, 'other'), () => 'x'), 'x');
      expect(friendlyErrorText(t, refused(500, 'service_paused'), () => 'x'), 'x');
    });

    test('names the alert in $locale', () {
      final t = lookupAppLocalizations(locale);
      expect(t.alertTitleFor('service_pause', 'server words', isEnglish: false), t.alertTitleServicePause);
      expect(t.alertCategory('service_pause'), t.planTitle);
      for (final (type, title) in [
        ('pause_announced', t.alertTitleServicePause),
        ('plan_ending', t.alertTitlePlanEnding),
        ('stop_announced', t.alertTitleProtectionStops),
      ]) {
        expect(t.alertTitleFor('service_pause', 'server words', isEnglish: false, tamperType: type), title);
        final typed = Alert.fromJson({
          'id': 'a', 'category': 'service_pause', 'severity': 'critical', 'title': 'T', 'body': 'B', 'metadata': {'type': type},
        });
        expect(alertBodyFor(typed, t), type == 'pause_announced' ? t.alertBodyServicePause : t.alertBodyProtectionStops);
      }
      final alert = Alert.fromJson({'id': 'a', 'category': 'service_pause', 'severity': 'critical', 'title': 'T', 'body': 'server words'});
      expect(alertBodyFor(alert, t), t.alertBodyServicePause);
    });
  }
}
