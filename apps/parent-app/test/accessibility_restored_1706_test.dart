import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1706 (Claude ruling 7638064433): when accessibility turns back on after a reported off episode,
/// the parent receives one calm `info` update (`metadata.type == 'accessibility_restored'`) in all
/// 7 languages, modelled on `location_restored`, without ever falling back to `alertTitleTamper`.
void main() {
  const rawTitle = 'Accessibility turned back on';
  const rawBody = 'Accessibility is back on for this device. Protection has resumed.';

  final alert = Alert(
    id: 'a-1706',
    childId: 'c-1',
    severity: 'info',
    category: 'tamper',
    title: rawTitle,
    body: rawBody,
    createdAt: DateTime.utc(2026, 12, 12, 0, 10),
    acknowledged: false,
    metadata: const {
      'type': 'accessibility_restored',
      'titleKey': 'alertTitleAccessibilityRestored',
      'bodyKey': 'alertBodyAccessibilityRestored',
    },
  );

  test('#1706 accessibility_restored resolves localized title and body in all 7 locales', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in const ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      final title = l10n.alertTitleFor('tamper', alert.title, isEnglish: code == 'en', tamperType: 'accessibility_restored');
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(title, equals(l10n.alertTitleAccessibilityRestored), reason: code);
      expect(title, isNot(equals(l10n.alertTitleTamper)), reason: '$code must not fall back to tamper title');
      expect(body, equals(l10n.alertBodyAccessibilityRestored), reason: code);
      if (code != 'en') {
        expect(title, isNot(equals(en.alertTitleAccessibilityRestored)), reason: '$code title translated');
        expect(body, isNot(equals(en.alertBodyAccessibilityRestored)), reason: '$code body translated');
      }
      titles.add(title);
      bodies.add(body);
    }
    expect(titles, hasLength(7));
    expect(bodies, hasLength(7));

    // Also verify fallback when bodyKey is omitted (direct tamper metadata type).
    final fallbackAlert = Alert(
      id: 'a-1706-fallback',
      childId: 'c-1',
      severity: 'info',
      category: 'tamper',
      title: rawTitle,
      body: rawBody,
      createdAt: DateTime.utc(2026, 12, 12, 0, 10),
      acknowledged: false,
      metadata: const {'type': 'accessibility_restored'},
    );
    final ar = lookupAppLocalizations(const Locale('ar'));
    expect(
      ar.alertTitleFor('tamper', fallbackAlert.title, isEnglish: false, tamperType: 'accessibility_restored'),
      equals(ar.alertTitleAccessibilityRestored),
    );
    expect(formatGeneralAlertBody(fallbackAlert, l10n: ar, localeName: 'ar'), equals(ar.alertBodyAccessibilityRestored));
  });
}
