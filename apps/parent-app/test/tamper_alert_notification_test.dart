// Karim, 23 Nov (#1010): every tamper notification must say what happened instead of
// generic "Protection tampered with", across all 7 shipped locales.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';
import 'package:familyshield_parent/push/local_notifier.dart';

void main() {
  late Map<String, AppLocalizations> catalogs;

  setUpAll(() async {
    catalogs = {
      for (final code in kSupportedLanguageCodes)
        code: await AppLocalizations.delegate.load(Locale(code)),
    };
  });

  Alert tamper(String type, {String severity = 'critical'}) => Alert(
        id: 'a-$type',
        childId: 'child-1',
        severity: severity,
        category: 'tamper',
        title: 'SERVER ENGLISH',
        body: 'SERVER ENGLISH BODY',
        metadata: {'type': type},
      );

  test('the notification for a tamper alert is titled by its type across all 7 locales', () {
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final isEn = code == 'en';
      expect(
        VisibleAlert.from(tamper('replaced', severity: 'info'), l10n: l10n, isEnglish: isEn).title,
        l10n.alertTitleAgentUpdated,
        reason: '$code replaced',
      );
      expect(
        VisibleAlert.from(tamper('device_silent'), l10n: l10n, isEnglish: isEn).title,
        l10n.alertTitleDeviceSilent,
        reason: '$code device_silent',
      );
      expect(
        VisibleAlert.from(tamper('accessibility_off'), l10n: l10n, isEnglish: isEn).title,
        l10n.alertTitleProtectionOff,
        reason: '$code accessibility_off',
      );
      expect(
        VisibleAlert.from(tamper('accessibility'), l10n: l10n, isEnglish: isEn).title,
        l10n.alertTitleProtectionOff,
        reason: '$code accessibility',
      );
      expect(
        VisibleAlert.from(tamper('block_bypass'), l10n: l10n, isEnglish: isEn).title,
        l10n.alertTitleBlockBypass,
        reason: '$code block_bypass',
      );
    }
  });

  test('an unknown tamper type keeps the generic title and never shows the server English body', () {
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final v = VisibleAlert.from(tamper('some_future_type'), l10n: l10n, isEnglish: code == 'en');
      expect(v.title, l10n.alertTitleTamper, reason: code);
      expect(v.body, l10n.alertPushBodyGeneric, reason: code);
    }
  });
}
