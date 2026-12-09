import 'package:dio/dio.dart';

import 'client.dart';

/// Why a forgot-password request did not go through. The server answers the
/// same `{ok:true}` for known and unknown addresses, so success never says
/// whether an account exists.
enum PasswordResetFailure {
  /// 400: the address is not a valid email.
  invalidEmail,

  /// 429 or 5xx (`reset_unavailable`): try again in a minute.
  unavailable,

  /// The request never reached the server.
  network,
}

class PasswordResetException implements Exception {
  final PasswordResetFailure kind;
  const PasswordResetException(this.kind);

  @override
  String toString() => 'PasswordResetException(${kind.name})';
}

/// #1443: `POST /v1/auth/reset/request`. The emailed link opens the server's
/// own `/reset` page, where the parent chooses the new password.
class PasswordResetApi {
  PasswordResetApi(this._client);

  final ApiClient _client;

  Future<void> request(String email) async {
    try {
      await _client.raw.post<dynamic>('/v1/auth/reset/request', data: {'email': email});
    } on DioException catch (e) {
      switch (e.type) {
        case DioExceptionType.connectionTimeout:
        case DioExceptionType.sendTimeout:
        case DioExceptionType.receiveTimeout:
        case DioExceptionType.connectionError:
          throw const PasswordResetException(PasswordResetFailure.network);
        default:
          break;
      }
      final status = e.response?.statusCode;
      if (status == 400) throw const PasswordResetException(PasswordResetFailure.invalidEmail);
      if (status == null) throw const PasswordResetException(PasswordResetFailure.network);
      throw const PasswordResetException(PasswordResetFailure.unavailable);
    }
  }
}
