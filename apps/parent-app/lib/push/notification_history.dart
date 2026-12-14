import 'package:shared_preferences/shared_preferences.dart';

/// Device-local presentation history shared by the two push presenters.
/// Each entry is written separately so overlapping wakes cannot overwrite
/// each other's history. A still-unread alert can outlive many later alerts.
class NotificationHistory {
  NotificationHistory({SharedPreferencesAsync? storage}) : _storage = storage;

  final SharedPreferencesAsync? _storage;
  SharedPreferencesAsync get _entries => _storage ?? SharedPreferencesAsync();

  static const _legacyKey = 'push.shownAlertIds';
  static const _entryPrefix = 'push.presented.';
  // Keep well beyond the original 50 deliveries. A very old unread item can
  // reappear after eviction, which is safer than dropping a new notification.
  static const _maxEntries = 512;

  Future<Set<String>> read(Set<String> candidates) async {
    if (candidates.isEmpty) return {};
    final shown = <String>{};
    try {
      final prefs = await SharedPreferences.getInstance();
      // Older versions kept plain IDs and packed delivery sequences together.
      shown.addAll(prefs.getStringList(_legacyKey) ?? const <String>[]);
    } catch (_) {
      // A corrupt legacy value must not prevent reading current history.
    }
    try {
      final stored = await _entries.getAll(
        allowList: {for (final key in candidates) '$_entryPrefix$key'},
      );
      for (final entry in stored.entries) {
        final key = entry.key;
        if (key.startsWith(_entryPrefix) &&
            _presentationTime(entry.value) >= 0) {
          shown.add(key.substring(_entryPrefix.length));
        }
      }
    } catch (_) {
      // Prefer a repeat to missing an alert if history cannot be read.
    }
    return shown;
  }

  Future<void> record(Set<String> keys) async {
    if (keys.isEmpty) return;
    final prefs = _entries;
    final presentedAt = DateTime.now().microsecondsSinceEpoch;
    for (final key in keys) {
      await prefs.setInt('$_entryPrefix$key', presentedAt);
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

  // Earlier per-delivery records used a boolean and have no timestamp.
  static int _presentationTime(Object? value) => switch (value) {
        true => 0,
        final int time when time > 0 => time,
        _ => -1,
      };
}
