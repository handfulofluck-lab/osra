import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../providers/phone_mfa_provider.dart';
import '../../theme/app_tokens.dart';
import 'mfa_settings_screen.dart';

/// #2375: true when the server says this parent signs in with text-message codes only.
///
/// Such a parent has no authenticator code to type, so a page that asks for one can never be completed. While the
/// status is loading, or when it cannot be read, this is false and the page asks for the proof as it always did.
bool hasNoAuthenticator(WidgetRef ref, {required bool mfaEnabled}) {
  if (!mfaEnabled) return false;
  final status = ref.watch(phoneMfaStatusProvider).valueOrNull;
  return status != null && status.mfaEnabled && !status.totpEnabled;
}

/// The server's own answer for the same parent.
bool isMfaReenrollRequired(Object error) {
  final data = error is DioException ? error.response?.data : null;
  return data is Map && data['error'] == 'mfa_reenroll_required';
}

/// #2375: stands where the password and code fields would be. [detail] is a second sentence for one page only.
class AuthenticatorNeededText extends StatelessWidget {
  final String? detail;
  const AuthenticatorNeededText({super.key, this.detail});

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.authenticatorNeeded, key: const ValueKey('authenticatorNeeded')),
            if (detail case final detail?) ...[
              const SizedBox(height: AppSpace.md),
              Text(detail, key: const ValueKey('authenticatorNeededDetail')),
            ],
          ],
        ),
      );
}

/// Opens Settings, Two-step verification, on top of the page or dialog that needs it. [onReturn] runs when the
/// parent comes back, after the status has been asked for again.
class SetUpAuthenticatorButton extends ConsumerWidget {
  final VoidCallback? onReturn;
  const SetUpAuthenticatorButton({super.key, this.onReturn});

  @override
  Widget build(BuildContext context, WidgetRef ref) => FilledButton(
        key: const ValueKey('setUpAuthenticator'),
        style: FilledButton.styleFrom(minimumSize: const Size(0, 48)),
        onPressed: () async {
          await Navigator.of(context).push<void>(
            MaterialPageRoute(builder: (_) => const MfaSettingsScreen()),
          );
          if (!context.mounted) return;
          ref.invalidate(phoneMfaStatusProvider);
          onReturn?.call();
        },
        child: Text(context.l10n.mfaSetupAuthenticator, textAlign: TextAlign.center),
      );
}
