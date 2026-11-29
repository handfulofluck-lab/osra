import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/mfa_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../theme/app_tokens.dart';
import '../onboarding/onboarding_messages.dart';
import 'mfa_recovery_screen.dart';
import 'mfa_reset_request_screen.dart';

/// Second step of sign-in when `POST /v1/auth/login` answers `401 mfa_sms_required`
/// (`#1305` item 13 / ADR-0052).
///
/// Displays only the masked phone ending (wrapped in LTR directionality so `***33`
/// never reverses in Arabic RTL), accepts a 6-digit code with Arabic-Indic digit
/// normalisation, maps every API error code to a plain localized sentence, and
/// links directly to recovery codes and MFA reset when SMS is unavailable.
class SmsLoginVerifyScreen extends ConsumerStatefulWidget {
  const SmsLoginVerifyScreen({
    super.key,
    required this.email,
    required this.password,
    this.onboarding = false,
  });

  final String email;
  final String password;
  final bool onboarding;

  @override
  ConsumerState<SmsLoginVerifyScreen> createState() => _SmsLoginVerifyScreenState();
}

class _SmsLoginVerifyScreenState extends ConsumerState<SmsLoginVerifyScreen> {
  final _code = TextEditingController();
  bool _resending = false;

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _verify(String challengeId) async {
    final normalized = normalizeDigits(_code.text).trim();
    if (normalized.length != 6) return;
    await ref.read(authProvider.notifier).verifySmsLogin(
          challengeId: challengeId,
          code: normalized,
        );
    if (!mounted) return;
    if (ref.read(authProvider).isAuthenticated) {
      if (widget.onboarding) {
        ref.read(onboardingProvider.notifier).signedIn();
      }
      ref.read(loginNoticeProvider.notifier).state = null;
      if (Navigator.of(context).canPop()) {
        Navigator.of(context).pop(true);
      } else {
        GoRouter.maybeOf(context)?.go('/');
      }
    }
  }

  Future<void> _resend() async {
    setState(() => _resending = true);
    try {
      await ref.read(authProvider.notifier).login(widget.email, widget.password);
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final theme = Theme.of(context);
    final auth = ref.watch(authProvider);
    final challenge = auth.pendingSmsChallenge;
    final masked = challenge?.maskedPhone ?? '***';
    final errorText = auth.error != null ? onboardingAuthError(l10n, auth.error!) : null;
    final codeDigits = normalizeDigits(_code.text).trim();
    final canSubmit = !auth.loading && !_resending && challenge != null && codeDigits.length == 6;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          l10n.phoneMfaLoginTitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        leading: BackButton(
          onPressed: () {
            ref.read(authProvider.notifier).clearPendingSmsChallenge();
            Navigator.of(context).pop();
          },
        ),
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    l10n.phoneMfaLoginSubtitle,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: AppSpace.sm),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpace.md,
                        vertical: AppSpace.sm,
                      ),
                      child: Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: AppSpace.xs,
                        runSpacing: AppSpace.xs,
                        children: [
                          const Icon(Icons.sms_outlined, size: 20),
                          Text(
                            l10n.phoneMfaSentToLabel,
                            style: theme.textTheme.bodyMedium,
                          ),
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              masked,
                              key: const ValueKey('smsLoginMaskedPhone'),
                              style: theme.textTheme.titleMedium,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpace.lg),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: TextField(
                      key: const ValueKey('smsLoginCodeField'),
                      controller: _code,
                      keyboardType: TextInputType.number,
                      maxLength: 6,
                      autofillHints: const [AutofillHints.oneTimeCode],
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) {
                        if (canSubmit) _verify(challenge.challengeId);
                      },
                      decoration: InputDecoration(
                        labelText: l10n.phoneMfaCodeLabel,
                        helperText: l10n.phoneMfaLoginCodeHelper,
                        helperMaxLines: 3,
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                      ),
                    ),
                  ),
                  if (errorText != null) ...[
                    const SizedBox(height: AppSpace.md),
                    Text(
                      errorText,
                      key: const ValueKey('smsLoginError'),
                      style: theme.textTheme.bodyMedium?.copyWith(color: tokens.danger),
                    ),
                  ],
                  const SizedBox(height: AppSpace.lg),
                  FilledButton.icon(
                    key: const ValueKey('smsLoginSubmit'),
                    onPressed: canSubmit ? () => _verify(challenge.challengeId) : null,
                    icon: auth.loading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.verified_user_outlined),
                    label: Text(l10n.phoneMfaVerifyAndSignIn),
                  ),
                  const SizedBox(height: AppSpace.sm),
                  OutlinedButton.icon(
                    key: const ValueKey('smsLoginResend'),
                    onPressed: (auth.loading || _resending) ? null : _resend,
                    icon: _resending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.refresh),
                    label: Text(l10n.phoneMfaResendCode),
                  ),
                  const SizedBox(height: AppSpace.lg),
                  Text(
                    l10n.phoneMfaNoAccessHeading,
                    style: theme.textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: AppSpace.xs),
                  TextButton(
                    key: const ValueKey('smsLoginUseRecovery'),
                    onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
                      builder: (_) => const MfaRecoveryScreen(),
                    )),
                    child: Text(l10n.phoneMfaUseRecoveryCode),
                  ),
                  TextButton(
                    key: const ValueKey('smsLoginStartReset'),
                    onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
                      builder: (_) => const MfaResetRequestScreen(),
                    )),
                    child: Text(l10n.mfaResetSettingsEntry),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
