import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/phone_mfa_api.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/phone_mfa_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import 'phone_mfa_messages.dart';
import 'phone_verify_screen.dart' show phoneEnding;
import 'reauth_dialog.dart';

/// The proof for a new authenticator and for new recovery codes (#894). A parent
/// with two steps and no authenticator types the password, then a code from a
/// message or a recovery code. Null when the parent cancels.
Future<ReauthProof?> showMfaChangeProof(BuildContext context, {required ReauthAsk ask, String? explanation}) async {
  if (ask != ReauthAsk.message) return showReauthDialog(context, ask: ask, explanation: explanation);
  var text = explanation;
  while (true) {
    final password = await showReauthDialog(context, ask: ReauthAsk.password, explanation: text);
    if (password == null || !context.mounted) return null;
    final result = await showDialog<_Result>(
      context: context,
      builder: (_) => _MessageCodeDialog(password: password.password),
    );
    if (result == null || !context.mounted) return null;
    if (result.proof case final proof?) return proof;
    text = context.l10n.mfaReauthPasswordFailed;
  }
}

/// No [proof]: the server refused the password.
class _Result {
  final ReauthProof? proof;
  const _Result([this.proof]);
}

class _MessageCodeDialog extends ConsumerStatefulWidget {
  const _MessageCodeDialog({required this.password});

  final String password;

  @override
  ConsumerState<_MessageCodeDialog> createState() => _MessageCodeDialogState();
}

class _MessageCodeDialogState extends ConsumerState<_MessageCodeDialog> {
  final _code = TextEditingController();
  Timer? _timer;
  int _wait = 0;
  bool _sending = false;
  bool _recovery = false;
  ChangeCodeSent? _sent;
  String? _error;
  String _errorChannel = 'sms';

  @override
  void initState() {
    super.initState();
    _send();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _code.dispose();
    super.dispose();
  }

  void _startWait(int seconds) {
    _timer?.cancel();
    _wait = seconds;
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_wait <= 1) timer.cancel();
      setState(() => _wait = _wait <= 1 ? 0 : _wait - 1);
    });
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final sent = await ref.read(phoneMfaApiProvider).sendChangeCode(widget.password);
      if (!mounted) return;
      setState(() {
        _sent = sent;
        _sending = false;
      });
      _startWait(sent.resendAfterSeconds);
    } on PhoneMfaFailure catch (failure) {
      if (!mounted) return;
      if (failure.code == 'reauth_required') return Navigator.of(context).pop(const _Result());
      // A server from before this step, or a status that has changed since: the password is what it asks for.
      if (failure.statusCode == 404 || failure.code == 'code_not_needed') {
        return Navigator.of(context).pop(_Result(ReauthProof(password: widget.password)));
      }
      setState(() {
        _sending = false;
        _error = failure.code;
        _errorChannel = failure.channel ?? 'sms';
        // No message can come, so show the way that works.
        if (failure.code == 'phone_too_new' || failure.code == 'phone_not_verified') _recovery = true;
      });
      if (failure.code == 'sms_cooldown_active') _startWait(60);
    }
  }

  void _submit() {
    final typed = normalizeDigits(_code.text.trim());
    if (_recovery ? typed.isEmpty : !RegExp(r'^\d{6}$').hasMatch(typed)) {
      setState(() => _error = _recovery ? 'recovery_code_missing' : 'invalid_code');
      return;
    }
    Navigator.of(context).pop(_Result(ReauthProof(
      password: widget.password,
      code: _recovery ? '' : typed,
      recoveryCode: _recovery ? typed : '',
    )));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final sent = _sent;
    final error = _error;
    return AlertDialog(
      scrollable: true,
      title: Text(l10n.mfaReauthTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_recovery)
            Text(l10n.mfaMessageRecoveryBody)
          else if (sent != null)
            Text(
              sent.isWhatsApp
                  ? l10n.phoneWhatsAppCodeSent(phoneEnding(sent.maskedPhone))
                  : l10n.phoneCodeSent(phoneEnding(sent.maskedPhone)),
              key: const ValueKey('changeCodeSent'),
            ),
          const SizedBox(height: AppSpace.md),
          FittingLabel(
            label: _recovery ? l10n.mfaRecoveryCodeLabel : l10n.phoneCodeLabel,
            width: FittingLabel.dialogFieldWidth(context),
            builder: (context, label) => TextField(
              key: ValueKey(_recovery ? 'changeRecoveryCode' : 'changeCode'),
              controller: _code,
              keyboardType: _recovery ? TextInputType.text : TextInputType.number,
              textCapitalization: _recovery ? TextCapitalization.characters : TextCapitalization.none,
              autocorrect: false,
              autofillHints: _recovery ? null : const [AutofillHints.oneTimeCode],
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: label,
                hintText: _recovery ? l10n.mfaRecoveryCodeHint : null,
                border: const OutlineInputBorder(),
              ),
              onSubmitted: (_) => _submit(),
            ),
          ),
          if (error != null) ...[
            const SizedBox(height: AppSpace.md),
            Text(
              error == 'recovery_code_missing'
                  ? l10n.mfaMessageRecoveryBody
                  : phoneMfaErrorText(l10n, error, channel: sent?.channel ?? _errorChannel),
              key: const ValueKey('changeCodeError'),
              style: TextStyle(color: context.tokens.danger),
            ),
          ],
          const SizedBox(height: AppSpace.xs),
          if (!_recovery)
            TextButton(
              key: const ValueKey('changeCodeResend'),
              onPressed: _sending || _wait > 0 ? null : _send,
              child: Text(_wait > 0 ? l10n.phoneResendIn(_wait) : l10n.phoneResend, textAlign: TextAlign.center),
            ),
          TextButton(
            key: const ValueKey('changeCodeSwitch'),
            onPressed: () => setState(() {
              _recovery = !_recovery;
              _error = null;
              _code.clear();
            }),
            child: Text(
              _recovery ? l10n.mfaMessageUseMessage : l10n.mfaMessageUseRecovery,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.cancel)),
        FilledButton(
          key: const ValueKey('changeCodeConfirm'),
          onPressed: _submit,
          child: Text(l10n.continueLabel),
        ),
      ],
    );
  }
}
