import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'parent_secure_storage.dart';

const kSessionGenerationPreferenceKey = 'parent_session_generation_v1';
const kSessionGenerationPendingPreferenceKey =
    'parent_session_generation_pending_v1';
const _sessionPairKey = 'parent_session_pair_v1';

class _DurableGenerationPreferences implements SharedPreferencesAsync {
  @override
  Future<int?> getInt(String key) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    return preferences.getInt(key);
  }

  @override
  Future<void> setInt(String key, int value) async {
    final preferences = await SharedPreferences.getInstance();
    if (!await preferences.setInt(key, value)) {
      throw StateError('session_generation_write_failed');
    }
    await preferences.reload();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Map<String, Object?>? _decodePair(String? raw) {
  if (raw == null) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const {};
    final generation = decoded['generation'];
    final access = decoded['access'];
    final refresh = decoded['refresh'];
    if (generation is! int ||
        (access is! String && access != null) ||
        (refresh is! String && refresh != null)) {
      return const {};
    }
    return {
      'generation': generation,
      'access': access,
      'refresh': refresh,
      if (decoded['spent'] == true) 'spent': true,
      if (decoded['signedInAt'] is int) 'signedInAt': decoded['signedInAt'],
    };
  } catch (_) {
    return const {};
  }
}

/// The stored sign-in for a background wake, or null when nobody is signed in on this phone. Throws when the
/// storage cannot be read or its record makes no sense: that does not mean signed out (osra#2088).
Future<String?> readSessionAccessToken(
  FlutterSecureStorage storage, {
  int? expectedGeneration,
}) async {
  final raw = await storage.read(key: _sessionPairKey);
  if (raw != null) {
    final pair = _decodePair(raw);
    if (pair == null || pair.isEmpty) {
      throw StateError('session_storage_unreadable');
    }
    if (expectedGeneration != null &&
        pair['generation'] != expectedGeneration) {
      return null;
    }
    return pair['access'] as String?;
  }
  if (expectedGeneration != null && expectedGeneration != 0) return null;
  return storage.read(key: 'jwt');
}

/// When the server issued [jwt], by the server's clock, in seconds. Null for a token that doesn't say it.
int? _issuedAt(String jwt) {
  try {
    final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(jwt.split('.')[1]))));
    final issued = (claims as Map)['iat'];
    return issued is num && issued > 0 ? issued.toInt() : null;
  } catch (_) {
    return null;
  }
}

/// osra#2088: when the parent signed in on this phone, by the server's clock. Renewals and a changed password keep
/// it. Null when it isn't known: nobody is signed in, or the sign-in comes from an app that didn't store it.
Future<DateTime?> readSessionSignedInAt(
  FlutterSecureStorage storage, {
  int? expectedGeneration,
}) async {
  final pair = _decodePair(await storage.read(key: _sessionPairKey));
  final seconds = pair?['signedInAt'];
  if (seconds is! int ||
      (expectedGeneration != null && pair?['generation'] != expectedGeneration)) {
    return null;
  }
  return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
}

class SessionTokenStore {
  SessionTokenStore({
    FlutterSecureStorage? storage,
    SharedPreferencesAsync? preferences,
  })  : _storage = storage ?? parentSecureStorage,
        _injectedPreferences = preferences;

  final FlutterSecureStorage _storage;
  final SharedPreferencesAsync? _injectedPreferences;
  SharedPreferencesAsync? _preferences;
  int _generation = 0;
  Future<void> _operations = Future<void>.value();
  void Function()? onTerminalSessionRefusal;

  SharedPreferencesAsync get _prefs =>
      _preferences ??= _injectedPreferences ?? _DurableGenerationPreferences();

  int get generation => _generation;

  bool isCurrent(int generation) => generation == _generation;

  Future<void> restore() => _serialized(() async {
        final saved = await _prefs.getInt(kSessionGenerationPreferenceKey) ?? 0;
        final pending =
            await _prefs.getInt(kSessionGenerationPendingPreferenceKey);
        if (saved < 0 ||
            (pending != null && (pending < 0 || pending != saved))) {
          throw StateError('session_generation_restore_failed');
        }
        if (saved > _generation) _generation = saved;
      });

