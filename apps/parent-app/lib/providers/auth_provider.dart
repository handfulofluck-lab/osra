import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Family;
import 'package:shared_preferences/shared_preferences.dart';

import '../api/client.dart';
import '../api/models.dart';
import '../api/permission_errors.dart';
import '../api/phone_mfa_api.dart';
import '../api/push_api.dart';
import '../app_messenger.dart';
import '../push/push_registration.dart';
import '../push/fcm_push_token_source.dart';
import '../push/local_notifier.dart';
import '../core/owner_presence.dart';
import '../core/session_scope.dart';
import '../core/session_persistence.dart';
import '../push/notification_permission_service.dart'
    show notificationPermissionPlatformProvider;
import '../push/notification_tap.dart';
import 'server_provider.dart';
import 'notification_levels_provider.dart' show clearCachedNotificationLevels;

/// Injectable [ApiClient] source; overridden in tests with a fake.
/// #742: the OS prompt for the two irreversible actions. One per app, so tests can override the gate
/// instead of faking the plugin.
final ownerPresenceGateProvider =
    Provider<OwnerPresenceGate>((ref) => OwnerPresenceGate());

/// Injectable [ApiClient] source; overridden in tests with a fake.
final apiClientProvider = Provider<ApiClient>(
  (ref) => ApiClient(
    ownerPresence: ref.watch(ownerPresenceGateProvider),
    sessionTokenStore: ref.watch(sessionScopeControllerProvider).tokenStore,
  ),
);

/// [AuthState.error] prefix for a 400 whose body is zod's `flatten()` output: the rejected field
/// names follow, sorted and comma-separated (`validation_failed:email,password`). The login screen
/// turns it into a sentence naming the field; a bare "Validation failed" told a parent nothing
/// (the 2026-10-23 setup run, where the password was under the server's 12 characters).
const kValidationFailedPrefix = 'validation_failed:';

/// #1305 item 12: registration was accepted but the details typed cannot sign in (the address is taken).
const String kRegisterCheckInbox = 'register_check_inbox';

/// #1259: [AuthState.error] when the server answered a sign-in with `401 mfa_required`.
const String kAuthMfaRequired = 'mfa_required';

/// Why the saved sign-in could not be used yet (osra#2243).
enum SessionWait {
  /// The phone could not reach the server.
  noConnection,

  /// The server answered, but not with the family.
  serverUnavailable,
}

/// #2251: what "Send a new link" led to. `notSent`: our server could not send the email. `requestFailed`: the request
/// itself failed, for example without a connection.
enum ResendOutcome { accepted, notSent, requestFailed }

/// Immutable authentication state for the signed-in parent.
@immutable
class AuthState {
  final bool isAuthenticated;
  final Parent? parent;
  final Family? family;
  final String? error;
  final bool loading;

  /// `bootstrap()` has not answered yet. The router holds a neutral screen
  /// until this is false so a resumed session does not flash the login step.
  final bool restoring;

  /// osra#2243: a sign-in is saved on this phone and nobody has refused it, but the family could not be read.
  /// The router shows the waiting page, not the sign-in page. No parent or family is known in this state.
  final SessionWait? waiting;

  /// osra#2355: what the server said at this start or sign-in: a child of the family already has a connected
  /// device. It is not updated afterwards, so pairing the first phone does not cut the setup short. False until the
  /// parent's email is confirmed, because the server holds the devices back until then.
  final bool familyHadDevice;

  /// #1305 item 13 / ADR-0052: a sign-in that answered `mfa_sms_required`. The login screen asks for the
  /// texted code and completes it with [AuthNotifier.verifySmsLogin]; null otherwise.
  final PhoneChallenge? smsChallenge;

  const AuthState({
    this.isAuthenticated = false,
    this.parent,
    this.family,
    this.error,
    this.loading = false,
    this.restoring = false,
    this.waiting,
    this.familyHadDevice = false,
    this.smsChallenge,
  });

