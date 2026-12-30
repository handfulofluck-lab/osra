import 'dart:convert';

import 'package:dio/dio.dart';

import '../api/models.dart';
import '../features/social/social_app_catalog.dart' show socialMonitoringSelectionVersion;

/// Two parents gave the same app, routine or setting a different answer at the same time.
///
/// Nothing was saved. The page shows [rules] and the parent decides again.
class RulesConflict implements Exception {
  const RulesConflict({required this.newest, required this.rules});

  /// What the server holds.
  final RuleSet newest;

  /// [newest] with this parent's other changes, the ones nobody else touched.
  final RuleSet rules;
}

/// The parent left the page or signed out before the save was sent.
class RulesSaveStopped implements Exception {
  const RulesSaveStopped();
}

/// Saves one parent's change to a child's rules without losing what another parent changed meanwhile.
///
/// The server replaces a list as a whole, so every save names the version of the rules it was made on. If the rules
/// are newer by then (409), the change is put on the newest rules and sent once more; a second 409 is thrown.
///
/// [base] is what the parent saw; without it the rules are read first. [change] makes the wanted rules out of it.
/// Before each save [isCurrent] says whether the parent is still there, else [RulesSaveStopped] is thrown.
/// Throws [RulesConflict] if the same thing was changed in two ways. Nothing is sent when there is nothing to change.
///
/// Returns the rules after the save. `stored` is false when the server did not send them back: then they are what
/// was sent, and carry no version.
Future<({RuleSet rules, bool stored})> saveRulesChange(
  Dio api,
  String childId, {
  RuleSet? base,
  required RuleSet Function(RuleSet base) change,
  required bool Function() isCurrent,
}) async {
  // Rules without a version may be older than the server's: they are only what the change is measured against.
  var newest = base != null && socialMonitoringSelectionVersion(base) != null ? base : null;
  for (var attempt = 0;; attempt++) {
    if (newest == null) {
      final answer = await api.get('/v1/rules/$childId');
      newest = RuleSet.fromJson(Map<String, dynamic>.from(answer.data as Map));
    }
    base ??= newest;
    final wanted = mergeRules(base: base, mine: change(base), newest: newest);
    final patch = wanted.changesFrom(newest);
    if (patch.isEmpty) return (rules: newest, stored: true);
    if (!isCurrent()) throw const RulesSaveStopped();
    final version = socialMonitoringSelectionVersion(newest);
    if (version == null) throw StateError('rules without a version');
    try {
      final answer = await api.patch('/v1/rules/$childId', data: {...patch, 'expectedRulesVersion': version});
      final data = answer.data;
      if (data is Map && data['screenTime'] is Map) {
        return (rules: RuleSet.fromJson(Map<String, dynamic>.from(data)), stored: true);
      }
      return (rules: wanted.withoutVersion(), stored: false);
    } on DioException catch (e) {
      if (e.response?.statusCode != 409 || attempt > 0 || !isCurrent()) rethrow;
      newest = null;
    }
  }
}

/// Whether [rules] were read before [than] were stored, for a reading that was already on its way during a save.
bool rulesAreOlder(RuleSet rules, {required RuleSet than}) =>
    (rules.rulesVersion ?? 0) < (than.rulesVersion ?? 0) && rules.rulesVersion != null;

/// [rules] with [rule] as the whole rule of [packageId], or without a rule for it.
RuleSet withAppRule(RuleSet rules, String packageId, AppRule? rule) {
  final others = [...rules.appRules];
  final at = others.indexWhere((r) => r.packageId == packageId);
  others.removeWhere((r) => r.packageId == packageId);
  if (rule != null) others.insert(at < 0 ? others.length : at, rule);
  return rules.copyWith(appRules: others);
}

