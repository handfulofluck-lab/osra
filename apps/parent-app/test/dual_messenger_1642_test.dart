import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/features/social/social_screen.dart';
import 'package:familyshield_parent/l10n/app_localizations.dart';

void main() {
  const all14Apps = <String>[
    'whatsapp',
    'instagram',
    'tiktok',
    'snapchat',
    'twitter',
    'discord',
    'roblox',
    'line',
    'youtube',
    'telegram',
    'reddit',
    'messenger',
    'facebook',
    'facebook_lite',
  ];

  test('socialAppLabel appends localized second-copy suffix across all 7 locales and 14 apps', () async {
    final expectedByLocale = <String, String>{
      'en': 'WhatsApp (second copy)',
      'ar': 'WhatsApp (النسخة الثانية)',
      'fr': 'WhatsApp (deuxième copie)',
      'id': 'WhatsApp (salinan kedua)',
      'ms': 'WhatsApp (salinan kedua)',
      'tr': 'WhatsApp (ikinci kopya)',
      'ur': 'WhatsApp (دوسرا نسخہ)',
    };

    for (final entry in expectedByLocale.entries) {
      final l10n = await AppLocalizations.delegate.load(Locale(entry.key));
      expect(socialAppLabel('whatsapp', l10n), 'WhatsApp');
      expect(socialAppLabel('whatsapp', l10n, true), entry.value);
      for (final appKey in all14Apps) {
        final base = socialAppLabel(appKey, l10n);
        final second = socialAppLabel(appKey, l10n, true);
        expect(second, contains(base));
        expect(second, isNot(equals(base)));
      }
    }
  });

  test('localizedAlertBody uses second copy label when bodyParams.secondCopy is true', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    final primaryAlert = Alert(
      id: 'a-1',
      childId: 'c-1',
      severity: 'warning',
      category: 'social_concern',
      title: 'Social concern in whatsapp',
      body: 'Mum sent a flagged message on whatsapp',
      metadata: const {
        'app': 'whatsapp',
        'bodyKey': 'alertBodySocialConcern',
        'bodyParams': {'app': 'whatsapp', 'contact': 'Mum'},
      },
      acknowledged: false,
      createdAt: DateTime.utc(2026, 12, 11, 14, 0),
    );
    final cloneAlert = Alert(
      id: 'a-2',
      childId: 'c-1',
      severity: 'warning',
      category: 'social_concern',
      title: 'Social concern in whatsapp (second copy)',
      body: 'Mum sent a flagged message on whatsapp (second copy)',
      metadata: const {
        'app': 'whatsapp',
        'secondCopy': true,
        'bodyKey': 'alertBodySocialConcern',
        'bodyParams': {'app': 'whatsapp', 'contact': 'Mum', 'secondCopy': true},
      },
      acknowledged: false,
      createdAt: DateTime.utc(2026, 12, 11, 14, 0),
    );

    final primaryBody = formatGeneralAlertBody(primaryAlert, l10n: l10n, localeName: 'en');
    final cloneBody = formatGeneralAlertBody(cloneAlert, l10n: l10n, localeName: 'en');
    expect(primaryBody, contains('WhatsApp'));
    expect(primaryBody, isNot(contains('second copy')));
    expect(cloneBody, contains('WhatsApp (second copy)'));
  });
}