  AuthState copyWith({
    bool? isAuthenticated,
    Parent? parent,
    Family? family,
    Object? error = _sentinel,
    bool? loading,
    bool? restoring,
    Object? smsChallenge = _sentinel,
  }) {
    return AuthState(
      isAuthenticated: isAuthenticated ?? this.isAuthenticated,
      parent: parent ?? this.parent,
      family: family ?? this.family,
      error: identical(error, _sentinel) ? this.error : error as String?,
      loading: loading ?? this.loading,
      restoring: restoring ?? this.restoring,
      waiting: waiting,
      familyHadDevice: familyHadDevice,
      smsChallenge:
          identical(smsChallenge, _sentinel) ? this.smsChallenge : smsChallenge as PhoneChallenge?,
    );
  }
}

const _sentinel = Object();
const _familyTimezoneChannel = MethodChannel('dev.familyshield.parent/family_timezone');

/// Listenable that fires on AuthState changes to trigger GoRouter refresh.
class AuthRouterListenable extends ChangeNotifier {
  void notify() => notifyListeners();
}

final authRouterListenable = AuthRouterListenable();

/// Signs the parent in/out, stores the JWT ('jwt' key) and refresh token
/// ('refresh' key) in secure storage and bootstraps the session from a
/// persisted token.
class AuthNotifier extends StateNotifier<AuthState> {
  final ApiClient _api;
  final ServerUrlNotifier? _serverUrl;
  final SessionScopeController _sessionScope;
  final Future<void> Function() _cancelNotifications;
  final Future<SharedPreferences> Function() _sessionPreferences;

  /// The push seam. Injectable so a test can supply a token source and see the
  /// forward happen; the default has no SDK behind it and therefore makes no
  /// request (`lib/push/push_registration.dart`).
  PushRegistration? _push;

  AuthNotifier(
    this._api, {
    ServerUrlNotifier? serverUrl,
    PushRegistration? push,
    SessionScopeController? sessionScope,
    Future<void> Function()? cancelNotifications,
    Future<SharedPreferences> Function()? sessionPreferences,
  })  : _serverUrl = serverUrl,
        _push = push,
        _sessionScope = sessionScope ?? SessionScopeController(),
        _cancelNotifications = cancelNotifications ?? FlutterLocalNotifier.cancelAll,
        _sessionPreferences = sessionPreferences ?? SharedPreferences.getInstance,
        super(const AuthState(restoring: true));

  PushRegistration get _pushRegistration =>
      _push ??= PushRegistration(api: PushApi(_api), source: defaultPushSource());

  /// Synchronises push token registration when the signed-in parent has
  /// finished onboarding or granted notifications in system settings (#1173).
  Future<PushRegistrationOutcome> syncPushRegistration({
    String? refreshedToken,
  }) async {
    if (_disposed || _loggingOut || !state.isAuthenticated) {
      return PushRegistrationOutcome.unavailable;
    }
    return _pushRegistration.ensureRegistered(refreshedToken: refreshedToken);
  }

  bool _disposed = false;
  bool _loggingOut = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Sets state unless disposed; the fire-and-forget bootstrap() can finish
  /// after a scoped ProviderContainer is torn down (e.g. in tests).
  void _setState(AuthState next) {
    if (_disposed) return;
    final previous = state;
    state = next;
    final identityChanged = previous.isAuthenticated &&
        (!next.isAuthenticated ||
            previous.parent?.id != next.parent?.id ||
            previous.family?.id != next.family?.id);
    if (identityChanged) {
      notificationTapController.clear();
      clearSessionSnackBars();
      unawaited(_cancelNotifications());
      _sessionScope.advance();
    }
    authRouterListenable.notify();
  }

  /// Applies the effective server URL to the shared Dio client before requests.
  Future<void> _applyServerUrl() async {
    await _serverUrl?.ensureApplied();
  }

  /// POSTs /v1/auth/login then bootstraps the family session. When [code] is
  /// non-empty (MFA) it is included in the request body as `code`.
  /// Drops the last auth error, so a screen opened after a failed sign-in does not inherit its message.
  void clearError() => _setState(state.copyWith(error: null));

