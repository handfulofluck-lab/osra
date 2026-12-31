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

/// The parent left the page or signed out before the save was sent, or before it turned out that nothing needs saving.
class RulesSaveStopped implements Exception {
  const RulesSaveStopped();
}

/// Saves one parent's change to a child's rules, on top of what another parent changed meanwhile.
///
/// The server replaces a list as a whole, so every save names the version of the rules it was made on. If the rules
/// are newer by then (409), the change is put on the newest rules and sent once more; a second 409 is thrown.
///
/// [base] is what the parent saw; without it the rules are read first. [change] makes the wanted rules out of it.
/// After each reading [isCurrent] says whether the parent is still there, else [RulesSaveStopped] is thrown.
/// Throws [RulesConflict] if the same thing was changed in two ways. Nothing is sent when there is nothing to change.
///
/// Returns the rules after the save, and the version the server holds at least by now: a reading with a lower one
/// was already on its way (see [rulesAreOlder]). Without rules in the answer they are read once; if that fails too,
/// they are what was sent, and carry no version.
Future<({RuleSet rules, int? version})> saveRulesChange(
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
    if (!isCurrent()) throw const RulesSaveStopped();
    if (patch.isEmpty) return (rules: newest, version: newest.rulesVersion);
    final version = socialMonitoringSelectionVersion(newest);
    if (version == null) throw StateError('rules without a version');
    try {
      final answer = await api.patch('/v1/rules/$childId', data: {...patch, 'expectedRulesVersion': version});
      final data = answer.data;
      if (data is Map && data['screenTime'] is Map) {
        final stored = RuleSet.fromJson(Map<String, dynamic>.from(data));
        return (rules: stored, version: stored.rulesVersion);
      }
    } on DioException catch (e) {
      if (e.response?.statusCode != 409 || attempt > 0 || !isCurrent()) rethrow;
      newest = null;
      continue;
    }
    if (isCurrent()) {
      try {
        final answer = await api.get('/v1/rules/$childId');
        final stored = RuleSet.fromJson(Map<String, dynamic>.from(answer.data as Map));
        if (!rulesAreOlder(stored, version + 1)) return (rules: stored, version: stored.rulesVersion);
      } catch (_) {
        // The change is saved. Only what the server made of it is not known yet.
      }
    }
    return (rules: wanted.withoutVersion(), version: version + 1);
  }
}

/// Whether [rules] were read before the server held [version]: a reading that was already on its way during a save.
bool rulesAreOlder(RuleSet rules, int? version) => (rules.rulesVersion ?? version ?? 0) < (version ?? 0);

