import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// The method every consent record made by this app carries (#1291, Karim 11 Dec): the parent's own
/// declaration, the tick-box. The server also still accepts `sms_plus`, `kba`, `face_match` and
/// `credit_card` so that older app builds keep working, but no check ever ran behind those names, and
/// this app no longer sends or shows them.
const String kConsentDeclarationMethod = 'checkbox_attestation';

/// The texts a parent can be shown when giving consent for a child. The server keeps the words of each version in every
/// language (`services/api/src/lib/childConsentText.ts`) and compares them with this app's language files in a test.
/// Changing `consentNotice`, `consentRegrantNotice` or `p04GuardianConfirm` in any language needs a new version in both.
enum ChildConsentText {
  /// `consentNotice` above the box.
  add('child-add-v1'),

  /// The box alone.
  addBoxOnly('child-add-box-v1'),

  /// `consentRegrantNotice` above the box.
  again('child-again-v1');

  const ChildConsentText(this.version);
  final String version;

  /// Names the text for the consent record. The server looks up the words itself.
  Map<String, String> shownIn(AppLocalizations l10n) => {'version': version, 'locale': l10n.localeName};
}

/// The parent's declaration: a notice and the tick-box "I'm this child's parent or legal guardian."
///
/// It replaces the four-method picker (#1291). The sentence is the one the add-child screen already
/// uses (`p04GuardianConfirm`), so a parent is asked the same thing wherever consent is given: adding a
/// child, and giving consent again on the consent screen. It is a controlled widget: the owner holds
/// [affirmed] and keeps its confirm button disabled until the box is ticked. Nothing more is shown
/// while it is unticked (UI/UX Bureau on #1676: the notice already says it); the owner puts
/// `p04GuardianRequired` on its disabled button as the screen-reader hint.
///
/// **Jurisdiction deliberately stays out.** The consent screen offers no region choice at all:
/// `POST /v1/family/children/:id/consent` refuses any jurisdiction other than the family's
/// (`family.ts`, `428 consent_jurisdiction_mismatch`), so a choice there would only be a way to fail.
class GuardianDeclaration extends StatelessWidget {
  /// Whether the box is ticked.
  final bool affirmed;

  /// Called when the parent ticks or unticks the box; null disables it (while a request is running).
  final ValueChanged<bool>? onChanged;

  /// The line above the box.
  final String notice;

  const GuardianDeclaration({
    super.key,
    required this.affirmed,
    required this.onChanged,
    required this.notice,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final onChanged = this.onChanged;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(notice),
        const SizedBox(height: AppSpace.sm),
        CheckboxListTile(
          key: const ValueKey('guardianDeclaration'),
          value: affirmed,
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          onChanged: onChanged == null ? null : (value) => onChanged(value ?? false),
          title: Text(l10n.p04GuardianConfirm),
        ),
      ],
    );
  }
}
