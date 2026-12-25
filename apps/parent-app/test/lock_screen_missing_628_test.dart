import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// #628: a computer that can't show the lock screen says which one it is, in the parent's own language.
///
/// Mutants: the type without its title reads "Protection tampered with"; a missing case in
/// `formatGeneralAlertBody` shows the server's English; a language without its words shows English.
void main() {
  test('#628: title and sentence in all 7 languages, with the computer named', () {
    final alert = Alert(
      id: 'a-lock',
      childId: 'child-1',
      severity: 'warning',
      category: 'tamper',
      title: 'SERVER TITLE',
      body: 'SERVER BODY',
      metadata: const {
        'type': 'lock_screen_missing',
        'bodyKey': 'alertBodyLockScreenMissing',
        'bodyParams': {'model': 'Mac (Mac14,2)'},
      },
    );
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in const ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      final title = l10n.alertTitleFor('tamper', alert.title, isEnglish: code == 'en', tamperType: 'lock_screen_missing');
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(title, isNot(l10n.alertTitleTamper), reason: code);
      expect(body, contains('\u2066Mac (Mac14,2)\u2069'), reason: code);
      titles.add(title);
      bodies.add(body);
    }
    expect(titles, hasLength(7));
    expect(bodies, hasLength(7));
  });
}