  Future<void> restoreForStartup({
    required Future<void> Function() cleanup,
  }) =>
      _serialized(() async {
        final saved = await _prefs.getInt(kSessionGenerationPreferenceKey) ?? 0;
        final pending =
            await _prefs.getInt(kSessionGenerationPendingPreferenceKey);
        if (saved < 0 || (pending != null && pending < 0)) {
          throw StateError('session_generation_restore_failed');
        }
        if (pending != null && pending == saved + 1) {
          await _writePair(saved, null, null);
          final raw = await _storage.read(key: _sessionPairKey);
          final pair = _decodePair(raw);
          if (pair == null ||
              pair['generation'] != saved ||
              pair['access'] != null ||
              pair['refresh'] != null ||
              await _storage.read(key: 'jwt') != null ||
              await _storage.read(key: 'refresh') != null) {
            throw StateError('session_recovery_credential_cleanup_failed');
          }
          await cleanup();
          await _prefs.setInt(kSessionGenerationPreferenceKey, pending);
          if (await _prefs.getInt(kSessionGenerationPreferenceKey) != pending ||
              await _prefs.getInt(kSessionGenerationPendingPreferenceKey) !=
                  pending) {
            throw StateError('session_generation_commit_failed');
          }
          _generation = pending;
          return;
        }
        if (pending != null && pending != saved) {
          throw StateError('session_generation_restore_failed');
        }
        if (saved > _generation) _generation = saved;
      });

  Future<void> advanceGeneration() {
    final next = ++_generation;
    return _serialized(() async {
      await _prefs.setInt(kSessionGenerationPendingPreferenceKey, next);
      if (await _prefs.getInt(kSessionGenerationPendingPreferenceKey) != next) {
        throw StateError('session_generation_pending_write_failed');
      }
      await _prefs.setInt(kSessionGenerationPreferenceKey, next);
      if (await _prefs.getInt(kSessionGenerationPreferenceKey) != next ||
          await _prefs.getInt(kSessionGenerationPendingPreferenceKey) != next) {
        throw StateError('session_generation_commit_failed');
      }
    });
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final previous = _operations;
    final result =
        Future<void>.value().then((_) => previous).then((_) => operation());
    _operations = result.then((_) {}, onError: (_, __) {});
    return result;
  }

  Future<T> serialized<T>(Future<T> Function() operation) =>
      _serialized(operation);

