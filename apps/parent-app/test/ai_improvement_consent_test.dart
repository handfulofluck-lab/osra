import 'package:flutter_test/flutter_test.dart';

import 'package:familyshield_parent/features/auth/consent_copy.dart';

/// F1 (#1305): a separate, unticked AI-training opt-in that is only ever shown when both the build and the
/// server agree. Mutant: `compiled || served` — the box appears on a production build the lawyer has not
/// approved, or as an empty row against a server that serves no such purpose.
void main() {
  test('the AI-training box needs the flag and the served purpose together', () {
    expect(shouldShowAiImprovement(compiled: true, served: true), isTrue);
    expect(shouldShowAiImprovement(compiled: false, served: true), isFalse,
        reason: 'production is flag-off until the lawyer approves asking at sign-up');
    expect(shouldShowAiImprovement(compiled: true, served: false), isFalse,
        reason: 'a build with the flag on must not render an empty or invented box');
  });

  test('the flag is off unless a build passes the define', () {
    // Production builds do not pass it; staging does. This row fails if the default is flipped.
    expect(kAiImprovementConsentVisible, isFalse);
  });
}
