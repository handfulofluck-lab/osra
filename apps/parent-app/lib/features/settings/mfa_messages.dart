import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/mfa_api.dart';
import '../../l10n/l10n.dart';
import '../../providers/phone_mfa_provider.dart';
import 'reauth_dialog.dart';

/// What a new authenticator and new recovery codes ask for (#894): the password,
/// and a current code too when there is an authenticator, or a code from a message
/// when there are two steps without one. Always read fresh. Null
/// when the server can't be reached.
Future<ReauthAsk?> askForMfaChange(WidgetRef ref) async {
  try {
    final status = await ref.read(phoneMfaApiProvider).status();
    if (status.totpEnabled) return ReauthAsk.both;
    return status.mfaEnabled ? ReauthAsk.message : ReauthAsk.password;
  } catch (_) {
    return null;
  }
}

/// Human copy for one API failure. The API deliberately returns one generic
/// answer for several recovery failures, so the text says what was rejected,
/// not which field was wrong.
///
/// [recoveryFlow] changes only what a 401 means: a session flow can tell the
/// parent to sign in again, while the recovery flow's token / credentials have
/// simply stopped being accepted.
String mfaFailureText(
  AppLocalizations l10n,
  MfaFailureKind kind, {
  bool recoveryFlow = false,
}) {
  switch (kind) {
    case MfaFailureKind.unauthorized:
      return recoveryFlow ? l10n.mfaRecoveryExpired : l10n.mfaSessionError;
    case MfaFailureKind.reauthRequired:
      return l10n.mfaReauthFailed;
    case MfaFailureKind.invalidCode:
      return l10n.mfaInvalidCode;
    case MfaFailureKind.mfaNotEnrolled:
      return l10n.mfaNotEnrolled;
    case MfaFailureKind.invalidRecovery:
      return l10n.mfaRecoveryInvalid;
    case MfaFailureKind.rateLimited:
      return l10n.mfaTooManyAttempts;
    case MfaFailureKind.network:
      return l10n.mfaNetworkError;
    case MfaFailureKind.malformed:
      return l10n.mfaRequestFailed;
    case MfaFailureKind.validation:
    case MfaFailureKind.unknown:
      return l10n.mfaRequestFailed;
  }
}
