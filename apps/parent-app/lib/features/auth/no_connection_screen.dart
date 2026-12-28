import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../theme/app_tokens.dart';
import 'sign_out.dart';

/// osra#2243: the app was opened with a saved sign-in, but the family could not be read: no internet, or OSRA is
/// not answering. The parent is still signed in, so this page takes the place of the sign-in page.
///
/// It tries again by itself, at once when the app comes to the front and otherwise after a pause, and the router
/// moves on as soon as one attempt works. No family is known here, so nothing of an earlier session can show.
class NoConnectionScreen extends ConsumerStatefulWidget {
  const NoConnectionScreen({super.key});

  /// Pause between attempts without internet. Such an attempt fails on the phone itself.
  static const Duration offlinePause = Duration(seconds: 5);

  /// Longest pause when OSRA answers that it can't serve now; it starts at [offlinePause] and doubles.
  static const Duration longestPause = Duration(minutes: 1);

  @override
  ConsumerState<NoConnectionScreen> createState() => _NoConnectionScreenState();
}

class _NoConnectionScreenState extends ConsumerState<NoConnectionScreen> with WidgetsBindingObserver {
  Timer? _next;
  Duration _pause = NoConnectionScreen.offlinePause;
  bool _inFront = true;
  bool _checking = false;
  bool _signingOut = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _inFront = state == null || state == AppLifecycleState.resumed;
    _plan();
  }

  @override
  void dispose() {
    _next?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _inFront = true;
      _pause = NoConnectionScreen.offlinePause;
      unawaited(_try());
    } else if (state == AppLifecycleState.paused) {
      _inFront = false;
      _next?.cancel();
    }
  }

  void _plan() {
    _next?.cancel();
    if (mounted && _inFront && !_signingOut) _next = Timer(_pause, () => unawaited(_try()));
  }

  Future<void> _try() async {
    _next?.cancel();
    if (_signingOut) return;
    await ref.read(authProvider.notifier).retrySavedSession();
    if (!mounted) return;
    if (ref.read(authProvider).waiting == SessionWait.serverUnavailable) {
      final doubled = _pause * 2;
      _pause = doubled > NoConnectionScreen.longestPause ? NoConnectionScreen.longestPause : doubled;
    } else {
      _pause = NoConnectionScreen.offlinePause;
    }
    _plan();
  }

  Future<void> _tapTryAgain() async {
    setState(() => _checking = true);
    await _try();
    if (mounted) setState(() => _checking = false);
  }

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    _next?.cancel();
    await signOutOrExplain(context, ref);
    if (!mounted) return;
    setState(() => _signingOut = false);
    _plan();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final serverUnavailable =
        ref.watch(authProvider.select((s) => s.waiting == SessionWait.serverUnavailable));
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ListView(
            key: const ValueKey('noConnectionList'),
            shrinkWrap: true,
            padding: const EdgeInsets.all(AppSpace.lg),
            children: [
              Icon(
                serverUnavailable ? Icons.cloud_off_outlined : Icons.wifi_off_outlined,
                size: 56,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: AppSpace.lg),
              Semantics(
                liveRegion: true,
                child: Text(
                  serverUnavailable ? l10n.errorServerUnavailable : l10n.onboardingNoNetwork,
                  key: const ValueKey('noConnectionReason'),
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              const SizedBox(height: AppSpace.sm),
              Text(
                l10n.noConnectionStaysSignedIn,
                key: const ValueKey('noConnectionStaysSignedIn'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpace.lg),
              FilledButton(
                key: const ValueKey('noConnectionTryAgain'),
                onPressed: _checking || _signingOut ? null : _tapTryAgain,
                child: _checking
                    ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(l10n.tryAgain),
              ),
              // Signing out needs the server: it ends the session there. Without internet the button stays away.
              if (serverUnavailable) ...[
                const SizedBox(height: AppSpace.sm),
                TextButton(
                  key: const ValueKey('noConnectionSignOut'),
                  onPressed: _signingOut ? null : _signOut,
                  child: _signingOut
                      ? const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(l10n.settingsSignOut),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
