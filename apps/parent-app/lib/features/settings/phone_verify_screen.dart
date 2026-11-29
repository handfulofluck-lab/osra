import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/phone_mfa_api.dart';
import '../../core/digits.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/mfa_provider.dart';
import '../../theme/app_tokens.dart';
import 'phone_mfa_messages.dart';
import 'reauth_dialog.dart';

/// Verifies a parent's phone number for the first time or replaces an already
/// verified phone number (`#1305` item 13 / ADR-0052).
///
/// - Changing an already-verified number requires re-authentication (TOTP code
///   if TOTP is enrolled, or account password otherwise) via [showReauthDialog],
///   and revokes every active session upon confirmation.
/// - Never displays the raw phone number once masked; masks and E.164 inputs
///   stay LTR even in Arabic RTL layouts.
class PhoneVerifyScreen extends ConsumerStatefulWidget {
  const PhoneVerifyScreen({
    super.key,
    this.isChange = false,
    this.currentMaskedPhone,
  });

  final bool isChange;
  final String? currentMaskedPhone;

  @override
  ConsumerState<PhoneVerifyScreen> createState() => _PhoneVerifyScreenState();
}

class _PhoneVerifyScreenState extends ConsumerState<PhoneVerifyScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;
  PhoneMfaFailureKind? _error;
  PhoneStartResult? _challenge;
  ReauthProof? _cachedProof;

  @override
  void dispose() {
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  String _normalizedPhone() {
    final raw = normalizeDigits(_phone.text).trim();
    return raw.replaceAll(RegExp(r'[\s\-\(\)]'), '');
  }

  Future<void> _start({bool forceReauthPrompt = false}) async {
    final phone = _normalizedPhone();
    if (!RegExp(r'^\+[1-9]\d{6,14}$').hasMatch(phone)) {
      setState(() => _error = PhoneMfaFailureKind.invalidPhoneNumber);
      return;
    }

    ReauthProof? proof = _cachedProof;
    if (widget.isChange && (proof == null || forceReauthPrompt)) {
      proof = await showReauthDialog(context);
      if (proof == null || !mounted) return;
      _cachedProof = proof;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref.read(phoneMfaApiProvider).startPhoneVerification(
            phoneNumber: phone,
            password: proof?.password,
            code: proof?.code,
          );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _challenge = result;
        _code.clear();
      });
    } on PhoneMfaFailure catch (failure) {
      if (!mounted) return;
      if (failure.kind == PhoneMfaFailureKind.reauthRequired) {
        _cachedProof = null;
      }
      setState(() {
        _busy = false;
        _error = failure.kind;
      });
    }
  }

  Future<void> _confirm() async {
    final challenge = _challenge;
    if (challenge == null) return;
    final normalizedCode = normalizeDigits(_code.text).trim();
    if (normalizedCode.length != 6) {
      setState(() => _error = PhoneMfaFailureKind.invalidCode);
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref.read(phoneMfaApiProvider).confirmPhoneVerification(
            challengeId: challenge.challengeId,
            code: normalizedCode,
          );
      if (!mounted) return;
      ref.invalidate(phoneMfaStatusProvider);
      if (result.sessionsRevoked) {
        // Changing a verified phone revokes every session (#1252 / #1323).
        ref.read(loginNoticeProvider.notifier).state = kLoginNoticeMfaSessionEnded;
        await ref.read(authProvider.notifier).logout();
        if (!mounted) return;
        Navigator.of(context).pop(true);
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(context.l10n.phoneMfaVerifiedSuccess)),
      );
      Navigator.of(context).pop(true);
    } on PhoneMfaFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = failure.kind;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final tokens = context.tokens;
    final challenge = _challenge;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isChange ? l10n.phoneMfaChangeTitle : l10n.phoneMfaVerifyTitle,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            if (widget.isChange && widget.currentMaskedPhone != null) ...[
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.md),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppSpace.xs,
                    runSpacing: AppSpace.xs,
                    children: [
                      const Icon(Icons.phone_outlined, size: 20),
                      Text(l10n.phoneMfaCurrentNumberLabel, style: theme.textTheme.bodyMedium),
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          widget.currentMaskedPhone!,
                          key: const ValueKey('phoneVerifyCurrentMasked'),
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.md),
              Text(
                l10n.phoneMfaChangeWarning,
                style: theme.textTheme.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
              ),
              const SizedBox(height: AppSpace.lg),
            ],
            if (challenge == null) ...[
              Text(l10n.phoneMfaEnterNumberIntro, style: theme.textTheme.bodyMedium),
              const SizedBox(height: AppSpace.md),
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(
                  key: const ValueKey('phoneVerifyNumberField'),
                  controller: _phone,
                  keyboardType: TextInputType.phone,
                  autofillHints: const [AutofillHints.telephoneNumber],
                  enabled: !_busy,
                  onSubmitted: (_) => _start(),
                  decoration: InputDecoration(
                    labelText: l10n.phoneMfaNumberLabel,
                    hintText: '+971501234567',
                    helperText: l10n.phoneMfaNumberHelper,
                    helperMaxLines: 3,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpace.md),
                Text(
                  phoneMfaFailureText(l10n, _error!),
                  key: const ValueKey('phoneVerifyError'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: tokens.danger),
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              FilledButton.icon(
                key: const ValueKey('phoneVerifySendCode'),
                onPressed: _busy ? null : () => _start(),
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sms_outlined),
                label: Text(l10n.phoneMfaSendCode),
              ),
            ] else ...[
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpace.xs,
                runSpacing: AppSpace.xs,
                children: [
                  Text(l10n.phoneMfaSentToLabel, style: theme.textTheme.bodyMedium),
                  Directionality(
                    textDirection: TextDirection.ltr,
                    child: Text(
                      challenge.maskedPhone,
                      key: const ValueKey('phoneVerifyChallengeMasked'),
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpace.md),
              Directionality(
                textDirection: TextDirection.ltr,
                child: TextField(
                  key: const ValueKey('phoneVerifyCodeField'),
                  controller: _code,
                  keyboardType: TextInputType.number,
                  maxLength: 6,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  enabled: !_busy,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _confirm(),
                  decoration: InputDecoration(
                    labelText: l10n.phoneMfaCodeLabel,
                    helperText: l10n.phoneMfaVerifyCodeHelper,
                    helperMaxLines: 3,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  ),
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpace.md),
                Text(
                  phoneMfaFailureText(l10n, _error!),
                  key: const ValueKey('phoneVerifyError'),
                  style: theme.textTheme.bodyMedium?.copyWith(color: tokens.danger),
                ),
              ],
              const SizedBox(height: AppSpace.lg),
              FilledButton.icon(
                key: const ValueKey('phoneVerifyConfirmButton'),
                onPressed: _busy ? null : _confirm,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check),
                label: Text(l10n.phoneMfaConfirmNumber),
              ),
              const SizedBox(height: AppSpace.sm),
              OutlinedButton.icon(
                key: const ValueKey('phoneVerifyResendButton'),
                onPressed: _busy ? null : () => _start(),
                icon: const Icon(Icons.refresh),
                label: Text(l10n.phoneMfaResendCode),
              ),
              const SizedBox(height: AppSpace.xs),
              TextButton(
                key: const ValueKey('phoneVerifyEditNumberButton'),
                onPressed: _busy
                    ? null
                    : () => setState(() {
                          _challenge = null;
                          _error = null;
                          _code.clear();
                        }),
                child: Text(l10n.phoneMfaUseDifferentNumber),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
