import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1707: the child phone tells the parent, once per episode, that Android is not exempting OSRA from
/// battery limits (`metadata.type == 'battery_exemption_lost'`, severity warning). The phone sends an
/// English fallback title and sentence; the parent must read their own language.
void main() {
  // What `TamperAlertWorker` posts.
  const rawTitle = 'Battery setting needs attention';
  const rawBody = 'This phone is not letting OSRA run in the background, so protection may stop. '
      'On the phone, open OSRA and set Battery to "No restrictions".';

  final alert = Alert(
    id: 'a-battery',
    childId: 'child-1',
    severity: 'warning',
    category: 'tamper',
    title: rawTitle,
    body: rawBody,
    acknowledged: false,
    createdAt: DateTime.utc(2026, 12, 12, 1, 0),
    metadata: const {'type': 'battery_exemption_lost'},
  );

  test('#1707: the battery alert has its own title and sentence in all 7 languages', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in const ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      final title = l10n.alertTitleFor('tamper', alert.title, isEnglish: code == 'en', tamperType: 'battery_exemption_lost');
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(title, l10n.alertTitleBatteryExemptionLost, reason: code);
      expect(title, isNot(l10n.alertTitleTamper), reason: '$code: not the generic "tampered with" title');
      expect(body, l10n.alertBodyBatteryExemptionLost, reason: code);
      expect(body, isNot(rawBody), reason: '$code: the phone\'s fallback sentence is not shown');
      if (code != 'en') {
        expect(title, isNot(en.alertTitleBatteryExemptionLost), reason: '$code title is translated');
        expect(body, isNot(en.alertBodyBatteryExemptionLost), reason: '$code sentence is translated');
      }
      titles.add(title);
      bodies.add(body);
    }
    expect(titles, hasLength(7));
    expect(bodies, hasLength(7));
  });

  test('#1707: another tamper type does not pick up the battery wording', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'location_disabled'),
      isNot(en.alertTitleBatteryExemptionLost),
    );
    expect(
      en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'something_new'),
      en.alertTitleTamper,
    );
  });
}
