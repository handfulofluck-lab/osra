import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

/// The web filter sees that the device asked for a blocked address, never that a person opened the page.
///
/// Mutants:
/// - Show the stored English `alert.body` again: "never repeats the stored sentence" fails.
/// - Drop the `host` fallback: the Windows row fails.
/// - Return only the plain sentence when a site is known: the named rows fail.
/// - Put "Your child tried to open" back in English: the English words row fails.
void main() {
  Alert alert(Map<String, dynamic> metadata) => Alert(
        id: 'a',
        childId: 'c',
        deviceId: 'd',
        severity: 'info',
        category: 'web_threat',
        title: 'Blocked site opened',
        body: 'Your child tried to open a blocked site.',
        metadata: metadata,
        createdAt: DateTime.utc(2026, 12, 24),
      );

  test('English words: the device tried to connect, not the child', () {
    final l10n = lookupAppLocalizations(AppLocalizations.supportedLocales
        .firstWhere((locale) => locale.languageCode == 'en'));
    const background = 'This can happen in the background, even if nobody opened the page.';
    expect(l10n.alertTitleBlockedSite, 'Blocked site');
    expect(l10n.alertBodyWebThreat,
        'This device tried to connect to a blocked site, and OSRA stopped it. $background');
    expect(l10n.alertBodyWebThreatNamed('example.org'),
        'This device tried to connect to example.org, and OSRA stopped it. $background');
  });

  for (final locale in AppLocalizations.supportedLocales) {
    final lang = locale.languageCode;
    final l10n = lookupAppLocalizations(locale);
    String body(Map<String, dynamic> metadata) =>
        formatGeneralAlertBody(alert(metadata), l10n: l10n, localeName: lang);

    test('$lang: without a site name, and never repeats the stored sentence', () {
      final text = body(const {'reason': 'category'});
      expect(text, '${l10n.alertBodyWebThreat}\n${l10n.blockedSiteNamesNotCollected}');
      expect(text, isNot(contains('Your child tried to open')));
    });

    test('$lang: names the site from a phone (domain) and from Windows (host)', () {
      final named = l10n.alertBodyWebThreatNamed('\u2066example.org\u2069');
      expect(named, contains('\u2066example.org\u2069'));
      expect(body(const {'domain': 'example.org'}), named);
      expect(body(const {'host': 'example.org', 'url': 'http://example.org/a/b'}), named);
    });
  }
}
