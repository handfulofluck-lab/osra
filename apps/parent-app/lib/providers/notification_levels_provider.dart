import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/permission_errors.dart' show logParentError;
import '../api/session_token_store.dart';
import '../core/session_scope.dart';
import 'auth_provider.dart';

/// Settings > Notifications: how this parent's phone tells them about each alert category.
///
/// Mirrors `services/api/src/lib/notificationLevels.ts`. The server is the source of truth: it decides what
/// iOS shows (the iOS banner comes from the push itself), and the Android background wake reads the levels
/// from the server on every wake (`background_push.dart`). The copy in shared preferences under
/// [kNotificationLevelsKey] only feeds the Settings row's "All on / Custom" value; it never silences anything,
/// and sign-out removes it.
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

/// Always "alert", whatever is stored: an SOS, a removed protection or a PIN reset (#1108) must always wake the parent.
const kLockedNotificationCategories = {'sos', 'tamper', 'device_pin_reset'};

/// The rows the screen shows when the server has not answered yet, in the server's order
/// (`services/api/src/lib/notificationLevels.ts`).
const kNotificationCategories = [
  'sos',
  'tamper',
  'self_harm',
  'helpline_visit',
  'grooming',
  'cyberbullying',
  'ai_concern',
  'social_concern',
  'gaming_chat',
  'unknown_contact',
  'web_threat',
  'suggestive_site',
  'app_blocked',
  'install_request',
  'app_first_used',
  'update_declined',
  'vpn_detected',
  'screen_time_exceeded',
  'geofence',
  'device_restarted',
  'child_deleted',
];

/// Server-gated categories that `PUT /v1/me/notification-levels` rejects with HTTP 400 when disabled
/// server-side (`services/api/src/routes/me.ts:65-69,154-156`). Kept in [kNotificationCategories]
/// for cached Settings summary detection, but omitted from [kFallbackVisibleNotificationCategories]
/// when a server response omits or empties `categories`.
const kConditionalNotificationCategories = {'suggestive_site'};

/// Conservative fallback list used by [parseNotificationLevels] when the server response has missing
/// or empty `categories`, so the screen never renders a control the server rejects with HTTP 400.
final kFallbackVisibleNotificationCategories = List<String>.unmodifiable(
  kNotificationCategories.where((c) => !kConditionalNotificationCategories.contains(c)),
);

/// Categories where turning notifications off, or making them silent, asks first, because a missed one can
/// matter most. Chat alerts are here because grooming often first shows up there (Fable review).
const kConfirmOffCategories = {
  'self_harm',
  'grooming',
  'cyberbullying',
  'ai_concern',
  'unknown_contact',
  'social_concern',
  'gaming_chat',
};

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

/// Removes the cached copy (sign-out), so the next parent on a shared phone starts from the defaults.
Future<void> clearCachedNotificationLevels() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(kNotificationLevelsKey);
  } catch (_) {}
}

/// What one `GET /v1/me/notification-levels` answers.
typedef NotificationLevelsSnapshot = ({
  List<String> categories,
  Map<String, NotificationLevel> levels,
  bool familyPushMuted,
  bool receivesAlerts,
});

@immutable
class NotificationLevelsState {
  final List<String> categories;
  final Map<String, NotificationLevel> levels;
  final bool loading;
  final bool loadFailed;

  /// The family-wide digest push switch is off: routine alerts reach nobody's phone.
  final bool familyPushMuted;

  /// False for a guardian without the `alerts` permission: no alert is ever pushed to them.
  final bool receivesAlerts;

  const NotificationLevelsState({
    this.categories = kNotificationCategories,
    this.levels = const {},
    this.loading = true,
    this.loadFailed = false,
    this.familyPushMuted = false,
    this.receivesAlerts = true,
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
    bool? familyPushMuted,
    bool? receivesAlerts,
  }) =>
      NotificationLevelsState(
        categories: categories ?? this.categories,
        levels: levels ?? this.levels,
        loading: loading ?? this.loading,
        loadFailed: loadFailed ?? this.loadFailed,
        familyPushMuted: familyPushMuted ?? this.familyPushMuted,
        receivesAlerts: receivesAlerts ?? this.receivesAlerts,
      );
}

/// Seams for the server and the cache, so the notifier is testable without a network or a platform channel.
abstract class NotificationLevelsApi {
  Future<NotificationLevelsSnapshot> fetch();
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level);
}

