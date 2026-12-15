import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kSessionGenerationPreferenceKey = 'parent_session_generation_v1';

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
      _preferences ??= _injectedPreferences ?? SharedPreferencesAsync();

  int get generation => _generation;

  bool isCurrent(int generation) => generation == _generation;

  Future<void> restore() async {
    try {
      final saved = await _prefs.getInt(kSessionGenerationPreferenceKey);
      if (saved != null && saved > _generation) _generation = saved;
    } catch (_) {}
  }

  void advanceGeneration() {
    _generation++;
    try {
      unawaited(_prefs
          .setInt(kSessionGenerationPreferenceKey, _generation)
          .catchError((_) {}));
    } catch (_) {}
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final previous = _operations;
    final result = Future<void>.value()
        .then((_) => previous)
        .then((_) => operation());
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

  Future<String?> readAccess(int generation) => _serialized(() async {
        if (!isCurrent(generation)) return null;
        final token = await _storage.read(key: 'jwt');
        return isCurrent(generation) ? token : null;
      });

  Future<String?> readRefresh(int generation) => _serialized(() async {
        if (!isCurrent(generation)) return null;
        final token = await _storage.read(key: 'refresh');
        return isCurrent(generation) ? token : null;
      });

  Future<bool> writeSession(
    int generation,
    String access,
    String? refresh,
  ) =>
      _serialized(() async {
        if (!isCurrent(generation)) return false;
        await _storage.write(key: 'jwt', value: access);
        if (!isCurrent(generation)) return false;
        if (refresh != null) {
          await _storage.write(key: 'refresh', value: refresh);
        }
        return isCurrent(generation);
      });

  Future<bool> clear(int generation) => _serialized(() async {
        if (!isCurrent(generation)) return false;
        await _storage.delete(key: 'jwt');
        if (!isCurrent(generation)) return false;
        await _storage.delete(key: 'refresh');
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
        final currentRefresh = await _storage.read(key: 'refresh');
        if (!isCurrent(generation) || currentRefresh != expectedRefresh) {
          return false;
        }
        await _storage.write(key: 'jwt', value: access);
        if (!isCurrent(generation)) return false;
        if (refresh != null) {
          await _storage.write(key: 'refresh', value: refresh);
        }
        return isCurrent(generation);
      });

  Future<bool> failRefresh(int generation, String expectedRefresh) async {
    final cleared = await _serialized(() async {
      if (!isCurrent(generation)) return false;
      final currentRefresh = await _storage.read(key: 'refresh');
      if (!isCurrent(generation) || currentRefresh != expectedRefresh) {
        return false;
      }
      await _storage.delete(key: 'jwt');
      if (!isCurrent(generation)) return false;
      await _storage.delete(key: 'refresh');
      return isCurrent(generation);
    });
    if (cleared) onTerminalSessionRefusal?.call();
    return cleared;
  }
}
