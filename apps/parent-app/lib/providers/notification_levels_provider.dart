import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/permission_errors.dart' show logParentError;
import 'auth_provider.dart';

/// Settings > Notifications: how this parent's phone tells them about each alert category.
///
/// Mirrors `services/api/src/lib/notificationLevels.ts`. The server is the source of truth (it decides what
/// iOS shows, because the iOS banner comes from the push itself); the app keeps a copy in shared preferences
/// under [kNotificationLevelsKey] so the Android background wake, which builds the notification locally, can
/// apply the same choice without a second request.
enum NotificationLevel {
  /// Lock screen, banner and sound (today's behaviour, the default).
  alert,

  /// No sound and no banner; the notification waits in the notification list.
  quiet,

  /// No notification. The alert is still listed in Alerts and counted in the badge.
  appOnly;

  String get wire => switch (this) {
        NotificationLevel.alert => 'alert',
        NotificationLevel.quiet => 'quiet',
        NotificationLevel.appOnly => 'app_only',
      };

  /// Anything unreadable is [alert]: the safe direction is "tell the parent".
  static NotificationLevel fromWire(Object? value) => switch (value) {
        'quiet' => NotificationLevel.quiet,
        'app_only' => NotificationLevel.appOnly,
        _ => NotificationLevel.alert,
      };
}

/// Shared-preferences key of the cached `{category: level}` map (only non-default entries).
const kNotificationLevelsKey = 'notify.levels';

/// Always "alert", whatever is stored: an SOS or a removed protection must always wake the parent.
const kLockedNotificationCategories = {'sos', 'tamper'};

/// The rows the screen shows when the server has not answered yet, in the server's order.
const kNotificationCategories = [
  'sos',
  'tamper',
  'self_harm',
  'grooming',
  'cyberbullying',
  'ai_concern',
  'social_concern',
  'gaming_chat',
  'unknown_contact',
  'web_threat',
  'app_blocked',
  'install_request',
  'vpn_detected',
  'screen_time_exceeded',
  'geofence',
  'device_restarted',
  'child_deleted',
];

/// Categories where turning notifications off asks first, because a missed one can matter most.
const kConfirmOffCategories = {'self_harm', 'grooming', 'cyberbullying', 'ai_concern', 'unknown_contact'};

/// The level for [category] in [levels]; locked categories are always [NotificationLevel.alert].
NotificationLevel notificationLevelFor(Map<String, NotificationLevel> levels, String category) {
  if (kLockedNotificationCategories.contains(category)) return NotificationLevel.alert;
  return levels[category] ?? NotificationLevel.alert;
}

/// Parses the cached JSON. A broken cache reads as "everything alert", never as silence.
Map<String, NotificationLevel> decodeNotificationLevels(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const {};
    return {
      for (final e in decoded.entries)
        if (e.key is String) e.key as String: NotificationLevel.fromWire(e.value),
    };
  } catch (_) {
    return const {};
  }
}

String encodeNotificationLevels(Map<String, NotificationLevel> levels) => jsonEncode({
      for (final e in levels.entries)
        if (e.value != NotificationLevel.alert && !kLockedNotificationCategories.contains(e.key)) e.key: e.value.wire,
    });

/// Reads the cached levels from shared preferences (the background isolate's path).
Future<Map<String, NotificationLevel>> readCachedNotificationLevels() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    try {
      await prefs.reload();
    } catch (_) {}
    return decodeNotificationLevels(prefs.getString(kNotificationLevelsKey));
  } catch (_) {
    return const {};
  }
}

@immutable
class NotificationLevelsState {
  final List<String> categories;
  final Map<String, NotificationLevel> levels;
  final bool loading;
  final bool loadFailed;

  const NotificationLevelsState({
    this.categories = kNotificationCategories,
    this.levels = const {},
    this.loading = true,
    this.loadFailed = false,
  });

  NotificationLevel levelOf(String category) => notificationLevelFor(levels, category);

  bool isLocked(String category) => kLockedNotificationCategories.contains(category);

  /// True when the parent changed anything from the default.
  bool get isCustom => categories.any((c) => levelOf(c) != NotificationLevel.alert);

  NotificationLevelsState copyWith({
    List<String>? categories,
    Map<String, NotificationLevel>? levels,
    bool? loading,
    bool? loadFailed,
  }) =>
      NotificationLevelsState(
        categories: categories ?? this.categories,
        levels: levels ?? this.levels,
        loading: loading ?? this.loading,
        loadFailed: loadFailed ?? this.loadFailed,
      );
}

