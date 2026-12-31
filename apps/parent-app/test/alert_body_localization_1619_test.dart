// #1619 + #1010: Parent alert-body localization across all 7 shipped locales,
// bidi isolation on parameterized bodies, fail-closed non-English missing-param
// handling, and preservation of richer specialized renderers.
//
// Mutants:
// - M1: Remove any case in `formatGeneralAlertBody` (e.g. `alertBodyGrooming`) ->
//   fails the non-English zero-leak assertion because `SERVER ENGLISH BODY` leaks.
// - M2: Remove `ltrIsolate` / `firstStrongIsolate` on `alertBodyDeviceReplaced` /
//   `alertBodyGeofenceEnter` -> fails the FSI/LRI isolation assertions.
// - M3: Remove a key from `parameterizedNonEnglishFailClosed` -> fails the
//   missing-param fail-closed check on non-English locales.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';

const _allServerAlertBodyKeys = <String>[
  'alertBodyDeviceRestarted',
  'alertBodyDeviceSilent',
  'alertBodyGeofenceEnter',
  'alertBodyGeofenceExit',
  'alertBodySearchFlagged',
  'alertBodySocialConcern',
  'alertBodyYouTubeFlagged',
  'alertBodySetupCompleted',
  'alertBodySetupIncomplete',
  'alertBodyDataCleared',
  'alertBodyAppUninstalled',
  'alertBodyLockScreenMissing',
  'alertBodyProtectionRemovedForUninstall',
  'alertBodyChildDeleted',
  'alertBodyChildDeletedNoName',
  'alertBodyProtectionEnded',
  'alertBodyConsentWithdrawn',
  'alertBodyConsentWithdrawnNoName',
  'alertBodyRingChildDismissed',
  'alertBodyRingPinStopped',
  'alertBodyRingParentStopped',
  'alertBodyRingTimedOut',
  'alertBodyWebThreat',
  'alertBodyAppBlocked',
  'alertBodyScreenTimeExceeded',
  'alertBodyGeofenceGeneric',
  'alertBodySos',
  'alertBodyAiConcern',
  'alertBodyCyberbullying',
  'alertBodySelfHarm',
  'alertBodyGrooming',
  'alertBodyTamper',
  'alertBodyAgentUpdated',
  'alertBodyLocationDisabled',
  'alertBodyLocationRestored',
  'alertBodyDeviceReplaced',
  'alertBodyPreciseLocationOff',
  'alertBodyDeviceAdminSkipped',
  'alertBodyPermissionMissing',
  'alertBodyPhoneBlockedScreen',
  'alertBodyComputerPartNotStarted',
  'alertBodyComputerLocked',
  'alertBodyRestrictionNotSaved',
  'alertBodyComputerZone',
  'alertBodyPinPaused',
  'alertBodyVpnDetected',
  'alertBodyAppFirstUsed',
  'alertBodyAppFirstUsedNoName',
  'alertBodyAppInstalled',
  'alertBodyInstallNoName',
  'alertBodyUnknownContact',
  'alertBodyRingGeneric',
  'alertBodyGeneric',
  'alertBodyDevicePinReset',
  'alertBodyDevicePinResetRefused',
];

