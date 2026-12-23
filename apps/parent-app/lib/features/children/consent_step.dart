import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';

/// The method every consent record made by this app carries (#1291, Karim 11 Dec): the parent's own
/// declaration, the tick-box. The server also still accepts `sms_plus`, `kba`, `face_match` and
/// `credit_card` so that older app builds keep working, but no check ever ran behind those names, and
/// this app no longer sends or shows them.
const String kConsentDeclarationMethod = 'checkbox_attestation';

/// The consent part of a request, only ever built once both boxes are ticked.
Map<String, dynamic> consentPayload(String jurisdiction) =>
    {'method': kConsentDeclarationMethod, 'jurisdiction': jurisdiction, 'childAgreed': true};

/// The second box, in every country (legal pack Schedule 3.2, #1374): the parent explained OSRA to the child and the
/// child agreed. It is the parent's statement; the notice on the child's phone never records an agreement.
class ChildAgreementCheck extends StatelessWidget {
  final bool agreed;

  /// Null disables the box (while a request is running).
  final ValueChanged<bool>? onChanged;
  final FocusNode? focusNode;

  /// Shown under the box, and read out, when the parent tries to go on without it.
  final String? errorText;

  const ChildAgreementCheck({super.key, required this.agreed, required this.onChanged, this.focusNode, this.errorText});

  @override
  Widget build(BuildContext context) {
    final onChanged = this.onChanged;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CheckboxListTile(
          key: const ValueKey('childAgreed'),
          focusNode: focusNode,
          value: agreed,
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
          onChanged: onChanged == null ? null : (value) => onChanged(value ?? false),
          title: Text(context.l10n.childAgreedConfirm),
        ),
        if (errorText != null)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(bottom: AppSpace.sm),
              child: Text(
                errorText!,
                key: const ValueKey('childAgreedError'),
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: context.tokens.danger),
              ),
            ),
          ),
      ],
    );
  }
}

/// The parent's declaration: a notice, the tick-box "I'm this child's parent or legal guardian." and the
/// [ChildAgreementCheck] under it.
///
/// It replaces the four-method picker (#1291). The sentence is the one the add-child screen already
/// uses (`p04GuardianConfirm`), so a parent is asked the same thing wherever consent is given: adding a
/// child, and giving consent again on the consent screen. It is a controlled widget: the owner holds
/// [affirmed] and [childAgreed] and keeps its confirm button disabled until both boxes are ticked. Nothing more is shown
/// while it is unticked (UI/UX Bureau on #1676: the notice already says it); the owner puts
/// [declarationHint] on its disabled button for screen readers.
///
/// **Jurisdiction deliberately stays out.** The consent screen offers no region choice at all:
/// `POST /v1/family/children/:id/consent` refuses any jurisdiction other than the family's
/// (`family.ts`, `428 consent_jurisdiction_mismatch`), so a choice there would only be a way to fail.
class GuardianDeclaration extends StatelessWidget {
  /// Whether the box is ticked.
  final bool affirmed;

  /// Called when the parent ticks or unticks the box; null disables it (while a request is running).
  final ValueChanged<bool>? onChanged;

  final bool childAgreed;
  final ValueChanged<bool>? onChildAgreed;

  /// The line above the boxes.
  final String notice;

  const GuardianDeclaration({
    super.key,
    required this.affirmed,
    required this.onChanged,
    required this.childAgreed,
    required this.onChildAgreed,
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
        ChildAgreementCheck(agreed: childAgreed, onChanged: onChildAgreed),
      ],
    );
  }
}

/// Why the confirm button is off, for a screen reader; null when both boxes are ticked.
String? declarationHint(AppLocalizations l10n, {required bool affirmed, required bool childAgreed}) => !affirmed
    ? l10n.p04GuardianRequired
    : childAgreed
        ? null
        : l10n.childAgreedRequired;