/// Seams for the server and the cache, so the notifier is testable without a network or a platform channel.
abstract class NotificationLevelsApi {
  Future<({List<String> categories, Map<String, NotificationLevel> levels})> fetch();
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level);
}

class HttpNotificationLevelsApi implements NotificationLevelsApi {
  HttpNotificationLevelsApi(this._ref);
  final Ref _ref;

  static ({List<String> categories, Map<String, NotificationLevel> levels}) _parse(Object? data) {
    final map = data is Map ? data : const {};
    final rawCategories = map['categories'];
    final categories = rawCategories is List
        ? rawCategories.whereType<String>().toList(growable: false)
        : kNotificationCategories;
    final rawLevels = map['levels'];
    final levels = <String, NotificationLevel>{
      if (rawLevels is Map)
        for (final e in rawLevels.entries)
          if (e.key is String) e.key as String: NotificationLevel.fromWire(e.value),
    };
    return (categories: categories.isEmpty ? kNotificationCategories : categories, levels: levels);
  }

  @override
  Future<({List<String> categories, Map<String, NotificationLevel> levels})> fetch() async {
    final res = await _ref.read(apiClientProvider).raw.get('/v1/me/notification-levels');
    return _parse(res.data);
  }

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async {
    final res = await _ref.read(apiClientProvider).raw.put('/v1/me/notification-levels', data: {
      'levels': {category: level.wire},
    });
    return _parse(res.data).levels;
  }
}

final notificationLevelsApiProvider = Provider<NotificationLevelsApi>((ref) => HttpNotificationLevelsApi(ref));

/// Writes the cache the background wake reads. A seam so tests do not need shared preferences.
typedef NotificationLevelsCacheWriter = Future<void> Function(Map<String, NotificationLevel> levels);

Future<void> writeCachedNotificationLevels(Map<String, NotificationLevel> levels) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kNotificationLevelsKey, encodeNotificationLevels(levels));
  } catch (_) {
    // Best effort: the server still applies the choice for iOS, and the next load rewrites the cache.
  }
}

final notificationLevelsCacheWriterProvider = Provider<NotificationLevelsCacheWriter>((ref) => (levels) async {
      await writeCachedNotificationLevels(levels);
      ref.read(notificationLevelsCacheRevisionProvider.notifier).state++;
    });

final notificationLevelsProvider =
    StateNotifierProvider.autoDispose<NotificationLevelsNotifier, NotificationLevelsState>((ref) {
  final notifier = NotificationLevelsNotifier(
    api: ref.watch(notificationLevelsApiProvider),
    writeCache: ref.watch(notificationLevelsCacheWriterProvider),
  );
  notifier.load();
  return notifier;
});

class NotificationLevelsNotifier extends StateNotifier<NotificationLevelsState> {
  NotificationLevelsNotifier({required this.api, required this.writeCache}) : super(const NotificationLevelsState());

  final NotificationLevelsApi api;
  final NotificationLevelsCacheWriter writeCache;

  Future<void> load() async {
    state = state.copyWith(loading: true, loadFailed: false);
    try {
      final result = await api.fetch();
      if (!mounted) return;
      state = state.copyWith(categories: result.categories, levels: result.levels, loading: false);
      await writeCache(result.levels);
    } catch (e) {
      logParentError(e);
      if (!mounted) return;
      state = state.copyWith(loading: false, loadFailed: true);
    }
  }

  /// Optimistic: the row changes at once, and goes back if the server refuses. Returns false on failure so
  /// the screen can say so.
  Future<bool> setLevel(String category, NotificationLevel level) async {
    if (state.isLocked(category)) return false;
    final previous = state.levels;
    state = state.copyWith(levels: {...previous, category: level});
    try {
      final saved = await api.save(category, level);
      if (!mounted) return true;
      state = state.copyWith(levels: saved);
      await writeCache(saved);
      return true;
    } catch (e) {
      logParentError(e);
      if (mounted) state = state.copyWith(levels: previous);
      return false;
    }
  }
}

/// Whether this phone's cached copy holds any non-default level (the Settings row's "All on" / "Custom").
/// Re-read whenever the Notifications screen saves, through [notificationLevelsProvider]'s cache writes.
final notificationLevelsCustomProvider = FutureProvider.autoDispose<bool>((ref) async {
  ref.watch(notificationLevelsCacheRevisionProvider);
  final cached = await readCachedNotificationLevels();
  return kNotificationCategories.any((c) => notificationLevelFor(cached, c) != NotificationLevel.alert);
});

/// Bumped after every cache write so [notificationLevelsCustomProvider] re-reads.
final notificationLevelsCacheRevisionProvider = StateProvider<int>((ref) => 0);
