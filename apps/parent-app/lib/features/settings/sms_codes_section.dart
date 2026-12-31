import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/phone_mfa_api.dart';
import '../../l10n/l10n.dart';
import '../../providers/phone_mfa_provider.dart';
import '../../theme/app_tokens.dart';
import 'phone_mfa_messages.dart';
import 'phone_verify_screen.dart';
import 'reauth_dialog.dart';
import 'recovery_codes_screen.dart';

/// #1305 item 13 / ADR-0052: the "Text-message codes" block of the two-step settings screen.
///
/// It reads `GET /v1/auth/mfa/status` and offers, in order: add or change the phone number, then turn codes
/// on or off. Turning codes on or off ends every session on the server, so after it the app shows any new
/// recovery codes and then signs the parent out with a notice.
class SmsCodesSection extends ConsumerStatefulWidget {
  const SmsCodesSection({super.key});

  @override
  ConsumerState<SmsCodesSection> createState() => _SmsCodesSectionState();
}

class _SmsCodesSectionState extends ConsumerState<SmsCodesSection> {
  bool _busy = false;
  String? _error;

  Future<void> _openPhone(bool isChange) async {
    await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => PhoneVerifyScreen(isChange: isChange),
    ));
    if (mounted) ref.invalidate(phoneMfaStatusProvider);
  }

  Future<void> _toggle(bool turnOn) async {
    final proof = await showReauthDialog(context);
    if (proof == null || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final api = ref.read(phoneMfaApiProvider);
    try {
      RecoveryCodeBatch? batch;
      if (turnOn) {
        batch = (await api.enableSms(password: proof.password, code: proof.code)).recoveryCodes;
      } else {
        await api.disableSms(password: proof.password, code: proof.code);
      }
      if (!mounted) return;
      if (batch != null && !batch.isEmpty) {
        // The only time these codes exist in plain text: show them before the session ends.
        await Navigator.of(context).push<void>(MaterialPageRoute(
          builder: (_) => RecoveryCodesScreen(batch: batch!),
        ));
      }
      await signOutAfterSecurityChange(ref);
      if (mounted) context.go('/login');
    } on PhoneMfaFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = failure.code;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final status = ref.watch(phoneMfaStatusProvider);
    final isWhatsApp = status.valueOrNull?.isWhatsApp ?? false;
    return Column(
      key: const ValueKey('smsCodesSection'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(isWhatsApp ? l10n.whatsappSectionTitle : l10n.phoneSectionTitle, style: theme.textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        Text(isWhatsApp ? l10n.whatsappSectionBody : l10n.phoneSectionBody, style: theme.textTheme.bodyMedium),
        const SizedBox(height: AppSpace.sm),
        status.when(
          loading: () => const Padding(
            padding: EdgeInsets.all(AppSpace.md),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, __) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.phoneStatusLoadFailed,
                key: const ValueKey('smsStatusError'),
                style: theme.textTheme.bodyMedium?.copyWith(color: context.tokens.danger),
              ),
              TextButton(
                onPressed: () => ref.invalidate(phoneMfaStatusProvider),
                child: Text(l10n.retry),
              ),
            ],
          ),
          data: (s) => _body(context, l10n, theme, s),
        ),
      ],
    );
  }

  Widget _body(BuildContext context, AppLocalizations l10n, ThemeData theme, PhoneMfaStatus s) {
    final error = _error;
    final masked = s.maskedPhone;
    final isWhatsApp = s.isWhatsApp;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          child: Column(children: [
            ListTile(
              key: const ValueKey('smsPhoneRow'),
              leading: Icon(Icons.phone_iphone, color: context.tokens.onSurfaceVariant),
              title: Text(s.phoneVerified && masked != null
                  ? l10n.phoneStatusVerified(phoneEnding(masked))
                  : l10n.phoneStatusNone),
            ),
            ListTile(
              key: const ValueKey('smsStateRow'),
              leading: Icon(
                s.smsEnabled
                    ? (isWhatsApp ? Icons.chat : Icons.sms)
                    : (isWhatsApp ? Icons.chat_outlined : Icons.sms_outlined),
                color: s.smsEnabled ? context.tokens.ok : context.tokens.onSurfaceVariant,
              ),
              title: Text(s.smsEnabled
                  ? (isWhatsApp ? l10n.whatsappStatusOn : l10n.smsStatusOn)
                  : (isWhatsApp ? l10n.whatsappStatusOff : l10n.smsStatusOff)),
            ),
          ]),
        ),
        const SizedBox(height: AppSpace.sm),
        OutlinedButton.icon(
          key: const ValueKey('smsPhoneButton'),
          onPressed: _busy ? null : () => _openPhone(s.phoneVerified),
          icon: const Icon(Icons.edit_outlined),
          label: Text(s.phoneVerified ? l10n.phoneChangeButton : l10n.phoneAddButton),
        ),
        if (s.phoneVerified) ...[
          const SizedBox(height: AppSpace.sm),
          (s.smsEnabled
              ? OutlinedButton.icon(
                  key: const ValueKey('smsToggleButton'),
                  onPressed: _busy ? null : () => _toggle(false),
                  icon: _busy
                      ? const _Spinner()
                      : Icon(isWhatsApp ? Icons.comments_disabled_outlined : Icons.sms_failed_outlined),
                  label: Text(isWhatsApp ? l10n.whatsappTurnOffButton : l10n.smsTurnOffButton),
                )
              : FilledButton.icon(
                  key: const ValueKey('smsToggleButton'),
                  onPressed: _busy ? null : () => _toggle(true),
                  icon: _busy
                      ? const _Spinner()
                      : Icon(isWhatsApp ? Icons.chat_outlined : Icons.sms_outlined),
                  label: Text(isWhatsApp ? l10n.whatsappTurnOnButton : l10n.smsTurnOnButton),
                )),
        ],
        if (error != null) ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            phoneMfaErrorText(l10n, error, channel: s.otpChannel),
            key: const ValueKey('smsSectionError'),
            style: theme.textTheme.bodyMedium?.copyWith(color: context.tokens.danger),
          ),
        ],
        const SizedBox(height: AppSpace.xs),
        Text(
          l10n.smsSignOutNote,
          style: theme.textTheme.bodySmall?.copyWith(color: context.tokens.onSurfaceVariant),
        ),
      ],
    );
  }
}

class _Spinner extends StatelessWidget {
  const _Spinner();

  @override
  Widget build(BuildContext context) =>
      const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2));
}
