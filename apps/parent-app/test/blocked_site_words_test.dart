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
/// - Ignore the server's mark, or go by the alert's age: the rows about a deleted name fail.
/// - Ignore the mark for a name this parent has no access to, take any value of it, or put it before the mark for
///   a deleted name: the rows about a withheld name fail.
/// - Put "Your child tried to open" back in English: the English words row fails.
void main() {
  Alert alert(Map<String, dynamic> metadata, {DateTime? createdAt}) => Alert(
        id: 'a',
        childId: 'c',
        deviceId: 'd',
        severity: 'info',
        category: 'web_threat',
        title: 'Blocked site opened',
        body: 'Your child tried to open a blocked site.',
        metadata: metadata,
        createdAt: createdAt ?? DateTime.utc(2026, 12, 24),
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

  test('English words: a name that was deleted after 90 days', () {
    final l10n = lookupAppLocalizations(AppLocalizations.supportedLocales
        .firstWhere((locale) => locale.languageCode == 'en'));
    expect(l10n.blockedSiteNameDeleted, "The site's name is deleted after 90 days.");
  });

  test('English words: a name this parent has no access to', () {
    final l10n = lookupAppLocalizations(AppLocalizations.supportedLocales
        .firstWhere((locale) => locale.languageCode == 'en'));
    expect(l10n.blockedSiteNameWithheld, 'Your family owner can give you access to site names.');
    expect(l10n.alertBodySuggestiveSiteNoName('Omar'), 'Omar opened a site that may not suit their age.');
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

    test('$lang: says that the name was deleted only when the server had one', () {
      final deleted = '${l10n.alertBodyWebThreat}\n${l10n.blockedSiteNameDeleted}';
      final never = '${l10n.alertBodyWebThreat}\n${l10n.blockedSiteNamesNotCollected}';
      expect(l10n.blockedSiteNameDeleted, contains('90'));
      expect(body(const {'reason': 'category', 'siteNameDeleted': true}), deleted);
      // An old alert of a server that never kept names has no mark.
      final old = alert(const {'reason': 'category'}, createdAt: DateTime.utc(2025, 12, 24));
      expect(formatGeneralAlertBody(old, l10n: l10n, localeName: lang, now: DateTime.utc(2026, 12, 24)), never);
      expect(body(const {'siteNameDeleted': 'no'}), never);
      expect(body(const {'domain': 'example.org', 'siteNameDeleted': true}),
          l10n.alertBodyWebThreatNamed('\u2066example.org\u2069'));
    });

    test('$lang: says who can give access only when the server withheld the name', () {
      final withheld = '${l10n.alertBodyWebThreat}\n${l10n.blockedSiteNameWithheld}';
      expect(body(const {'reason': 'category', 'siteNameWithheld': true}), withheld);
      expect(body(const {'siteNameWithheld': 'no'}),
          '${l10n.alertBodyWebThreat}\n${l10n.blockedSiteNamesNotCollected}');
      // Access would not bring a deleted name back.
      expect(body(const {'siteNameWithheld': true, 'siteNameDeleted': true}),
          '${l10n.alertBodyWebThreat}\n${l10n.blockedSiteNameDeleted}');
      expect(body(const {'domain': 'example.org', 'siteNameWithheld': true}),
          l10n.alertBodyWebThreatNamed('\u2066example.org\u2069'));
    });

    test('$lang: names the site from a phone (domain) and from Windows (host)', () {
      final named = l10n.alertBodyWebThreatNamed('\u2066example.org\u2069');
      expect(named, contains('\u2066example.org\u2069'));
      expect(body(const {'domain': 'example.org'}), named);
      expect(body(const {'host': 'example.org', 'url': 'http://example.org/a/b'}), named);
    });
  }
}
