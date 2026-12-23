import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The child phone tells the parent that OSRA Kids' own notifications were turned off
/// (`metadata.type == 'notifications_off'`). The phone sends an English fallback title and sentence; the
/// parent must read their own language.
void main() {
  const rawTitle = 'Notifications off';
  const rawBody = 'OSRA notifications are turned off on this phone.';

  final alert = Alert(
    id: 'a-notifications',
    childId: 'child-1',
    severity: 'warning',
    category: 'tamper',
    title: rawTitle,
    body: rawBody,
    acknowledged: false,
    createdAt: DateTime.utc(2026, 12, 12, 1, 0),
    metadata: const {'type': 'notifications_off'},
  );

  test('the notifications alert has its own title and sentence in all 7 languages', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in const ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      final title = l10n.alertTitleFor('tamper', alert.title, isEnglish: code == 'en', tamperType: 'notifications_off');
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(title, l10n.alertTitleNotificationsOff, reason: code);
      expect(title, isNot(l10n.alertTitleTamper), reason: '$code: not the generic "tampered with" title');
      expect(body, l10n.alertBodyNotificationsOff, reason: code);
      expect(body, isNot(rawBody), reason: '$code: the phone\'s fallback sentence is not shown');
      if (code != 'en') {
        expect(title, isNot(en.alertTitleNotificationsOff), reason: '$code title is translated');
        expect(body, isNot(en.alertBodyNotificationsOff), reason: '$code sentence is translated');
      }
      titles.add(title);
      bodies.add(body);
    }
    expect(titles, hasLength(7));
    expect(bodies, hasLength(7));
  });

  test('the sentence about paused checks is shown only once pausing is switched on', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(kChecksPauseWithoutNotice, isFalse);
    expect(notificationsOffBody(en), en.alertBodyNotificationsOff);
    expect(
      notificationsOffBody(en, checksPaused: true),
      '${en.alertBodyNotificationsOff} Until then, chat and search checks are paused.',
    );
  });

  test('another tamper type does not pick up the notifications wording', () {
    final en = lookupAppLocalizations(const Locale('en'));
    expect(
      en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'location_disabled'),
      isNot(en.alertTitleNotificationsOff),
    );
    expect(
      en.alertTitleFor('tamper', 'x', isEnglish: true, tamperType: 'something_new'),
      en.alertTitleTamper,
    );
  });
}
