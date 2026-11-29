import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/mfa_api.dart';
import '../api/mfa_reset_api.dart';
import '../api/phone_mfa_api.dart';
import 'auth_provider.dart';

/// MFA routes, built on the same injected [ApiClient] as every other screen so
/// tests can answer them from a route table.
final mfaApiProvider = Provider<MfaApi>((ref) => MfaApi(ref.watch(apiClientProvider)));

/// ADR-0031 reset routes, on the same injected client.
final mfaResetApiProvider =
    Provider<MfaResetApi>((ref) => MfaResetApi(ref.watch(apiClientProvider)));

/// ADR-0052 (`#1305` item 13) phone-verification and SMS 2FA routes.
final phoneMfaApiProvider =
    Provider<PhoneMfaApi>((ref) => PhoneMfaApi(ref.watch(apiClientProvider)));

/// Current parent's MFA and masked-phone status from `GET /v1/auth/mfa/status`.
/// Fails open to `null` when unavailable so existing TOTP settings never block.
final phoneMfaStatusProvider = FutureProvider.autoDispose<PhoneMfaStatus?>((ref) async {
  try {
    return await ref.watch(phoneMfaApiProvider).getStatus();
  } catch (_) {
    return null;
  }
});

/// A one-shot notice shown on the login screen. `/mfa/verify` revokes every
/// session, so the app must say why the parent is signing in again instead of
/// silently landing back on the login form.
const kLoginNoticeMfaSessionEnded = 'mfa_session_ended';

final loginNoticeProvider = StateProvider<String?>((ref) => null);
