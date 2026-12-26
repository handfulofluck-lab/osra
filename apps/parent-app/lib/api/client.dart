import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' show SnackBar, Text;

import '../app_messenger.dart';
import '../core/owner_presence.dart';
import '../l10n/app_copy.dart';
import 'client_identity.dart';
import 'permission_errors.dart' show isUnansweredDioError;
import 'session_token_store.dart';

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
  final SessionTokenStore sessionTokenStore;

  final _dio = createParentDio(_base)
    ..options.connectTimeout = connectTimeout
    ..options.receiveTimeout = receiveTimeout
    ..options.sendTimeout = sendTimeout;
  Future<String?>? _refreshFuture;
  int? _refreshGeneration;

  Future<String?> _refreshToken(int generation) async {
    final refresh = await this.sessionTokenStore.readRefresh(generation);
    if (refresh == null || !this.sessionTokenStore.isCurrent(generation)) {
      await this.sessionTokenStore.endSpentSession(generation);
      return null;
    }
    try {
      final resp = await _dio.post(
        '/v1/auth/token/refresh',
        data: {'refreshToken': refresh},
        options: Options(extra: {'sessionGeneration': generation}),
      );
      final data = resp.data is Map ? resp.data as Map : const <String, dynamic>{};
      final token = data['token'] as String?;
      if (token == null) throw const FormatException('refresh response missing token');
      final stored = await this.sessionTokenStore.completeRefresh(
        generation,
        refresh,
        token,
        data['refreshToken'] as String?,
      );
      return stored ? token : null;
    } catch (e) {
      // osra#2243: a token that was surely not used can be sent again, so the parent stays signed in.
      if (e is! DioException || !_leftTokenUnused(e)) {
        await this.sessionTokenStore.failRefresh(generation, refresh);
      }
      rethrow;
    }
  }

  /// osra#2088: a sign-in older than this is renewed when the app comes to the front, because only the open app
  /// may renew it.
  static const Duration renewAfter = Duration(days: 1);
  static const Duration _renewRetryAfter = Duration(hours: 1);
  final DateTime Function() _now;
  DateTime? _lastEarlyRenewal;

  /// Renews the stored sign-in when it is older than [renewAfter]. Call it only while the app is open: it uses
  /// the same single renewal as a refused request, and a second one running elsewhere would look like theft.
  /// Never signs the parent out because of a bad connection. Never throws.
  Future<void> renewSessionIfOld() async {
    try {
      final now = _now();
      final last = _lastEarlyRenewal;
      if (_refreshFuture != null ||
          (last != null && now.difference(last).abs() < _renewRetryAfter)) return;
      final generation = this.sessionTokenStore.generation;
      final access = await this.sessionTokenStore.readAccess(generation);
      final times = access == null ? null : _signInTimes(access);
      if (access == null || times == null) return;
      // An expired one is the refused request's business. A sign-in "from the future" means the phone's clock
      // is behind, so its age says nothing: renew.
      final age = now.difference(times.issued);
      if (!now.isBefore(times.expires) || (!age.isNegative && age < renewAfter)) return;
      if (_refreshFuture != null || !this.sessionTokenStore.isCurrent(generation)) return;
      _lastEarlyRenewal = now;
      await _shareRenewal(generation, _renewEarly(generation, access));
    } catch (_) {
      // The sign-in in use is still valid; the next opening tries again.
    }
  }

  static ({DateTime issued, DateTime expires})? _signInTimes(String jwt) {
    try {
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(jwt.split('.')[1]))));
      DateTime at(String name) =>
          DateTime.fromMillisecondsSinceEpoch(((claims as Map)[name] as num).toInt() * 1000, isUtc: true);
      return (issued: at('iat'), expires: at('exp'));
    } catch (_) {
      return null;
    }
  }

  Future<String?> _renewEarly(int generation, String access) async {
    final store = this.sessionTokenStore;
    final refresh = await store.takeRefresh(generation, access);
    if (refresh == null) return null;
    final Response<dynamic> resp;
    try {
      resp = await _dio.post(
        '/v1/auth/token/refresh',
        data: {'refreshToken': refresh},
        options: Options(extra: {'sessionGeneration': generation}),
      );
    } on DioException catch (e) {
      final body = e.response?.data;
      final error = body is Map ? body['error'] : null;
      if (error == 'refresh_token_reused' || error == 'session_revoked') {
        await store.endSpentSession(generation);
      } else if (_leftTokenUnused(e)) {
        await store.settleTakenRefresh(generation, access, refresh);
      }
      // Anything else may have used the token up. It stays out of storage, and the sign-in in use goes on to its
      // end.
      return null;
    }
    final data = resp.data is Map ? resp.data as Map : const <String, dynamic>{};
    final token = data['token'];
    final next = data['refreshToken'];
    if (token is! String || next is! String) return null;
    if (await store.settleTakenRefresh(generation, access, next, newAccess: token)) return token;
    // The parent signed out while this ran: the session just issued belongs to nobody, so end it.
    try {
      await _dio.post('/v1/auth/logout', data: {'refreshToken': next});
    } catch (_) {}
    return null;
  }

  /// Whether a failed renewal certainly left the refresh token unused: the connection never opened, or the answer
  /// is one that is given before the server looks at the token: too many requests, `overloaded`, or a 503 of the
  /// balancer, which has no body of ours. The server uses the token before it reads the parent, so every other
  /// answer, `temporarily_unavailable` and `invalid_input` included, may come after it was used.
  static bool _leftTokenUnused(DioException e) {
    final status = e.response?.statusCode;
    if (status != null) {
      final body = e.response?.data;
      return status == 429 ||
          (status == 503 && (body is! Map || body['error'] == 'overloaded'));
    }
    return e.type == DioExceptionType.connectionTimeout ||
        (e.type == DioExceptionType.connectionError && e.error is SocketException);
  }

  /// Makes [created] the one renewal in flight: a request refused meanwhile waits for it instead of starting its
  /// own.
  Future<String?> _shareRenewal(int generation, Future<String?> created) {
    void clearCompleted() {
      if (identical(_refreshFuture, created)) {
        _refreshFuture = null;
        _refreshGeneration = null;
      }
    }

    _refreshFuture = created;
    _refreshGeneration = generation;
    created.then((_) => clearCompleted(), onError: (_, __) => clearCompleted());
    return created;
  }

  ApiClient({this.ownerPresence, SessionTokenStore? sessionTokenStore, DateTime Function()? now})
      : sessionTokenStore = sessionTokenStore ?? SessionTokenStore(),
        _now = now ?? DateTime.now {
    _dio.interceptors.add(InterceptorsWrapper(
      onRequest: (opts, handler) async {
        final generation = opts.extra['sessionGeneration'] as int? ??
            this.sessionTokenStore.generation;
        opts.extra['sessionGeneration'] = generation;
        bool rejectStaleRetry() {
          if (this.sessionTokenStore.isCurrent(generation) ||
              opts.extra['retried'] != true) return false;
          final original = opts.extra['sessionOriginalError'];
          if (original is DioException) {
            handler.reject(original);
          } else {
            handler.reject(DioException(
              requestOptions: opts,
              type: DioExceptionType.cancel,
            ));
          }
          return true;
        }
        if (rejectStaleRetry()) return;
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
            : await this.sessionTokenStore.readAccess(generation);
        if (rejectStaleRetry()) return;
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
        final generation = e.requestOptions.extra['sessionGeneration'] as int?;
        if (generation == null || !this.sessionTokenStore.isCurrent(generation)) {
          return handler.next(e);
        }

        final String? newToken;
        try {
          var refresh = _refreshFuture;
          if (refresh == null || _refreshGeneration != generation) {
            refresh = _shareRenewal(generation, _refreshToken(generation));
          }
          newToken = await refresh;
        } on DioException catch (renewal) {
          // osra#2243: the sign-in was not refused, it could not be renewed now. Passing the 401 on would read as
          // "signed out", so the request fails for the reason the renewal did.
          return handler.next(_leftTokenUnused(renewal)
              ? renewal.copyWith(requestOptions: e.requestOptions)
              : e);
        } catch (_) {
          return handler.next(e);
        }
        if (newToken == null || !this.sessionTokenStore.isCurrent(generation)) {
          return handler.next(e);
        }
        try {
          e.requestOptions.extra['retried'] = true;
          e.requestOptions.extra['sessionOriginalError'] = e;
          e.requestOptions.headers['Authorization'] = 'Bearer $newToken';
          return handler.resolve(await _dio.fetch<dynamic>(e.requestOptions));
        } on DioException catch (retry) {
          // The sign-in is renewed by now: a lost connection or a busy server is not a refusal of it either.
          return handler.next(isUnansweredDioError(retry) ? retry : e);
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
  Future<void> storeSession(
    String token,
    String? refreshToken, {
    int? generation,
  }) async {
    final stored = await sessionTokenStore.writeSession(
      generation ?? sessionTokenStore.generation,
      token,
      refreshToken != null && refreshToken.isNotEmpty ? refreshToken : null,
    );
    if (!stored) throw StateError('session_changed');
  }
}
