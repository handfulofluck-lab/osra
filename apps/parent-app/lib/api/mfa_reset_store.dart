import 'package:flutter/foundation.dart';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'parent_secure_storage.dart';
import 'session_token_store.dart';

/// What the app remembers between launches about a reset: the request id and
/// the address the parent typed. **Never the password.** The password is asked
/// again by the waiting screen for a single `/status` call and then dropped.
///
/// The two values are all `/reset/status` needs, together with that password,
/// to rebuild the stage. A partial record (one key without the other) is not
/// usable and reads as absent.
@immutable
class StoredMfaReset {
  final String requestId;
  final String email;

  const StoredMfaReset({required this.requestId, required this.email});
}

/// The persistent half of [StoredMfaReset], in `flutter_secure_storage` beside
/// the session tokens (`jwt`, `refresh` in `AuthNotifier` / `ApiClient`).
///
/// Resume reads and ordinary writes are best-effort: a keyboard or keystore
/// problem costs the resume rather than breaking the reset flow. Strict
/// identity cleanup is the exception and fails closed when removal cannot be
/// verified. Nothing here is a credential.
class MfaResetStore {
  const MfaResetStore([
    this._storage = parentSecureStorage,
    this._tokenStore,
    this._ownerGeneration,
  ]);

  MfaResetStore.withSession(SessionTokenStore tokenStore)
      : this(parentSecureStorage, tokenStore, tokenStore.generation);

  final FlutterSecureStorage _storage;
  final SessionTokenStore? _tokenStore;
  final int? _ownerGeneration;

  static const requestIdKey = 'mfa_reset_request_id';
  static const emailKey = 'mfa_reset_email';
  static const recordKey = 'mfa_reset_record_v1';

  Future<bool> hasAnyStoredState() async {
    try {
      final values = await Future.wait([
        _storage.read(key: recordKey),
        _storage.read(key: requestIdKey),
        _storage.read(key: emailKey),
      ]);
      return values.any((value) => value != null);
    } catch (_) {
      return true;
    }
  }

  Future<StoredMfaReset?> read() async {
    try {
      final raw = await _storage.read(key: recordKey);
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final requestId = decoded['requestId'];
      final email = decoded['email'];
      if (requestId is! String ||
          requestId.isEmpty ||
          email is! String ||
          email.isEmpty) {
        return null;
      }
      return StoredMfaReset(requestId: requestId, email: email);
    } catch (_) {
      return null;
    }
  }

  Future<void> save({required String requestId, required String email}) async {
    if (requestId.isEmpty || email.isEmpty) return;
    final store = _tokenStore;
    final generation = _ownerGeneration ?? store?.generation;
    try {
      Future<void> write() async {
        await _storage.write(
          key: recordKey,
          value: jsonEncode({'requestId': requestId, 'email': email}),
        );
        await _storage.write(key: requestIdKey, value: requestId);
        await _storage.write(key: emailKey, value: email);
      }
      if (store != null) {
        await store.writePreferences(generation!, write);
      } else {
        await write();
      }
    } catch (_) {}
  }

  Future<void> clear() async {
    final store = _tokenStore;
    final generation = _ownerGeneration ?? store?.generation;
    try {
      Future<void> clear() async {
        await _storage.delete(key: recordKey);
        await _storage.delete(key: requestIdKey);
        await _storage.delete(key: emailKey);
      }
      if (store != null) {
        await store.writePreferences(generation!, clear);
      } else {
        await clear();
      }
    } catch (_) {}
  }

  Future<void> clearAndVerify() async {
    await clear();
    try {
      final record = await _storage.read(key: recordKey);
      final requestId = await _storage.read(key: requestIdKey);
      final email = await _storage.read(key: emailKey);
      if (record != null || requestId != null || email != null) {
        throw StateError('session_cleanup_failed');
      }
    } catch (e) {
      if (e is StateError) rethrow;
      throw StateError('session_cleanup_failed');
    }
  }
}
