import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/core/ltr_isolate.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/push/local_notifier.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// #1704: parent alert presentation for `update_blocked` (MIUI/OEM blocked Child Full auto-update).
///
/// Mutants caught:
/// - M1: Remove `'update_blocked'` branch in `l10n.alertTitleFor` -> title falls back to
///   `alertTitleUpdateDeclined` and all 7-locale assertions fail.
/// - M2: Remove `'alertBodyUpdateBlocked'` branch in `formatGeneralAlertBody` -> body falls back
///   to English server string and non-English assertions fail.
/// - M3: Remove `update_blocked` push handling in `VisibleAlert.from` -> push title/body test fails.
void main() {
  const locales = ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur'];

  Alert makeBlockedAlert({
    bool withBodyKey = true,
    String reason = 'system_blocked',
    Object? targetBuild = 1788,
  }) => Alert(
        id: 'alert-blk-1704',
        childId: 'child-1',
        deviceId: 'dev-1',
        severity: 'warning',
        category: 'update_declined',
        title: "OSRA update needed on Zayd's phone",
        body:
            'The phone could not update OSRA Kids automatically. Open OSRA Kids on that phone and follow the update instructions.',
        acknowledged: false,
        createdAt: DateTime.utc(2026, 12, 12, 4, 0),
        metadata: {
          'type': 'update_blocked',
          if (targetBuild != null) 'targetBuild': targetBuild,
          'reason': reason,
          if (withBodyKey) 'bodyKey': 'alertBodyUpdateBlocked',
          'bodyParams': {'childName': 'Zayd'},
        },
      );

  test('#1704 update_blocked resolves distinct localized title and body in all 7 locales', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final titles = <String>{};
    final bodies = <String>{};

    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      final alert = makeBlockedAlert();

      final title = l10n.alertTitleFor(
        'update_declined',
        alert.title,
        isEnglish: code == 'en',
        tamperType: 'update_blocked',
        childName: 'Zayd',
      );
      expect(title, l10n.alertTitleUpdateBlocked(firstStrongIsolate('Zayd')), reason: code);
      expect(title, isNot(l10n.alertTitleUpdateDeclined), reason: '$code must not accuse child of declining');
      expect(title, isNot(l10n.alertTitleUpdateOverdue), reason: '$code distinct from overdue');

      final genericTitle = l10n.alertTitleFor(
        'update_declined',
        alert.title,
        isEnglish: code == 'en',
        tamperType: 'update_blocked',
      );
      expect(genericTitle, l10n.alertTitleUpdateBlockedGeneric, reason: '$code generic title fallback');

      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(body, l10n.alertBodyUpdateBlockedVersioned(ltrIsolate('1788')), reason: code);

      final legacyBody = formatGeneralAlertBody(makeBlockedAlert(withBodyKey: false), l10n: l10n, localeName: code);
      expect(legacyBody, body, reason: '$code fallback without bodyKey');

      if (code != 'en') {
        expect(title, isNot(en.alertTitleUpdateBlocked(firstStrongIsolate('Zayd'))), reason: '$code translated title');
        expect(body, isNot(en.alertBodyUpdateBlockedVersioned(ltrIsolate('1788'))), reason: '$code translated body');
      }
      titles.add(title);
      bodies.add(body);
    }

    expect(titles, hasLength(7));
    expect(bodies, hasLength(7));
  });

  test('blocked notification and verifier reasons use their localized guidance', () {
    // Mutant: always show the generic blocked-update message despite a known reason.
    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      for (final (reason, expected) in [
        ('notifications_blocked', l10n.alertBodyUpdateNotificationsBlockedVersioned(ltrIsolate('1788'))),
        ('verification_refused', l10n.alertBodyUpdateVerificationRefused),
      ]) {
        final alert = makeBlockedAlert(reason: reason);
        expect(VisibleAlert.from(alert, l10n: l10n, isEnglish: code == 'en').body, expected);
        expect(formatGeneralAlertBody(alert, l10n: l10n, localeName: code), expected);
      }
    }
  });

  test('#1704 VisibleAlert.from localizes update_blocked push notification with child name', () {
    final alert = makeBlockedAlert();
    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      final visible = VisibleAlert.from(alert, l10n: l10n, isEnglish: code == 'en');
      expect(visible.title, l10n.alertTitleUpdateBlocked(firstStrongIsolate('Zayd')), reason: code);
      expect(visible.body, l10n.alertBodyUpdateBlockedVersioned(ltrIsolate('1788')), reason: code);
    }
  });

  test('#1799 a missing or unusable build number keeps the older wording', () {
    // Mutant: format any targetBuild -> the parent reads "build null" or "build 0".
    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      for (final bad in <Object?>[null, '', 'abc', 0, -5, '0', 17.5, '17 88']) {
        for (final (reason, expected) in [
          ('system_blocked', l10n.alertBodyUpdateBlocked),
          ('notifications_blocked', l10n.alertBodyUpdateNotificationsBlocked),
        ]) {
          final alert = makeBlockedAlert(reason: reason, targetBuild: bad);
          expect(formatGeneralAlertBody(alert, l10n: l10n, localeName: code), expected, reason: '$code $bad');
          expect(VisibleAlert.from(alert, l10n: l10n, isEnglish: code == 'en').body, expected, reason: '$code $bad');
        }
      }
    }
  });

  test('#1799 the update notice names the installed build when the phone sent it', () {
    for (final code in locales) {
      final l10n = lookupAppLocalizations(Locale(code));
      Alert updated(Map<String, dynamic> extra) => Alert(
            id: 'alert-upd-1799',
            childId: 'child-1',
            deviceId: 'dev-1',
            severity: 'info',
            category: 'tamper',
            title: 'Agent updated',
            body: 'OSRA agent was reinstalled/updated',
            acknowledged: false,
            createdAt: DateTime.utc(2026, 12, 24, 4, 0),
            metadata: {'type': 'replaced', 'bodyKey': 'alertBodyAgentUpdated', ...extra},
          );
      expect(
        formatGeneralAlertBody(updated({'build': '1800'}), l10n: l10n, localeName: code),
        l10n.alertBodyAgentUpdatedVersioned(ltrIsolate('1800')),
        reason: code,
      );
      expect(
        formatGeneralAlertBody(updated({}), l10n: l10n, localeName: code),
        l10n.alertBodyAgentUpdated,
        reason: code,
      );
    }
  });
}
