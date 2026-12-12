// #1066 Parts B + E: the Parent renders the first-use alert as a first-class row, and the install
// alert stops claiming permission was requested.
//
// Mutants this file refuses:
// - M1: map `app_first_used` back to the generic title/label -> the category/title assertions fail.
// - M2: drop `alertBodyAppFirstUsed` from `formatGeneralAlertBody` -> the non-English rows fall back
//   to the agent's English sentence and the zero-leak assertion fails.
// - M3: render the named sentence without bidi isolation -> the isolate assertions fail.
// - M4: keep `alertBodyInstallRequest` alongside the rename -> the retired-key assertion fails.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart';

void main() {
  late Map<String, AppLocalizations> catalogs;

  setUpAll(() async {
    catalogs = {
      for (final code in kSupportedLanguageCodes)
        code: await AppLocalizations.delegate.load(Locale(code)),
    };
  });

  Alert appAlert({
    required String category,
    required String bodyKey,
    Map<String, dynamic> bodyParams = const {},
  }) =>
      Alert(
        id: 'a-$bodyKey',
        childId: 'child-1',
        severity: 'info',
        category: category,
        title: 'SERVER ENGLISH TITLE',
        body: 'SERVER ENGLISH BODY',
        metadata: {'bodyKey': bodyKey, 'bodyParams': bodyParams},
      );

  Map<String, dynamic> arb(String code) =>
      jsonDecode(File('lib/l10n/app_$code.arb').readAsStringSync())
          as Map<String, dynamic>;

  test('app_first_used has its own title and category label in all 7 catalogs', () {
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      expect(serverAlertCategories, contains('app_first_used'), reason: code);
      expect(l10n.alertCategory('app_first_used'), l10n.alertTitleAppFirstUsed,
          reason: '$code category label');
      expect(
        l10n.alertTitleFor('app_first_used', 'SERVER ENGLISH TITLE',
            isEnglish: code.startsWith('en')),
        l10n.alertTitleAppFirstUsed,
        reason: '$code title',
      );
      expect(l10n.alertTitleAppFirstUsed.trim(), isNotEmpty, reason: code);
    }
  });

  test('the first-use body names the app and the child, isolated, in all 7 locales', () {
    final alert = appAlert(
      category: 'app_first_used',
      bodyKey: 'alertBodyAppFirstUsed',
      bodyParams: {'app': 'Minecraft', 'child': 'Sara'},
    );
    for (final code in kSupportedLanguageCodes) {
      final out = formatGeneralAlertBody(
        alert,
        l10n: catalogs[code]!,
        localeName: code,
        childName: 'Sara',
      );
      expect(out, contains('\u2068Minecraft\u2069'), reason: '$code app FSI');
      expect(out, contains('\u2068Sara\u2069'), reason: '$code child FSI');
      expect(out, isNot('SERVER ENGLISH BODY'), reason: '$code leaked server English');
    }
  });

  test('a missing app label or an unknown child takes the NoName line, never English', () {
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final noApp = appAlert(
        category: 'app_first_used',
        bodyKey: 'alertBodyAppFirstUsed',
        bodyParams: const {},
      );
      expect(
        formatGeneralAlertBody(noApp, l10n: l10n, localeName: code, childName: 'Sara'),
        l10n.alertBodyAppFirstUsedNoName,
        reason: '$code no app',
      );

      final noChild = appAlert(
        category: 'app_first_used',
        bodyKey: 'alertBodyAppFirstUsed',
        bodyParams: const {'app': 'Minecraft'},
      );
      expect(
        formatGeneralAlertBody(noChild, l10n: l10n, localeName: code),
        l10n.alertBodyAppFirstUsedNoName,
        reason: '$code no child',
      );
    }
  });

  test('the install body says installed, not requested, in all 7 locales', () {
    final alert = appAlert(
      category: 'install_request',
      bodyKey: 'alertBodyAppInstalled',
      bodyParams: {'app': 'Minecraft', 'child': 'Sara'},
    );
    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;
      final out = formatGeneralAlertBody(
        alert,
        l10n: l10n,
        localeName: code,
        childName: 'Sara',
      );
      expect(out, contains('\u2068Minecraft\u2069'), reason: '$code app FSI');
      expect(out, contains('\u2068Sara\u2069'), reason: '$code child FSI');
      expect(out, isNot('SERVER ENGLISH BODY'), reason: '$code leaked server English');

      final noApp = appAlert(
        category: 'install_request',
        bodyKey: 'alertBodyAppInstalled',
      );
      expect(
        formatGeneralAlertBody(noApp, l10n: l10n, localeName: code),
        l10n.alertBodyInstallNoName,
        reason: '$code install no app',
      );
    }
  });

  // Neon's adcfca98 finding 1: the unit rows above fabricated `bodyKey`, so they passed while a real alert
  // rendered the agent's English in all seven locales. These are the shapes the producers actually send —
  // no `bodyKey`, no `bodyParams`, just `packageId` and maybe `appName` — and the row must still localize.
  test('a real alert with no bodyKey localizes from its category, per the label the agent sent', () {
    Alert rawAlert({
      required String category,
      String? appName,
    }) =>
        Alert(
          id: 'a-raw',
          childId: 'child-1',
          severity: 'info',
          category: category,
          title: 'SERVER ENGLISH TITLE',
          body: 'SERVER ENGLISH BODY',
          metadata: {
            'packageId': 'com.example.maps',
            if (appName != null) 'appName': appName,
          },
        );

    for (final code in kSupportedLanguageCodes) {
      final l10n = catalogs[code]!;

      final firstUse = formatGeneralAlertBody(
        rawAlert(category: 'app_first_used', appName: 'Maps'),
        l10n: l10n,
        localeName: code,
        childName: 'Sara',
      );
      expect(firstUse, contains('\u2068Maps\u2069'), reason: '$code unkeyed first use');
      expect(firstUse, isNot('SERVER ENGLISH BODY'), reason: '$code unkeyed first use leaked English');

      final installed = formatGeneralAlertBody(
        rawAlert(category: 'install_request', appName: 'Maps'),
        l10n: l10n,
        localeName: code,
        childName: 'Sara',
      );
      expect(installed, contains('\u2068Maps\u2069'), reason: '$code unkeyed install');
      expect(installed, isNot('SERVER ENGLISH BODY'), reason: '$code unkeyed install leaked English');

      // The Bureau's rule, on the row as an older agent sends it: a package id is not an app name.
      final asPackageId = formatGeneralAlertBody(
        rawAlert(category: 'app_first_used', appName: 'com.example.maps'),
        l10n: l10n,
        localeName: code,
        childName: 'Sara',
      );
      expect(asPackageId, l10n.alertBodyAppFirstUsedNoName, reason: '$code package id as label');
    }
  });

  test('the retired alertBodyInstallRequest key is gone from every catalog', () {
    for (final code in kSupportedLanguageCodes) {
      final decoded = arb(code);
      expect(decoded.containsKey('alertBodyInstallRequest'), isFalse,
          reason: 'app_$code.arb still carries the retired install body');
      for (final key in const [
        'alertTitleAppFirstUsed',
        'alertBodyAppFirstUsed',
        'alertBodyAppFirstUsedNoName',
        'alertBodyAppInstalled',
        'alertBodyInstallNoName',
      ]) {
        expect(decoded[key], isA<String>(), reason: 'app_$code.arb missing $key');
        expect((decoded[key] as String).trim(), isNotEmpty,
            reason: 'app_$code.arb empty $key');
      }
    }
  });
}
