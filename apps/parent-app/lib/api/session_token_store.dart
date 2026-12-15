import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
    };
  } catch (_) {
    return const {};
  }
}

Future<String?> readSessionAccessToken(
  FlutterSecureStorage storage, {
  int? expectedGeneration,
}) async {
  try {
    final raw = await storage.read(key: _sessionPairKey);
    if (raw != null) {
      final pair = _decodePair(raw);
      if (pair == null ||
          pair.isEmpty ||
          (expectedGeneration != null &&
              pair['generation'] != expectedGeneration)) {
        return null;
      }
      return pair['access'] as String?;
    }
    if (expectedGeneration != null && expectedGeneration != 0) return null;
    return await storage.read(key: 'jwt');
  } catch (_) {
    return null;
  }
}

class SessionTokenStore {
  SessionTokenStore({
    FlutterSecureStorage? storage,
    SharedPreferencesAsync? preferences,
  })  : _storage = storage ?? const FlutterSecureStorage(),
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
    String? refresh,
  ) async {
    await _storage.write(
      key: _sessionPairKey,
      value: jsonEncode({
        'generation': generation,
        'access': access,
        'refresh': refresh,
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

  Future<bool> writeSession(
    int generation,
    String access,
    String? refresh,
  ) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        final current = await _readPair(generation);
        if (!isCurrent(generation)) return false;
        await _writePair(
          generation,
          access,
          refresh ?? current?['refresh'] as String?,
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
        );
        return isCurrent(generation);
      });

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
