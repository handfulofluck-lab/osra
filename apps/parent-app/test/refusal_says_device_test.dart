import 'package:familyshield_parent/features/children/command_messages.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Why a command didn't work is shown for tablets and computers too, so the sentence must not call them a phone.
void main() {
  const phone = {
    'en': 'phone',
    'ar': 'هاتف',
    'tr': 'telefon',
    'fr': 'téléphone',
    'id': 'ponsel',
    'ms': 'telefon',
    'ur': 'فون',
  };
  // `unsupported_os` is only about iPhones, `alarm_permission_denied` names the device by its model.
  const reasons = [
    'background_location_missing',
    'location_permission_missing',
    'location_services_disabled',
    'lock_screen_unavailable',
    'web_filter_not_set_up',
    'web_filter_start_failed',
    'unsupported_command',
    'not_supported',
    'alarm_permission_denied',
    'invalid_payload',
  ];

  for (final locale in AppLocalizations.supportedLocales) {
    final language = locale.languageCode;
    test('a refused command never calls the device a phone ($language)', () {
      final l10n = lookupAppLocalizations(Locale(language));
      for (final reason in reasons) {
        for (final platform in ['android', 'windows', 'macos', null]) {
          final text = commandRefusalText(l10n, 'lock', 'Galaxy Tab S9', reason, devicePlatform: platform);
          expect(text, isNot(l10n.commandFailed), reason: '$reason has a sentence of its own');
          expect(text.toLowerCase(), isNot(contains(phone[language]!)), reason: reason);
        }
      }
    });
  }
}
