import 'package:dio/dio.dart';
import 'package:flutter/material.dart' show SnackBar, Text;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../app_messenger.dart';
import '../core/owner_presence.dart';
import '../l10n/app_copy.dart';
import 'client_identity.dart';

/// `/v1/auth/*` paths whose 401 is the answer, not an expired session.
///
/// These routes authenticate with a credential in the request (a password, a
/// recovery code, a mailbox or cancel link, the refresh token itself) and the
/// parent being reset deliberately holds no session. A token refresh could not
/// help them, and replaying the call after one would turn "wrong password" into
/// a second attempt at the same wrong password. Everything else under
/// `/v1/auth/*` — `/mfa/reset/pending`, `/mfa/reset/approve`, the session form
/// of `/mfa/reset/cancel`, `/mfa/recovery-codes`, `/logout-all`, and
/// `/mfa/enroll` + `/mfa/verify` when they carry the parent session — refreshes
/// like any signed-in call.
const Set<String> credentialOnlyAuthPaths = {
  '/v1/auth/register',
  '/v1/auth/login',
  '/v1/auth/logout',
  '/v1/auth/token/refresh',
  '/v1/auth/reset/request',
  '/v1/auth/reset/confirm',
  '/v1/auth/mfa/recover',
  '/v1/auth/mfa/reset/request',
  '/v1/auth/mfa/reset/confirm',
  '/v1/auth/mfa/reset/witness',
  '/v1/auth/mfa/reset/status',
  '/v1/auth/mfa/reset/complete',
};

/// Whether a 401 on [options] should trigger the stored-session refresh.
///
/// The exemption is per route, not the whole `/v1/auth/` prefix: two routes
/// share a path with different authentication. `/mfa/reset/cancel` is the
/// emailed-link form when the body has `token` (no session) and the
/// owner/co-parent form when it has `requestId` (session). A purpose-scoped
/// token in `extra['authToken']` (the 15-minute `mfa_recovery` credential) is
/// never swapped for the stored session.
///
/// [response] is the 401 that caused this, when the interceptor has it. The
/// `/v1/auth/` prefix alone cannot separate an expired session from a secret
/// the parent typed wrong: `/mfa/verify` answers `401 invalid_code` for a
/// mistyped code and `/mfa/enroll`, `/mfa/recovery-codes` answer
/// `401 reauth_required` for a mistyped password. Refreshing those replays the
/// same wrong secret, spends a second rate-limit slot and a second password
/// check, and a failed refresh deletes the stored tokens — a typo would sign
/// the parent out. So the prefix refreshes only for the session's own refusals.
bool shouldRefreshOn401(RequestOptions options, [Response<dynamic>? response]) {
  final scoped = options.extra['authToken'];
  if (scoped is String && scoped.isNotEmpty) return false;
  if (options.extra['retried'] == true) return false;
  final data = response?.data;
  final error = data is Map ? data['error'] : null;
  // #1129 / #442: a 401 reauth refusal on any route (e.g. `DELETE /v1/family/children/:id`,
  // `DELETE /v1/family`, `DELETE /v1/me`) means the password or TOTP code was wrong, not that the
  // session expired. Refreshing would replay the wrong proof and burn another rate-limit slot.
  if (error == 'reauth_failed' || error == 'mfa_reenroll_required') return false;
  final path = options.path;
  if (path.startsWith('/v1/auth/')) {
    if (error != 'unauthorized' && error != 'session_revoked') return false;
  }
  if (path == '/v1/auth/mfa/reset/cancel') {
    final body = options.data;
    final linkForm = body is Map && body.containsKey('token') && !body.containsKey('requestId');
    return !linkForm;
  }
  return !credentialOnlyAuthPaths.contains(path);
}

class ApiClient {
  static const _base = String.fromEnvironment('API_BASE', defaultValue: '');
  /// Explicit transport timeouts (#763): prevents Dio from reporting `0:00:00.000000`
  /// and bounds how long a parent waits on an unreachable server.
  static const Duration connectTimeout = Duration(seconds: 15);
  static const Duration receiveTimeout = Duration(seconds: 20);
  static const Duration sendTimeout = Duration(seconds: 15);

  /// #742: the owner-presence gate for the irreversible actions (see [OwnerPresencePolicy]).
  /// Null in tests and in any caller that has not opted in; the provider always passes one.
  final OwnerPresenceGate? ownerPresence;

  final _dio = createParentDio(_base)
    ..options.connectTimeout = connectTimeout
    ..options.receiveTimeout = receiveTimeout
    ..options.sendTimeout = sendTimeout;
  final _storage = const FlutterSecureStorage();
  Future<String?>? _refreshFuture;

