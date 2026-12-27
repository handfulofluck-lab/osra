import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;

import 'package:shared_preferences/shared_preferences.dart';

import '../api/push_api.dart';

/// The answer to the OS permission prompt.
enum PushPermission {
  granted,
  denied,

  /// This build carries no push SDK, so no prompt can be shown at all. Distinct
  /// from [denied] on purpose: "we never asked" and "the parent said no" are
  /// different facts to report, and only the second is the parent's choice.
  unavailable,
}

/// What a platform push SDK has to provide.
abstract class PushTokenSource {
  /// Ask the OS. Must not throw: a refusal is [PushPermission.denied].
  Future<PushPermission> requestPermission();

  /// The token to forward, or null when this phone surely has none. Throws when the SDK can't say: signing out
  /// must not take that for "nothing to take off the push list".
  Future<String?> token();
}

/// The source used until a push SDK is added.
class UnavailablePushTokenSource implements PushTokenSource {
  const UnavailablePushTokenSource();

  @override
  Future<PushPermission> requestPermission() async => PushPermission.unavailable;

  @override
  Future<String?> token() async => null;
}

/// The `platform` value `POST /v1/me/push-token` expects for a running target.
PushPlatform pushPlatformFor(TargetPlatform target) =>
    target == TargetPlatform.iOS ? PushPlatform.ios : PushPlatform.android;

/// Set on the phone before the first push token goes to the server, cleared once a sign-out has surely taken it off.
/// It belongs to the phone and not to an account, so a change of account leaves it alone.
const kPushTokenSentPreferenceKey = 'push.tokenSent';

/// What one registration attempt did. Every path returns one; none throws.
enum PushRegistrationOutcome {
  /// Permission granted, a token was minted, and the server accepted it.
  registered,

  /// The parent refused the OS prompt. Do not ask again in this session.
  denied,

  /// No push SDK in this build ([UnavailablePushTokenSource]), or session ended.
  unavailable,

  /// Permission granted but the SDK has not produced a token.
  noToken,

  /// The route refused, or the network failed. The token is not registered.
  failed,
}

class _InFlightRegister {
  _InFlightRegister(this.request, this.token);
  final Future<void> request;
  final String token;
}

/// Push registration over the interface the server already has.
class PushRegistration {
  PushRegistration({
    required PushApi api,
    PushTokenSource source = const UnavailablePushTokenSource(),
    PushPlatform? platform,
    String? appVersion,
    Future<bool> Function()? canPostRefreshedToken,
    this.tokenLookupTimeout = const Duration(seconds: 10),
  })  : _api = api,
        _source = source,
        _platform = platform ?? pushPlatformFor(defaultTargetPlatform),
        _appVersion = appVersion,
        _canPostRefreshedToken = canPostRefreshedToken;

  final PushApi _api;
  final PushTokenSource _source;
  final PushPlatform _platform;
  final String? _appVersion;
  final Future<bool> Function()? _canPostRefreshedToken;

  /// Monotonic session epoch bumped at the start of [unregister] so an in-flight
  /// registration started before logout can never attach a token to a departed session.
  int _sessionEpoch = 0;

  /// All wire-in-flight `POST /v1/me/push-token` calls so [unregister] awaits
  /// every outstanding delivery before `/v1/auth/logout` revokes the bearer token.
  final List<_InFlightRegister> _inFlight = <_InFlightRegister>[];

  /// Every distinct token accepted by the server during the current session.
  /// Because the server stores distinct token rows independently, sign-out must
  /// remove all of them (both initial registration and any rotated tokens), and
  /// in-flight completions during sign-out must never clear previously owned tokens.
  final Set<String> _ownedTokens = <String>{};

  /// Latest token registered in the active session.
  String? _registeredToken;

  /// The latest token this instance registered, for callers/tests inspecting state.
  String? get registeredToken => _registeredToken;

