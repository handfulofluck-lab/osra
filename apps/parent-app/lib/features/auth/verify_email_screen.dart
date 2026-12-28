import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/fitting_text.dart';
import '../../widgets/setup_stages.dart';
import 'sign_out.dart';

/// #1305 item 12 (ADR-0051): a new parent confirms their email before OSRA shows the family or pairs a phone.
///
/// The server decides: `/v1/family/me` says `emailVerificationRequired` and `emailVerified`, and until the link
/// is opened it holds back child data and refuses pairing. So this is a step, not a banner over an empty home:
/// a banner would sit on top of a family that looks empty for a reason the parent cannot see.
///
/// Coming back to the app (from the mail app or the browser) re-reads `/v1/family/me` by itself, and says
/// nothing when the answer is still "not yet": the parent did not ask. "I've confirmed it" does the same read
/// on request and does answer; the router moves on by itself when the server says verified.
/// "Send a new link" answers the same whatever the server did (cooldown, cap), so the line under it never says
/// whether an email went out.
class VerifyEmailScreen extends ConsumerStatefulWidget {
  const VerifyEmailScreen({super.key});

  @override
  ConsumerState<VerifyEmailScreen> createState() => _VerifyEmailScreenState();
}

enum _Note { none, notYet, checkFailed, resent, resendFailed }

class _VerifyEmailScreenState extends ConsumerState<VerifyEmailScreen> {
  bool _checking = false;

  /// The read that is under way. The one on return is silent, so the button stays as it is; a tap during it
  /// waits for the same answer instead of asking twice.
  Future<bool>? _reading;
  bool _sending = false;
  _Note _note = _Note.none;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _checkOnReturn);
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _checkOnReturn() async {
    if (_reading != null || _sending) return;
    await _read();
  }

  Future<bool> _read() => _reading ??=
      ref.read(authProvider.notifier).refreshVerification().whenComplete(() => _reading = null);

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _note = _Note.none;
    });
    final checked = await _read();
    if (!mounted) return;
    final stillWaiting = ref.read(authProvider).parent?.needsEmailVerification ?? false;
    setState(() {
      _checking = false;
      _note = !checked ? _Note.checkFailed : stillWaiting ? _Note.notYet : _Note.none;
    });
  }

  Future<void> _resend() async {
    setState(() {
      _sending = true;
      _note = _Note.none;
    });
    final ok = await ref.read(authProvider.notifier).resendEmailVerification();
    if (!mounted) return;
    setState(() {
      _sending = false;
      _note = ok ? _Note.resent : _Note.resendFailed;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final email = ref.watch(authProvider).parent?.email ?? '';
    final note = switch (_note) {
      _Note.notYet => l10n.verifyEmailNotYet,
      _Note.checkFailed => l10n.verifyEmailCheckFailed,
      _Note.resent => l10n.verifyEmailResent,
      _Note.resendFailed => l10n.verifyEmailResendFailed,
      _Note.none => null,
    };
    return Scaffold(
      appBar: fittingAppBar(context, title: l10n.verifyEmailTitle, automaticallyImplyLeading: false),
      body: SafeArea(
        child: SetupStages(
        stage: SetupStage.account,
        child: ListView(
          key: const ValueKey('verifyEmailList'),
          padding: const EdgeInsets.all(AppSpace.lg),
          children: [
            Icon(Icons.mark_email_unread_outlined, size: 56, color: theme.colorScheme.primary),
            const SizedBox(height: AppSpace.lg),
            Text(
              // FSI…PDI keeps the address and its full stop in order inside an Arabic sentence.
              l10n.verifyEmailBody('\u2066$email\u2069'),
              key: const ValueKey('verifyEmailBody'),
              style: theme.textTheme.bodyLarge,
            ),
            const SizedBox(height: AppSpace.lg),
            FilledButton(
              key: const ValueKey('verifyEmailCheck'),
              onPressed: _checking ? null : _check,
              child: _checking
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(l10n.verifyEmailCheckButton),
            ),
            const SizedBox(height: AppSpace.sm),
            OutlinedButton(
              key: const ValueKey('verifyEmailResend'),
              onPressed: _sending ? null : _resend,
              child: _sending
                  ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(l10n.verifyEmailResend),
            ),
            if (note != null) ...[
              const SizedBox(height: AppSpace.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  note,
                  key: const ValueKey('verifyEmailNote'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: _note == _Note.resendFailed || _note == _Note.checkFailed
                          ? theme.colorScheme.error
                          : null,
                  ),
                ),
              ),
            ],
            const SizedBox(height: AppSpace.xl),
            TextButton(
              key: const ValueKey('verifyEmailSignOut'),
              onPressed: () => signOutOrExplain(context, ref),
              child: Text(l10n.settingsSignOut),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