  Future<void> login(String email, String password, [String? code]) => _authenticate(() {
        final body = <String, dynamic>{'email': email, 'password': password};
        final trimmed = code?.trim();
        if (trimmed != null && trimmed.isNotEmpty) body['code'] = trimmed;
        return _api.raw.post('/v1/auth/login', data: body);
      });

  /// POSTs /v1/auth/register (creates family + owner parent) then bootstraps.
  ///
  /// ADR-0043 D4: registration carries the consent it showed. The version is the one the copy served; the
  /// server answers `400 consent_text_outdated` for an old one, and the screen refetches.
  Future<void> register({
    required String email,
    required String password,
    required String displayName,
    required String familyName,
    required String region,
    required String consentTextVersion,
    required String consentLocale,
    String creatorCode = '',
  }) async {
    var accepted = false;
    await _authenticate(() async {
      final res = await _api.raw.post('/v1/auth/register', data: {
        'email': email,
        'password': password,
        'displayName': displayName,
        'familyName': familyName,
        'region': region,
        if (creatorCode.isNotEmpty) 'creatorCode': creatorCode,
        'consents': {
          'termsPrivacy': true,
          'textVersion': consentTextVersion,
          'locale': consentLocale,
        },
        // F1 (#1305): only sent when the parent ticked the separate opt-in; absent means "not asked
        // or not accepted", and the server writes no second row for it.
      });
      final data = res.data is Map ? res.data as Map : const <String, dynamic>{};
      if (data['token'] is String) return res; // an older server still signs in on registration
      // #1305 item 12 (ADR-0051): registration answers 202 with no session, the same for a new and a taken
      // address. Sign in with the details just typed; the banner then asks for the emailed link.
      accepted = data['accepted'] == true;
      return _api.raw.post('/v1/auth/login', data: {'email': email, 'password': password});
    });
    // The address belongs to someone else (or the password does not match theirs): the server has emailed
    // that inbox, and the screen must not say which case it was.
    if (accepted && state.error == 'invalid_credentials') {
      _setState(const AuthState(error: kRegisterCheckInbox));
    }
  }

  /// #1305 item 12: asks the server for a fresh verification link. The server answers the same for sent, cooldown,
  /// cap and already verified, and says so when the email could not be sent (#2251).
  Future<ResendOutcome> resendEmailVerification() async {
    try {
      await _api.raw.post('/v1/me/email-verification/resend');
      return ResendOutcome.accepted;
    } on DioException catch (e) {
      logParentError(e);
      final body = e.response?.data;
      return body is Map && body['error'] == 'verification_unavailable'
          ? ResendOutcome.notSent
          : ResendOutcome.requestFailed;
    }
  }

  /// Re-reads the family from the confirmation screen; a temporary failure can be retried.
  Future<bool> refreshVerification() => _restoreSession(confirmationSession: state);

  /// #716: stores the token pair a password change hands back. The change revoked every earlier session,
  /// this device's included, so the old pair must be replaced before the next request.
  Future<void> adoptSession(
    String token,
    String? refreshToken, {
    int? generation,
  }) async {
    final sessionGeneration = generation ?? _api.sessionTokenStore.generation;
    final stored = await _api.sessionTokenStore.writeSession(
      sessionGeneration,
      token,
      refreshToken,
    );
    if (!stored) return;
    // The change also retired this device's push row with the old session, so alerts would stop arriving until
    // the next sign-in. Put it back under the new session. Best effort (register() never throws), and only when
    // a token was registered before, so no permission prompt can appear here.
    final push = _push;
    if (!_disposed &&
        _api.sessionTokenStore.isCurrent(sessionGeneration) &&
        push != null &&
        push.registeredToken != null) {
      unawaited(push.register());
    }
  }

