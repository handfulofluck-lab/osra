import 'package:flutter/material.dart';

import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';

/// What the parent typed to prove who they are: the account password, a code
/// from the current authenticator, or both. See [ReauthAsk].
@immutable
class ReauthProof {
  final String password;
  final String code;

  /// In place of [code], see [ReauthAsk.message].
  final String recoveryCode;

  const ReauthProof({this.password = '', this.code = '', this.recoveryCode = ''});

  bool get isEmpty => password.trim().isEmpty && code.trim().isEmpty;
}

/// What the API asks for before the step the dialog is for.
enum ReauthAsk {
  /// One of the two is enough.
  either,

  /// The parent has no authenticator app, so there is no code to ask for.
  password,

  /// A new authenticator or new recovery codes, for a parent who has an
  /// authenticator (#894).
  both,

  /// The same for a parent with two steps and no authenticator: the password,
  /// then a code from a message or a recovery code. `showMfaChangeProof` asks.
  message,
}

/// Returns null when the parent cancels — the caller must then do nothing
/// rather than retrying the privileged call without proof.
///
/// [explanation] replaces the sentence above the fields.
Future<ReauthProof?> showReauthDialog(BuildContext context,
    {ReauthAsk ask = ReauthAsk.either, String? explanation}) {
  return showDialog<ReauthProof>(
    context: context,
    builder: (_) => ReauthDialog(ask: ask, explanation: explanation),
  );
}

class ReauthDialog extends StatefulWidget {
  const ReauthDialog({super.key, this.ask = ReauthAsk.either, this.explanation});

  final ReauthAsk ask;
  final String? explanation;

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

  bool get _passwordOnly => widget.ask == ReauthAsk.password;

  String _askText(AppLocalizations l10n) => switch (widget.ask) {
        ReauthAsk.either => l10n.mfaReauthRequired,
        ReauthAsk.password => l10n.mfaReauthPasswordRequired,
        ReauthAsk.both || ReauthAsk.message => l10n.mfaReauthBoth,
      };

  void _submit() {
    final proof = ReauthProof(
        password: _password.text, code: normalizeDigits(_code.text.trim()));
    final missing = switch (widget.ask) {
      ReauthAsk.either => proof.isEmpty,
      ReauthAsk.password => proof.password.trim().isEmpty,
      ReauthAsk.both || ReauthAsk.message => proof.password.trim().isEmpty || proof.code.isEmpty,
    };
    if (missing) {
      setState(() => _error = _askText(context.l10n));
      return;
    }
    Navigator.of(context)
        .pop(_passwordOnly ? ReauthProof(password: proof.password) : proof);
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
          Text(widget.explanation ?? _askText(l10n)),
          const SizedBox(height: AppSpace.md),
          FittingLabel(
            label: l10n.accountPasswordLabel,
            alwaysAbove: true,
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
          if (!_passwordOnly) ...[
            const SizedBox(height: AppSpace.md),
            FittingLabel(
              label: l10n.mfaReauthCode,
              // The password's name above stands above its field too.
              alwaysAbove: true,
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
