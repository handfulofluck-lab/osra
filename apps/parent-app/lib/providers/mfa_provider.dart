import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/mfa_api.dart';
import '../api/mfa_reset_api.dart';
import 'auth_provider.dart';

/// MFA routes, built on the same injected [ApiClient] as every other screen so
/// tests can answer them from a route table.
final mfaApiProvider = Provider<MfaApi>((ref) => MfaApi(ref.watch(apiClientProvider)));

/// ADR-0031 reset routes, on the same injected client.
final mfaResetApiProvider =
    Provider<MfaResetApi>((ref) => MfaResetApi(ref.watch(apiClientProvider)));

/// A one-shot notice shown on the login screen. `/mfa/verify` revokes every
/// older session; since #1443 the enrolling phone gets a new one back, so this
/// notice is only the fallback when no session was re-issued (an older server
/// or a storage failure), saying why the parent is signing in again.
const kLoginNoticeMfaSessionEnded = 'mfa_session_ended';

/// #1305 item 13: text-message codes turned on or off, or the verified phone changed. ADR-0052 ends every
/// session for each, so the login screen says why the parent is signing in again.
const kLoginNoticeSecurityChanged = 'security_changed';

final loginNoticeProvider = StateProvider<String?>((ref) => null);
