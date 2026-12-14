import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class SessionTokenStore {
  SessionTokenStore({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  int _generation = 0;
  Future<void> _operations = Future<void>.value();

  int get generation => _generation;

  bool isCurrent(int generation) => generation == _generation;

  void advanceGeneration() {
    _generation++;
  }

  Future<T> _serialized<T>(Future<T> Function() operation) {
    final result = _operations.then((_) => operation());
    _operations = result.then((_) {}, onError: (_, __) {});
    return result;
  }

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

  Future<bool> failRefresh(int generation, String expectedRefresh) =>
      _serialized(() async {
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
}
