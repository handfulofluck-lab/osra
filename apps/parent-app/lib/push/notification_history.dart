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

  Future<Set<String>> read(Set<String> candidates) async {
    if (candidates.isEmpty) return {};
    final prefs = await SharedPreferences.getInstance();
    // Earlier installs kept plain IDs and packed delivery sequences together.
    final legacy = prefs.getStringList(_legacyKey) ?? const <String>[];
    final stored = await _entries.getKeys(
      allowList: {for (final key in candidates) '$_entryPrefix$key'},
    );
    return {
      ...legacy,
      for (final key in stored) key.substring(_entryPrefix.length),
    };
  }

  Future<void> record(Set<String> keys) async {
    if (keys.isEmpty) return;
    final prefs = _entries;
    for (final key in keys) {
      await prefs.setBool('$_entryPrefix$key', true);
    }
  }
}