class HttpNotificationLevelsApi implements NotificationLevelsApi {
  HttpNotificationLevelsApi(this._ref);
  final Ref _ref;

  @override
  Future<NotificationLevelsSnapshot> fetch() async {
    final res = await _ref.read(apiClientProvider).raw.get('/v1/me/notification-levels');
    return parseNotificationLevels(res.data);
  }

  @override
  Future<Map<String, NotificationLevel>> save(String category, NotificationLevel level) async {
    final res = await _ref.read(apiClientProvider).raw.put('/v1/me/notification-levels', data: {
      'levels': {category: level.wire},
    });
    return parseNotificationLevels(res.data).levels;
  }
}

/// Parses a `GET`/`PUT /v1/me/notification-levels` answer. Also used by the background wake.
///
/// An explicit non-empty server `categories` list is authoritative (showing 20 rows when
/// `suggestive_site` is disabled server-side, or 21 rows when enabled). When `categories` is
/// missing or empty, falls back conservatively to [kFallbackVisibleNotificationCategories] so the
/// screen never displays a server-gated control that `PUT` would reject with HTTP 400.
NotificationLevelsSnapshot parseNotificationLevels(Object? data) {
  final map = data is Map ? data : const {};
  final rawCategories = map['categories'];
  final explicitCategories =
      rawCategories is List ? rawCategories.whereType<String>().toList(growable: false) : const <String>[];
  final rawLevels = map['levels'];
  final levels = <String, NotificationLevel>{
    if (rawLevels is Map)
      for (final e in rawLevels.entries)
        if (e.key is String) e.key as String: NotificationLevel.fromWire(e.value),
  };
  return (
    categories: explicitCategories.isEmpty ? kFallbackVisibleNotificationCategories : explicitCategories,
    levels: levels,
    familyPushMuted: map['familyPushMuted'] == true,
    receivesAlerts: map['receivesAlerts'] != false,
  );
}

/// What the Android wake needs from `GET /v1/me/notification-levels`: the levels, and per category the time it
/// was last turned back on from "in the app only". An alert created before that time was decided "in the app
/// only" and stays that way through the catch-up (Codex review, #1512).
@immutable
class WakeNotificationLevels {
  const WakeNotificationLevels(this.levels, {this.onSince = const {}});
  final Map<String, NotificationLevel> levels;
  final Map<String, DateTime> onSince;

  static const none = WakeNotificationLevels({});

  /// True when [category]'s alert from [createdAt] was due "in the app only" when it was made: the category
  /// was turned back on after it. An unknown time is not suppressed (a wake that cannot tell, notifies).
  /// SOS and tamper are never suppressed, whatever stamp reaches the client (Codex review, #1512).
  bool decidedInAppOnly(String category, DateTime? createdAt) {
    if (kLockedNotificationCategories.contains(category)) return false;
    final since = onSince[category];
    return since != null && createdAt != null && createdAt.isBefore(since);
  }
}

WakeNotificationLevels parseWakeNotificationLevels(Object? data) {
  final map = data is Map ? data : const {};
  final rawOnSince = map['onSince'];
  final onSince = <String, DateTime>{
    if (rawOnSince is Map)
      for (final e in rawOnSince.entries)
        if (e.key is String && e.value is String && DateTime.tryParse(e.value as String) != null)
          e.key as String: DateTime.parse(e.value as String),
  };
  return WakeNotificationLevels(parseNotificationLevels(data).levels, onSince: onSince);
}

final notificationLevelsApiProvider = Provider<NotificationLevelsApi>((ref) => HttpNotificationLevelsApi(ref));

/// Writes the cached copy (Settings row value only). A seam so tests do not need shared preferences.
typedef NotificationLevelsCacheWriter = Future<void> Function(Map<String, NotificationLevel> levels);

Future<void> writeCachedNotificationLevels(Map<String, NotificationLevel> levels) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(kNotificationLevelsKey, encodeNotificationLevels(levels));
  } catch (_) {
    // Best effort: the server still applies the choice for iOS, and the next load rewrites the cache.
  }
}

