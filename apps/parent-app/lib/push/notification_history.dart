import 'package:shared_preferences/shared_preferences.dart';

import '../api/models.dart';
import '../api/session_token_store.dart';
import 'alert_notification.dart';

Future<int?> readNotificationSessionGeneration({
  Future<int?> Function()? readCommitted,
}) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final committed = readCommitted == null
        ? prefs.getInt(kSessionGenerationPreferenceKey) ?? 0
        : await readCommitted() ?? 0;
    final pending = prefs.getInt(kSessionGenerationPendingPreferenceKey);
    if (committed < 0 ||
        (pending != null && (pending < 0 || pending != committed))) {
      return null;
    }
    return committed;
  } catch (_) {
    return null;
  }
}

/// Device-local presentation history shared by the two push presenters.
/// Each entry is written separately so overlapping wakes cannot overwrite
/// each other's history. A still-unread alert can outlive many later alerts.
class NotificationHistory {
  NotificationHistory({SharedPreferencesAsync? storage, int? generation})
      : _storage = storage,
        _generation = generation;

  final SharedPreferencesAsync? _storage;
  final int? _generation;
  late final SharedPreferencesAsync _defaultEntries = _createDefaultEntries();
  SharedPreferencesAsync get _entries => _storage ?? _defaultEntries;

  static SharedPreferencesAsync _createDefaultEntries() {
    try {
      return SharedPreferencesAsync();
    } on StateError {
      return _LegacyNotificationEntries();
    }
  }

  static const _legacyKey = 'push.shownAlertIds';
  static const _entryPrefix = 'push.presented.';

  static String _generationPrefix(int generation) =>
      generation == 0 ? _entryPrefix : '${_entryPrefix}g$generation.';

  Future<int?> _readGeneration() async {
    final boundGeneration = _generation;
    if (boundGeneration != null) return boundGeneration;
    return readNotificationSessionGeneration();
  }

  // Keep well beyond the original 50 deliveries. A very old unread item can
  // reappear after eviction, which is safer than dropping a new notification.
  static const _maxEntries = 512;

  Future<Set<String>> read(Set<String> candidates) async {
    if (candidates.isEmpty) return {};
    final generation = await _readGeneration();
    if (generation == null) return {};
    final entryPrefix = _generationPrefix(generation);
    final shown = <String>{};
    if (generation == 0) {
      try {
        final prefs = await SharedPreferences.getInstance();
        // Older versions kept plain IDs and packed delivery sequences together.
        shown.addAll(prefs.getStringList(_legacyKey) ?? const <String>[]);
      } catch (_) {
        // A corrupt legacy value must not prevent reading current history.
      }
    }
    try {
      final stored = await _entries.getAll(
        allowList: {for (final key in candidates) '$entryPrefix$key'},
      );
      for (final entry in stored.entries) {
        final key = entry.key;
        if (key.startsWith(entryPrefix) &&
            _presentationTime(entry.value) >= 0) {
          shown.add(key.substring(entryPrefix.length));
        }
      }
    } catch (_) {
      // Prefer a repeat to missing an alert if history cannot be read.
    }
    return shown;
  }

  Future<void> record(Set<String> keys) async {
    if (keys.isEmpty) return;
    final generation = await _readGeneration();
    if (generation == null) {
      throw StateError('notification_history_generation_unavailable');
    }
    final entryPrefix = _generationPrefix(generation);
    final prefs = _entries;
    final presentedAt = DateTime.now().microsecondsSinceEpoch;
    for (final key in keys) {
      await prefs.setInt('$entryPrefix$key', presentedAt);
    }

    final historyKeys = (await prefs.getKeys())
        .where((key) => key.startsWith(_entryPrefix))
        .toSet();
    if (historyKeys.length <= _maxEntries) return;
    final stored = await prefs.getAll(allowList: historyKeys);
    final oldestFirst = historyKeys.toList()
      ..sort((left, right) {
        final byTime = _presentationTime(stored[left])
            .compareTo(_presentationTime(stored[right]));
        return byTime == 0 ? left.compareTo(right) : byTime;
      });
    final overflow = oldestFirst.length - _maxEntries;
    await prefs.clear(allowList: oldestFirst.take(overflow).toSet());
  }

