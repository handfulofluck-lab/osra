import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/phone_mfa_api.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/mfa_provider.dart';
import '../../providers/phone_mfa_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import 'phone_mfa_messages.dart';
import 'reauth_dialog.dart';

/// #1305 item 13 / ADR-0052: add a phone number, or change the verified one, by a 6-digit text-message code.
///
/// Changing a verified number needs the account proof first (password, or the authenticator code when one is
/// set up), and the server then ends every session, this one included, so the screen signs the parent out
/// with a notice instead of leaving them on a dead session.
class PhoneVerifyScreen extends ConsumerStatefulWidget {
  const PhoneVerifyScreen({super.key, this.isChange = false});

  final bool isChange;

  @override
  ConsumerState<PhoneVerifyScreen> createState() => _PhoneVerifyScreenState();
}

class _PhoneVerifyScreenState extends ConsumerState<PhoneVerifyScreen> {
  final _phone = TextEditingController();
  final _code = TextEditingController();
  PhoneChallenge? _challenge;
  ReauthProof? _proof;
  bool _busy = false;
  String? _error;
  String? _errorChannel;
  Timer? _resendTimer;
  int _resendSecondsLeft = 0;

  @override
  void dispose() {
    _resendTimer?.cancel();
    _phone.dispose();
    _code.dispose();
    super.dispose();
  }

