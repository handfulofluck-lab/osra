import 'dart:convert';
import 'dart:io';

import 'package:familyshield_parent/api/models.dart';
import 'package:familyshield_parent/features/alerts/alert_detail_screen.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:familyshield_parent/providers/locale_provider.dart' show kSupportedLanguageCodes;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

/// #1372: the app's half of the message before a child without consent is deleted.
void main() {
  setUpAll(initializeDateFormatting);

  // What `tellBeforeDeletion` in services/api/src/lib/consentWaitNotice.ts sends. It is 21 January in New York.
  Alert alert([Map<String, dynamic> params = const {}]) => Alert.fromJson({
        'id': 'al-consent-wait',
        'childId': 'child-1',
        'severity': 'warning',
        'category': 'consent_wait',
        'title': 'SERVER ENGLISH TITLE',
        'body': 'SERVER ENGLISH BODY',
        'createdAt': '2027-01-15T03:00:00.000Z',
        'acknowledged': false,
        'metadata': {
          'bodyKey': 'alertBodyConsentWait',
          'bodyParams': {'child': 'Maya', 'deletedOn': '2027-01-22T03:00:00.000Z', 'timeZone': 'America/New_York', ...params},
        },
      });
  String body(String code, [Map<String, dynamic> params = const {}]) =>
      formatGeneralAlertBody(alert(params), l10n: lookupAppLocalizations(Locale(code)), localeName: code);

  // Mutants: this phone's own day, or UTC's; the server's English in another language; an unknown title.
  for (final code in kSupportedLanguageCodes) {
    test('$code: names the child and the family\'s day, under the email\'s title', () {
      final l10n = lookupAppLocalizations(Locale(code));
      final email = jsonDecode(File('../../services/api/data/email-l10n/$code.json').readAsStringSync()) as Map<String, dynamic>;
      expect(l10n.alertTitleFor('consent_wait', 'SERVER ENGLISH TITLE', isEnglish: code == 'en'), email['consentWaitTitle']);
      expect(l10n.alertCategory('consent_wait'), email['consentWaitTitle']);
      expect(body(code), allOf(contains('\u2068Maya\u2069'), contains('21 '), contains('2027'), contains('America/New_York')));
      expect(body(code), allOf(isNot(contains('22 ')), isNot(contains('SERVER'))));
    });

    test('$code: without a day it can read, only English shows the server\'s text', () {
      expect(body(code, {'deletedOn': 'soon'}), code == 'en' ? 'SERVER ENGLISH BODY' : '');
    });
  }
}