  /// Remembers alerts the parent has seen in the open app. Best effort: a failure means one repeat.
  Future<void> recordSeenInApp(Iterable<Alert> alerts, {DateTime? now}) async {
    try {
      final keys = seenInAppKeys(alerts, now: now);
      if (keys.isEmpty) return;
      await record(keys.difference(await read(keys)));
    } catch (_) {}
  }

  Future<bool> hasAnyStoredState() async {
    try {
      final legacy = await SharedPreferences.getInstance();
      if (legacy.containsKey(_legacyKey) ||
          legacy.getKeys().any((key) => key.startsWith(_entryPrefix))) {
        return true;
      }
    } catch (_) {
      return true;
    }
    try {
      final keys = await _entries.getKeys();
      return keys.any((key) => key.startsWith(_entryPrefix));
    } catch (_) {
      return true;
    }
  }

  Future<void> clear() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_legacyKey);
    } catch (_) {}
    try {
      final prefs = _entries;
      final keys = (await prefs.getKeys())
          .where((key) => key.startsWith(_entryPrefix))
          .toSet();
      if (keys.isNotEmpty) await prefs.clear(allowList: keys);
    } catch (_) {}
  }

  Future<void> clearAndVerify({bool Function()? isCurrent}) async {
    bool current() => isCurrent?.call() ?? true;
    final legacy = await SharedPreferences.getInstance();
    if (!current()) return;
    if (legacy.containsKey(_legacyKey)) {
      if (!current()) return;
      final removed = await legacy.remove(_legacyKey);
      if (!current()) return;
      if (!removed) throw StateError('session_cleanup_failed');
    }
    final prefs = _entries;
    final keys = (await prefs.getKeys())
        .where((key) => key.startsWith(_entryPrefix))
        .toSet();
    if (!current()) return;
    if (keys.isNotEmpty) {
      if (prefs is _LegacyNotificationEntries) {
        await prefs.clearWithLiveness(keys, current);
      } else {
        if (!current()) return;
        await prefs.clear(allowList: keys);
      }
      if (!current()) return;
    }

    await legacy.reload();
    if (!current()) return;
    if (legacy.containsKey(_legacyKey)) {
      throw StateError('session_cleanup_failed');
    }
    final remaining =
        (await prefs.getKeys()).where((key) => key.startsWith(_entryPrefix));
    if (!current()) return;
    if (remaining.isNotEmpty) throw StateError('session_cleanup_failed');
  }

  // Earlier per-delivery records used a boolean and have no timestamp.
  static int _presentationTime(Object? value) => switch (value) {
        true => 0,
        final int time when time > 0 => time,
        _ => -1,
      };
}

class _LegacyNotificationEntries implements SharedPreferencesAsync {
  @override
  Future<Set<String>> getKeys({Set<String>? allowList}) async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();
    return allowList == null ? keys : keys.intersection(allowList);
  }

  @override
  Future<Map<String, Object?>> getAll({Set<String>? allowList}) async {
    final prefs = await SharedPreferences.getInstance();
    return {
      for (final key in await getKeys(allowList: allowList))
        key: prefs.get(key),
    };
  }

  @override
  Future<void> setBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool(key, value)) {
      throw StateError('notification_history_write_failed');
    }
  }

  @override
  Future<void> setInt(String key, int value) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setInt(key, value)) {
      throw StateError('notification_history_write_failed');
    }
  }

  @override
  Future<void> clear({Set<String>? allowList}) async {
    final prefs = await SharedPreferences.getInstance();
    for (final key in allowList ?? prefs.getKeys()) {
      if (!await prefs.remove(key)) {
        throw StateError('notification_history_cleanup_failed');
      }
    }
  }

  Future<void> clearWithLiveness(
    Set<String> keys,
    bool Function() isCurrent,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    if (!isCurrent()) return;
    for (final key in keys) {
      if (!isCurrent()) return;
      final removed = await prefs.remove(key);
      if (!isCurrent()) return;
      if (!removed) {
        throw StateError('notification_history_cleanup_failed');
      }
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