  /// Permission -> token -> forward. Never throws: a push token is not a
  /// precondition for being signed in.
  Future<PushRegistrationOutcome> register() async {
    final epoch = _sessionEpoch;
    final permission = await _source.requestPermission();
    if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
    if (permission == PushPermission.unavailable) return PushRegistrationOutcome.unavailable;
    if (permission == PushPermission.denied) return PushRegistrationOutcome.denied;

    final token = await _tokenIfAny();
    if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
    if (token == null || token.isEmpty) return PushRegistrationOutcome.noToken;

    return _postTokenForEpoch(token: token, epoch: epoch);
  }

  /// Ensures the current or [refreshedToken] is registered with the server (#1173).
  Future<PushRegistrationOutcome> ensureRegistered({String? refreshedToken}) async {
    final epoch = _sessionEpoch;
    if (refreshedToken != null && refreshedToken.isNotEmpty) {
      if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
      if (_canPostRefreshedToken != null && !await _canPostRefreshedToken()) {
        return PushRegistrationOutcome.denied;
      }
      if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
      if (refreshedToken == _registeredToken) {
        return PushRegistrationOutcome.registered;
      }
      return _postTokenForEpoch(token: refreshedToken, epoch: epoch);
    }

    final permission = await _source.requestPermission();
    if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
    if (permission == PushPermission.unavailable) {
      return PushRegistrationOutcome.unavailable;
    }
    if (permission == PushPermission.denied) {
      return PushRegistrationOutcome.denied;
    }

    final token = await _tokenIfAny();
    if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
    if (token == null || token.isEmpty) {
      return PushRegistrationOutcome.noToken;
    }
    if (token == _registeredToken) {
      return PushRegistrationOutcome.registered;
    }

    return _postTokenForEpoch(token: token, epoch: epoch);
  }

  Future<String?> _tokenIfAny() async {
    try {
      return await _source.token();
    } catch (_) {
      return null;
    }
  }

  static bool _isAuthoritativeServerRefusal(Object error) =>
      error is PushFailure &&
      (error.kind == PushFailureKind.validation ||
          error.kind == PushFailureKind.unauthorized);

  Future<PushRegistrationOutcome> _postTokenForEpoch({
    required String token,
    required int epoch,
  }) async {
    if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
    // Before the request, because a lost answer can still have left a row on the server.
    await _rememberTokenSent(true);
    if (_sessionEpoch != epoch) return PushRegistrationOutcome.unavailable;
    final req = _api.register(
      token: token,
      platform: _platform,
      appVersion: _appVersion,
    );
    final entry = _InFlightRegister(req, token);
    _inFlight.add(entry);
    try {
      await req;
      // Record ownership as soon as the server accepts the POST, even if sign-out
      // bumped [_sessionEpoch] while the request was in flight, and NEVER clear
      // [_registeredToken] or [_ownedTokens] here — [unregister] owns cleanup.
      _ownedTokens.add(token);
    } catch (e) {
      // A dropped response, network timeout, 5xx gateway error, or malformed 2xx
      // can occur after the server already stored the row. Retain the candidate for
      // sign-out cleanup unless the server explicitly refused it (400/401).
      if (!_isAuthoritativeServerRefusal(e)) {
        _ownedTokens.add(token);
      }
      return PushRegistrationOutcome.failed;
    } finally {
      _inFlight.remove(entry);
    }
    if (_sessionEpoch != epoch) {
      return PushRegistrationOutcome.unavailable;
    }
    _registeredToken = token;
    return PushRegistrationOutcome.registered;
  }

  /// Removes every token owned by this session. Call it **before** the session is
  /// cleared: the route authenticates as the parent it is removing the token for.
  Future<bool> unregister() async => (await _removeTokens()).removedAny;

  /// How long [removeFromServer] waits for the push SDK to name this phone's token.
  final Duration tokenLookupTimeout;

