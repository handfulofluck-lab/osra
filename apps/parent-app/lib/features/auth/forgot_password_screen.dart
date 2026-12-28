import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/password_reset_api.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';

final passwordResetApiProvider =
    Provider<PasswordResetApi>((ref) => PasswordResetApi(ref.watch(apiClientProvider)));

/// #1443 "Forgot password?": email in, link out. The confirmation is the same
/// whether or not the address has an account, exactly as the server answers.
/// An account created for a parent uses this to set their own password.
class ForgotPasswordScreen extends ConsumerStatefulWidget {
  const ForgotPasswordScreen({super.key, this.initialEmail = ''});

  final String initialEmail;

  @override
  ConsumerState<ForgotPasswordScreen> createState() => _ForgotPasswordScreenState();
}

class _ForgotPasswordScreenState extends ConsumerState<ForgotPasswordScreen> {
  late final _email = TextEditingController(text: widget.initialEmail);
  bool _sending = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  String _failureText(AppLocalizations l10n, PasswordResetFailure kind) => switch (kind) {
        PasswordResetFailure.invalidEmail => l10n.forgotPasswordInvalidEmail,
        PasswordResetFailure.unavailable => l10n.forgotPasswordUnavailable,
        PasswordResetFailure.network => l10n.forgotPasswordNetwork,
      };

  Future<void> _submit() async {
    final l10n = context.l10n;
    final email = _email.text.trim();
    if (email.isEmpty) {
      setState(() => _error = l10n.forgotPasswordEmailRequired);
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await ref.read(passwordResetApiProvider).request(email);
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sent = true;
      });
    } on PasswordResetException catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = _failureText(l10n, e.kind);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: fittingAppBar(context, title: l10n.forgotPasswordTitle),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            if (_sent) ...[
              Icon(Icons.mark_email_read_outlined, size: 48, color: theme.colorScheme.primary),
              const SizedBox(height: AppSpace.md),
              Text(
                l10n.forgotPasswordSent,
                key: const ValueKey('forgotPasswordSent'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge,
              ),
              const SizedBox(height: AppSpace.lg),
              FilledButton(
                key: const ValueKey('forgotPasswordBack'),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(l10n.forgotPasswordBackToSignIn),
              ),
            ] else ...[
              Text(l10n.forgotPasswordIntro, style: theme.textTheme.bodyMedium),
              const SizedBox(height: AppSpace.lg),
              FittingLabel(
                label: l10n.emailLabel,
                builder: (context, label) => TextField(
                  key: const ValueKey('forgotPasswordEmail'),
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: const [AutofillHints.email],
                  decoration: InputDecoration(
                    labelText: label,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  ),
                  onSubmitted: (_) {
                    if (!_sending) _submit();
                  },
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpace.md),
                Text(
                  _error!,
                  key: const ValueKey('forgotPasswordError'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: context.tokens.danger),
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              FilledButton.icon(
                key: const ValueKey('forgotPasswordSubmit'),
                onPressed: _sending ? null : _submit,
                icon: _sending
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send_outlined),
                label: Text(l10n.forgotPasswordSubmit),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