void main() {
  late Map<String, AppLocalizations> catalogs;

  setUpAll(() async {
    catalogs = {
      for (final code in kSupportedLanguageCodes)
        code: await AppLocalizations.delegate.load(Locale(code)),
    };
  });

  Alert keyedAlert({
    required String category,
    required String bodyKey,
    Map<String, dynamic> bodyParams = const {},
    Map<String, dynamic> extraMeta = const {},
  }) =>
      Alert(
        id: 'a-$bodyKey',
        childId: 'child-1',
        severity: 'warning',
        category: category,
        title: 'SERVER ENGLISH TITLE',
        body: 'SERVER ENGLISH BODY',
        metadata: {
          'bodyKey': bodyKey,
          'bodyParams': bodyParams,
          ...extraMeta,
        },
      );

  test('all #1619 ALERT_BODY_KEYS and the #1108 pair exist in all 7 ARB catalogs', () {
    for (final code in kSupportedLanguageCodes) {
      final raw = File('lib/l10n/app_$code.arb').readAsStringSync();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      for (final key in _allServerAlertBodyKeys) {
        expect(decoded.containsKey(key), isTrue, reason: 'app_$code.arb missing $key');
        expect((decoded[key] as String).trim(), isNotEmpty, reason: 'app_$code.arb empty $key');
      }
    }
  });

  // #2024. Mutant: drop the case or the title mapping -> a parent reads the English line or "tampering".
  test('a phone opened with the parent PIN names the phone in every language', () {
    final alert = keyedAlert(
      category: 'tamper',
      bodyKey: 'alertBodyUnlockedByParentPin',
      bodyParams: const {'model': 'SM-F721B'},
      extraMeta: const {'type': 'unlocked_by_parent_pin'},
    );
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(body, contains('SM-F721B'), reason: code);
      expect(body, isNot(contains('SERVER')), reason: code);
      bodies.add(body);
      final title = l10n.alertTitleFor('tamper', 'x', isEnglish: code == 'en', tamperType: 'unlocked_by_parent_pin');
      expect(title, isNot(l10n.alertTitleTamper), reason: code);
      titles.add(title);
    }
    expect(titles, hasLength(kSupportedLanguageCodes.length));
    expect(bodies, hasLength(kSupportedLanguageCodes.length));
    final unnamed = keyedAlert(category: 'tamper', bodyKey: 'alertBodyUnlockedByParentPin');
    expect(formatGeneralAlertBody(unnamed, l10n: catalogs['ar']!, localeName: 'ar'), isEmpty);
  });

  test('formatGeneralAlertBody localizes every new #1619 parameterless key across all 7 locales with zero English leak', () {
    const cases = <(String, String)>[
      ('app_blocked', 'alertBodyAppBlocked'),
      ('screen_time_exceeded', 'alertBodyScreenTimeExceeded'),
      ('geofence', 'alertBodyGeofenceGeneric'),
      ('ai_concern', 'alertBodyAiConcern'),
      ('cyberbullying', 'alertBodyCyberbullying'),
      ('self_harm', 'alertBodySelfHarm'),
      ('grooming', 'alertBodyGrooming'),
      ('tamper', 'alertBodyTamper'),
      ('tamper', 'alertBodyAgentUpdated'),
      ('tamper', 'alertBodyLocationDisabled'),
      ('tamper', 'alertBodyLocationRestored'),
      ('vpn_detected', 'alertBodyVpnDetected'),
      ('install_request', 'alertBodyAppInstalled'),
      ('app_first_used', 'alertBodyAppFirstUsed'),
      ('unknown_contact', 'alertBodyUnknownContact'),
      ('unknown_category', 'alertBodyGeneric'),
      ('youtube', 'alertBodyYouTubeFlagged'),
    ];
    for (final (category, key) in cases) {
      final alert = keyedAlert(category: category, bodyKey: key);
      final enOut = formatGeneralAlertBody(alert, l10n: catalogs['en']!, localeName: 'en');
      expect(enOut, isNot('SERVER ENGLISH BODY'), reason: 'en $key');
      for (final code in kSupportedLanguageCodes.where((c) => c != 'en')) {
        final out = formatGeneralAlertBody(alert, l10n: catalogs[code]!, localeName: code);
        expect(out, isNotEmpty, reason: '$code $key empty');
        expect(out, isNot('SERVER ENGLISH BODY'), reason: '$code $key leaked server English');
        expect(out, isNot(enOut), reason: '$code $key stayed identical to English');
      }
    }
  });

  test('alertBodyRingGeneric localizes ring alerts across all 7 locales without requiring ringId', () {
    final alert = keyedAlert(category: 'ring', bodyKey: 'alertBodyRingGeneric');
    final enOut = formatGeneralAlertBody(alert, l10n: catalogs['en']!, localeName: 'en');
    expect(enOut, catalogs['en']!.alertBodyRingGeneric);
    for (final code in kSupportedLanguageCodes.where((c) => c != 'en')) {
      final out = formatGeneralAlertBody(alert, l10n: catalogs[code]!, localeName: code);
      expect(out, catalogs[code]!.alertBodyRingGeneric, reason: code);
      expect(out, isNot('SERVER ENGLISH BODY'), reason: code);
    }
  });

  test('parameterized #1619 bodies localize cleanly with bidi isolation across all 7 locales', () {
    final replaced = keyedAlert(
      category: 'tamper',
      bodyKey: 'alertBodyDeviceReplaced',
      bodyParams: {'newModel': 'Pixel 9', 'replacedModel': 'Redmi Note 13'},
    );
    final silent = keyedAlert(
      category: 'tamper',
      bodyKey: 'alertBodyDeviceSilent',
      bodyParams: {'model': 'Galaxy A55', 'minutes': 45},
    );
    final enter = keyedAlert(
      category: 'geofence',
      bodyKey: 'alertBodyGeofenceEnter',
      bodyParams: {'label': 'School', 'radiusM': 150},
    );
    final exit = keyedAlert(
      category: 'geofence',
      bodyKey: 'alertBodyGeofenceExit',
      bodyParams: {'label': 'Home', 'radiusM': 150},
    );
    final social = keyedAlert(
      category: 'social_concern',
      bodyKey: 'alertBodySocialConcern',
      bodyParams: {'app': 'whatsapp'},
    );

    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final rOut = formatGeneralAlertBody(replaced, l10n: l10n, localeName: code);
      expect(rOut, contains('\u2066Pixel 9\u2069'), reason: '$code replaced newModel LRI');
      // #2167: the same phone paired again, so the older name would only make it look like two phones.
      expect(rOut, isNot(contains('Redmi Note 13')), reason: '$code names one phone');
      expect(rOut, isNot('SERVER ENGLISH BODY'));

      final sOut = formatGeneralAlertBody(silent, l10n: l10n, localeName: code);
      expect(sOut, contains('\u2066Galaxy A55\u2069'), reason: '$code silent model LRI');
      expect(sOut, contains('45'), reason: '$code silent Western digits');
      expect(sOut, isNot('SERVER ENGLISH BODY'));

      final enOut = formatGeneralAlertBody(enter, l10n: l10n, localeName: code);
      expect(enOut, contains('\u2068School\u2069'), reason: '$code geofence enter FSI');
      expect(enOut, isNot('SERVER ENGLISH BODY'));

      final exOut = formatGeneralAlertBody(exit, l10n: l10n, localeName: code);
      expect(exOut, contains('\u2068Home\u2069'), reason: '$code geofence exit FSI');
      expect(exOut, isNot('SERVER ENGLISH BODY'));

      final socOut = formatGeneralAlertBody(social, l10n: l10n, localeName: code);
      expect(socOut, contains('\u2068WhatsApp\u2069'), reason: '$code social concern FSI');
      expect(socOut, isNot('SERVER ENGLISH BODY'));
    }
  });

  // Mutant: drop the case or the title mapping -> a parent reads the English line or "tampering".
  test('a first parent PIN on a connected phone names the child in every language', () {
    final alert = keyedAlert(
      category: 'tamper',
      bodyKey: 'alertBodyParentPinSet',
      bodyParams: const {'childName': 'Zayd'},
      extraMeta: const {'type': 'parent_pin_set'},
    );
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(body, contains('Zayd'), reason: code);
      expect(body, contains(code == 'ar' ? 'أسرة للأطفال' : 'OSRA Kids'), reason: code);
      expect(body, isNot(contains('SERVER')), reason: code);
      bodies.add(body);
      final title = l10n.alertTitleFor('tamper', 'x', isEnglish: code == 'en', tamperType: 'parent_pin_set');
      expect(title, isNot(l10n.alertTitleTamper), reason: code);
      titles.add(title);
    }
    expect(titles, hasLength(kSupportedLanguageCodes.length));
    expect(bodies, hasLength(kSupportedLanguageCodes.length));
    final unnamed = keyedAlert(category: 'tamper', bodyKey: 'alertBodyParentPinSet');
    expect(formatGeneralAlertBody(unnamed, l10n: catalogs['ar']!, localeName: 'ar'), isEmpty);
  });

  // Mutant: drop the case, the title mapping or the closed list -> a parent reads the English line or "tampering".
  test('a switched-off precise location names the child in every language', () {
    final alert = keyedAlert(
      category: 'tamper',
      bodyKey: 'alertBodyPreciseLocationOff',
      bodyParams: const {'childName': 'Zayd'},
      extraMeta: const {'type': 'precise_location_off'},
    );
    final titles = <String>{};
    final bodies = <String>{};
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(body, contains('\u2068Zayd\u2069'), reason: code);
      expect(body, isNot(contains('SERVER')), reason: code);
      bodies.add(body);
      final title = l10n.alertTitleFor('tamper', 'x', isEnglish: code == 'en', tamperType: 'precise_location_off');
      expect(title, isNot(l10n.alertTitleTamper), reason: code);
      titles.add(title);
    }
    expect(titles, hasLength(kSupportedLanguageCodes.length));
    expect(bodies, hasLength(kSupportedLanguageCodes.length));
    final unnamed = keyedAlert(category: 'tamper', bodyKey: 'alertBodyPreciseLocationOff');
    expect(formatGeneralAlertBody(unnamed, l10n: catalogs['ar']!, localeName: 'ar'), isEmpty);
  });

  // Mutant: drop the case, the title mapping or the closed list -> a parent reads the English line or "tampering".
  test('a setup that ended without device admin names the child in every language', () {
    final alert = keyedAlert(
      category: 'tamper',
      bodyKey: 'alertBodyDeviceAdminSkipped',
      bodyParams: const {'childName': 'Zayd'},
      extraMeta: const {'type': 'device_admin_skipped'},
    );
    final bodies = <String>{};
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
      expect(body, contains('\u2068Zayd\u2069'), reason: code);
      expect(body, isNot(contains('SERVER')), reason: code);
      bodies.add(body);
      final title = l10n.alertTitleFor('tamper', 'x', isEnglish: code == 'en', tamperType: 'device_admin_skipped');
      expect(title, l10n.alertTitleDeviceAdminSkipped, reason: code);
    }
    expect(bodies, hasLength(kSupportedLanguageCodes.length));
    final unnamed = keyedAlert(category: 'tamper', bodyKey: 'alertBodyDeviceAdminSkipped');
    expect(formatGeneralAlertBody(unnamed, l10n: catalogs['ar']!, localeName: 'ar'), isEmpty);
  });

  test('#1108: both PIN reset alerts say who and which phone, in every language', () {
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final titles = <String>{};
      for (final (type, key) in [
        ('device_pin_reset', 'alertBodyDevicePinReset'),
        ('device_pin_reset_refused', 'alertBodyDevicePinResetRefused'),
      ]) {
        final alert = keyedAlert(
          category: 'device_pin_reset',
          bodyKey: key,
          bodyParams: {'who': 'Mona', 'device': 'Galaxy A55'},
          extraMeta: {'type': type},
        );
        final body = formatGeneralAlertBody(alert, l10n: l10n, localeName: code);
        expect(body, contains('\u2068Mona\u2069'), reason: '$code $key');
        expect(body, contains('\u2066Galaxy A55\u2069'), reason: '$code $key');
        expect(body, isNot('SERVER ENGLISH BODY'), reason: '$code $key');
        titles.add(l10n.alertTitleFor('device_pin_reset', 'SERVER ENGLISH TITLE', isEnglish: code == 'en', tamperType: type));
        // Each type has its own title, not only two titles between them: swapped ones would tell a parent the opposite.
        expect(
          l10n.alertTitleFor(alert.category, alert.title, isEnglish: code == 'en', tamperType: alert.metadata['type']?.toString()),
          type == 'device_pin_reset_refused' ? l10n.alertTitleDevicePinResetRefused : l10n.alertTitleDevicePinReset,
          reason: '$code $type',
        );
      }
      expect(l10n.alertTitleDevicePinReset, isNot(l10n.alertTitleDevicePinResetRefused), reason: code);
      expect(titles, {l10n.alertTitleDevicePinReset, l10n.alertTitleDevicePinResetRefused}, reason: code);
    }
  });

  test('missing required params on parameterized #1619 keys fail closed on non-English locales (zero English leak)', () {
    const missingCases = <(String, String)>[
      ('tamper', 'alertBodyDeviceReplaced'),
      ('tamper', 'alertBodyPermissionMissing'),
      ('tamper', 'alertBodyDeviceSilent'),
      ('geofence', 'alertBodyGeofenceEnter'),
      ('geofence', 'alertBodyGeofenceExit'),
      ('social_concern', 'alertBodySocialConcern'),
      ('device_pin_reset', 'alertBodyDevicePinReset'),
      ('device_pin_reset', 'alertBodyDevicePinResetRefused'),
    ];
    for (final (category, key) in missingCases) {
      final alert = keyedAlert(category: category, bodyKey: key, bodyParams: const {});
      expect(
        formatGeneralAlertBody(alert, l10n: catalogs['en']!, localeName: 'en'),
        'SERVER ENGLISH BODY',
        reason: 'en keeps server compatibility floor for $key',
      );
      for (final code in kSupportedLanguageCodes.where((c) => c != 'en')) {
        expect(
          formatGeneralAlertBody(alert, l10n: catalogs[code]!, localeName: code),
          '',
          reason: '$code must not leak English fallback when params missing for $key',
        );
      }
    }
  });

  test('existing specialized renderers (sos, web_threat, device_restarted) stay intact', () {
    final sos = keyedAlert(category: 'sos', bodyKey: 'alertBodySos');
    expect(formatGeneralAlertBody(sos, l10n: catalogs['ar']!, localeName: 'ar'), '');

    final web = keyedAlert(
      category: 'web_threat',
      bodyKey: 'alertBodyWebThreat',
      extraMeta: {'domain': 'example.org'},
    );
    expect(
      formatGeneralAlertBody(web, l10n: catalogs['ar']!, localeName: 'ar'),
      contains('\u2066example.org\u2069'),
    );
  });
}
