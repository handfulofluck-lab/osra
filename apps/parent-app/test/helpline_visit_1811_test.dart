import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/alerts/alerts_p14_screen.dart';
import 'package:familyshield_parent/features/settings/notification_levels_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';

/// #1811: Parent app localization, category, icon, and P-14 badge regression gate
/// for `helpline_visit` across all 7 shipped locales (`ar, en, fr, id, ms, tr, ur`).
///
/// Mutants:
/// - Remove `'helpline_visit'` from `serverAlertCategories`, `alertCategory`, or `alertTitleFor` → fails.
/// - Drop `alertBodyHelplineVisit` formatting or `firstStrongIsolate` → fails.
/// - Words that say the child opened the page, or no word about the background, in any language → fails.
/// - Showing the words stored with an older alert instead of the app's own → fails.
/// - Lower severity from `'warning'` to `'info'` → fails P-14 badge count assertion.
void main() {
  test('helpline_visit is registered in serverAlertCategories with distinct icon', () {
    expect(serverAlertCategories, contains('helpline_visit'));
    expect(
      NotificationLevelsScreen.iconFor('helpline_visit'),
      Icons.support_outlined,
    );
  });

  test('helpline_visit resolves localized category, title, and bidi-isolated body in all 7 locales', () {
    const locales = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];
    final en = lookupAppLocalizations(const Locale('en'));

    // Both rows carry the words an older server or child app stored with them.
    final namedAlert = Alert(
      id: 'a-hl-1',
      childId: 'child-1',
      severity: 'warning',
      category: 'helpline_visit',
      title: 'Help or crisis service visited',
      body: 'Childline was visited. This service always stays open.',
      metadata: const {
        'serviceId': 'childline_uk',
        'serviceName': 'Childline',
        'topic': 'abuse',
        'bodyKey': 'alertBodyHelplineVisit',
        'bodyParams': {'service': 'Childline'},
      },
      acknowledged: false,
      createdAt: DateTime.utc(2026, 12, 13, 1, 0),
    );
    final noNameAlert = Alert(
      id: 'a-hl-2',
      childId: 'child-1',
      severity: 'warning',
      category: 'helpline_visit',
      title: 'Help or crisis service visited',
      body: 'A help or crisis service was visited. This service always stays open.',
      metadata: const {'bodyKey': 'alertBodyHelplineVisitNoName'},
      acknowledged: false,
      createdAt: DateTime.utc(2026, 12, 13, 1, 5),
    );

    expect([namedAlert].where(p14NeedsParent).length, 1);

    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      final isEn = code == 'en';
      final cat = l10n.alertCategory('helpline_visit');
      final title = l10n.alertTitleFor('helpline_visit', namedAlert.title, isEnglish: isEn);
      final body = formatGeneralAlertBody(namedAlert, l10n: l10n, localeName: code);
      final noNameBody = formatGeneralAlertBody(noNameAlert, l10n: l10n, localeName: code);

      expect(cat, isNot('helpline_visit'), reason: '$code category must be localized');
      expect(title, l10n.alertTitleHelplineVisit, reason: code);
      expect(body, contains(firstStrongIsolate('Childline')), reason: '$code isolates service name');
      expect(noNameBody, l10n.alertBodyHelplineVisitNoName, reason: code);
      if (!isEn) {
        expect(cat, isNot(en.alertCategoryHelplineVisit), reason: '$code category translated');
        expect(title, isNot(en.alertTitleHelplineVisit), reason: '$code title translated');
        expect(noNameBody, isNot(en.alertBodyHelplineVisitNoName), reason: '$code fallback translated');
      }
    }

    // The phone reports a name lookup, before any page opens, and an app can do that in the background.
    const background = {
      'en': 'in the background',
      'ar': 'في الخلفية',
      'fr': 'en arrière-plan',
      'id': 'di latar belakang',
      'ms': 'di latar belakang',
      'tr': 'arka planda',
      'ur': 'پس منظر میں',
    };
    const visited = {
      'en': 'visited',
      'ar': 'زيارة',
      'fr': 'onsult',
      'id': 'kunjungi',
      'ms': 'lawati',
      'tr': 'ziyaret',
      'ur': 'کھولی گئی',
    };
    // The last sentence is about this service only (#1825).
    const staysOpen = {
      'en': 'This service always stays open.',
      'ar': 'تبقى هذه الخدمة متاحة دائمًا.',
      'fr': 'Ce service reste toujours accessible.',
      'id': 'Layanan ini selalu dapat diakses.',
      'ms': 'Perkhidmatan ini sentiasa boleh diakses.',
      'tr': 'Bu hizmet her zaman açık kalır.',
      'ur': 'یہ خدمت ہمیشہ کھلی رہتی ہے۔',
    };
    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      expect(l10n.alertTitleHelplineVisit, isNot(contains(visited[code]!)), reason: code);
      for (final body in [l10n.alertBodyHelplineVisit('Childline'), l10n.alertBodyHelplineVisitNoName]) {
        expect(body, contains(background[code]!), reason: code);
        expect(body, isNot(contains(visited[code]!)), reason: code);
        expect(body, endsWith(staysOpen[code]!), reason: code);
      }
    }
    expect(en.alertTitleHelplineVisit, 'Connection to a help or crisis service');
    expect(
        en.alertBodyHelplineVisit('Childline'),
        'This device tried to connect to Childline. This can happen in the background, even if nobody '
        'opened the page. This service always stays open.');
    expect(lookupAppLocalizations(const Locale('tr')).alertCategoryHelplineVisit, 'Yardım ve kriz hizmetleri');
  });
}