  /// Runs an auth call, persists the returned token, then loads /v1/family/me.
  Future<void> _authenticate(Future<Response<dynamic>> Function() call) async {
    final generation = _api.sessionTokenStore.generation;
    await _applyServerUrl();
    _setState(state.copyWith(loading: true, error: null, restoring: false));
    try {
      final res = await call();
      if (_disposed || !_api.sessionTokenStore.isCurrent(generation)) return;
      final data = res.data is Map ? res.data as Map : const <String, dynamic>{};
      final token = data['token'] as String?;
      if (token == null) {
        throw const FormatException('auth response missing token');
      }
      final stored = await _api.sessionTokenStore.writeSession(
        generation,
        token,
        data['refreshToken'] as String?,
      );
      if (!stored || _disposed) return;
      await bootstrap(silentOn401: false);
    } on DioException catch (e) {
      // ADR-0052: an SMS-only account answers the password with a texted code to enter, not a failure.
      final body = e.response?.data;
      if (body is Map && body['error'] == 'mfa_sms_required') {
        final challenge = PhoneChallenge.fromJson(body);
        if (challenge != null) {
          _smsAttempt++;
          _setState(AuthState(smsChallenge: challenge));
          return;
        }
      }
      _setState(AuthState(error: _errorMessage(e)));
    } catch (e) {
      logParentError(e);
      _setState(const AuthState(error: 'unexpected_error'));
    }
  }

  /// osra-security#106: the SMS attempt a verify response belongs to. "Start again" (or a new challenge)
  /// moves it on, so a response that lands after the parent left that attempt changes nothing.
  int _smsAttempt = 0;
  bool _smsVerifying = false;

  /// Set once a verified session is being installed (tokens written, then bootstrap). From then on
  /// "Start again" is a no-op, so the parent never ends up half signed in (Codex review 4732426480).
  bool _smsInstalling = false;

