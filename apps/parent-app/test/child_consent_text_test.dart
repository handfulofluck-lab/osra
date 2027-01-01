import 'package:familyshield_parent/features/children/consent_step.dart';
import 'package:familyshield_parent/l10n/l10n.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The server keeps the words of each text under these names, so a name that changes alone leaves the record empty.
/// Mutants: send 'en' whatever the app's language is; rename a version here but not on the server.
void main() {
  test('each text names its version and the language on the page', () {
    for (final code in ['en', 'ar', 'fr', 'id', 'ms', 'tr', 'ur']) {
      final l10n = lookupAppLocalizations(Locale(code));
      expect(ChildConsentText.add.shownIn(l10n), {'version': 'child-add-v1', 'locale': code});
      expect(ChildConsentText.addBoxOnly.shownIn(l10n), {'version': 'child-add-box-v1', 'locale': code});
      expect(ChildConsentText.again.shownIn(l10n), {'version': 'child-again-v1', 'locale': code});
    }
  });
}
