import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'push_registration.dart';

/// The FCM source behind [PushTokenSource] (roadmap 3.9 / #360).
///
/// **Only [token] throws**, when the SDK can't say whether this phone has a token. The parent app ships in three shapes and only one of them can
/// mint a token:
///
///  - **No `google-services.json`** — the rule from #317. The file stays out of the repository,
///    so a build made from a clean clone has no Firebase config and `Firebase.initializeApp()`
///    fails. Push is not broken in that build; it is *absent*, and the seam says so with
///    [PushPermission.unavailable] rather than pretending the parent refused.
///  - **Config present, the OS declines** — `denied`. Different fact, different consequence:
///    the app must not ask again in this session.
///  - **Config present and granted** — a token, which [PushRegistration] forwards to
///    `POST /v1/me/push-token`.
///
/// The distinction between "not configured" and "refused" is the whole reason [PushPermission]
/// has three values, so this source is careful never to collapse them.
class FcmPushTokenSource implements PushTokenSource {
  FcmPushTokenSource({
    Future<void> Function()? ensureInitialized,
    Future<String?> Function()? apnsToken,
    bool? waitForApns,
    Duration apnsRetryDelay = const Duration(milliseconds: 500),
    int apnsAttempts = 10,
  })  : _ensureInitialized = ensureInitialized ?? _initializeDefault,
        _apnsToken = apnsToken ?? (() => FirebaseMessaging.instance.getAPNSToken()),
        _waitForApns = waitForApns ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS),
        _apnsRetryDelay = apnsRetryDelay,
        _apnsAttempts = apnsAttempts;

  final Future<void> Function() _ensureInitialized;

  /// #558: on iOS FCM can only mint a token once APNs has handed the app its device token, which
  /// arrives asynchronously after `registerForRemoteNotifications()` (AppDelegate.swift). Asking
  /// `getToken()` before that throws `apns-token-not-set`, which used to end registration silently.
  final Future<String?> Function() _apnsToken;
  final bool _waitForApns;
  final Duration _apnsRetryDelay;
  final int _apnsAttempts;

  /// Waits, briefly, for the APNs device token. True when it arrived.
  Future<bool> _apnsReady() async {
    for (var i = 0; i < _apnsAttempts; i++) {
      try {
        final apns = await _apnsToken();
        if (apns != null && apns.isNotEmpty) return true;
      } catch (_) {
        // Not yet available; try again after the delay.
      }
      if (i < _apnsAttempts - 1) await Future<void>.delayed(_apnsRetryDelay);
    }
    return false;
  }

  /// Set once initialisation has succeeded, so a build without config pays for the failure
  /// exactly once rather than on every poll and every sign-in.
  bool _ready = false;
  bool _failed = false;

  static Future<void> _initializeDefault() async {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
  }

  /// True when the SDK is usable: config was found and initialisation succeeded.
  Future<bool> _available() async {
    if (_ready) return true;
    if (_failed) return false;
    try {
      await _ensureInitialized();
      _ready = true;
      return true;
    } catch (_) {
      // No config (or a platform without Firebase): absent, not denied.
      _failed = true;
      return false;
    }
  }

  @override
  Future<PushPermission> requestPermission() async {
    if (!await _available()) return PushPermission.unavailable;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      return switch (settings.authorizationStatus) {
        AuthorizationStatus.authorized || AuthorizationStatus.provisional => PushPermission.granted,
        AuthorizationStatus.denied => PushPermission.denied,
        // `notDetermined` means the prompt was not shown; the parent has decided nothing yet, so
        // this is not a refusal. The seam has no third mobile state, and reporting `denied` would
        // stop the app asking next launch, so it is treated as a soft denial for this session only.
        AuthorizationStatus.notDetermined => PushPermission.denied,
      };
    } catch (_) {
      // The plugin is present but unusable on this platform (or in a unit test): no SDK.
      return PushPermission.unavailable;
    }
  }

  @override
  Future<String?> token() async {
    if (!await _available()) return null;
    // Permission given but no token yet: an asynchronous registration can still be in flight.
    if (_waitForApns && !await _apnsReady()) throw StateError('no APNs token yet');
    return FirebaseMessaging.instance.getToken();
  }
}

/// The source a running build should use (roadmap 3.9 / #360).
///
/// FCM on both mobile targets: `firebase_messaging` mints an FCM token on Android and on iOS, so a
/// parent `ios` token is sent through the FCM provider and never through APNs (#391 review). The parent
/// app has no web target, so there is no third case; [UnavailablePushTokenSource] remains for a build
/// where Firebase has no configuration and a token cannot be minted at all.
PushTokenSource defaultPushSource() => FcmPushTokenSource();