  /// #1305 item 13: completes an SMS sign-in with the 6-digit [code]. A wrong code keeps the challenge so the
  /// parent can retry; an expired or locked one drops it so the screen goes back to the password step.
  /// One verify at a time; a response for an attempt the parent already left is discarded, and if it
  /// carried a session, that session's refresh token is revoked instead of installed (osra-security#106).
  Future<void> verifySmsLogin(String code) async {
    final challenge = state.smsChallenge;
    if (challenge == null || _smsVerifying) return;
    // Malformed input never reaches the server: its 400 would read as a phone-number error and drop a
    // still-valid challenge (Codex review 4732426487). The parent stays on the code step.
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      _setState(state.copyWith(error: 'sms:invalid_code', loading: false));
      return;
    }
    final attempt = _smsAttempt;
    final generation = _api.sessionTokenStore.generation;
    bool current() =>
        !_disposed &&
        _api.sessionTokenStore.isCurrent(generation) &&
        attempt == _smsAttempt &&
        identical(state.smsChallenge, challenge);
    _smsVerifying = true;
    try {
      await _applyServerUrl();
      if (!current()) return;
      _setState(state.copyWith(loading: true, error: null));
      final Response<dynamic> res;
      try {
        res = await _api.raw.post('/v1/auth/login/sms-verify', data: {
          'challengeId': challenge.challengeId,
          'code': code,
        });
      } on DioException catch (e) {
        if (!current()) return;
        logParentError(e);
        final failure = PhoneMfaApi.failureOf(e);
        final keep = failure.code == 'invalid_code' || failure.code == 'network';
        _setState(AuthState(error: 'sms:${failure.code}', smsChallenge: keep ? challenge : null));
        return;
      }
      final data = res.data is Map ? res.data as Map : const <String, dynamic>{};
      final token = data['token'] as String?;
      final refresh = data['refreshToken'] as String?;
      if (!current()) {
        // The parent pressed "Start again" while this was in flight: never install the abandoned session.
        if (refresh != null) {
          try {
            await _api.raw.post('/v1/auth/logout', data: {'refreshToken': refresh});
          } catch (_) {}
        }
        return;
      }
      if (token == null) throw const FormatException('sms-verify response missing token');
      _smsInstalling = true;
      final stored = await _api.sessionTokenStore.writeSession(
        generation,
        token,
        refresh,
      );
      if (!stored) return;
      await bootstrap();
    } catch (e) {
      if (!current()) return;
      logParentError(e);
      _setState(AuthState(error: 'sms:request_failed', smsChallenge: challenge));
    } finally {
      _smsVerifying = false;
      _smsInstalling = false;
    }
  }

  /// Leaves the texted-code step and returns to the password form. Any verify still in flight for the
  /// abandoned attempt is ignored when it answers (osra-security#106).
  void cancelSmsLogin() {
    if (_smsInstalling) return;
    _smsAttempt++;
    _setState(const AuthState());
  }

  /// Loads GET /v1/family/me with the stored token; clears it on 401.
  ///
  /// When [silentOn401] is true (startup restore of a stale stored session, #763),
  /// a 401 clears the stale tokens quietly and returns to the plain sign-in screen
  /// with no red error message.
  Future<void> bootstrap({bool silentOn401 = true}) async {
    await _restoreSession(silentOn401: silentOn401);
  }

  Future<void>? _waitingRetry;

  /// osra#2243: tries the saved sign-in again from the waiting page. One attempt at a time: a tap while the page
  /// is already trying waits for that attempt.
  Future<void> retrySavedSession() {
    if (_disposed || _loggingOut || state.waiting == null) return Future<void>.value();
    return _waitingRetry ??= bootstrap().whenComplete(() => _waitingRetry = null);
  }

  /// The attempt to open the saved sign-in that may still change the state. Signing out from the waiting page
  /// ends it, so a late answer cannot sign the parent in again.
  int _restoreAttempt = 0;

  Future<bool> _restoreSession({AuthState? confirmationSession, bool silentOn401 = false}) async {
    final generation = _api.sessionTokenStore.generation;
    final attempt = confirmationSession == null ? ++_restoreAttempt : _restoreAttempt;
    bool superseded() =>
        _disposed ||
        attempt != _restoreAttempt ||
        !_api.sessionTokenStore.isCurrent(generation) ||
        (confirmationSession != null && (_loggingOut || !identical(state, confirmationSession)));
    try {
      await _applyServerUrl();
    } catch (_) {
      // A broken server-URL read must not leave the app on the startup frame.
      if (!superseded() && confirmationSession == null) _setState(const AuthState());
      return false;
    }
    String? token;
    try {
      token = await _api.sessionTokenStore.readAccess(generation);
    } catch (_) {
      if (!superseded() && confirmationSession == null) _setState(const AuthState());
      return false;
    }
    if (superseded()) return false;
    if (token == null) {
      _setState(const AuthState());
      return false;
    }
    try {
      final res = await _api.raw.get('/v1/family/me');
      if (superseded()) return false;
      final FamilyOverview overview;
      try {
        overview = FamilyOverview.fromJson(Map<String, dynamic>.from(res.data as Map));
      } catch (e) {
        // Not our server's answer, e.g. the sign-in page of a hotel's Wi-Fi.
        logParentError(e);
        if (confirmationSession == null) _setState(const AuthState(waiting: SessionWait.serverUnavailable));
        return false;
      }
      _loggingOut = false;
      final session = AuthState(
        isAuthenticated: true,
        parent: overview.parent,
        family: overview.family,
        familyHadDevice: overview.hasConnectedDevice,
      );
      final identity = '${_api.raw.options.baseUrl}|${session.parent?.id}|${session.family?.id}';
      final preferences = await _sessionPreferences();
      if (superseded()) return false;
      final differentIdentity =
          await isDifferentSessionIdentity(identity, preferences: preferences);
      if (superseded()) return false;
      if (differentIdentity) {
        final previousIdentity =
            await readLastSessionIdentity(preferences: preferences);
        if (superseded()) return false;
        final rollbackIdentity = previousIdentity ?? '';
        if (previousIdentity == null) {
          await _api.sessionTokenStore.serialized(() async {
            if (superseded()) return;
            await recordLastSessionIdentity(rollbackIdentity,
                preferences: preferences);
          });
          if (superseded()) return false;
        }
        await _api.sessionTokenStore.serialized(() async {
          if (superseded()) return;
          await clearDifferentIdentityState(
            preferences: preferences,
            isCurrent: () => !superseded(),
          );
          if (superseded()) return;
        });
        if (superseded()) return false;
        notificationTapController.clear();
        clearSessionSnackBars();
        await _cancelNotifications();
        if (superseded()) return false;
        var recordedSuccessor = false;
        var attemptedAdvance = false;
        try {
          if (!await _api.sessionTokenStore.rebindPairToNextGeneration(generation)) {
            throw StateError('session_identity_activation_failed');
          }
          if (superseded()) return false;
          await _api.sessionTokenStore.serialized(() async {
            if (superseded()) return;
            recordedSuccessor = true;
            await recordLastSessionIdentity(identity, preferences: preferences);
          });
          if (superseded()) return false;
          attemptedAdvance = true;
          await _sessionScope.advance();
        } catch (_) {
          if (recordedSuccessor) {
            await _api.sessionTokenStore.serialized(() async {
              await recordLastSessionIdentity(rollbackIdentity,
                  preferences: preferences);
            });
          }
          if (attemptedAdvance && !_disposed && confirmationSession == null) {
            _setState(const AuthState(error: 'unexpected_error'));
          }
          rethrow;
        }
        return true;
      } else {
        await _api.sessionTokenStore.serialized(() async {
          if (superseded()) return;
          await recordLastSessionIdentity(identity, preferences: preferences);
        });
        if (superseded()) return false;
      }
      _setState(session);
      unawaited(_fillDeviceTimezone(session));
      unawaited(_api.renewSessionIfOld());
      // #1173: Notification permission prompting and token registration are
      // coordinated by NotificationPermissionController once the parent is
      // signed in and past first-run family setup (never during onboarding or
      // cold start before sign-in), and re-checked on AppLifecycleState.resumed.
      return true;
    } on DioException catch (e) {
      if (superseded()) return false;
      final error = _errorMessage(e);
      if (e.response?.statusCode == 401) {
        final cleared = await _api.sessionTokenStore.clear(generation);
        if (cleared) {
          // A shared phone must not inherit the previous parent's notification choices (Fable review).
          await clearCachedNotificationLevels();
        }
        if (!superseded()) {
          _setState(silentOn401 ? const AuthState() : AuthState(error: error));
        }
      } else if (confirmationSession == null) {
        _setState(isUnansweredDioError(e)
            ? AuthState(
                waiting: e.response == null ? SessionWait.noConnection : SessionWait.serverUnavailable,
              )
            : AuthState(error: error));
      }
    } catch (e) {
      logParentError(e);
      if (!superseded() && confirmationSession == null) {
        _setState(const AuthState(error: 'unexpected_error'));
      }
    }
    return false;
  }

  Future<void> _fillDeviceTimezone(AuthState session) async {
    final family = session.family;
    if (family == null || family.timezoneSource != 'default' || session.parent?.role != 'owner') return;

    bool sessionIsCurrent() => !_disposed && !_loggingOut && identical(state, session);

    try {
      final zone = await _familyTimezoneChannel.invokeMethod<Object?>('ianaTimezone');
      if (zone is! String || zone.isEmpty || !sessionIsCurrent()) return;
      final response = await _api.raw.patch(
        '/v1/family/me/device-timezone',
        data: {'familyId': family.id, 'timezone': zone},
        options: Options(receiveTimeout: const Duration(seconds: 3)),
      );
      if (!sessionIsCurrent()) return;
      final body = response.data;
      final updated = body is Map ? body['family'] : null;
      if (updated is! Map || updated['id'] != family.id) return;
      final timezone = updated['timezone'];
      final source = updated['timezoneSource'];
      final offset = updated['utcOffsetMinutes'];
      if (timezone is! String || source is! String || offset is! num) return;
      _setState(session.copyWith(
        family: Family(
          id: family.id,
          name: family.name,
          region: family.region,
          createdAt: family.createdAt,
          timezone: timezone,
          timezoneSource: source,
          utcOffsetMinutes: offset.toInt(),
        ),
      ));
    } on MissingPluginException {
      // The family session is already usable without a native zone.
    } on PlatformException {
      // Keep the family session if the device cannot provide a zone.
    } on DioException {
      // An older API or offline phone can still use the loaded family session.
    }
  }

  Future<bool>? _signOut;

  /// The parent's own "Sign out" (osra-security#110). False when the server could not be reached for it: the
  /// parent then stays signed in, because a phone that only looks signed out would go on showing the family's
  /// alerts. One sign-out at a time.
  Future<bool> signOut() => _signOut ??= _finishSignOut().whenComplete(() => _signOut = null);

  Future<bool> _finishSignOut() async {
    final generation = _api.sessionTokenStore.generation;
    bool sessionEnded() => _disposed || !_api.sessionTokenStore.isCurrent(generation);
    _loggingOut = true;
    _restoreAttempt++;
    final push = _pushRegistration;
    var wasListed = false;
    var stays = false;
    try {
      // First the push list, which needs the session, then the session itself (see [logout]).
      final removal = await push.removeFromServer();
      wasListed = removal.wasListed;
      stays = !removal.certain;
      if (sessionEnded()) return true;
      if (!stays) stays = !await _endSession(generation);
      if (sessionEnded()) return true;
      if (stays) return false;
      final cleared = await _api.sessionTokenStore.clear(generation);
      if (cleared) {
        await clearCachedNotificationLevels();
        _setState(const AuthState());
      }
      return true;
    } finally {
      _loggingOut = false;
      // Still signed in, so the alerts must go on. Only where a token was sent before: no prompt can appear.
      if (stays && wasListed && !sessionEnded()) unawaited(push.ensureRegistered());
    }
  }

  /// Ends the session on the server. False only when the request surely never got there. After any other failure
  /// the server may have used the renewal token up, and sending it once more would sign out every phone of this
  /// parent, so the session counts as ended.
  Future<bool> _endSession(int generation) async {
    try {
      final refresh = await _api.sessionTokenStore.readRefresh(generation);
      if (refresh != null) await _api.raw.post('/v1/auth/logout', data: {'refreshToken': refresh});
    } on DioException catch (e) {
      return !ApiClient.leftTokenUnused(e);
    } catch (e) {
      logParentError(e);
    }
    return true;
  }

  /// Deletes the stored tokens and resets to the logged-out state, whatever the server says. For a session that
  /// the server has already ended (account deleted, two-step sign-in changed); a parent who taps "Sign out"
  /// gets [signOut].
  Future<void> logout() async {
    final generation = _api.sessionTokenStore.generation;
    _loggingOut = true;
    _restoreAttempt++;
    try {
      // Before logout: `/v1/auth/logout` revokes the access token issued with this
      // refresh token (`services/api/src/routes/auth.ts:1442`, ADR-0014), and
      // `DELETE /v1/me/push-token` authenticates with it — so the removal has to
      // go first or it is a 401 and the row survives on a signed-out phone.
      try {
        await _push?.unregister();
      } catch (_) {}
      // Handoff item 2: revoke the refresh token server-side before clearing locally.
      try {
        final refresh = await _api.sessionTokenStore.readRefresh(generation);
        if (refresh != null) {
          await _api.raw.post('/v1/auth/logout', data: {'refreshToken': refresh});
        }
      } catch (_) {}
      final cleared = await _api.sessionTokenStore.clear(generation);
      if (cleared) {
        // A shared phone must not inherit the previous parent's notification choices (Fable review).
        await clearCachedNotificationLevels();
        _setState(const AuthState());
      }
    } finally {
      _loggingOut = false;
    }
  }

  /// Account-wide sign-out (P-22). **Same ordering rule as [logout]**, which Codex caught on osra-security#92:
  /// the push registration authenticates with the session this call is about to revoke, so it must be removed
  /// first — after the revocation a removal is a 401 and the row survives on a signed-out phone, which
  /// means that phone keeps receiving the family notifications.
  Future<void> logoutEverywhere() async {
    final generation = _api.sessionTokenStore.generation;
    _loggingOut = true;
    var pushRemoved = false;
    try {
      try {
        // Claude / Codex on osra-security#92 (7216597155): `unregister()` returns whether it actually removed
        // a row. Read it instead of assuming: a session that never registered a token has nothing to put back,
        // and re-registering one after a failed revoke would create a row the parent never had.
        pushRemoved = await _push?.unregister() ?? false;
      } catch (_) {}
      // A failed revocation must NOT clear the phone: the parent still holds a live session and has to be
      // able to retry, so the exception is left to propagate and nothing is deleted here (Claude, 11:36).
      // The push row was already retired, so it is put back before the failure is rethrown — otherwise a parent
      // who could not sign out has also silently stopped receiving their family's alerts (osra-security#92).
      try {
        await _api.raw.post('/v1/auth/logout-all');
      } catch (e) {
        if (pushRemoved && _api.sessionTokenStore.isCurrent(generation)) {
          try {
            await _push?.register();
          } catch (_) {}
        }
        rethrow;
      }
      final cleared = await _api.sessionTokenStore.clear(generation);
      if (cleared) {
        // A shared phone must not inherit the previous parent's notification choices (Fable review).
        await clearCachedNotificationLevels();
        _setState(const AuthState());
      }
    } finally {
      _loggingOut = false;
    }
  }

  /// Structured token for a failed auth response; technical text is logged only.
  static String _errorMessage(DioException e) {
    logParentError(e);
    if (isNetworkDioError(e)) return 'network_error';
    final status = e.response?.statusCode;
    if (status == 429) return 'too_many_attempts';
    if (status != null && status >= 500) return 'server_unavailable';
    final data = e.response?.data;
    if (data is Map) {
      final err = data['error'];
      if (err is String) {
        if (err == 'mfa_reenroll_required') {
          return 'Your two-step verification was reset, but the new authenticator isn\'t set up yet. '
              'Tap "Lost your authenticator?" and request a reset again.';
        }
        // #1305 item 13 / ADR-0052: the SMS sign-in failures keep their own code so the screen can name
        // the way out (recovery code, wait, reset) instead of "invalid authentication code".
        if (err == 'mfa_sms_unavailable' || err.startsWith('sms_') || err == 'too_many_attempts') {
          return 'sms:$err';
        }
        // #1259: `mfa_required` is the server asking for the authenticator code (none sent, or the one
        // sent was not accepted). The sign-in screen needs the code itself to open its second step, so it
        // is passed through and not folded into "Invalid authentication code".
        if (err == 'mfa_required') return kAuthMfaRequired;
        final lower = err.toLowerCase();
        if (e.response?.statusCode == 401 && (lower.contains('mfa') || lower == 'invalid_code')) {
          return 'Invalid authentication code';
        }
        if (err == 'invalid_credentials' ||
            err == 'email_taken' ||
            err == 'unknown_code' ||
            err == 'consent_text_outdated') {
          return err;
        }
      }
      if (err is Map && err['fieldErrors'] is Map) {
        final fields = (err['fieldErrors'] as Map).keys.map((k) => '$k').toList()..sort();
        return '$kValidationFailedPrefix${fields.join(',')}';
      }
    }
    return 'request_failed';
  }
}