  Future<bool> writePreferences(
    int generation,
    Future<void> Function() write,
  ) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        await write();
        return isCurrent(generation);
      });

  Future<Map<String, Object?>?> _readPair(int generation) async {
    final raw = await _storage.read(key: _sessionPairKey);
    if (raw != null) {
      final pair = _decodePair(raw);
      if (pair == null || pair.isEmpty || pair['generation'] != generation) {
        return null;
      }
      return pair;
    }
    if (generation != 0) return null;
    return {
      'access': await _storage.read(key: 'jwt'),
      'refresh': await _storage.read(key: 'refresh'),
    };
  }

  Future<void> _writePair(
    int generation,
    String? access,
    String? refresh, {
    bool spent = false,
    Object? signedInAt,
  }) async {
    await _storage.write(
      key: _sessionPairKey,
      value: jsonEncode({
        'generation': generation,
        'access': access,
        'refresh': refresh,
        if (spent) 'spent': true,
        if (signedInAt != null) 'signedInAt': signedInAt,
      }),
    );
    if (access == null) {
      await _storage.delete(key: 'jwt');
    } else {
      await _storage.write(key: 'jwt', value: access);
    }
    if (refresh == null) {
      await _storage.delete(key: 'refresh');
    } else {
      await _storage.write(key: 'refresh', value: refresh);
    }
  }

  Future<String?> readAccess(int generation) => _serialized(() async {
        if (!isCurrent(generation)) return null;
        final pair = await _readPair(generation);
        if (!isCurrent(generation)) return null;
        return pair?['access'] as String?;
      });

  Future<String?> readRefresh(int generation) => _serialized(() async {
        if (!isCurrent(generation)) return null;
        final pair = await _readPair(generation);
        if (!isCurrent(generation)) return null;
        return pair?['refresh'] as String?;
      });

  /// [signIn]: the parent just signed in on this phone, so [access] says when. Every other new pair belongs to
  /// the sign-in that is already here.
  Future<bool> writeSession(
    int generation,
    String access,
    String? refresh, {
    bool signIn = false,
  }) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        final current = await _readPair(generation);
        if (!isCurrent(generation)) return false;
        await _writePair(
          generation,
          access,
          refresh ?? current?['refresh'] as String?,
          signedInAt: signIn ? _issuedAt(access) : current?['signedInAt'],
        );
        return isCurrent(generation);
      });

  Future<bool> rebindPairToNextGeneration(int generation) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        final pair = await _readPair(generation);
        final access = pair?['access'];
        if (!isCurrent(generation) || access is! String || access.isEmpty) {
          return false;
        }
        await _writePair(
          generation + 1,
          access,
          pair?['refresh'] as String?,
          spent: pair?['spent'] == true,
          signedInAt: pair?['signedInAt'],
        );
        return isCurrent(generation);
      });

  /// osra#2088: takes the refresh token out of storage before an early renewal sends it, and leaves the sign-in
  /// itself in place. The server treats a token it sees twice as stolen and signs the whole account out, so a
  /// renewal that ends without an answer (no reply, app closed) must not leave the token behind to be sent
  /// again. Null when there is nothing to take, or [access] is no longer the stored sign-in.
  Future<String?> takeRefresh(int generation, String access) =>
      _serialized(() async {
        if (!isCurrent(generation)) return null;
        final pair = await _readPair(generation);
        final refresh = pair?['refresh'];
        if (!isCurrent(generation) ||
            pair?['access'] != access ||
            refresh is! String ||
            refresh.isEmpty) {
          return null;
        }
        await _writePair(generation, access, null, spent: true, signedInAt: pair?['signedInAt']);
        return refresh;
      });

  /// Ends [takeRefresh]: stores [newAccess] with [refresh], or puts the unused token back when [newAccess] is
  /// null. False when the parent signed out or the session was replaced meanwhile; nothing is written then.
  Future<bool> settleTakenRefresh(
    int generation,
    String access,
    String refresh, {
    String? newAccess,
  }) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        final pair = await _readPair(generation);
        if (!isCurrent(generation) ||
            pair?['access'] != access ||
            pair?['spent'] != true) {
          return false;
        }
        await _writePair(generation, newAccess ?? access, refresh, signedInAt: pair?['signedInAt']);
        return isCurrent(generation);
      });

  /// Signs this phone out when its sign-in was refused and its refresh token went out without an answer: there
  /// is nothing left to renew with, and sending the token again is not an option.
  Future<bool> endSpentSession(int generation) async {
    final cleared = await _serialized(() async {
      if (!isCurrent(generation)) return false;
      final pair = await _readPair(generation);
      if (!isCurrent(generation) || pair?['spent'] != true) return false;
      await _writePair(generation, null, null);
      return isCurrent(generation);
    });
    if (cleared) onTerminalSessionRefusal?.call();
    return cleared;
  }

  Future<bool> clear(int generation) => _serialized(() async {
        if (!isCurrent(generation)) return false;
        await _writePair(generation, null, null);
        return isCurrent(generation);
      });

  Future<bool> completeRefresh(
    int generation,
    String expectedRefresh,
    String access,
    String? refresh,
  ) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        final current = await _readPair(generation);
        if (!isCurrent(generation) || current?['refresh'] != expectedRefresh) {
          return false;
        }
        await _writePair(
          generation,
          access,
          refresh ?? expectedRefresh,
          signedInAt: current?['signedInAt'],
        );
        return isCurrent(generation);
      });

  Future<bool> failRefresh(int generation, String expectedRefresh) async {
    final cleared = await _serialized(() async {
      if (!isCurrent(generation)) return false;
      final current = await _readPair(generation);
      if (!isCurrent(generation) || current?['refresh'] != expectedRefresh) {
        return false;
      }
      await _writePair(generation, null, null);
      return isCurrent(generation);
    });
    if (cleared) onTerminalSessionRefusal?.call();
    return cleared;
  }
}
