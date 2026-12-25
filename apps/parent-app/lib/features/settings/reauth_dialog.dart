import 'package:flutter/material.dart';

import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';

/// The #139 proof of parentage: the account password, or a code from the
/// current authenticator. The API accepts either; the dialog requires at least
/// one and refuses to send an empty proof.
@immutable
class ReauthProof {
  final String password;
  final String code;

  const ReauthProof({this.password = '', this.code = ''});

  bool get isEmpty => password.trim().isEmpty && code.trim().isEmpty;
}

/// Returns null when the parent cancels — the caller must then do nothing
/// rather than retrying the privileged call without proof.
///
/// [passwordOnly] is for a parent with no authenticator app: the API can then
/// accept only the account password, so the code field is not shown and the
/// words ask for the password alone (osra-security#150 hardening).
Future<ReauthProof?> showReauthDialog(BuildContext context,
    {bool passwordOnly = false}) {
  return showDialog<ReauthProof>(
    context: context,
    builder: (_) => ReauthDialog(passwordOnly: passwordOnly),
  );
}

class ReauthDialog extends StatefulWidget {
  const ReauthDialog({super.key, this.passwordOnly = false});

  final bool passwordOnly;

  @override
  State<ReauthDialog> createState() => _ReauthDialogState();
}

class _ReauthDialogState extends State<ReauthDialog> {
  final _password = TextEditingController();
  final _code = TextEditingController();
  bool _obscured = true;
  String? _error;

  @override
  void dispose() {
    _password.dispose();
    _code.dispose();
    super.dispose();
  }

  void _submit() {
    final proof = ReauthProof(
        password: _password.text, code: normalizeDigits(_code.text.trim()));
    final missing =
        widget.passwordOnly ? proof.password.trim().isEmpty : proof.isEmpty;
    if (missing) {
      setState(() => _error = widget.passwordOnly
          ? context.l10n.mfaReauthPasswordRequired
          : context.l10n.mfaReauthRequired);
      return;
    }
    Navigator.of(context).pop(
        widget.passwordOnly ? ReauthProof(password: proof.password) : proof);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.mfaReauthTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(widget.passwordOnly
              ? l10n.mfaReauthPasswordExplanation
              : l10n.mfaReauthExplanation),
          const SizedBox(height: AppSpace.md),
          FittingLabel(
            label: l10n.passwordLabel,
            iconsInField: 1,
            width: FittingLabel.dialogFieldWidth(context),
            builder: (context, label) => TextField(
              key: const ValueKey('reauthPassword'),
              controller: _password,
              obscureText: _obscured,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(
                labelText: label,
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  tooltip: _obscured ? l10n.showPassword : l10n.hidePassword,
                  icon: Icon(_obscured ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _obscured = !_obscured),
                ),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ),
          if (!widget.passwordOnly) ...[
            const SizedBox(height: AppSpace.md),
            FittingLabel(
              label: l10n.mfaReauthCode,
              width: FittingLabel.dialogFieldWidth(context),
              builder: (context, label) => TextField(
                key: const ValueKey('reauthCode'),
                controller: _code,
                keyboardType: TextInputType.number,
                autofillHints: const [AutofillHints.oneTimeCode],
                decoration: InputDecoration(
                  labelText: label,
                  border: const OutlineInputBorder(),
                ),
                onSubmitted: (_) => _submit(),
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppSpace.md),
            Text(
              _error!,
              key: const ValueKey('reauthError'),
              style: TextStyle(color: context.tokens.danger),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const ValueKey('reauthConfirm'),
          onPressed: _submit,
          child: Text(l10n.continueLabel),
        ),
      ],
    );
  }
}