  void _startResendCooldown(int seconds) {
    _resendTimer?.cancel();
    if (seconds <= 0) {
      _resendSecondsLeft = 0;
      return;
    }
    _resendSecondsLeft = seconds;
    _resendTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_resendSecondsLeft <= 1) {
        timer.cancel();
        setState(() => _resendSecondsLeft = 0);
      } else {
        setState(() => _resendSecondsLeft -= 1);
      }
    });
  }

  Future<void> _send() async {
    final number = normalizeDigits(_phone.text.trim()).replaceAll(RegExp(r'[\s\-().]'), '');
    if (number.length < 4) {
      setState(() {
        _error = 'invalid_phone_number';
        _errorChannel = null;
      });
      return;
    }
    if (widget.isChange && _proof == null) {
      final proof = await showReauthDialog(context);
      if (proof == null || !mounted) return;
      _proof = proof;
    }
    setState(() {
      _busy = true;
      _error = null;
      _errorChannel = null;
    });
    try {
      final challenge = await ref.read(phoneMfaApiProvider).startPhone(
            number,
            password: _proof?.password,
            code: _proof?.code,
          );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _challenge = challenge;
        _code.clear();
        _startResendCooldown(challenge.resendAfterSeconds);
      });
    } on PhoneMfaFailure catch (failure) {
      if (!mounted) return;
      // A refused proof is asked for again on the next tap rather than resent.
      if (failure.code == 'reauth_required' || failure.code == 'totp_reauth_required') _proof = null;
      setState(() {
        _busy = false;
        _error = failure.code;
        _errorChannel = failure.channel;
        if (failure.code == 'sms_cooldown_active' && _resendSecondsLeft == 0) {
          _startResendCooldown(60);
        }
      });
    }
  }

  Future<void> _confirm() async {
    final challenge = _challenge;
    if (challenge == null) return;
    final code = normalizeDigits(_code.text.trim());
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      setState(() => _error = 'invalid_code');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await ref.read(phoneMfaApiProvider).confirmPhone(challenge.challengeId, code);
      // The re-auth proof can hold the password: drop it as soon as the change is done (Ahmed 7259760525).
      _proof = null;
      if (!mounted) return;
      ref.invalidate(phoneMfaStatusProvider);
      if (result.sessionsRevoked) {
        await signOutAfterSecurityChange(ref);
        if (mounted) context.go('/login');
        return;
      }
      final l10n = context.l10n;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(l10n.phoneVerifiedDone(phoneEnding(result.maskedPhone ?? challenge.maskedPhone)))),
      );
      Navigator.of(context).pop(true);
    } on PhoneMfaFailure catch (failure) {
      // A challenge that ended takes its proof with it; a new code asks for the password again.
      if (kChallengeEndedErrors.contains(failure.code)) {
        _proof = null;
        if (failure.code == 'invalid_or_expired_challenge') {
          _resendTimer?.cancel();
          _resendSecondsLeft = 0;
        }
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = failure.code;
        _errorChannel = failure.channel;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final challenge = _challenge;
    final error = _error;
    final statusChannel = ref.watch(phoneMfaStatusProvider).valueOrNull?.otpChannel;
    final activeChannel = challenge?.channel ?? _errorChannel ?? statusChannel ?? 'sms';
    final isWhatsApp = activeChannel == 'whatsapp';
    final resendDisabled = _busy || _resendSecondsLeft > 0;
    return Scaffold(
      appBar: fittingAppBar(context, title: widget.isChange ? l10n.phoneChangeTitle : l10n.phoneVerifyTitle),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            if (isWhatsApp && challenge == null) ...[
              Text(
                l10n.phoneWhatsAppIntro,
                key: const ValueKey('phoneChannelIntro'),
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpace.md),
            ],
            FittingLabel(
              label: l10n.phoneNumberLabel,
              builder: (context, label) => TextField(
                key: const ValueKey('phoneNumberField'),
                controller: _phone,
                enabled: !_busy && challenge == null,
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumber],
                // A phone number reads left to right in an Arabic layout too.
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: label,
                  helperText: l10n.phoneNumberHelper(isolateLtr(kPhoneExample)),
                  helperMaxLines: 3,
                  // At large text the example would take two lines and make the field as tall; it also stands below.
                  hintText: isLargeText(context) ? null : kPhoneExample,
                  hintTextDirection: TextDirection.ltr,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                ),
              ),
            ),
            const SizedBox(height: AppSpace.md),
            if (challenge == null)
              FilledButton.icon(
                key: const ValueKey('phoneSendCode'),
                onPressed: _busy ? null : _send,
                icon: _busy
                    ? const _Spinner()
                    : Icon(isWhatsApp ? Icons.chat_outlined : Icons.sms_outlined),
                label: Text(l10n.phoneSendCode),
              )
            else ...[
              Text(
                isWhatsApp
                    ? l10n.phoneWhatsAppCodeSent(phoneEnding(challenge.maskedPhone))
                    : l10n.phoneCodeSent(phoneEnding(challenge.maskedPhone)),
                key: const ValueKey('phoneCodeSent'),
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpace.md),
              FittingLabel(
                label: l10n.phoneCodeLabel,
                builder: (context, label) => TextField(
                  key: const ValueKey('phoneCodeField'),
                  controller: _code,
                  enabled: !_busy,
                  keyboardType: TextInputType.number,
                  autofillHints: const [AutofillHints.oneTimeCode],
                  maxLength: 6,
                  textDirection: TextDirection.ltr,
                  decoration: InputDecoration(
                    labelText: label,
                    counterText: '',
                    errorText: error != null && kCodeFieldErrors.contains(error)
                        ? phoneMfaErrorText(l10n, error, channel: activeChannel)
                        : null,
                    errorMaxLines: 3,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(AppRadius.sm)),
                  ),
                  onSubmitted: (_) => _confirm(),
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              FilledButton(
                key: const ValueKey('phoneConfirm'),
                onPressed: _busy ? null : _confirm,
                child: _busy ? const _Spinner() : Text(l10n.phoneConfirmButton),
              ),
              const SizedBox(height: AppSpace.xs),
              TextButton(
                key: const ValueKey('phoneResend'),
                onPressed: resendDisabled ? null : _send,
                child: Text(
                  _resendSecondsLeft > 0 ? l10n.phoneResendIn(_resendSecondsLeft) : l10n.phoneResend,
                ),
              ),
              if (isWhatsApp) ...[
                const SizedBox(height: AppSpace.xs),
                Text(
                  l10n.phoneWhatsAppFallback,
                  key: const ValueKey('phoneWhatsAppFallback'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
                ),
              ],
            ],
            if (error != null && !(challenge != null && kCodeFieldErrors.contains(error))) ...[
              const SizedBox(height: AppSpace.md),
              Text(
                phoneMfaErrorText(l10n, error, channel: activeChannel),
                key: const ValueKey('phoneError'),
                style: theme.textTheme.bodyMedium?.copyWith(color: context.tokens.danger),
              ),
            ],
            if (isWhatsApp && challenge == null) ...[
              const SizedBox(height: AppSpace.md),
              Text(
                l10n.phoneWhatsAppFallback,
                key: const ValueKey('phoneWhatsAppFallback'),
                style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
              ),
            ],
            if (widget.isChange) ...[
              const SizedBox(height: AppSpace.lg),
              Text(
                l10n.smsSignOutNote,
                style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) =>
      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
}

/// The example number in the helper and the error, isolated so it reads left to right in Arabic.
const kPhoneExample = '+971 50 123 4567';

/// A number inside an Arabic sentence keeps its own left-to-right order (Arabic Bureau 7256399067).
/// The app's one LRI/PDI helper (`lib/core/ltr_isolate.dart`, Arabic Bureau 7259626020). Checked with a
/// TextPainter in an RTL paragraph on 29 Nov: the `+` lays out left of the last digits, so the example stays
/// one left-to-right run.
String isolateLtr(String value) => ltrIsolate(value);

/// Only the trailing digits of the server's mask (`***23` → `23`), isolated, so a sentence reads
/// "ending in 23" instead of "ending in ***23" (UI/UX Bureau 7259617761 item 1).
String phoneEnding(String? masked) {
  final digits = RegExp(r'\d+$').firstMatch(masked ?? '')?.group(0) ?? '';
  return isolateLtr(digits);
}

/// Codes that are about the 6-digit code itself; they show as the code field's own error, not below the
/// buttons (UI/UX Bureau 7259617761 item 3).
const kChallengeEndedErrors = {'invalid_or_expired_challenge', 'too_many_attempts', 'challenge_locked'};

const kCodeFieldErrors = {'invalid_code', 'invalid_or_expired_challenge', 'too_many_attempts', 'challenge_locked'};

/// Enabling or disabling text-message codes, and changing a verified number, end every session on the server.
/// The app signs out locally and tells the login screen why, instead of failing on the next tap.
Future<void> signOutAfterSecurityChange(WidgetRef ref) async {
  ref.read(loginNoticeProvider.notifier).state = kLoginNoticeSecurityChanged;
  await ref.read(authProvider.notifier).logout();
}