/// Global auth state; bootstrap() runs at creation to restore a saved session.
/// Injectable [PushTokenSource] for [authProvider]; overridden in tests (#1173).
final pushTokenSourceProvider = Provider<PushTokenSource>(
  (_) => defaultPushSource(),
);

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  final api = ref.watch(apiClientProvider);
  final sessionScope = ref.watch(sessionScopeControllerProvider);
  final cleanupNotifications = ref.watch(sessionNotificationCleanupProvider);
  sessionScope.tokenStore.onTerminalSessionRefusal = () {
    notificationTapController.clear();
    clearSessionSnackBars();
    unawaited(cleanupNotifications());
    sessionScope.advance();
  };
  final notifier = AuthNotifier(
    api,
    serverUrl: ref.watch(serverUrlProvider.notifier),
    sessionScope: sessionScope,
    cancelNotifications: cleanupNotifications,
    sessionPreferences: ref.watch(sessionPreferencesProvider),
    push: PushRegistration(
      api: PushApi(api),
      source: ref.watch(pushTokenSourceProvider),
      canPostRefreshedToken: () async =>
          (await ref
              .read(notificationPermissionPlatformProvider)
              .areNotificationsEnabled()) ==
          true,
    ),
  );
  notifier.bootstrap();
  return notifier;
});