  Future<String?> _refreshToken() async {
    String? refresh;
    try {
      refresh = await _storage.read(key: 'refresh');
    } catch (_) {}
    if (refresh == null) return null;
    try {
      final resp = await _dio.post('/v1/auth/token/refresh', data: {'refreshToken': refresh});
      final data = resp.data is Map ? resp.data as Map : const <String, dynamic>{};
      final token = data['token'] as String?;
      if (token == null) throw const FormatException('refresh response missing token');
      await _storage.write(key: 'jwt', value: token);
      final newRefresh = data['refreshToken'] as String?;
      if (newRefresh != null) await _storage.write(key: 'refresh', value: newRefresh);
      return token;
    } catch (_) {
      try {
        await _storage.delete(key: 'jwt');
        await _storage.delete(key: 'refresh');
      } catch (_) {}
      rethrow;
    }
  }

  ApiClient({this.ownerPresence}) {
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (opts, handler) async {
        // #1691: tell the server the language the app is showing, so a message it sends the parent
        // (the WhatsApp sign-in code) is in that language. Absent before the first frame; the server
        // then uses the language recorded at sign-up, or its fallback.
        final language = AppCopy.current?.localeName;
        if (language != null && language.isNotEmpty) {
          opts.headers['Accept-Language'] = language.replaceAll('_', '-');
        }
        final gate = ownerPresence;
        if (gate != null && OwnerPresencePolicy.requiresPresence(opts.method, opts.path)) {
          // #742, no-text-in-code (Karim's rule): the prompt reason comes from the catalogue. If the
          // catalogue is not available there is no sentence to show, so the request is refused rather
          // than prompted in English — the gate fails closed and no user-facing string lives in code.
          final reason = AppCopy.current?.ownerPresenceBody;
          try {
            if (reason == null || reason.isEmpty) {
              throw const OwnerPresenceRequired(OwnerPresence.unavailable);
            }
            await guardRiskyAction(
              method: opts.method,
              path: opts.path,
              askOwner: gate.authorise,
              reason: reason,
            );
          } on OwnerPresenceRequired catch (e) {
            // Speak once, with the short line that matches the answer; never with an identifier
            // (Ahmed, #742 condition 5). Then reject before any byte is written: a refused or
            // impossible prompt must never fall through to "allow".
            final copy = AppCopy.current;
            final message = e.result == OwnerPresence.unavailable
                ? copy?.ownerPresenceNoLockTitle
                : copy?.ownerPresenceCancelled;
            if (message != null && message.isNotEmpty) {
              appMessengerKey.currentState?.showSnackBar(
                SnackBar(content: Text(message)),
              );
            }
            handler.reject(DioException(
              requestOptions: opts,
              type: DioExceptionType.cancel,
              error: e,
            ));
            return;
          }
        }
        // A purpose-scoped token (the 15-minute `mfa_recovery` credential) is
        // passed per request and must win over the stored session: it is not a
        // session, and it must never be written to the 'jwt' key.
        final scoped = opts.extra['authToken'];
        final token = scoped is String && scoped.isNotEmpty
            ? scoped
            : await _storage.read(key: 'jwt');
        if (token != null && token.isNotEmpty) {
          opts.headers['Authorization'] = 'Bearer $token';
        }
        handler.next(opts);
      },
      onError: (e, handler) async {
        final res = e.response;
        if (res == null || res.statusCode != 401) return handler.next(e);
        // Credential-only auth routes (and the refresh call itself) answer their
        // own 401; the others refresh only when the 401 is the session's own.
        if (!shouldRefreshOn401(e.requestOptions, res)) return handler.next(e);

        try {
          _refreshFuture ??= _refreshToken().whenComplete(() {
            _refreshFuture = null;
          });
          final newToken = await _refreshFuture;
          if (newToken == null) return handler.next(e);
          e.requestOptions.extra['retried'] = true;
          e.requestOptions.headers['Authorization'] = 'Bearer $newToken';
          return handler.resolve(await _dio.fetch<dynamic>(e.requestOptions));
        } catch (_) {
          return handler.next(e);
        }
      },
    ));
  }

  Dio get raw => _dio;

  /// #1443: store a session the server re-issued in place of the one it just
  /// revoked (today only `/mfa/verify` from a signed-in phone). Same keys as a
  /// sign-in, so the next request and the next refresh use the new pair.
  Future<void> storeSession(String token, String? refreshToken) async {
    await _storage.write(key: 'jwt', value: token);
    if (refreshToken != null && refreshToken.isNotEmpty) {
      await _storage.write(key: 'refresh', value: refreshToken);
    }
  }
}
