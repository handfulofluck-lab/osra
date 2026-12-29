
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
/// "Send a new link" answers the same for cooldown, cap and sent, so the line under it never promises an email.
/// #2251: when our server could not send the email, at sign-up or here, the screen says that instead of naming a
/// link, and "Send a new link" is the main button until an email went out.
/// "Check your connection" stays for a request that failed.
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

  /// What "Send a new link" led to; until then the server's answer counts. A failed email also ends the earlier link.
  bool? _sent;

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
    final outcome = await ref.read(authProvider.notifier).resendEmailVerification();
    if (!mounted) return;
    setState(() {
      _sending = false;
      switch (outcome) {
        case ResendOutcome.accepted:
          _sent = true;
          _note = _Note.resent;
        case ResendOutcome.notSent:
          _sent = false;
          _note = _Note.none;
        case ResendOutcome.requestFailed:
          _note = _Note.resendFailed;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final parent = ref.watch(authProvider).parent;
    final email = parent?.email ?? '';
    // FSI…PDI keeps the address and its full stop in order inside an Arabic sentence.
    final address = '\u2066$email\u2069';
    final sent = _sent ?? parent?.emailVerificationSent ?? true;
    final note = switch (_note) {
      // Without an email there is no link to open, so "open the link first" would be wrong.
      _Note.notYet => sent ? l10n.verifyEmailNotYet : null,
      _Note.checkFailed => l10n.verifyEmailCheckFailed,
      _Note.resent => l10n.verifyEmailResent,
      _Note.resendFailed => l10n.verifyEmailResendFailed,
      _Note.none => null,
    };
    Widget button({
      required Key key,
      required bool main,
      required bool busy,
      required String label,
      required VoidCallback onPressed,
    }) {
      final child = busy
          ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
          : Text(label, textAlign: TextAlign.center);
      final action = busy ? null : onPressed;
      return main
          ? FilledButton(key: key, onPressed: action, child: child)
          : OutlinedButton(key: key, onPressed: action, child: child);
    }

    final check = button(
      key: const ValueKey('verifyEmailCheck'),
      main: sent,
      busy: _checking,
      label: l10n.verifyEmailCheckButton,
      onPressed: _check,
    );
    final resend = button(
      key: const ValueKey('verifyEmailResend'),
      main: !sent,
      busy: _sending,
      label: l10n.verifyEmailResend,
      onPressed: _resend,
    );
    const gap = SizedBox(height: AppSpace.sm);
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
            if (sent)
              Text(
                l10n.verifyEmailBody(address),
                key: const ValueKey('verifyEmailBody'),
                style: theme.textTheme.bodyLarge,
              )
            else
              // Gone while a request runs, so a screen reader hears it again when it comes back. It keeps its room, so
              // the buttons don't move under the finger.
              Visibility(
                visible: !_sending && !_checking,
                maintainSize: true,
                maintainAnimation: true,
                maintainState: true,
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    l10n.verifyEmailSendFailed(address),
                    key: const ValueKey('verifyEmailNotSent'),
                    style: theme.textTheme.bodyLarge?.copyWith(color: theme.colorScheme.error),
                  ),
                ),
              ),
            const SizedBox(height: AppSpace.lg),
            if (sent) ...[check, gap, resend] else ...[resend, gap, check],
            if (note != null) ...[
              const SizedBox(height: AppSpace.md),
              Semantics(
                liveRegion: true,
                child: Text(
                  note,
                  key: const ValueKey('verifyEmailNote'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: switch (_note) {
                      _Note.resendFailed || _Note.checkFailed => theme.colorScheme.error,
                      _ => null,
                    },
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