/// [rules] with [rule] as the whole rule of [packageId], or without a rule for it.
///
/// "Always allowed" beats every rule on the child's device, so a block or a limit takes the app out of that list: the
/// parent's last word counts. Only a parent puts apps there. The apps a device must keep open (phone, emergency) are
/// the device's own list and never stand here. [alwaysAllowed] puts the app back, for Undo.
RuleSet withAppRule(RuleSet rules, String packageId, AppRule? rule, {bool alwaysAllowed = false}) {
  final others = [...rules.appRules];
  final at = others.indexWhere((r) => r.packageId == packageId);
  others.removeWhere((r) => r.packageId == packageId);
  if (rule != null) others.insert(at < 0 ? others.length : at, rule);
  final restricts = rule != null && rule.action != 'allow';
  final always = rules.alwaysAllowedApps;
  return rules.copyWith(
    appRules: others,
    alwaysAllowedApps: switch (always.contains(packageId)) {
      true when restricts && !alwaysAllowed => [...always.where((id) => id != packageId)],
      false when alwaysAllowed => [...always, packageId],
      _ => always,
    },
  );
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
/// Everything a parent decides on its own goes one by one: a setting, a category, a routine, an app group, a web
/// address (allowed, blocked or neither), an app (its rule together with "always allowed"). Throws [RulesConflict] if
/// both sides changed the same one and the results differ. What only one side changed is never a conflict.
RuleSet mergeRules({required RuleSet base, required RuleSet mine, required RuleSet newest}) {
  if (identical(base, newest)) return mine;
  final was = base.toJson();
  final want = mine.toJson();
  final now = newest.toJson();
  var conflict = false;

  /// Whether [want] is a change that goes on top of [now].
  bool isMine(Object? was, Object? want, Object? now) {
    final (before, after, current) = (jsonEncode(was), jsonEncode(want), jsonEncode(now));
    if (before == after || current == after) return false;
    if (current == before) return true;
    conflict = true;
    return false;
  }

  /// Merges lists that together hold one answer for each id, for example the allowed and the blocked addresses.
  List<List<Object?>> together(
    List<(Object? was, Object? want, Object? now)> lists, {
    required String Function(Object? entry) id,
    required Object? Function(Object? entry) meaning,
  }) {
    // Of two entries with one id the first counts, as on the child's device.
    Map<String, Object?> byId(Object? list) {
      final entries = <String, Object?>{};
      for (final entry in list as List) {
        entries.putIfAbsent(id(entry), () => entry);
      }
      return entries;
    }

    final sides = [for (final (was, want, now) in lists) (was: byId(was), want: byId(want), now: byId(now))];
    Object? answer(Map<String, Object?> list, String key) => list.containsKey(key) ? meaning(list[key]) : null;
    final mine = {
      for (final key in {for (final side in sides) ...side.want.keys, for (final side in sides) ...side.was.keys})
        if (isMine(
          [for (final side in sides) answer(side.was, key)],
          [for (final side in sides) answer(side.want, key)],
          [for (final side in sides) answer(side.now, key)],
        ))
          key,
    };
    return [
      for (final side in sides)
        [
          for (final key in {...side.now.keys, ...side.want.keys})
            if ((mine.contains(key) ? side.want : side.now)[key] case final entry?) entry,
        ],
    ];
  }

  // The name is only what the app was called when the rule was made.
  Object? ruleMeaning(Object? entry) => entry is Map ? [entry['action'], entry['dailyLimitMinutes']] : true;

  (Object?, Object?, Object?) at(String field, [String? section]) => section == null
      ? (was[field], want[field], now[field])
      : ((was[section] as Map)[field], (want[section] as Map)[field], (now[section] as Map)[field]);

  const webLists = {'blockedCategories', 'allowedDomains', 'blockedDomains'};
  Map<String, dynamic> settings(String section) => {
        for (final MapEntry(:key, :value) in (now[section] as Map<String, dynamic>).entries)
          key: !webLists.contains(key) && isMine(at(key, section).$1, at(key, section).$2, value) ? at(key, section).$2 : value,
      };

  final [categories] =
      together([at('blockedCategories', 'webFilter')], id: (entry) => entry as String, meaning: (_) => true);
  final [allowed, blocked] = together(
    [at('allowedDomains', 'webFilter'), at('blockedDomains', 'webFilter')],
    id: (entry) => _address(entry as String),
    meaning: (_) => true,
  );
  final [appRules, alwaysAllowed] = together(
    [at('appRules'), at('alwaysAllowedApps')],
    id: (entry) => (entry is Map ? entry['packageId'] : entry) as String,
    meaning: ruleMeaning,
  );
  // The phone makes upper-case ids and the server may store either case.
  final [groups] = together(
    [at('appGroupRules')],
    id: (entry) => ((entry as Map)['groupId'] as String).toLowerCase(),
    meaning: (entry) => (entry as Map)['action'],
  );
  final [routines] =
      together([at('routines')], id: (entry) => (entry as Map)['id'] as String, meaning: (entry) => entry);

  final merged = RuleSet.fromJson({
    ...now,
    'id': newest.id,
    'childId': newest.childId,
    'screenTime': settings('screenTime'),
    'webFilter': {
      ...settings('webFilter'),
      'blockedCategories': categories,
      'allowedDomains': allowed,
      'blockedDomains': blocked,
    },
    'appRules': appRules,
    'alwaysAllowedApps': alwaysAllowed,
    'appGroupRules': groups,
    'routines': routines,
  });
  if (conflict) throw RulesConflict(newest: newest, rules: merged);
  return merged;
}
