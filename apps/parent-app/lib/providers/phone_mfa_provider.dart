import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/phone_mfa_api.dart';
import 'auth_provider.dart';

/// #1305 item 13: the ADR-0052 phone and text-message-code routes, on the same injected client as every
/// other screen so tests can answer them from a route table.
final phoneMfaApiProvider = Provider<PhoneMfaApi>((ref) => PhoneMfaApi(ref.watch(apiClientProvider)));

/// `GET /v1/auth/mfa/status`: masked phone, whether it is verified, and whether codes are on.
final phoneMfaStatusProvider = FutureProvider.autoDispose<PhoneMfaStatus>(
  (ref) => ref.watch(phoneMfaApiProvider).status(),
);