/// A web address without the parts that the server takes off, so what a parent typed is found in its answer.
String _address(String typed) => typed
    .trim()
    .toLowerCase()
    .replaceFirst(RegExp(r'^[a-z]+://'), '')
    .replaceFirst(RegExp(r'[/?#:].*$'), '')
    .replaceFirst(RegExp(r'^\*\.'), '')
    .replaceFirst(RegExp(r'\.+$'), '');

/// What changed from [base] to [mine], put on [newest].
///
/// Words in a list (addresses, categories, apps that stay open) are added or taken out one by one. Rules for apps,
/// app groups and routines go one by one too. Every other setting is one thing. Throws [RulesConflict] if [newest]
/// differs from [base] in the same place and says something else than [mine].
RuleSet mergeRules({required RuleSet base, required RuleSet mine, required RuleSet newest}) {
  if (identical(base, newest)) return mine;
  final was = base.toJson();
  final want = mine.toJson();
  final now = newest.toJson();
  var conflict = false;

  Object? one(Object? was, Object? want, Object? now, [Object? Function(Object?)? meaning]) {
    String text(Object? value) => jsonEncode(value == null || meaning == null ? value : meaning(value));
    if (text(was) == text(want) || text(now) == text(want)) return now;
    if (text(now) == text(was)) return want;
    conflict = true;
    return now;
  }

  List<Object?> words(Object? was, Object? want, Object? now, [String Function(String)? meaning]) {
    Map<String, String> byMeaning(Object? list) =>
        {for (final word in (list as List).cast<String>()) meaning?.call(word) ?? word: word};
    final before = byMeaning(was), after = byMeaning(want), current = byMeaning(now);
    return [
      for (final MapEntry(:key, :value) in current.entries)
        if (after.containsKey(key) || !before.containsKey(key)) value,
      for (final MapEntry(:key, :value) in after.entries)
        if (!before.containsKey(key) && !current.containsKey(key)) value,
    ];
  }

  List<Object?> entries(Object? was, Object? want, Object? now, String Function(Map<String, dynamic>) id,
      [Object? Function(Object?)? meaning]) {
    Map<String, Map<String, dynamic>> byId(Object? list) =>
        {for (final entry in (list as List).cast<Map<String, dynamic>>()) id(entry): entry};
    final before = byId(was), after = byId(want), current = byId(now);
    return [
      for (final key in {...current.keys, ...after.keys})
        if (one(before[key], after[key], current[key], meaning) case final entry?) entry,
    ];
  }

  Map<String, dynamic> section(String name, [Map<String, String Function(String)?> lists = const {}]) {
    final (before, after, current) =
        (was[name] as Map<String, dynamic>, want[name] as Map<String, dynamic>, now[name] as Map<String, dynamic>);
    return {
      for (final key in current.keys)
        key: lists.containsKey(key)
            ? words(before[key], after[key], current[key], lists[key])
            : one(before[key], after[key], current[key]),
    };
  }

  final merged = RuleSet.fromJson({
    ...now,
    'screenTime': section('screenTime'),
    'webFilter': section('webFilter', const {
      'blockedCategories': null,
      'allowedDomains': _address,
      'blockedDomains': _address,
    }),
    'alwaysAllowedApps': words(was['alwaysAllowedApps'], want['alwaysAllowedApps'], now['alwaysAllowedApps']),
    // The name is only what the app was called when the rule was made.
    'appRules': entries(was['appRules'], want['appRules'], now['appRules'], (rule) => rule['packageId'] as String,
        (rule) => [(rule as Map)['action'], rule['dailyLimitMinutes']]),
    // The phone makes upper-case ids and the server may store either case.
    'appGroupRules': entries(was['appGroupRules'], want['appGroupRules'], now['appGroupRules'],
        (rule) => (rule['groupId'] as String).toLowerCase(), (rule) => (rule as Map)['action']),
    'routines': entries(was['routines'], want['routines'], now['routines'], (routine) => routine['id'] as String),
    'id': newest.id,
    'childId': newest.childId,
  });
  if (conflict) throw RulesConflict(newest: newest, rules: merged);
  return merged;
}