  /// Takes this phone off the parent's push list. Unlike [unregister] it also asks the SDK for the phone's token: a
  /// parent can sign out before this run of the app has registered, while the row of an earlier run is still on the
  /// server. Tokens whose removal failed are kept for the next try.
  ///
  /// `certain` is false when a row may be left: a removal without an answer, or an SDK that can't name the token of
  /// a phone that has sent one before. A phone that never sent one (no Google services) is not held up.
  /// `wasListed` says that the phone was, or may have been, on the list, so it has to go back if the parent stays.
  Future<({bool certain, bool wasListed})> removeFromServer() async {
    final wasRegistered = _registeredToken != null;
    final sentBefore = await _tokenSentBefore();
    String? current;
    var unknown = false;
    try {
      current = await _source.token().timeout(tokenLookupTimeout);
    } catch (_) {
      unknown = true;
    }
    final result = await _removeTokens(current: current);
    _ownedTokens.addAll(result.unconfirmed);
    final certain = result.unconfirmed.isEmpty && !(unknown && sentBefore && !wasRegistered);
    if (certain) await _rememberTokenSent(false);
    return (certain: certain, wasListed: wasRegistered || sentBefore || result.removedAny);
  }

  /// True as well when the phone can't read its own note.
  Future<bool> _tokenSentBefore() async {
    try {
      return (await SharedPreferences.getInstance()).getBool(kPushTokenSentPreferenceKey) ?? false;
    } catch (_) {
      return true;
    }
  }

  Future<void> _rememberTokenSent(bool sent) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (sent) {
        await prefs.setBool(kPushTokenSentPreferenceKey, true);
      } else {
        await prefs.remove(kPushTokenSentPreferenceKey);
      }
    } catch (_) {
      // Push never stands in the way of being signed in or out.
    }
  }

  Future<({bool removedAny, Set<String> unconfirmed})> _removeTokens({String? current}) async {
    final cleanupEpoch = ++_sessionEpoch;

    // Snapshot already-owned tokens BEFORE awaiting any in-flight request so an
    // awaiting rotation can never drop a previously registered identifier.
    final cleanupTokens = <String>{
      ..._ownedTokens,
      if (_registeredToken != null && _registeredToken!.isNotEmpty)
        _registeredToken!,
      if (current != null && current.isNotEmpty) current,
    };

    while (_inFlight.isNotEmpty) {
      final snapshot = List<_InFlightRegister>.of(_inFlight);
      for (final entry in snapshot) {
        // Add the pending candidate BEFORE awaiting its response so a server-side
        // commit whose response is lost in flight is still cleaned up on sign-out.
        final alreadyOwned = cleanupTokens.contains(entry.token);
        cleanupTokens.add(entry.token);
        try {
          await entry.request;
        } catch (e) {
          if (!alreadyOwned && _isAuthoritativeServerRefusal(e)) {
            cleanupTokens.remove(entry.token);
          }
        }
      }
    }
    cleanupTokens.addAll(_ownedTokens);

    if (cleanupTokens.isEmpty) {
      if (_sessionEpoch == cleanupEpoch) {
        _registeredToken = null;
      }
      return (removedAny: false, unconfirmed: const <String>{});
    }

    var removedAny = false;
    final unconfirmed = <String>{};
    try {
      for (final token in cleanupTokens) {
        try {
          final removed = await _api.remove(token);
          if (removed > 0) removedAny = true;
        } catch (e) {
          // A session the server has ended can't ask for anything any more, so there is nothing left to try.
          if (!_isAuthoritativeServerRefusal(e)) unconfirmed.add(token);
        }
      }
      return (removedAny: removedAny, unconfirmed: unconfirmed);
    } finally {
      // Clear local session state so a subsequent sign-in on the same app run
      // re-registers cleanly even if the sign-out happened offline.
      _ownedTokens.removeAll(cleanupTokens);
      if (_sessionEpoch == cleanupEpoch || _ownedTokens.isEmpty) {
        _registeredToken = null;
      }
    }
  }
}