final notificationLevelsCacheWriterProvider = Provider<NotificationLevelsCacheWriter>((ref) {
  final store = ref.watch(sessionScopeControllerProvider).tokenStore;
  final generation = store.generation;
  return (levels) async {
    final written = await store.writePreferences(
      generation,
      () => writeCachedNotificationLevels(levels),
    );
    if (written) ref.read(notificationLevelsCacheRevisionProvider.notifier).state++;
  };
});

final notificationLevelsProvider =
    StateNotifierProvider.autoDispose<NotificationLevelsNotifier, NotificationLevelsState>((ref) {
  final notifier = NotificationLevelsNotifier(
    api: ref.watch(notificationLevelsApiProvider),
    writeCache: ref.watch(notificationLevelsCacheWriterProvider),
    tokenStore: ref.watch(sessionScopeControllerProvider).tokenStore,
  );
  notifier.load();
  return notifier;
});

class NotificationLevelsNotifier extends StateNotifier<NotificationLevelsState> {
  NotificationLevelsNotifier({
    required this.api,
    required this.writeCache,
    SessionTokenStore? tokenStore,
  })  : _tokenStore = tokenStore,
        _ownerGeneration = tokenStore?.generation,
        super(const NotificationLevelsState());

  final NotificationLevelsApi api;
  final NotificationLevelsCacheWriter writeCache;
  final SessionTokenStore? _tokenStore;
  final int? _ownerGeneration;

  Future<void> load() async {
    state = state.copyWith(loading: true, loadFailed: false);
    final generation = _ownerGeneration;
    try {
      final result = await api.fetch();
      if (generation != null && !_tokenStore!.isCurrent(generation)) return;
      _confirmed = result.levels;
      await writeCache(result.levels);
      if (!mounted) return;
      state = state.copyWith(
        categories: result.categories,
        levels: result.levels,
        loading: false,
        familyPushMuted: result.familyPushMuted,
        receivesAlerts: result.receivesAlerts,
      );
    } catch (e) {
      logParentError(e);
      if (!mounted) return;
      state = state.copyWith(loading: false, loadFailed: true);
    }
  }

  /// Saves run one at a time, in the order the parent tapped (Codex review on #1512: two overlapping saves
  /// whose answers arrived in reverse order let the older answer reset the newer row).
  Future<void> _saveQueue = Future<void>.value();

  /// Optimistic changes whose save has not finished yet, newest per category. A server answer is applied
  /// under these, so a row the parent changed after the request was sent never flickers back.
  final Map<String, ({int seq, NotificationLevel level})> _pending = {};
  int _seq = 0;

  /// The last map the server confirmed (load or a successful save). A rejected save restores from this,
  /// never from the value on screen at tap time (Codex review on #1512: two rejected taps on one row left
  /// it at the first tap's value).
  Map<String, NotificationLevel> _confirmed = const {};

  Map<String, NotificationLevel> _withPending(Map<String, NotificationLevel> saved) =>
      {...saved, for (final e in _pending.entries) e.key: e.value.level};

  /// Optimistic: the row changes at once, and goes back if the server refuses. Returns false on failure so
  /// the screen can say so.
  Future<bool> setLevel(String category, NotificationLevel level) {
    if (state.isLocked(category)) return Future.value(false);
    final generation = _ownerGeneration;
    final seq = ++_seq;
    _pending[category] = (seq: seq, level: level);
    state = state.copyWith(levels: {...state.levels, category: level});

    final result = Completer<bool>();
    _saveQueue = _saveQueue.then((_) async {
      try {
        final saved = await api.save(category, level);
        if (generation != null && !_tokenStore!.isCurrent(generation)) {
          result.complete(false);
          return;
        }
        if (_pending[category]?.seq == seq) _pending.remove(category);
        _confirmed = saved;
        // Cache first: the parent may already have left the screen (autoDispose), and the Settings row and a
        // later screen open read this copy (Fable review). Answers arrive in tap order, so the last write wins
        // correctly.
        await writeCache(saved);
        if (mounted) state = state.copyWith(levels: _withPending(saved));
        result.complete(true);
      } catch (e) {
        logParentError(e);
        if (_pending[category]?.seq == seq) _pending.remove(category);
        // Back to what the server last confirmed, with the parent's still-unsaved taps on top. The cache
        // already holds the confirmed map, so screen and cache agree.
        if (mounted) state = state.copyWith(levels: _withPending(_confirmed));
        result.complete(false);
      }
    });
    return result.future;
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
