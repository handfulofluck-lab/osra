import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every parent hears that consent for a child was withdrawn. Mutants: keep the generic title "Protection tampered
/// with"; leave out one of the two texts; show the server's English in another language.
void main() {
  const locales = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];
  const server = 'the server\'s English text';

  Alert alert({String? who}) => Alert(
        id: 'a1',
        childId: 'child-1',
        deviceId: null,
        severity: 'critical',
        category: 'tamper',
        title: 'OSRA has stopped for Maya',
        body: server,
        acknowledged: false,
        createdAt: DateTime.utc(2026, 12, 28, 17),
        metadata: {
          'type': 'consent_withdrawn',
          'bodyKey': who == null ? 'alertBodyConsentWithdrawnNoName' : 'alertBodyConsentWithdrawn',
          'bodyParams': {if (who != null) 'who': who, 'childName': 'Maya'},
        },
      );

  for (final code in locales) {
    test('$code: the title names the child, the text who did it', () {
      final l10n = lookupAppLocalizations(Locale(code));
      final title = l10n.alertTitleFor('tamper', server,
          isEnglish: code == 'en', tamperType: 'consent_withdrawn', childName: 'Maya');
      expect(title, contains('Maya'));
      expect(title, isNot(l10n.alertTitleTamper));

      final named = formatGeneralAlertBody(alert(who: 'Nadia'), l10n: l10n, localeName: code);
      expect(named, allOf(contains('Nadia'), contains('Maya'), contains(code == 'ar' ? 'الاستغاثة' : 'SOS')));
      final unnamed = formatGeneralAlertBody(alert(), l10n: l10n, localeName: code);
      expect(unnamed, allOf(contains('Maya'), isNot(contains('Nadia')), isNot(named)));

      expect(VisibleAlert.from(alert(who: 'Nadia'), l10n: l10n, isEnglish: code == 'en').title, contains('Maya'));
    });
  }
}
