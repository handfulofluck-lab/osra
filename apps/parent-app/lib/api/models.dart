import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show Color, Colors;

import '../core/social_sender.dart';

/// Plain Dart models mirroring `packages/shared-types/src/index.ts` field
/// names (displayName, birthDate, batteryPct, lastSeen, blockedCategories,
/// dailyLimitMinutes, bedtimeStart, ...). All `fromJson` factories tolerate
/// missing/extra keys and never throw on absent optional fields.

String _str(dynamic v, [String fallback = '']) =>
    v is String ? v : (v?.toString() ?? fallback);
int _int(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

bool _bool(dynamic v, [bool fallback = false]) => v is bool ? v : fallback;
String? _strOrNull(dynamic v) => v == null ? null : _str(v);

String? _blankToNull(String? v) {
  final t = v?.trim();
  return (t == null || t.isEmpty) ? null : t;
}
double? _doubleOrNull(dynamic v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v is String) {
    final parsed = double.tryParse(v.trim());
    return parsed != null && parsed.isFinite ? parsed : null;
  }
  return null;
}

int? _intOrNull(dynamic v) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

List<String> _strList(dynamic v) =>
    v is List ? [for (final e in v) _str(e)] : const <String>[];
List<int> _intList(dynamic v) =>
    v is List ? [for (final e in v) _int(e)] : const <int>[];

/// Like [_mapList], but skips an entry that is not an object instead of throwing, so one odd entry in a
/// list this app reads from a newer phone or server never costs the whole response (ADR-0037 groups).
List<Map<String, dynamic>> _mapEntries(dynamic v) => v is List
    ? [
        for (final e in v)
          if (e is Map) Map<String, dynamic>.from(e)
      ]
    : const <Map<String, dynamic>>[];
List<Map<String, dynamic>> _mapList(dynamic v) => v is List
    ? [for (final e in v) Map<String, dynamic>.from(e as Map)]
    : const <Map<String, dynamic>>[];

/// Family account record; `region` is one of US/EU/UK/OTHER.
@immutable
class Family {
  final String id;
  final String name;
  final String region;
  final DateTime? createdAt;

  /// #476: the family zone's offset from UTC when `/me` was read, in minutes. Null while the family
  /// has no zone set (`timezoneSource = default`); the app then reads windows on its own clock.
  final int? utcOffsetMinutes;

  /// #1211: the family's IANA zone and where it came from (`default`, `parent` or a device fill).
  /// Null while the server omits them; P-22 then keeps the offset-only label.
  final String? timezone;
  final String? timezoneSource;

  /// #1372: set for the owner while a filled zone has stopped OSRA for children and the owner has not answered.
  final TimeZoneQuestion? timezoneQuestion;

  const Family(
      {required this.id,
      required this.name,
      required this.region,
      this.createdAt,
      this.utcOffsetMinutes,
      this.timezone,
      this.timezoneSource,
      this.timezoneQuestion});

  factory Family.fromJson(Map<String, dynamic> json) => Family(
        id: _str(json['id']),
        name: _str(json['name']),
        region: _str(json['region'], 'US'),
        createdAt: DateTime.tryParse(_str(json['createdAt'])),
        utcOffsetMinutes: _intOrNull(json['utcOffsetMinutes']),
        timezone: _strOrNull(json['timezone']),
        timezoneSource: _strOrNull(json['timezoneSource']),
        timezoneQuestion: TimeZoneQuestion.fromJson(json['timezoneQuestion']),
      );
}

/// #1372: the children for whom a time zone ends OSRA, by name, and whether another parent is told.
@immutable
class TimeZoneQuestion {
  final List<String> children;
  final bool otherParents;

  const TimeZoneQuestion({required this.children, required this.otherParents});

  /// Null when the server names no child: then there is nothing to ask.
  static TimeZoneQuestion? fromJson(Object? json) {
    final rows = json is Map ? json['children'] : null;
    if (rows is! List) return null;
    final names = [
      for (final row in rows)
        if (row is Map) _str(row['displayName']),
    ].where((name) => name.isNotEmpty).toList();
    if (names.isEmpty) return null;
    return TimeZoneQuestion(children: names, otherParents: (json as Map)['otherParents'] == true);
  }
}

/// A parent/guardian account. `role` is owner/co-parent/guardian.
@immutable
class Parent {
  final String id;
  final String familyId;
  final String email;
  final String displayName;
  final String role;
  final bool mfaEnabled;
  final List<String> permissions;

  /// #1305 item 12 (ADR-0051): server-derived. Absent on an older server, which reads as "nothing to ask",
  /// so no banner appears against a deployment that cannot verify.
  final bool emailVerified;
  final bool emailVerificationRequired;

  /// #2251: false only when the server says that no confirmation email went out. An older server doesn't send it.
  final bool emailVerificationSent;

  const Parent({
    required this.id,
    required this.familyId,
    required this.email,
    required this.displayName,
    this.role = 'owner',
    this.mfaEnabled = false,
    this.permissions = const [],
    this.emailVerified = true,
    this.emailVerificationRequired = false,
    this.emailVerificationSent = true,
  });

  /// The server asks for the same (`requirePermission("rules")`).
  bool get mayChangeRules => role == 'owner' || permissions.contains('rules');

  /// True while the parent must still confirm their address: the banner shows and the server holds back
  /// child data and pairing.
  bool get needsEmailVerification =>
      emailVerificationRequired && !emailVerified;

  factory Parent.fromJson(Map<String, dynamic> json) => Parent(
        id: _str(json['id']),
        familyId: _str(json['familyId']),
        email: _str(json['email']),
        displayName: _str(json['displayName']),
        role: _str(json['role'], 'owner'),
        mfaEnabled: _bool(json['mfaEnabled']),
        permissions: _strList(json['permissions']),
        emailVerified: json['emailVerified'] is bool
            ? json['emailVerified'] as bool
            : true,
        emailVerificationRequired: json['emailVerificationRequired'] == true,
        emailVerificationSent: json['emailVerificationSent'] != false,
      );
}

/// A calendar day from the server. It arrives as midnight UTC, and reading that as a moment would show the day
/// before in every country west of Greenwich, so only the first ten characters count.
DateTime? _calendarDay(dynamic v) => v is String && v.length >= 10 ? DateTime.tryParse(v.substring(0, 10)) : null;

/// A child profile. `screenTimeTodayMinutes` is a server-side aggregation
/// convenience used by the dashboard progress bar (not in shared-types).
@immutable
class Child {
  final String id;
  final String familyId;
  final String displayName;

  /// The calendar day the child was born (#1372). Null only for a child added before OSRA asked for the date.
  final DateTime? birthDate;
  final String? avatarUrl;
  final String consentRecordId;
  final int screenTimeTodayMinutes;

  /// Whether the server supplied a valid non-negative numeric
  /// `screenTimeTodayMinutes`. Missing, null, negative or malformed input is
  /// kept distinct for Home's recorded-time states while [screenTimeTodayMinutes]
  /// keeps its existing normalized value for other consumers.
  final bool screenTimeTodayMinutesValid;
  final String? screenTimeUsageDay;

  /// Issue #475: the ruleset's version and the version the child's phones report they have applied.
  ///
  /// Both are nullable and mean different absences: `rulesVersion` null means the server did not answer
  /// with one (an older deployment), and `appliedRulesVersion` null means **no device has ever reported**.
  /// Neither is a reason to warn — a phone that has never reported is not a phone that is behind.
  final int? rulesVersion;
  final int? appliedRulesVersion;

  const Child({
    required this.id,
    required this.familyId,
    required this.displayName,
    this.birthDate,
    this.avatarUrl,
    this.consentRecordId = '',
    this.screenTimeTodayMinutes = 0,
    this.screenTimeTodayMinutesValid = true,
    this.screenTimeUsageDay,
    this.rulesVersion,
    this.appliedRulesVersion,
  });

  factory Child.fromJson(Map<String, dynamic> json) {
    final rawMinutes = json['screenTimeTodayMinutes'];
    final minutesValid = rawMinutes is int
        ? rawMinutes >= 0
        : rawMinutes is num &&
            rawMinutes.isFinite &&
            rawMinutes >= 0 &&
            rawMinutes == rawMinutes.roundToDouble();
    return Child(
        id: _str(json['id']),
        familyId: _str(json['familyId']),
        displayName: _str(json['displayName']),
        birthDate: _calendarDay(json['birthDate']),
        avatarUrl: _strOrNull(json['avatarUrl']),
        consentRecordId: _str(json['consentRecordId']),
        screenTimeTodayMinutes: _int(rawMinutes),
        screenTimeTodayMinutesValid: minutesValid,
        screenTimeUsageDay: _strOrNull(json['screenTimeUsageDay']),
        rulesVersion:
            json['rulesVersion'] is num ? _int(json['rulesVersion']) : null,
        appliedRulesVersion: json['appliedRulesVersion'] is num
            ? _int(json['appliedRulesVersion'])
            : null,
      );
  }

  /// First letters of the display name, for avatar initials.
  String get initials {
    final parts = displayName
        .trim()
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first.substring(0, 1).toUpperCase();
    return (parts.first.substring(0, 1) + parts.last.substring(0, 1))
        .toUpperCase();
  }
}

/// A child's enrolled device. `status` is online/offline/locked/sos.
@immutable
class Device {
  final String id;
  final String childId;
  final String platform;
  final String model;

  /// #1574: optional parent-chosen label for this device (1–30 chars, family-scoped).
  /// Null uses the reported hardware [model].
  final String? displayName;
  final String osVersion;
  final String status;
  final int batteryPct;
  final DateTime? lastSeen;
  final String? pushToken;

  /// ADR-0034 decision 3: what this phone says it can do, as the server judged it (`GET /v1/devices`).
  ///
  /// Null on any device that has never reported — every agent older than the report itself, and every
  /// phone before its first upload. That is "we do not know yet", never "nothing works". A device the
  /// server *has* judged carries a setup whose [DeviceSetup.reportedAt] is the receipt time.
  final DeviceSetup? setup;

  /// Raw grant states reported by the agent. Only an explicit `granted` counts as proof;
  /// absent or malformed data is empty rather than optimistic.
  final Map<String, String> capabilityGrants;

  /// Build flavour from the same capability report; Full Android requires notification access.
  final String capabilityFlavour;

  /// ADR-0047: when the server authenticated completion of required setup grants.
  final DateTime? setupCompletedAt;

  /// Whether the server sent [setupCompletedAt], distinguishing an explicit null from a legacy response.
  final bool hasSetupCompletedAtField;

  /// ADR-0060 (#1687): the OSRA app on this device, as its last authenticated request reported it
  /// (`child-android`, `child-ios`, `agent-desktop`, `agent-macos`). Null until the device reports.
  final String? clientApp;

  /// The app's version name, for example `0.2.0`. Null until the device reports.
  final String? clientVersion;

  /// The app's build number, for example `1788`. Null until the device reports.
  final int? clientBuild;

  /// The app's edition as reported (`full` or `play` on Android).
  final String? clientFlavour;

  /// OSRA Kids from Google Play. The last request names the edition; the capability report is the fallback.
  bool get hasStoreEdition => (clientFlavour ?? capabilityFlavour) == 'play';

  /// OSRA Kids Full, the edition that can read calls and texts.
  bool get hasFullEdition => platform == 'android' && (clientFlavour ?? capabilityFlavour) == 'full';

  /// When the server last saw the reported app change (an update). Null on servers before #1683.
  final DateTime? clientChangedAt;

  /// #442: false when this phone says it doesn't send its app list and screen time. Null when it has never said.
  final bool? appInfoShared;

  /// #1372: protection started again, but this device has not come back since. OSRA may have been removed from it.
  final bool awaitingRestart;

  /// A parent took OSRA's protection off this device with the PIN (`protectionRemovedAt`), and it is not back.
  final bool protectionRemoved;

  /// #2248: this phone was opened with the parent PIN and no parent's Lock or Unlock came after it. Null otherwise.
  final PinOpening? pinOpening;

  /// #1133: what the parents are asked about this computer's time zone. Null: nothing to ask.
  final ComputerTimeZoneQuestion? timeZoneQuestion;

  const Device({
    required this.id,
    required this.childId,
    required this.platform,
    required this.model,
    this.displayName,
    required this.osVersion,
    required this.status,
    required this.batteryPct,
    this.lastSeen,
    this.pushToken,
    this.setup,
    this.capabilityGrants = const {},
    this.capabilityFlavour = '',
    this.setupCompletedAt,
    this.hasSetupCompletedAtField = false,
    this.clientApp,
    this.clientVersion,
    this.clientBuild,
    this.clientFlavour,
    this.clientChangedAt,
    this.appInfoShared,
    this.awaitingRestart = false,
    this.protectionRemoved = false,
    this.pinOpening,
    this.timeZoneQuestion,
  });

  factory Device.fromJson(Map<String, dynamic> json) => Device(
        id: _str(json['id']),
        childId: _str(json['childId']),
        platform: _str(json['platform']),
        model: _str(json['model']),
        displayName: () {
          final raw = _strOrNull(json['displayName'])?.trim();
          return (raw == null || raw.isEmpty) ? null : raw;
        }(),
        osVersion: _str(json['osVersion']),
        status: _str(json['status'], 'offline'),
        batteryPct: _int(json['batteryPct']),
        lastSeen: DateTime.tryParse(_str(json['lastSeen'])),
        pushToken: _strOrNull(json['pushToken']),
        setupCompletedAt: DateTime.tryParse(_str(json['setupCompletedAt'])),
        hasSetupCompletedAtField: json.containsKey('setupCompletedAt'),
        clientApp: _blankToNull(_strOrNull(json['clientApp'])),
        clientVersion: _blankToNull(_strOrNull(json['clientVersion'])),
        clientBuild: json['clientBuild'] is int && (json['clientBuild'] as int) > 0
            ? json['clientBuild'] as int
            : null,
        clientFlavour: _blankToNull(_strOrNull(json['clientFlavour'])),
        clientChangedAt: DateTime.tryParse(_str(json['clientChangedAt'])),
        appInfoShared: json['appInfoShared'] is bool ? json['appInfoShared'] as bool : null,
        awaitingRestart: json['awaitingRestart'] == true,
        protectionRemoved: json['protectionRemovedAt'] != null,
        pinOpening: PinOpening.fromJson(json['pinOpening']),
        timeZoneQuestion: ComputerTimeZoneQuestion.fromJson(json['timeZoneQuestion']),
        setup: json['setup'] is Map
            ? DeviceSetup.fromJson(
                Map<String, dynamic>.from(json['setup'] as Map))
            : null,
        capabilityGrants: json['capabilities'] is Map &&
                (json['capabilities'] as Map)['grants'] is Map
            ? {
                for (final entry
                    in ((json['capabilities'] as Map)['grants'] as Map).entries)
                  if (entry.value is String)
                    entry.key.toString(): entry.value as String,
              }
            : const {},
        capabilityFlavour: json['capabilities'] is Map &&
                (json['capabilities'] as Map)['client'] is Map &&
                ((json['capabilities'] as Map)['client'] as Map)['flavour']
                    is String
            ? switch (_str(
                ((json['capabilities'] as Map)['client'] as Map)['flavour'])) {
                'play' => 'play',
                'full' => 'full',
                _ => '',
              }
            : '',
      );

  /// The server's own online/offline judgement (`status`), never a clock rule on this phone.
  ///
  /// Issue #601: the dashboard and the child page used to override this with a local 15-minute window
  /// on [lastSeen], which read a healthy suspended iPhone as offline while the API answered `online`.
  /// `services/api/src/jobs/deviceSilence.ts` owns the flip to `offline`, and an agent call or an upload
  /// owns the flip back; [lastSeen] is shown beside the word as an age, not re-read as a verdict.
  bool get isOnline => status == 'online';

  /// ADR-0047 first-setup state exists only for Android responses carrying the new server field.
  bool get tracksSetupCompletion =>
      platform.toLowerCase() == 'android' && hasSetupCompletedAtField;

  /// Whether the server has a capability report for this phone (ADR-0034 decision 3).
  ///
  /// The server always answers with a `setup` object; `reportedAt == null` inside it is how it says
  /// "no report yet". A setup that failed to parse comes back the same way
  /// (`services/api/src/lib/capabilities.ts` `setupFor`), so this is the one test both cases share.
  bool get hasCapabilityReport => setup?.reportedAt != null;

  /// #1574: whether a parent-chosen custom name distinct from [model] is currently set.
  bool get hasCustomName {
    final custom = displayName?.trim();
    if (custom == null || custom.isEmpty) return false;
    return custom != model.trim();
  }

  /// #1574: single source of truth for the parent-facing device label across every surface.
  String get effectiveName {
    final custom = displayName?.trim();
    if (custom != null && custom.isNotEmpty) return custom;
    return model;
  }

  /// #1574: returns a copy with an updated [displayName] (pass null to reset to hardware [model]).
  Device withDisplayName(String? nextDisplayName) => Device(
        id: id,
        childId: childId,
        platform: platform,
        model: model,
        displayName: nextDisplayName,
        osVersion: osVersion,
        status: status,
        batteryPct: batteryPct,
        lastSeen: lastSeen,
        pushToken: pushToken,
        setup: setup,
        capabilityGrants: capabilityGrants,
        capabilityFlavour: capabilityFlavour,
        setupCompletedAt: setupCompletedAt,
        hasSetupCompletedAtField: hasSetupCompletedAtField,
        clientApp: clientApp,
        clientVersion: clientVersion,
        clientBuild: clientBuild,
        clientFlavour: clientFlavour,
        clientChangedAt: clientChangedAt,
        appInfoShared: appInfoShared,
        protectionRemoved: protectionRemoved,
        pinOpening: pinOpening,
        timeZoneQuestion: timeZoneQuestion,
      );

  /// Only an explicit "no" from the phone counts as off.
  bool get appInfoOff => appInfoShared == false;
}

/// ADR-0034 decision 3 — the "Phone setup" answer for one device.
///
/// [features] is the device's own verdict, **except** where the server's static table says the build cannot
/// do a feature at all; those arrive as `not_supported` and are the server's word, not the phone's
/// (`services/api/src/lib/capabilityTable.ts`). [missing] is the "what to fix" list: the grants the phone
/// reported as `missing`, in the vocabulary's order.
///
/// [stale] is the server's judgement on its own clock (one telemetry period plus its flex, A4), so a phone
/// that has not reported in 20 minutes is shown with its age rather than dropped.
class DeviceSetup {
  final DateTime? reportedAt;
  final bool stale;
  final Map<String, String> features;
  final List<String> missing;
  final List<String> confirmedUnverified;
  final DeviceProfiles? profiles;

  /// ADR-0037: the iPhone's app groups, null until the phone has reported any (and always for Android).
  final List<AppGroupReport>? groups;

  /// #2288: there when this iPhone blocks adult websites with Apple's own filter, with the number of blocked and
  /// allowed sites that fit. Null on an older OSRA Kids, without Screen Time access, and on every other device.
  final ({int maxBlockedSites, int maxAllowedSites})? iphoneWebFilter;
  final bool updateStale;

  /// #2287: a computer whose Windows is too old for the waiting update of OSRA Kids.
  final bool windowsTooOld;
  final PendingUpdate? pendingUpdate;

  /// When OSRA Kids' own notifications went off; null while they are on or when the phone did not say.
  final DateTime? notificationsOffSince;

  const DeviceSetup({
    this.reportedAt,
    this.stale = false,
    this.features = const {},
    this.missing = const [],
    this.confirmedUnverified = const [],
    this.profiles,
    this.groups,
    this.iphoneWebFilter,
    this.updateStale = false,
    this.windowsTooOld = false,
    this.pendingUpdate,
    this.notificationsOffSince,
  });

  factory DeviceSetup.fromJson(Map<String, dynamic> json) => DeviceSetup(
        notificationsOffSince:
            DateTime.tryParse(_str(json['notificationsOffSince'])),
        reportedAt: DateTime.tryParse(_str(json['reportedAt'])),
        stale: json['stale'] == true,
        updateStale: json['updateStatus'] == 'update_stale',
        windowsTooOld: json['updateStatus'] == 'windows_too_old',
        pendingUpdate: json['pendingUpdate'] is Map
            ? PendingUpdate.tryFromJson(
                Map<String, dynamic>.from(json['pendingUpdate'] as Map))
            : null,
        features: json['features'] is Map
            ? {
                for (final e in (json['features'] as Map).entries)
                  if (e.value is String) e.key.toString(): e.value as String,
              }
            : const {},
        missing: json['missing'] is List
            ? [
                for (final v in json['missing'] as List)
                  if (v is String) v
              ]
            : const [],
        confirmedUnverified: json['confirmedUnverified'] is List
            ? [
                for (final v in json['confirmedUnverified'] as List)
                  if (v is String) v
              ]
            : const [],
        profiles: json['profiles'] is Map
            ? DeviceProfiles.fromJson(
                Map<String, dynamic>.from(json['profiles'] as Map))
            : null,
        groups: json['groups'] is List
            ? [
                for (final m in _mapEntries(json['groups']))
                  if (AppGroupReport.tryFromJson(m) case final g?) g,
              ]
            : null,
        iphoneWebFilter: switch (json['webFilter']) {
          {'adultFilter': true, 'maxBlockedSites': final int blocked, 'maxAllowedSites': final int allowed} => (
              maxBlockedSites: blocked,
              maxAllowedSites: allowed,
            ),
          _ => null,
        },
      );

  /// The state of one feature, or null when this device never mentioned it.
  ///
  /// Null is *not* `unavailable`: a build that cannot do a feature **omits** the key rather than claiming
  /// `not_supported` (the server's word), so an absent key is "the phone did not say", and the screen says
  /// nothing rather than something false.
  String? feature(String key) => features[key];
}

/// #1646: current vs ready build codes for a waiting Child Full over-the-air update.
class PendingUpdate {
  final int currentBuild;
  final int readyBuild;
  final DateTime? detectedAt;

  const PendingUpdate({
    required this.currentBuild,
    required this.readyBuild,
    this.detectedAt,
  });

  static PendingUpdate? tryFromJson(Map<String, dynamic> json) {
    final current = json['currentBuild'];
    final ready = json['readyBuild'];
    final currentInt = current is num ? current.toInt() : null;
    final readyInt = ready is num ? ready.toInt() : null;
    if (currentInt == null || readyInt == null || currentInt <= 0 || readyInt <= currentInt) {
      return null;
    }
    return PendingUpdate(
      currentBuild: currentInt,
      readyBuild: readyInt,
      detectedAt: DateTime.tryParse(_str(json['detectedAt'])),
    );
  }
}

/// osra-security#6 item 2 — how many other users or profiles the phone holds, and of what kinds.
///
/// Counts and kinds only: no user id, name or app list ever leaves the phone.
class DeviceProfiles {
  final int others;
  final List<String> kinds;

  const DeviceProfiles({this.others = 0, this.kinds = const []});

  factory DeviceProfiles.fromJson(Map<String, dynamic> json) => DeviceProfiles(
        others: _int(json['others']),
        kinds: json['kinds'] is List
            ? [
                for (final v in json['kinds'] as List)
                  if (v is String) v
              ]
            : const [],
      );
}

/// #2248: how long a phone that was opened with the parent PIN stays open. All times are the server's.
@immutable
class PinOpening {
  /// When the phone was opened, by the server's clock.
  final DateTime? openedAt;

  /// Null: until a parent locks it again.
  final DateTime? openUntil;

  /// When the phone locked again by itself, as it reported.
  final DateTime? lockedAgainAt;

  const PinOpening({this.openedAt, this.openUntil, this.lockedAgainAt});

  static PinOpening? fromJson(Object? json) => json is! Map
      ? null
      : PinOpening(
          openedAt: DateTime.tryParse(_str(json['openedAt'])),
          openUntil: DateTime.tryParse(_str(json['openUntil'])),
          lockedAgainAt: DateTime.tryParse(_str(json['lockedAgainAt'])),
        );
}

/// #1133: the time zone on a computer was changed: which one do its bedtime and time limits follow?
@immutable
class ComputerTimeZoneQuestion {
  /// What the computer reported; the answer names it.
  final String asked;

  /// The two zones to show.
  final String now;
  final String follows;

  /// Their offsets from UTC when the server answered, in minutes. Null from an older server.
  final int? nowOffset;
  final int? followsOffset;

  /// A parent has said "keep". Nothing is asked, but the two clocks still differ.
  final bool kept;

  const ComputerTimeZoneQuestion(
      {required this.asked, required this.now, required this.follows, this.nowOffset, this.followsOffset, this.kept = false});

  static ComputerTimeZoneQuestion? fromJson(Object? json) {
    if (json is! Map) return null;
    final asked = _str(json['asked']), now = _str(json['now']), follows = _str(json['follows']);
    return asked.isEmpty || now.isEmpty || follows.isEmpty
        ? null
        : ComputerTimeZoneQuestion(
            asked: asked,
            now: now,
            follows: follows,
            nowOffset: _intOrNull(json['nowOffset']),
            followsOffset: _intOrNull(json['followsOffset']),
            kept: json['kept'] == true);
  }
}

/// One durable device command from `GET /v1/devices/:id/commands/history`.
///
/// `status` is one of `pending`, `delivered`, `acked`, `failed`, `expired`
/// (`services/api/src/lib/deviceCommands.ts`). Only `acked` means the child
/// device confirmed it ran the command; `delivered` only means the agent
/// collected the row.
@immutable
class DeviceCommand {
  final String id;
  final String deviceId;
  final String type;
  final String status;
  final DateTime? createdAt;
  final DateTime? expiresAt;
  final DateTime? deliveredAt;
  final DateTime? ackedAt;

  /// #1108: when a newer `reset_pin` replaced this one. Kept apart from [status], which still says what became of it.
  final DateTime? supersededAt;
  final int attempts;

  /// Issue #231: what the agent reported when it settled the row — `{'reason': ...}` for a
  /// device-side refusal, `{'fix': 'fresh'|'cached'}` for a locate that produced a fix. Null for
  /// rows settled before this contract or by the server (a `locate_now` refused at the POST).
  final Map<String, dynamic>? payload;
  final Map<String, dynamic>? result;

  const DeviceCommand({
    required this.id,
    required this.deviceId,
    required this.type,
    required this.status,
    this.createdAt,
    this.expiresAt,
    this.deliveredAt,
    this.ackedAt,
    this.supersededAt,
    this.attempts = 0,
    this.payload,
    this.result,
  });

  factory DeviceCommand.fromJson(Map<String, dynamic> json) => DeviceCommand(
        id: _str(json['id']),
        deviceId: _str(json['deviceId']),
        type: _str(json['type']),
        status: _str(json['status'], 'pending'),
        createdAt: DateTime.tryParse(_str(json['createdAt'])),
        expiresAt: DateTime.tryParse(_str(json['expiresAt'])),
        deliveredAt: DateTime.tryParse(_str(json['deliveredAt'])),
        ackedAt: DateTime.tryParse(_str(json['ackedAt'])),
        supersededAt: DateTime.tryParse(_str(json['supersededAt'])),
        attempts: _int(json['attempts']),
        payload: json['payload'] is Map
            ? Map<String, dynamic>.from(json['payload'] as Map)
            : null,
        result: json['result'] is Map
            ? Map<String, dynamic>.from(json['result'] as Map)
            : null,
      );

  /// The child device has confirmed it ran the command.
  bool get isAcked => status == 'acked';

  /// The agent's own refusal reason (`lock_screen_unavailable`, `background_location_missing`, …),
  /// or null when the row carries none. Issue #231: a device-side refusal arrives as an ack, long
  /// after the POST returned, so this is the only place the parent can learn why it failed.
  ///
  /// #2249: only on a failed row. The server also writes a `reason` on rows that didn't fail: an Unlock
  /// made with the parent PIN (`parent_pin`, acked) and a command a newer one replaced (`superseded`, expired).
  String? get refusalReason => status == 'failed' && result?['reason'] is String
      ? result!['reason'] as String
      : null;
}

/// Daily screen-time windows. Times are "HH:mm" local strings; `days` is a
/// list of ISO weekday numbers (1=Mon ... 7=Sun).
@immutable
class ScreenTimeRule {
  final int dailyLimitMinutes;
  final int weekendLimitMinutes;
  final String bedtimeStart;
  final String bedtimeEnd;

  /// #1172: Bedtime applies only when on. Missing from the server means on (rules saved before the switch).
  final bool bedtimeEnabled;

  /// #1172: School-hours blocking applies only when on; [schoolDays] still split the daily limits either way.
  /// Missing from the server means on (rules saved before the switch).
  final bool schoolHoursEnabled;
  final String schoolStart;
  final String schoolEnd;
  final List<int> schoolDays;

  const ScreenTimeRule({
    this.dailyLimitMinutes = 180,
    this.weekendLimitMinutes = 240,
    this.bedtimeStart = '21:00',
    this.bedtimeEnd = '07:00',
    this.bedtimeEnabled = true,
    this.schoolHoursEnabled = true,
    this.schoolStart = '08:00',
    this.schoolEnd = '15:00',
    this.schoolDays = const [1, 2, 3, 4, 5],
  });

  factory ScreenTimeRule.fromJson(Map<String, dynamic> json) {
    final school = json['schoolHours'] is Map
        ? Map<String, dynamic>.from(json['schoolHours'] as Map)
        : const <String, dynamic>{};
    final rawDays = school['days'];
    final days = _intList(rawDays);
    final hasSchoolDays =
        days.isNotEmpty || (rawDays is List && rawDays.isEmpty);
    return ScreenTimeRule(
      dailyLimitMinutes: _int(json['dailyLimitMinutes'], 180),
      weekendLimitMinutes: _int(json['weekendLimitMinutes'], 240),
      bedtimeStart: _str(json['bedtimeStart'], '21:00'),
      bedtimeEnd: _str(json['bedtimeEnd'], '07:00'),
      bedtimeEnabled: json['bedtimeEnabled'] != false,
      schoolHoursEnabled: json['schoolHoursEnabled'] != false,
      schoolStart: _str(school['start'], '08:00'),
      schoolEnd: _str(school['end'], '15:00'),
      schoolDays: hasSchoolDays ? days : const [1, 2, 3, 4, 5],
    );
  }

  /// A copy with only the fields given changed.
  ScreenTimeRule copyWith({
    int? dailyLimitMinutes,
    int? weekendLimitMinutes,
    String? bedtimeStart,
    String? bedtimeEnd,
    bool? bedtimeEnabled,
    bool? schoolHoursEnabled,
    String? schoolStart,
    String? schoolEnd,
    List<int>? schoolDays,
  }) =>
      ScreenTimeRule(
        dailyLimitMinutes: dailyLimitMinutes ?? this.dailyLimitMinutes,
        weekendLimitMinutes: weekendLimitMinutes ?? this.weekendLimitMinutes,
        bedtimeStart: bedtimeStart ?? this.bedtimeStart,
        bedtimeEnd: bedtimeEnd ?? this.bedtimeEnd,
        bedtimeEnabled: bedtimeEnabled ?? this.bedtimeEnabled,
        schoolHoursEnabled: schoolHoursEnabled ?? this.schoolHoursEnabled,
        schoolStart: schoolStart ?? this.schoolStart,
        schoolEnd: schoolEnd ?? this.schoolEnd,
        schoolDays: schoolDays ?? this.schoolDays,
      );

  Map<String, dynamic> toJson() => {
        'dailyLimitMinutes': dailyLimitMinutes,
        'weekendLimitMinutes': weekendLimitMinutes,
        'bedtimeStart': bedtimeStart,
        'bedtimeEnd': bedtimeEnd,
        'bedtimeEnabled': bedtimeEnabled,
        'schoolHoursEnabled': schoolHoursEnabled,
        'schoolHours': {
          'start': schoolStart,
          'end': schoolEnd,
          'days': schoolDays
        },
      };
}

/// The 13 recommended web-filter categories applied by the Feature #1
/// 'Recommended protection' preset. Duplicates `DEFAULT_BLOCKED_CATEGORIES`
/// in packages/shared-types/src/world-class.ts — Dart cannot import the TS
/// package, so this mirror must be kept in sync manually.
const kRecommendedCategories = [
  'pornography',
  'gambling',
  'drugs',
  'violence',
  'weapons',
  'hate',
  'self_harm',
  'dating',
  'social_media_nsfw',
  'chat_random',
  'proxies_vpn',
  'warez',
  'ai_chatbots',
];

/// Flip4, 11 Dec (Karim): categories a parent can turn on that are **not** part of recommended protection or
/// any default. Mirror of `OPTIONAL_BLOCK_CATEGORIES` in packages/shared-types/src/world-class.ts.
///
/// Karim, 25 Dec: not part of a store build. Screens ask `offeredOptionalCategories` (features/rules/).
const kOptionalWebCategories = ['lgbt'];

/// Web-filtering policy. Categories are free-form strings
/// (e.g. pornography, gambling) matching the server's category list.
@immutable
class WebFilterRule {
  final List<String> blockedCategories;
  final List<String> allowedDomains;
  final List<String> blockedDomains;
  final bool safeSearchEnforced;
  final String youtubeRestrictedMode;

  const WebFilterRule({
    this.blockedCategories = const [],
    this.allowedDomains = const [],
    this.blockedDomains = const [],
    this.safeSearchEnforced = true,
    this.youtubeRestrictedMode = 'strict',
  });

  factory WebFilterRule.fromJson(Map<String, dynamic> json) => WebFilterRule(
        blockedCategories: _strList(json['blockedCategories']),
        allowedDomains: _strList(json['allowedDomains']),
        blockedDomains: _strList(json['blockedDomains']),
        safeSearchEnforced: _bool(json['safeSearchEnforced'], true),
        youtubeRestrictedMode: _str(json['youtubeRestrictedMode'], 'strict'),
      );

  Map<String, dynamic> toJson() => {
        'blockedCategories': blockedCategories,
        'allowedDomains': allowedDomains,
        'blockedDomains': blockedDomains,
        'safeSearchEnforced': safeSearchEnforced,
        'youtubeRestrictedMode': youtubeRestrictedMode,
      };

  WebFilterRule copyWith({
    List<String>? blockedCategories,
    List<String>? allowedDomains,
    List<String>? blockedDomains,
    bool? safeSearchEnforced,
    String? youtubeRestrictedMode,
  }) =>
      WebFilterRule(
        blockedCategories: blockedCategories ?? this.blockedCategories,
        allowedDomains: allowedDomains ?? this.allowedDomains,
        blockedDomains: blockedDomains ?? this.blockedDomains,
        safeSearchEnforced: safeSearchEnforced ?? this.safeSearchEnforced,
        youtubeRestrictedMode:
            youtubeRestrictedMode ?? this.youtubeRestrictedMode,
      );
}

/// Per-app policy. `action` is allow/block/time_limit; `dailyLimitMinutes`
/// is only meaningful for time_limit.
@immutable
class AppRule {
  final String packageId;
  final String appName;
  final String action;
  final int? dailyLimitMinutes;

  const AppRule(
      {required this.packageId,
      required this.appName,
      this.action = 'allow',
      this.dailyLimitMinutes});

  factory AppRule.fromJson(Map<String, dynamic> json) => AppRule(
        packageId: _str(json['packageId']),
        appName: _str(json['appName']),
        action: _str(json['action'], 'allow'),
        dailyLimitMinutes: json['dailyLimitMinutes'] == null
            ? null
            : _int(json['dailyLimitMinutes']),
      );

  Map<String, dynamic> toJson() => {
        'packageId': packageId,
        'appName': appName,
        'action': action,
        if (dailyLimitMinutes != null) 'dailyLimitMinutes': dailyLimitMinutes,
      };
}

/// Roadmap 3.4: one launcher-visible app reported by a child device
/// (`GET /v1/devices/:id/apps`). `isSystem` is the OS system flag; the list
/// carries no usage, launch counts or icons.
@immutable
class InstalledApp {
  final String packageId;
  final String label;
  final bool isSystem;

  /// Issue #199 item 5: whether Android treats this package as essential (dialer, HOME, the agent).
  ///
  /// **Tri-state on purpose.** `true` means the phone reported it and the row must not accept a rule;
  /// `false` means it reported it is not; **`null` means it has not reported** — an older agent, the iOS
  /// agent, or a row written before the field existed. The picker treats `null` exactly as it did
  /// before this field: selectable, with no label. A stale row must not claim either answer.
  final bool? essential;

  /// U33 (#868): a URL the server serves this app's icon from, or null while it has not arrived.
  ///
  /// Null is the normal state until the child agent uploads icons (`kimi/u33-app-icons`): the picker
  /// draws a letter avatar in the brand tint for null, never a blank square. The field is additive, so
  /// an older server answer simply leaves it null and nothing else in the row changes.
  final String? iconUrl;

  const InstalledApp({
    required this.packageId,
    required this.label,
    this.isSystem = false,
    this.essential,
    this.iconUrl,
  });

  factory InstalledApp.fromJson(Map<String, dynamic> json) {
    final packageId = _str(json['packageId']);
    final label = _str(json['label']).trim();
    final rawEssential = json['essential'];
    final rawIcon = _strOrNull(json['iconUrl'])?.trim();
    return InstalledApp(
      packageId: packageId,
      // The API already falls back to the package id; repeat it so a hand-written
      // fixture cannot render an empty row.
      label: label.isEmpty ? packageId : label,
      isSystem: _bool(json['isSystem']),
      // Absent and explicit null both mean "not reported"; anything that is not a bool is not a claim.
      essential: rawEssential is bool ? rawEssential : null,
      // An empty string is not a URL: treat it as "no icon yet" so the row draws its letter avatar.
      iconUrl: rawIcon == null || rawIcon.isEmpty ? null : rawIcon,
    );
  }
}

/// The union of a child's devices' installed-app reports. A child with two
/// devices sees one merged list; the first device that names a package wins.
@immutable
class InstalledAppsReport {
  final List<InstalledApp> apps;
  final int version;
  final DateTime? reportedAt;
  final bool truncated;

  const InstalledAppsReport({
    this.apps = const [],
    this.version = 1,
    this.reportedAt,
    this.truncated = false,
  });

  factory InstalledAppsReport.fromJson(Map<String, dynamic> json) =>
      InstalledAppsReport(
        apps: [
          for (final m in _mapList(json['apps'])) InstalledApp.fromJson(m)
        ],
        version: _int(json['version'], 1),
        reportedAt: DateTime.tryParse(_str(json['reportedAt'])),
        truncated: _bool(json['truncated']),
      );

  /// Merge another device's report into this one: dedupe by package id, keep
  /// the newest `reportedAt`, and sort by label then package for a stable UI.
  InstalledAppsReport merge(InstalledAppsReport other) {
    final byPackage = <String, InstalledApp>{};
    for (final app in [...apps, ...other.apps]) {
      byPackage.putIfAbsent(app.packageId, () => app);
    }
    final merged = byPackage.values.toList()
      ..sort((a, b) {
        final byLabel = a.label.toLowerCase().compareTo(b.label.toLowerCase());
        return byLabel != 0 ? byLabel : a.packageId.compareTo(b.packageId);
      });
    final a = reportedAt;
    final b = other.reportedAt;
    final newest = a == null ? b : (b == null || !b.isAfter(a) ? a : b);
    return InstalledAppsReport(
      apps: merged,
      version: version >= other.version ? version : other.version,
      reportedAt: newest,
      truncated: truncated || other.truncated,
    );
  }
}

/// U33 (#868): one device's installed-app report, kept apart so the picker can group rows under the
/// device that reported them. A child with two Android phones gets two of these; a phone that has not
/// reported arrives with an empty [report] (and its own empty state), never as a missing entry.
@immutable
class DeviceApps {
  final String deviceId;

  /// The device's display name. Today that is the model string the phone reported (`Pixel 7a`); a
  /// user-set name needs an API field that does not exist yet (asked on #868).
  final String label;

  final InstalledAppsReport report;

  /// #442: the phone says its app list is switched off, so an empty [report] is not "no apps".
  final bool appInfoOff;

  const DeviceApps({
    required this.deviceId,
    required this.label,
    this.report = const InstalledAppsReport(),
    this.appInfoOff = false,
  });
}

/// A named time window (homework, dinner, ...). Times are "HH:mm"; `days`
/// is ISO weekday numbers (1=Mon ... 7=Sun).
@immutable
class Routine {
  final String id;
  final String name;
  final String startTime;
  final String endTime;
  final List<int> days;
  final List<String> blockedApps;
  final List<String> allowedApps;

  const Routine({
    required this.id,
    required this.name,
    required this.startTime,
    required this.endTime,
    this.days = const [],
    this.blockedApps = const [],
    this.allowedApps = const [],
  });

  factory Routine.fromJson(Map<String, dynamic> json) => Routine(
        id: _str(json['id']),
        name: _str(json['name']),
        startTime: _str(json['startTime']),
        endTime: _str(json['endTime']),
        days: _intList(json['days']),
        blockedApps: _strList(json['blockedApps']),
        allowedApps: _strList(json['allowedApps']),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'startTime': startTime,
        'endTime': endTime,
        'days': days,
        'blockedApps': blockedApps,
        'allowedApps': allowedApps,
      };
}

/// Full ruleset for one child (the unit exchanged with `/v1/rules/:childId`).
@immutable
class RuleSet {
  final String id;
  final String childId;
  final ScreenTimeRule screenTime;
  final WebFilterRule webFilter;
  final List<AppRule> appRules;
  final List<Routine> routines;
  final Map<String, bool> socialMonitoring;
  final List<String> contactAllowlist;
  final List<String> alwaysAllowedApps;

  /// ADR-0037 PR B3: iPhone app groups this child's parent blocked, by the id the phone reported. Carried
  /// through every read-modify-write so a save from any screen keeps them (the server also keeps them when the
  /// field is absent, for older apps).
  final List<AppGroupRule> appGroupRules;
  final DateTime? updatedAt;
  final int? rulesVersion;
  final String? socialMonitoringOrigin;

  /// #1372, from the server and never sent back: whether this family can have the list of calls and texts, and whether
  /// texts can be checked for signs of danger. An older server doesn't say, and that is no.
  final bool callTextListAvailable;
  final bool textCheckAvailable;

  /// Switches that came with something else than on or off. They are never shown as off.
  final Set<String> unreadableSwitches;

  const RuleSet({
    this.id = '',
    this.childId = '',
    this.screenTime = const ScreenTimeRule(),
    this.webFilter = const WebFilterRule(),
    this.appRules = const [],
    this.routines = const [],
    this.socialMonitoring = const {},
    this.contactAllowlist = const [],
    this.alwaysAllowedApps = const [],
    this.appGroupRules = const [],
    this.updatedAt,
    this.rulesVersion,
    this.socialMonitoringOrigin,
    this.callTextListAvailable = false,
    this.textCheckAvailable = false,
    this.unreadableSwitches = const {},
  });

  factory RuleSet.fromJson(Map<String, dynamic> json) {
    final root = json['ruleSet'] is Map
        ? Map<String, dynamic>.from(json['ruleSet'] as Map)
        : json;
    final social = root['socialMonitoring'] is Map
        ? Map<String, dynamic>.from(root['socialMonitoring'] as Map)
        : const <String, dynamic>{};
    return RuleSet(
      id: _str(root['id']),
      childId: _str(root['childId']),
      screenTime: root['screenTime'] is Map
          ? ScreenTimeRule.fromJson(
              Map<String, dynamic>.from(root['screenTime'] as Map))
          : const ScreenTimeRule(),
      webFilter: root['webFilter'] is Map
          ? WebFilterRule.fromJson(
              Map<String, dynamic>.from(root['webFilter'] as Map))
          : const WebFilterRule(),
      appRules: [
        for (final m in _mapList(root['appRules'])) AppRule.fromJson(m)
      ],
      routines: [
        for (final m in _mapList(root['routines'])) Routine.fromJson(m)
      ],
      // NOTE: apps absent from the map default to ON in the UI (spec #2).
      socialMonitoring: {
        for (final e in social.entries) e.key: e.value == true
      },
      contactAllowlist: _strList(root['contactAllowlist']),
      alwaysAllowedApps: _strList(root['alwaysAllowedApps']),
      appGroupRules: [
        for (final m in _mapEntries(root['appGroupRules']))
          if (AppGroupRule.tryFromJson(m) case final rule?) rule,
      ],
      updatedAt: DateTime.tryParse(_str(root['updatedAt'])),
      rulesVersion: root['rulesVersion'] is num ? _int(root['rulesVersion']) : null,
      socialMonitoringOrigin: _strOrNull(root['socialMonitoringOrigin']),
      callTextListAvailable: root['textFeatures'] is Map && (root['textFeatures'] as Map)['callTextList'] == true,
      textCheckAvailable: root['textFeatures'] is Map && (root['textFeatures'] as Map)['textCheck'] == true,
      unreadableSwitches: {
        for (final e in social.entries)
          if (e.value is! bool) e.key
      },
    );
  }

  /// The complete ruleset body.
  Map<String, dynamic> toJson() => {
        'screenTime': screenTime.toJson(),
        'webFilter': webFilter.toJson(),
        'appRules': [for (final r in appRules) r.toJson()],
        'routines': [for (final r in routines) r.toJson()],
        'socialMonitoring': socialMonitoring,
        'contactAllowlist': contactAllowlist,
        'alwaysAllowedApps': alwaysAllowedApps,
        'appGroupRules': [for (final r in appGroupRules) r.toJson()],
      };

  /// Changes to send to the server's rules PATCH endpoint.
  ///
  /// The endpoint merges screen time and web filter by field. Keep an
  /// unchanged bedtime or school window out of the patch so the API only
  /// checks for overlap when a parent edits a schedule.
  Map<String, dynamic> changesFrom(RuleSet saved) {
    final before = saved.toJson();
    final after = toJson();
    final patch = _changedFields(before, after);
    for (final section in ['screenTime', 'webFilter']) {
      if (!patch.containsKey(section)) continue;
      patch[section] = _changedFields(
        before[section] as Map<String, dynamic>,
        after[section] as Map<String, dynamic>,
      );
    }
    return patch;
  }

  static Map<String, dynamic> _changedFields(
    Map<String, dynamic> before,
    Map<String, dynamic> after,
  ) =>
      {
        for (final field in after.entries)
          if (jsonEncode(before[field.key]) != jsonEncode(field.value))
            field.key: field.value,
      };

  /// A copy with only the fields given changed; every other field, [appGroupRules] included, is kept.
  RuleSet copyWith({
    ScreenTimeRule? screenTime,
    WebFilterRule? webFilter,
    List<AppRule>? appRules,
    List<Routine>? routines,
    Map<String, bool>? socialMonitoring,
    List<String>? contactAllowlist,
    List<String>? alwaysAllowedApps,
    List<AppGroupRule>? appGroupRules,
  }) =>
      RuleSet(
        id: id,
        childId: childId,
        screenTime: screenTime ?? this.screenTime,
        webFilter: webFilter ?? this.webFilter,
        appRules: appRules ?? this.appRules,
        routines: routines ?? this.routines,
        socialMonitoring: socialMonitoring ?? this.socialMonitoring,
        contactAllowlist: contactAllowlist ?? this.contactAllowlist,
        alwaysAllowedApps: alwaysAllowedApps ?? this.alwaysAllowedApps,
        appGroupRules: appGroupRules ?? this.appGroupRules,
        updatedAt: updatedAt,
      );
}

/// ADR-0037 PR B3: a rule on one iPhone app group. `block` is the only action (limits are PR C).
@immutable
class AppGroupRule {
  final String groupId;
  final String action;

  const AppGroupRule({required this.groupId, this.action = 'block'});

  /// Null for an entry this app does not understand, so one odd row never costs the others.
  static AppGroupRule? tryFromJson(Map<String, dynamic> json) {
    final id = _str(json['groupId']);
    final action = _str(json['action']);
    if (id.isEmpty || action != 'block') return null;
    return AppGroupRule(groupId: id, action: action);
  }

  Map<String, dynamic> toJson() => {'groupId': groupId, 'action': action};
}

/// ADR-0037: one app group as the iPhone reported it (`DeviceSetup.groups`): an id, the label the parent typed
/// on the phone, and counts only. The parent app never learns which apps are in it.
@immutable
class AppGroupReport {
  final String id;
  final String label;
  final int apps;
  final int categories;
  final int sites;

  const AppGroupReport(
      {required this.id,
      required this.label,
      this.apps = 0,
      this.categories = 0,
      this.sites = 0});

  static AppGroupReport? tryFromJson(Map<String, dynamic> json) {
    final id = _str(json['id']);
    final label = _str(json['label']);
    if (id.isEmpty || label.isEmpty) return null;
    return AppGroupReport(
      id: id,
      label: label,
      apps: _int(json['apps']),
      categories: _int(json['categories']),
      sites: _int(json['sites']),
    );
  }
}

/// #1305 item 7 (ADR-0053): one surrounding redacted message line in a flagged concern's
/// 3-before / 3-after conversation context (`direction`: `inbound` | `outbound` | `unknown`).
@immutable
class SocialContextLine {
  final String text;
  final String direction;

  const SocialContextLine({
    required this.text,
    required this.direction,
  });

  bool get isOutbound => direction == 'outbound';

  static List<SocialContextLine> listFromJson(dynamic raw) {
    if (raw is! List) return const [];
    final out = <SocialContextLine>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final text = _str(entry['text']).trim();
      final direction = _str(entry['direction']).trim().toLowerCase();
      if (text.isEmpty) continue;
      if (direction != 'inbound' &&
          direction != 'outbound' &&
          direction != 'unknown') continue;
      out.add(SocialContextLine(text: text, direction: direction));
    }
    return out;
  }
}

/// A flagged social-monitoring event from the encrypted vault (features #2/#24).
/// `severity` is info/warning/critical; `concernTypes` are free-form tags.
@immutable
class SocialConcernEvent {
  final String id;
  final String app;
  final String contact;
  final bool contactUncertain;
  final String severity;
  final String preview;
  final String? flaggedDirection;
  /// #1575: true/false reported by Full SMS from the raw sender address; null when absent.
  final bool? senderIsService;
  final List<SocialContextLine> contextBefore;
  final List<SocialContextLine> contextAfter;
  final List<String> concernTypes;
  final DateTime? createdAt;
  final String? latestFeedbackVerdict;
  final String? latestFeedbackParentDisplayName;
  final DateTime? latestFeedbackFirstVotedAt;
  final DateTime? latestFeedbackLastChangedAt;
  final String? ownFeedbackVerdict;
  final DateTime? ownFeedbackFirstVotedAt;
  final DateTime? ownFeedbackLastChangedAt;

  bool get hasContext => contextBefore.isNotEmpty || contextAfter.isNotEmpty;

  const SocialConcernEvent({
    required this.id,
    required this.app,
    required this.contact,
    this.contactUncertain = false,
    required this.severity,
    required this.preview,
    this.flaggedDirection,
    this.senderIsService,
    this.contextBefore = const [],
    this.contextAfter = const [],
    this.concernTypes = const [],
    this.createdAt,
    this.latestFeedbackVerdict,
    this.latestFeedbackParentDisplayName,
    this.latestFeedbackFirstVotedAt,
    this.latestFeedbackLastChangedAt,
    this.ownFeedbackVerdict,
    this.ownFeedbackFirstVotedAt,
    this.ownFeedbackLastChangedAt,
  });

  factory SocialConcernEvent.fromJson(Map<String, dynamic> json) {
    final latestFeedback = json['latestFeedback'];
    final feedback =
        latestFeedback is Map ? latestFeedback : const <String, dynamic>{};
    final verdict = _str(feedback['verdict']);
    final parentDisplayName = _str(feedback['parentDisplayName']);
    final ownFeedback = json['ownFeedback'];
    final own = ownFeedback is Map ? ownFeedback : const <String, dynamic>{};
    final ownVerdict = _str(own['verdict']);
    final rawDir = _str(json['flaggedDirection'] ?? json['direction'])
        .trim()
        .toLowerCase();
    final flaggedDirection =
        (rawDir == 'inbound' || rawDir == 'outbound') ? rawDir : null;
    return SocialConcernEvent(
      id: _str(json['id']),
      app: _str(json['app']),
      contact: _str(json['contact']),
      contactUncertain: _bool(json['contactUncertain']),
      severity: _str(json['severity'], 'info'),
      preview: _str(json['preview']),
      flaggedDirection: flaggedDirection,
      senderIsService:
          json['senderIsService'] is bool ? json['senderIsService'] as bool : null,
      contextBefore: SocialContextLine.listFromJson(json['contextBefore']),
      contextAfter: SocialContextLine.listFromJson(json['contextAfter']),
      concernTypes: _strList(json['concernTypes']),
      createdAt: DateTime.tryParse(_str(json['createdAt'])),
      latestFeedbackVerdict: verdict.isEmpty ? null : verdict,
      latestFeedbackParentDisplayName:
          parentDisplayName.isEmpty ? null : parentDisplayName,
      latestFeedbackFirstVotedAt:
          DateTime.tryParse(_str(feedback['firstVotedAt'])),
      latestFeedbackLastChangedAt:
          DateTime.tryParse(_str(feedback['lastChangedAt'])),
      ownFeedbackVerdict: ownVerdict.isEmpty ? null : ownVerdict,
      ownFeedbackFirstVotedAt: DateTime.tryParse(_str(own['firstVotedAt'])),
      ownFeedbackLastChangedAt: DateTime.tryParse(_str(own['lastChangedAt'])),
    );
  }
}

/// A flagged search query event (Track 1 & 2 content monitoring).
@immutable
class SearchEventItem {
  final String id;
  final String engine;
  final String query;
  final String severity;
  final List<String> concernTypes;
  final DateTime? createdAt;

  const SearchEventItem({
    required this.id,
    required this.engine,
    required this.query,
    required this.severity,
    this.concernTypes = const [],
    this.createdAt,
  });

  factory SearchEventItem.fromJson(Map<String, dynamic> json) =>
      SearchEventItem(
        id: _str(json['id']),
        engine: _str(json['engine'], 'search'),
        query: _str(json['query']),
        severity: _str(json['severity'], 'info'),
        concernTypes: _strList(json['concernTypes']),
        createdAt: DateTime.tryParse(_str(json['createdAt'])),
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'engine': engine,
        'query': query,
        'severity': severity,
        'concernTypes': concernTypes,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
      };
}

/// One persisted call/SMS activity entry (feature #6). `payload` holds
/// `{number, durationSec, direction}` for calls and `{number, bodyPreview}`
/// for texts; extra keys are preserved and ignored.
@immutable
class ActivityEvent {
  final String id;
  final String type;
  final Map<String, dynamic> payload;
  final DateTime? ts;

  const ActivityEvent(
      {required this.id, required this.type, this.payload = const {}, this.ts});

  factory ActivityEvent.fromJson(Map<String, dynamic> json) => ActivityEvent(
        id: _str(json['id']),
        type: _str(json['type']),
        payload: json['payload'] is Map
            ? Map<String, dynamic>.from(json['payload'] as Map)
            : const {},
        ts: DateTime.tryParse(_str(json['ts'] ?? json['createdAt'])),
      );

  String? get number =>
      payload['number'] is String ? payload['number'] as String : null;

  /// Issue 4.5: **null when the agent sent no duration** — a missed call carries none, and reading that
  /// as 0 renders "0:00", which says the call connected and ended instantly.
  int? get durationSec {
    final v = payload['durationSec'];
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v);
    return null;
  }

  String get direction => _str(payload['direction']);

  /// Which app produced the call, when it was not the phone itself. `whatsapp` today (roadmap 4.5);
  /// absent on every row the call log wrote, so old rows keep their meaning.
  String? get source {
    final v = payload['source'];
    return v is String && v.isNotEmpty ? v : null;
  }

  /// True when the caller phone measured the call from notifications rather than timing it, so the
  /// screen can say "about" instead of claiming a measurement.
  bool get durationApprox => payload['durationApprox'] == true;

  String get bodyPreview => _str(payload['bodyPreview']);
}

/// One location sample from a device.
@immutable
class LocationPing {
  final String deviceId;
  final double lat;
  final double lng;
  final double accuracyM;
  final DateTime? timestamp;

  const LocationPing(
      {required this.deviceId,
      required this.lat,
      required this.lng,
      this.accuracyM = 0,
      this.timestamp});

  factory LocationPing.fromJson(Map<String, dynamic> json) => LocationPing(
        deviceId: _str(json['deviceId']),
        lat: (json['lat'] as num?)?.toDouble() ?? 0,
        lng: (json['lng'] as num?)?.toDouble() ?? 0,
        accuracyM: (json['accuracyM'] as num?)?.toDouble() ?? 0,
        timestamp: DateTime.tryParse(_str(json['timestamp'])),
      );
}

/// A named geofence circle around a lat/lng point. `routineId` optionally
/// binds a routine that agents auto-apply while the child is inside (#23).
@immutable
class Geofence {
  final String id;
  final String childId;
  final String label;
  final double lat;
  final double lng;
  final double radiusM;
  final bool notifyOnEnter;
  final bool notifyOnExit;
  final String? routineId;

  const Geofence({
    required this.id,
    required this.childId,
    required this.label,
    required this.lat,
    required this.lng,
    this.radiusM = 100,
    this.notifyOnEnter = true,
    this.notifyOnExit = true,
    this.routineId,
  });

  factory Geofence.fromJson(Map<String, dynamic> json) => Geofence(
        id: _str(json['id']),
        childId: _str(json['childId']),
        label: _str(json['label']),
        lat: (json['lat'] as num?)?.toDouble() ?? 0,
        lng: (json['lng'] as num?)?.toDouble() ?? 0,
        radiusM: (json['radiusM'] as num?)?.toDouble() ?? 100,
        notifyOnEnter: _bool(json['notifyOnEnter'], true),
        notifyOnExit: _bool(json['notifyOnExit'], true),
        routineId: _strOrNull(json['routineId']),
      );
}

/// A family invite (feature #13). `status` is pending/accepted/revoked;
/// `permissions` is a subset of rules/location/alerts/social.
@immutable
class FamilyInvite {
  final String id;
  final String email;
  final String role;
  final String status;
  final List<String> permissions;
  final DateTime? createdAt;

  const FamilyInvite({
    required this.id,
    required this.email,
    this.role = 'guardian',
    this.status = 'pending',
    this.permissions = const [],
    this.createdAt,
  });

  factory FamilyInvite.fromJson(Map<String, dynamic> json) => FamilyInvite(
        id: _str(json['id']),
        email: _str(json['email']),
        role: _str(json['role'], 'guardian'),
        status: _str(json['status'], 'pending'),
        permissions: _strList(json['permissions']),
        createdAt: DateTime.tryParse(_str(json['createdAt'])),
      );
}

/// A safety/security alert. `severity` is info/warning/critical;
/// `category` is one of the shared-types Alert categories.
/// Issue #672: where an SOS was sent from, read from the alert's metadata.
///
/// The child agent writes five flat keys (`SosLocationPolicy` in `apps/child-android`) and
/// `services/api/src/lib/alertLocation.ts` stores them normalised — numbers, ISO time. This is the one
/// place the app interprets them, and it is deliberately forgiving: a stored fix that does not describe a
/// point is `null`, so an alert is never lost to a location it could not read.
///
/// No place name: this app has no reverse geocoder (`family_map_screen.dart` calls that a non-goal), so
/// "near" means the coordinates. The age is what makes that honest.
@immutable
class AlertFix {
  final double lat;
  final double lng;

  /// Horizontal accuracy in metres, when the phone knew it.
  final double? accuracyM;

  /// When the platform took the fix, when the alert dated it.
  final DateTime? takenAt;

  /// How old the fix was when the SOS was sent, when the phone said so.
  final Duration? age;

  const AlertFix(
      {required this.lat,
      required this.lng,
      this.accuracyM,
      this.takenAt,
      this.age});

  /// The fix in [metadata], or null when there is no usable one.
  static AlertFix? fromMetadata(Map<String, dynamic> metadata) {
    final lat = _doubleOrNull(metadata['lat']);
    final lng = _doubleOrNull(metadata['lng']);
    // A half fix is not a fix: one axis cannot place a pin, so it must not place a wrong one.
    if (lat == null || lng == null) return null;
    if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    final accuracy = _doubleOrNull(metadata['accuracyM']);
    final ageSeconds = _doubleOrNull(metadata['ageSeconds']);
    // Same rule as the server: an age that leads back before 2001 is a broken number, so it is not known (#2036).
    final maxAgeSeconds =
        DateTime.now().difference(DateTime.utc(2001, 9, 9)).inSeconds;
    return AlertFix(
      lat: lat,
      lng: lng,
      accuracyM: accuracy != null && accuracy >= 0 ? accuracy : null,
      takenAt: DateTime.tryParse(_strOrNull(metadata['takenAt']) ?? ''),
      age: ageSeconds != null &&
              ageSeconds >= 0 &&
              ageSeconds < maxAgeSeconds
          ? Duration(seconds: ageSeconds.round())
          : null,
    );
  }

  /// The coordinates as the parent reads them: **five** decimals, about one metre.
  ///
  /// Five, not six, and the same five in [copyText]: a parent reading the screen aloud while someone else
  /// pastes the copied text must not see two different numbers for the same fix (UI/UX Bureau, #743).
  String get coordsText => copyText;

  /// What "Copy coordinates" puts on the clipboard. Identical to [coordsText] on purpose — one number,
  /// one place to change it.
  String get copyText => '${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)}';

  /// U+2066 (LRI) … U+2069 (PDI) around [coordsText], in **code** and for every language (#672 Arabic
  /// Language Bureau): in a right-to-left line the two numbers are two separate left-to-right runs, so
  /// without the isolate they are laid out from the right and the pair draws longitude first — a parent
  /// who reads the line aloud or types it into a map lands in another country. The marks do not go into
  /// the ARB: they are direction, not words.
  String get isolatedCoords => '\u2066$coordsText\u2069';

  /// How old the fix is *now*: the platform time when the alert dated it (a cache older than the alert is
  /// then aged past what the phone thought), else the phone's own figure plus the time since the alert, so
  /// a notification read ten minutes later does not claim the fix is still fresh. The phone measured its figure
  /// at the press, so without the press ([alertCreatedAt] null) the age is not known.
  Duration? ageAt(DateTime now, {DateTime? alertCreatedAt}) {
    final taken = takenAt;
    if (taken != null) {
      final byTime = now.difference(taken);
      return byTime.isNegative ? Duration.zero : byTime;
    }
    final sent = age;
    final created = alertCreatedAt;
    if (sent == null || created == null) return null;
    final since = now.difference(created);
    return sent + (since.isNegative ? Duration.zero : since);
  }
}

/// The first decision saved by the server for a daily-limit time request.
@immutable
class TimeRequestResolution {
  final int? grantedMinutes;
  final String actorName;
  final DateTime resolvedAt;
  final bool? decidedByViewer;

  const TimeRequestResolution({
    required this.grantedMinutes,
    required this.actorName,
    required this.resolvedAt,
    this.decidedByViewer,
  });

  static TimeRequestResolution? fromJson(Object? json,
      {bool ownSubmission = false}) {
    if (json is! Map) return null;
    final minutes = json['minutes'];
    final grantedMinutes = switch (json['action']) {
      'grant' when minutes == 15 => 15,
      'grant' when minutes == 30 => 30,
      'grant' when minutes == 60 => 60,
      'decline' when minutes == null => null,
      _ => -1,
    };
    final resolvedAt = DateTime.tryParse(_str(json['resolvedAt']));
    if (grantedMinutes == -1 || resolvedAt == null) return null;
    final viewer = json['decidedByViewer'];
    return TimeRequestResolution(
      grantedMinutes: grantedMinutes,
      actorName: _str(json['actorName']).trim(),
      resolvedAt: resolvedAt,
      decidedByViewer: viewer is bool ? viewer : (ownSubmission ? true : null),
    );
  }
}

@immutable
class AccessRequestResolution {
  final String action;
  final String actorName;
  final String actorParentId;
  final DateTime resolvedAt;

  const AccessRequestResolution({
    required this.action,
    required this.actorName,
    required this.actorParentId,
    required this.resolvedAt,
  });

  static AccessRequestResolution? fromJson(Object? json) {
    if (json is! Map) return null;
    final action = _str(json['action']);
    final resolvedAt = DateTime.tryParse(_str(json['resolvedAt']));
    if ((action != 'allowed' && action != 'kept_blocked') ||
        resolvedAt == null) {
      return null;
    }
    return AccessRequestResolution(
      action: action,
      actorName: _str(json['actorName']).trim(),
      actorParentId: _str(json['actorParentId']),
      resolvedAt: resolvedAt,
    );
  }
}

/// One alert as the parent app reads it. [AlertFix] is #672: the SOS's own location, when it has one.
@immutable
class Alert {
  final String id;
  final String childId;
  final String? deviceId;
  final String severity;
  final String category;
  final String title;
  final String body;
  final Map<String, dynamic> metadata;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? lastActivityAt;
  final bool acknowledged;
  final int attemptCount;
  final TimeRequestResolution? timeRequestResolution;
  final AccessRequestResolution? accessRequestResolution;
  /// Server-computed family-local calendar day (`yyyy-mm-dd`) for daily-limit time requests (#1602).
  final String? timeRequestDay;
  /// Server-computed expiry flag (`true` once the request's family-local day has passed, #1602).
  final bool timeRequestExpired;

  const Alert({
    required this.id,
    required this.childId,
    this.deviceId,
    required this.severity,
    required this.category,
    required this.title,
    required this.body,
    this.metadata = const {},
    this.createdAt,
    this.updatedAt,
    this.lastActivityAt,
    this.acknowledged = false,
    this.attemptCount = 1,
    this.timeRequestResolution,
    this.accessRequestResolution,
    this.timeRequestDay,
    this.timeRequestExpired = false,
  });

  factory Alert.fromJson(Map<String, dynamic> json) => Alert(
        id: _str(json['id']),
        childId: _str(json['childId']),
        deviceId: _strOrNull(json['deviceId']),
        severity: _str(json['severity'], 'info'),
        category: _str(json['category']),
        title: _str(json['title']),
        body: _str(json['body']),
        metadata: json['metadata'] is Map
            ? Map<String, dynamic>.from(json['metadata'] as Map)
            : const {},
        createdAt: DateTime.tryParse(_str(json['createdAt'])),
        updatedAt: DateTime.tryParse(_str(json['updatedAt'])),
        lastActivityAt: DateTime.tryParse(_str(json['lastActivityAt'])),
        acknowledged: _bool(json['acknowledged']),
        attemptCount: _int(json['attemptCount'], 1),
        timeRequestResolution:
            TimeRequestResolution.fromJson(json['timeRequestResolution']),
        accessRequestResolution:
            AccessRequestResolution.fromJson(json['accessRequestResolution']),
        timeRequestDay: _strOrNull(json['timeRequestDay']),
        timeRequestExpired: _bool(json['timeRequestExpired']),
      );

  Alert copyWith({
    Map<String, dynamic>? metadata,
    DateTime? updatedAt,
    DateTime? lastActivityAt,
    bool? acknowledged,
    int? attemptCount,
    TimeRequestResolution? timeRequestResolution,
    AccessRequestResolution? accessRequestResolution,
    String? timeRequestDay,
    bool? timeRequestExpired,
  }) =>
      Alert(
        id: id,
        childId: childId,
        deviceId: deviceId,
        severity: severity,
        category: category,
        title: title,
        body: body,
        metadata: metadata ?? this.metadata,
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        lastActivityAt: lastActivityAt ?? this.lastActivityAt,
        acknowledged: acknowledged ?? this.acknowledged,
        attemptCount: attemptCount ?? this.attemptCount,
        timeRequestResolution:
            timeRequestResolution ?? this.timeRequestResolution,
        accessRequestResolution:
            accessRequestResolution ?? this.accessRequestResolution,
        timeRequestDay: timeRequestDay ?? this.timeRequestDay,
        timeRequestExpired: timeRequestExpired ?? this.timeRequestExpired,
      );

  int? get requestedScreenTimeMinutes {
    if (category != 'app_blocked' ||
        metadata['requestType'] != 'time' ||
        metadata['reason'] != 'daily_limit') {
      return null;
    }
    return switch (metadata['minutes']) {
      15 || '15' => 15,
      30 || '30' => 30,
      60 || '60' => 60,
      _ => null,
    };
  }

  /// #1029: whether this alert is a social/gaming chat concern alert.
  bool get isSocialAlert =>
      category == 'social_concern' || category == 'gaming_chat';

  /// An SOS the parent has not resolved yet. The server has no SOS state of its own: the row is
  /// open until it is acknowledged, which is the app's one resolution act (`POST /v1/alerts/:id/ack`).
  /// "Dismiss all" never hides one, and the feed filter restores it even if a mark says otherwise.
  bool get isOpenSos => category == 'sos' && !acknowledged;

  static int? _positiveMetaInt(Map<String, dynamic> meta, List<String> keys) {
    for (final k in keys) {
      final v = meta[k];
      if (v is num && v.toInt() > 0) return v.toInt();
      if (v is String) {
        final parsed = int.tryParse(v.trim());
        if (parsed != null && parsed > 0) return parsed;
      }
    }
    return null;
  }

  /// #1029: explicit flagged message count from metadata (or `attemptCount` when > 1), else null.
  int? get socialFlaggedCount =>
      _positiveMetaInt(
          metadata, const ['flaggedCount', 'messageCount', 'count']) ??
      (attemptCount > 1 ? attemptCount : null);

  /// #1029: total flagged messages represented by this social alert (at least 1).
  int get socialMessageCount =>
      socialFlaggedCount ?? (attemptCount > 0 ? attemptCount : 1);

  /// #1029: distinct contact count from metadata (count only, never names on card/push).
  int? get socialContactCount {
    final explicit = _positiveMetaInt(
      metadata,
      const ['contactCount', 'distinctContactCount', 'contactsCount'],
    );
    if (explicit != null) return explicit;
    final contact = metadata['contact']?.toString().trim() ?? '';
    return contact.isNotEmpty ? 1 : null;
  }

  /// #1029: contact display name from metadata (as the child's app shows it), or null if absent/blank.
  String? get socialContactName =>
      socialSenderDisplayName(metadata['contact']?.toString());

  bool get contactUncertain => metadata['contactUncertain'] == true;

  /// #1575: boolean reported from raw Full SMS sender address, or null when not reported.
  bool? get senderIsService =>
      metadata['senderIsService'] is bool ? metadata['senderIsService'] as bool : null;

  /// #1029: latest flagged-message timestamp in the throttle window, if present.
  DateTime? get socialLatestAt {
    for (final k in const ['latestAt', 'lastAt', 'updatedAt']) {
      final raw = metadata[k];
      if (raw is String && raw.trim().isNotEmpty) {
        final parsed = DateTime.tryParse(raw.trim());
        if (parsed != null) return parsed;
      }
    }
    return lastActivityAt ?? updatedAt ?? createdAt;
  }

  /// When the child pressed SOS (#2027). The server works it out; without it, the arrival. See [sosPressKnown].
  DateTime? get sosPressedAt => _sosPressedAt ?? createdAt;

  DateTime? get _sosPressedAt =>
      DateTime.tryParse(_strOrNull(metadata['sosPressedAt']) ?? '');

  /// False when only the arrival is known, for example because the phone was restarted while the SOS waited. Then
  /// nothing may say "pressed at".
  bool get sosPressKnown => _sosPressedAt != null;

  /// The SOS reached OSRA well after it was pressed, for example because the phone was offline.
  bool get sosArrivedLate =>
      sosPressKnown && metadata['sosArrivedLate'] == true;

  /// #1029 / #1349: timestamp used for feed ordering and day grouping so in-place updated alerts move to top.
  /// Server `lastActivityAt` wins when present; legacy metadata (`latestAt`/`lastAt`/`updatedAt`) and
  /// `updatedAt`/`createdAt` remain fallbacks when `lastActivityAt` is absent.
  DateTime? get effectiveTimestamp =>
      lastActivityAt ?? socialLatestAt ?? updatedAt ?? createdAt;

  /// True when something happened on this alert after [other], another copy of it: one more attempt or
  /// message, or the same setup problem raised again. A resent notification changes neither.
  bool isNewerThan(Alert other) {
    if (attemptCount != other.attemptCount) {
      return attemptCount > other.attemptCount;
    }
    final mine = lastActivityAt, theirs = other.lastActivityAt;
    return mine != null && theirs != null && mine.isAfter(theirs);
  }

  /// #1349: authoritative grouped SocialEvent IDs linked to this alert (deduplicated, ordered).
  /// Falls back to `[primarySocialEventId, latestSourceEventId]` for alerts created before `sourceEventIds`.
  List<String> get socialSourceEventIds {
    final ordered = <String>[];
    final seen = <String>{};
    void addId(dynamic raw) {
      if (raw is! String) return;
      final trimmed = raw.trim();
      if (trimmed.isEmpty || !seen.add(trimmed)) return;
      ordered.add(trimmed);
    }

    final rawList = metadata['sourceEventIds'];
    if (rawList is List) {
      for (final item in rawList) {
        addId(item);
      }
    }
    addId(metadata['primarySocialEventId']);
    addId(metadata['latestSourceEventId']);
    return ordered;
  }

  /// #1430: newest SocialEvent ID linked to this alert (prefers `latestSourceEventId`,
  /// falling back to the last valid ID in stored `metadata['sourceEventIds']`, then
  /// `primarySocialEventId`). Reads stored `sourceEventIds` directly instead of
  /// `socialSourceEventIds` (which appends `primarySocialEventId`) so an older primary
  /// outside the retained list never wins over newer retained IDs.
  String? get newestSocialEventId {
    final latest = metadata['latestSourceEventId'];
    if (latest is String && latest.trim().isNotEmpty) return latest.trim();
    final rawList = metadata['sourceEventIds'];
    if (rawList is List) {
      for (var i = rawList.length - 1; i >= 0; i--) {
        final item = rawList[i];
        if (item is String && item.trim().isNotEmpty) return item.trim();
      }
    }
    final primary = metadata['primarySocialEventId'];
    if (primary is String && primary.trim().isNotEmpty) return primary.trim();
    return null;
  }

  /// #1029: true when this social alert carries running-count aggregate metadata (or attemptCount > 1)
  /// and an app name so the card/detail renders `socialAlertCountTitle` + `socialAlertCountSub`.
  bool get hasSocialCountSummary {
    if (!isSocialAlert) return false;
    final app = metadata['app']?.toString().trim() ?? '';
    if (app.isEmpty) return false;
    return socialFlaggedCount != null ||
        _positiveMetaInt(
              metadata,
              const ['contactCount', 'distinctContactCount', 'contactsCount'],
            ) !=
            null;
  }

  /// #1798: true when this social alert describes video/content activity
  /// (YouTube, YouTube Kids, `search:*`, or explicit `contentKind`/`videoId`)
  /// rather than chat messages. Falls back to known content app keys so legacy
  /// alerts written without `source` or `contentKind` metadata stay accurate.
  bool get isContentSocialAlert {
    final explicit =
        metadata['contentKind']?.toString().trim().toLowerCase() ?? '';
    if (explicit == 'content') return true;
    if (explicit == 'message') return false;
    final videoId = metadata['videoId']?.toString().trim() ?? '';
    if (videoId.isNotEmpty) return true;
    final app = metadata['app']?.toString().trim().toLowerCase() ?? '';
    return app == 'youtube' ||
        app == 'youtube_kids' ||
        app == 'com.google.android.youtube' ||
        app == 'com.google.android.apps.youtube.kids' ||
        app.startsWith('search:');
  }

  /// Issue #672: the fix an SOS carried, or null. Every other category has none — this reads metadata
  /// only, so the getter is safe on any alert.
  AlertFix? get location => AlertFix.fromMetadata(metadata);
}

/// Monotonic network-read counter for `/v1/alerts` responses within a single
/// `ProviderScope` / `ApiClient` / session generation.
///
/// Every live `GET /v1/alerts` reserves its sequence number via
/// [reserveRequestSeq] **before** awaiting the HTTP call and attaches an
/// [AlertReadProvenance] to the parsed response only if that HTTP call
/// succeeds. Views opened at `epoch.current` can then verify whether a
/// candidate lookup came from a live network request started strictly after
/// open in the same session context — never a pre-open cache hit, a pre-open
/// in-flight request, or a failed revalidation retaining an earlier value.
class AlertsNetworkEpoch {
  final int sessionGeneration;
  int _seq = 0;

  AlertsNetworkEpoch({required this.sessionGeneration});

  int get current => _seq;
  int reserveRequestSeq() => ++_seq;
}

/// Explicit provenance carried by a live `/v1/alerts` network response.
@immutable
class AlertReadProvenance {
  final AlertsNetworkEpoch epoch;
  final int startedSeq;
  final int sessionGeneration;

  const AlertReadProvenance({
    required this.epoch,
    required this.startedSeq,
    required this.sessionGeneration,
  });

  /// True only when this response came from a live HTTP request started
  /// strictly after [openedAtSeq] on the exact same [openedEpoch] and active
  /// [currentSessionGeneration].
  bool isPostOpenNetworkRead({
    required AlertsNetworkEpoch? openedEpoch,
    required int openedAtSeq,
    required int currentSessionGeneration,
  }) =>
      openedEpoch != null &&
      identical(epoch, openedEpoch) &&
      sessionGeneration == currentSessionGeneration &&
      epoch.sessionGeneration == currentSessionGeneration &&
      startedSeq > openedAtSeq;
}

/// One page of alerts from `GET /v1/alerts`.
@immutable
class AlertsPage {
  final List<Alert> items;
  final int total;
  final int page;
  final int limit;
  final AlertReadProvenance? readProvenance;

  const AlertsPage(
      {required this.items,
      required this.total,
      this.page = 1,
      this.limit = 20,
      this.readProvenance});

  factory AlertsPage.fromJson(
    dynamic json, {
    AlertReadProvenance? readProvenance,
  }) {
    if (json is List) {
      return AlertsPage(
        items: [
          for (final a in json)
            Alert.fromJson(Map<String, dynamic>.from(a as Map))
        ],
        total: json.length,
        readProvenance: readProvenance,
      );
    }
    final map = json is Map
        ? Map<String, dynamic>.from(json)
        : const <String, dynamic>{};
    final items = [for (final a in _mapList(map['items'])) Alert.fromJson(a)];
    final meta = map['meta'] is Map
        ? Map<String, dynamic>.from(map['meta'] as Map)
        : const <String, dynamic>{};
    return AlertsPage(
      items: items,
      total: _int(map['total'] ?? meta['total'], items.length),
      page: _int(map['page'] ?? meta['page'], 1),
      limit: _int(map['limit'] ?? meta['limit'], 20),
      readProvenance: readProvenance,
    );
  }
}

/// Verifiable parental consent record (COPPA/GDPR-K evidence).
@immutable
class ConsentRecord {
  final String id;
  final String childId;
  final String method;
  final String jurisdiction;
  final DateTime? grantedAt;
  final DateTime? expiresAt;
  final DateTime? revokedAt;
  final bool thirdPartySharing;

  const ConsentRecord({
    required this.id,
    required this.childId,
    required this.method,
    required this.jurisdiction,
    this.grantedAt,
    this.expiresAt,
    this.revokedAt,
    this.thirdPartySharing = false,
  });

  factory ConsentRecord.fromJson(Map<String, dynamic> json) => ConsentRecord(
        id: _str(json['id']),
        childId: _str(json['childId']),
        method: _str(json['method']),
        jurisdiction: _str(json['jurisdiction']),
        grantedAt: DateTime.tryParse(_str(json['grantedAt'])),
        expiresAt: DateTime.tryParse(_str(json['expiresAt'])),
        revokedAt: DateTime.tryParse(_str(json['revokedAt'])),
        thirdPartySharing: _bool(json['thirdPartySharing']),
      );
}

/// What the consent screen shows for one child. Derived from the server's
/// active/inactive answer plus the raw `records` history, so a withdrawn or
/// expired record is reported as such instead of as "no record".
enum ConsentState {
  active,
  expiring,
  expired,
  revoked,
  jurisdictionMismatch,
  none
}

/// `GET /v1/family/children/:id/consent` (ADR-0008). `records` is newest
/// first and includes revoked/expired rows.
@immutable
class ConsentStatus {
  static const expiringWindow = Duration(days: 14);

  final bool active;
  final String? reason;
  final String jurisdiction;
  final ConsentRecord? consent;
  final List<ConsentRecord> records;

  const ConsentStatus({
    required this.active,
    this.reason,
    this.jurisdiction = '',
    this.consent,
    this.records = const [],
  });

  factory ConsentStatus.fromJson(Map<String, dynamic> json) {
    final consent = json['consent'] is Map
        ? ConsentRecord.fromJson(
            Map<String, dynamic>.from(json['consent'] as Map))
        : null;
    return ConsentStatus(
      active: _bool(json['active']),
      reason: _strOrNull(json['reason']),
      jurisdiction: _str(json['jurisdiction']),
      consent: consent,
      records: [
        for (final r in _mapList(json['records'])) ConsentRecord.fromJson(r)
      ],
    );
  }

  /// The record the screen describes: the server's active one, else the
  /// newest row in the history.
  ConsentRecord? get current =>
      consent ?? (records.isEmpty ? null : records.first);

  /// The state at [now]; kept as a function so expiry is testable.
  ConsentState stateAt(DateTime now) {
    final record = current;
    if (active) {
      final expiresAt = record?.expiresAt;
      if (expiresAt != null &&
          !expiresAt.isBefore(now) &&
          expiresAt.difference(now) <= expiringWindow) {
        return ConsentState.expiring;
      }
      return ConsentState.active;
    }
    if (record != null && record.revokedAt != null) return ConsentState.revoked;
    final expiresAt = record?.expiresAt;
    if (expiresAt != null && !expiresAt.isAfter(now))
      return ConsentState.expired;
    if (reason == 'consent_jurisdiction_mismatch')
      return ConsentState.jurisdictionMismatch;
    return ConsentState.none;
  }

  ConsentState get state => stateAt(DateTime.now());
}

/// One entry of `ReportSummary.topApps` (feature #4).
@immutable
class TopApp {
  final String name;
  final int minutes;

  const TopApp({required this.name, required this.minutes});

  factory TopApp.fromJson(Map<String, dynamic> json) => TopApp(
        name: _str(json['name']),
        minutes: _int(json['minutes']),
      );
}

/// One entry of `ReportSummary.topBlockedDomains` (feature #4).
@immutable
class BlockedDomain {
  final String domain;
  final int count;

  const BlockedDomain({required this.domain, required this.count});

  factory BlockedDomain.fromJson(Map<String, dynamic> json) => BlockedDomain(
        domain: _str(json['domain']),
        count: _int(json['count']),
      );
}

/// `GET /v1/reports/summary` aggregate for one child and day range (#4).
@immutable
class ReportSummary {
  final int totalAppMinutes;
  final List<TopApp> topApps;
  final int urlVisits;
  final List<BlockedDomain> topBlockedDomains;
  final int socialConcerns;
  final int calls;
  final int sms;

  const ReportSummary({
    this.totalAppMinutes = 0,
    this.topApps = const [],
    this.urlVisits = 0,
    this.topBlockedDomains = const [],
    this.socialConcerns = 0,
    this.calls = 0,
    this.sms = 0,
    this.blockedDomainsVisible = false,
  });

  /// True when the server sent `topBlockedDomains` at all.
  ///
  /// The key is absent — not empty — when host names may not be shown: the
  /// site-names flag is off (`SITE_NAMES_ENABLED`), or the reader has no
  /// `social` permission (`services/api/src/routes/reports.ts`). P-12 must hide
  /// the whole recently-blocked list in that case rather than say "no sites".
  final bool blockedDomainsVisible;

  factory ReportSummary.fromJson(Map<String, dynamic> json) => ReportSummary(
        totalAppMinutes: _int(json['totalAppMinutes']),
        topApps: [
          for (final m in _mapList(json['topApps'])) TopApp.fromJson(m)
        ],
        urlVisits: _int(json['urlVisits']),
        topBlockedDomains: [
          for (final m in _mapList(json['topBlockedDomains']))
            BlockedDomain.fromJson(m)
        ],
        socialConcerns: _int(json['socialConcerns']),
        blockedDomainsVisible: json.containsKey('topBlockedDomains'),
        calls: _int(json['calls']),
        sms: _int(json['sms']),
      );

  /// True when there is nothing to chart or list for the selected range.
  bool get isEmpty =>
      totalAppMinutes == 0 &&
      topApps.isEmpty &&
      urlVisits == 0 &&
      topBlockedDomains.isEmpty &&
      socialConcerns == 0 &&
      calls == 0 &&
      sms == 0;
}

/// One app's usage and optional daily limit inside Insights v2 (#1305 item 14).
@immutable
class InsightsAppEntry {
  final String packageId;
  final String name;
  final String category;
  final int minutes;
  final int todayMinutes;
  final int? dailyLimitMinutes;

  const InsightsAppEntry({
    required this.packageId,
    required this.name,
    required this.category,
    this.minutes = 0,
    this.todayMinutes = 0,
    this.dailyLimitMinutes,
  });

  factory InsightsAppEntry.fromJson(Map<String, dynamic> json) =>
      InsightsAppEntry(
        packageId: _str(json['packageId']),
        name: _str(json['name'], _str(json['packageId'])),
        category: _str(json['category'], 'other'),
        minutes: _int(json['minutes']),
        todayMinutes: _int(json['todayMinutes']),
        dailyLimitMinutes: _intOrNull(json['dailyLimitMinutes']),
      );
}

/// Per-category rollup powering the Insights v2 donut chart and category view.
@immutable
class InsightsCategoryRollup {
  final String category;
  final int minutes;
  final int sharePct;
  final int appCount;
  final List<InsightsAppEntry> apps;

  const InsightsCategoryRollup({
    required this.category,
    this.minutes = 0,
    this.sharePct = 0,
    this.appCount = 0,
    this.apps = const [],
  });

  factory InsightsCategoryRollup.fromJson(Map<String, dynamic> json) {
    final apps = [
      for (final m in _mapList(json['apps'])) InsightsAppEntry.fromJson(m),
    ];
    return InsightsCategoryRollup(
      category: _str(json['category'], 'other'),
      minutes: _int(json['minutes']),
      sharePct: _int(json['sharePct']),
      appCount: _int(json['appCount'], apps.length),
      apps: apps,
    );
  }
}

/// One day on the Insights v2 daily trend line chart.
@immutable
class InsightsTrendPoint {
  final String day;
  final int minutes;
  final int limitMinutes;

  const InsightsTrendPoint({
    required this.day,
    this.minutes = 0,
    this.limitMinutes = 0,
  });

  factory InsightsTrendPoint.fromJson(Map<String, dynamic> json) =>
      InsightsTrendPoint(
        day: _str(json['day']),
        minutes: _int(json['minutes']),
        limitMinutes: _int(json['limitMinutes']),
      );
}

/// Today's overall daily budget ring for Insights v2.
@immutable
class InsightsDailyLimitRing {
  final int usedMinutes;
  final int limitMinutes;
  final int bonusMinutes;
  final int effectiveLimitMinutes;

  const InsightsDailyLimitRing({
    this.usedMinutes = 0,
    this.limitMinutes = 0,
    this.bonusMinutes = 0,
    this.effectiveLimitMinutes = 0,
  });

  factory InsightsDailyLimitRing.fromJson(Map<String, dynamic> json) {
    final limit = _int(json['limitMinutes']);
    final bonus = _int(json['bonusMinutes']);
    return InsightsDailyLimitRing(
      usedMinutes: _int(json['usedMinutes']),
      limitMinutes: limit,
      bonusMinutes: bonus,
      effectiveLimitMinutes:
          _int(json['effectiveLimitMinutes'], limit > 0 ? limit + bonus : 0),
    );
  }
}

/// Today's per-app limit ring for a `time_limit` rule in Insights v2.
@immutable
class InsightsAppLimitRing {
  final String packageId;
  final String name;
  final String category;
  final int usedMinutes;
  final int limitMinutes;

  const InsightsAppLimitRing({
    required this.packageId,
    required this.name,
    this.category = 'other',
    this.usedMinutes = 0,
    this.limitMinutes = 0,
  });

  factory InsightsAppLimitRing.fromJson(Map<String, dynamic> json) =>
      InsightsAppLimitRing(
        packageId: _str(json['packageId']),
        name: _str(json['name'], _str(json['packageId'])),
        category: _str(json['category'], 'other'),
        usedMinutes: _int(json['usedMinutes']),
        limitMinutes: _int(json['limitMinutes']),
      );
}

/// One chronological entry on the Insights v2 timeline.
@immutable
class InsightsTimelineItem {
  final String id;
  final DateTime? ts;
  final String kind;
  final String category;
  final String title;
  final int? minutes;
  final bool blocked;
  final String? severity;

  const InsightsTimelineItem({
    required this.id,
    this.ts,
    required this.kind,
    this.category = 'other',
    this.title = '',
    this.minutes,
    this.blocked = false,
    this.severity,
  });

  factory InsightsTimelineItem.fromJson(Map<String, dynamic> json) =>
      InsightsTimelineItem(
        id: _str(json['id']),
        ts: DateTime.tryParse(_str(json['ts'])),
        kind: _str(json['kind'], 'app_usage'),
        category: _str(json['category'], 'other'),
        title: _str(json['title']),
        minutes: _intOrNull(json['minutes']),
        blocked: _bool(json['blocked']),
        severity: _strOrNull(json['severity']),
      );
}

/// Full Insights v2 payload (`GET /v1/reports/insights?childId=&days=`, #1305 item 14).
@immutable
class ChildInsightsV2 {
  final String childId;
  final int days;
  final int totalAppMinutes;
  final int avgDailyMinutes;
  final List<InsightsCategoryRollup> categories;
  final List<InsightsAppEntry> apps;
  final List<InsightsTrendPoint> trend;
  final InsightsDailyLimitRing dailyRing;
  final List<InsightsAppLimitRing> appRings;
  final List<InsightsTimelineItem> timeline;

  /// The server holds the timeline back from this reader. An empty list alone
  /// means that nothing happened.
  final bool timelineWithheld;
  final ReportSummary summary;

  const ChildInsightsV2({
    required this.childId,
    this.days = 7,
    this.totalAppMinutes = 0,
    this.avgDailyMinutes = 0,
    this.categories = const [],
    this.apps = const [],
    this.trend = const [],
    this.dailyRing = const InsightsDailyLimitRing(),
    this.appRings = const [],
    this.timeline = const [],
    this.timelineWithheld = false,
    this.summary = const ReportSummary(),
  });

  factory ChildInsightsV2.fromJson(Map<String, dynamic> json) {
    final rings = json['limitRings'] is Map
        ? Map<String, dynamic>.from(json['limitRings'] as Map)
        : const <String, dynamic>{};
    final dailyRaw = rings['daily'] is Map
        ? Map<String, dynamic>.from(rings['daily'] as Map)
        : const <String, dynamic>{};
    final summaryRaw = json['summary'] is Map
        ? Map<String, dynamic>.from(json['summary'] as Map)
        : const <String, dynamic>{};
    return ChildInsightsV2(
      childId: _str(json['childId']),
      days: _int(json['days'], 7),
      totalAppMinutes: _int(json['totalAppMinutes']),
      avgDailyMinutes: _int(json['avgDailyMinutes']),
      categories: [
        for (final m in _mapList(json['categories']))
          InsightsCategoryRollup.fromJson(m),
      ],
      apps: [
        for (final m in _mapList(json['apps'])) InsightsAppEntry.fromJson(m),
      ],
      trend: [
        for (final m in _mapList(json['trend'])) InsightsTrendPoint.fromJson(m),
      ],
      dailyRing: InsightsDailyLimitRing.fromJson(dailyRaw),
      appRings: [
        for (final m in _mapList(rings['apps']))
          InsightsAppLimitRing.fromJson(m),
      ],
      timeline: [
        for (final m in _mapList(json['timeline']))
          InsightsTimelineItem.fromJson(m),
      ],
      timelineWithheld: json['timelineWithheld'] == true,
      summary: ReportSummary.fromJson(summaryRaw),
    );
  }

  bool get isEmpty =>
      totalAppMinutes == 0 &&
      apps.isEmpty &&
      timeline.isEmpty &&
      appRings.isEmpty &&
      summary.isEmpty;
}

/// One app's minutes inside a [UsageDay] (`GET /v1/reports/usage`).
@immutable
class UsageApp {
  final String app;
  final int minutes;

  const UsageApp({required this.app, this.minutes = 0});

  factory UsageApp.fromJson(Map<String, dynamic> json) => UsageApp(
        app: _str(json['app']),
        minutes: _int(json['minutes']),
      );
}

/// One UTC calendar day of the durable usage rollup (`UsageDay` in
/// `services/api/src/lib/usageModel.ts`). `day` is `YYYY-MM-DD` and `minutes` is
/// the device-reported total when the device sent one, else the per-app sum.
@immutable
class UsageDay {
  final String day;
  final int minutes;
  final List<UsageApp> apps;

  const UsageDay({required this.day, this.minutes = 0, this.apps = const []});

  factory UsageDay.fromJson(Map<String, dynamic> json) => UsageDay(
        day: _str(json['day']),
        minutes: _int(json['minutes']),
        apps: [for (final m in _mapList(json['apps'])) UsageApp.fromJson(m)],
      );
}

/// #1842: optional pre-cutover partial UTC day returned alongside `series`
/// (`GET /v1/reports/usage`) when a family switched from UTC to local calendar
/// tracking mid-UTC-day. Always kept separate from local `series` days.
@immutable
class UsageArchiveTail {
  final String utcDate;
  final int minutes;
  final List<UsageApp> apps;
  final String basis;
  final bool includedInSeries;

  const UsageArchiveTail({
    required this.utcDate,
    this.minutes = 0,
    this.apps = const [],
    this.basis = 'utc',
    this.includedInSeries = false,
  });

  factory UsageArchiveTail.fromJson(Map<String, dynamic> json) => UsageArchiveTail(
        utcDate: _str(json['utcDate']),
        minutes: _int(json['minutes']),
        apps: [for (final m in _mapList(json['apps'])) UsageApp.fromJson(m)],
        basis: _str(json['basis'], 'utc'),
        includedInSeries: json['includedInSeries'] == true,
      );
}

/// Full UTC archive day displaced from `series[]` by a post-cutover local row
/// sharing the same calendar date (Claude Option A ruling 7668189904).
@immutable
class UsageArchiveOverlap {
  final String day;
  final int minutes;

  const UsageArchiveOverlap({required this.day, this.minutes = 0});

  factory UsageArchiveOverlap.fromJson(Map<String, dynamic> json) =>
      UsageArchiveOverlap(
        day: _str(json['day']),
        minutes: _int(json['minutes']),
      );
}

/// `GET /v1/reports/usage?childId&days=` — oldest first, one entry per
/// requested day. The API already fills a day with no rows as 0 (see
/// `usageSeries`), so the UI never invents padding; if a shorter series ever
/// arrives, only what was returned is shown.
@immutable
class UsageReport {
  final String childId;
  final int days;
  final int totalMinutes;
  final List<UsageDay> series;
  final UsageArchiveTail? archiveTail;
  final List<UsageArchiveOverlap> archiveOverlaps;

  const UsageReport({
    required this.childId,
    this.days = 0,
    this.totalMinutes = 0,
    this.series = const [],
    this.archiveTail,
    this.archiveOverlaps = const [],
  });

  factory UsageReport.fromJson(Map<String, dynamic> json) {
    final series = [
      for (final m in _mapList(json['series'])) UsageDay.fromJson(m)
    ];
    final rawTail = json['archiveTail'];
    final tail = rawTail is Map<String, dynamic>
        ? UsageArchiveTail.fromJson(rawTail)
        : null;
    final overlaps = [
      for (final m in _mapList(json['archiveOverlaps']))
        UsageArchiveOverlap.fromJson(m)
    ].where((o) => o.day.isNotEmpty).toList();
    final validTail = tail != null && tail.utcDate.isNotEmpty ? tail : null;
    final computedTotal = series.fold<int>(0, (n, d) => n + d.minutes) +
        (validTail != null && !validTail.includedInSeries
            ? validTail.minutes
            : 0) +
        overlaps.fold<int>(0, (n, o) => n + o.minutes);
    return UsageReport(
      childId: _str(json['childId']),
      days: _int(json['days'], series.length),
      totalMinutes: _int(json['totalMinutes'], computedTotal),
      series: series,
      archiveTail: validTail,
      archiveOverlaps: overlaps,
    );
  }

  /// Sum of the days actually returned in `series[]`.
  int get seriesMinutes => series.fold<int>(0, (n, d) => n + d.minutes);

  /// Sum across all rendered rows (series + non-included `archiveTail` + `archiveOverlaps`).
  int get displayedTotalMinutes =>
      seriesMinutes +
      (archiveTail != null && !archiveTail!.includedInSeries
          ? archiveTail!.minutes
          : 0) +
      archiveOverlaps.fold<int>(0, (n, o) => n + o.minutes);
}

/// One `WebVisit` row from `GET /v1/reports/web` (newest first). `blocked` is
/// what the web filter decided at visit time; `ts` is the visit instant.
@immutable
class WebVisit {
  final String id;
  final String domain;
  final String url;
  final String category;
  final bool blocked;
  final DateTime? ts;

  const WebVisit({
    required this.id,
    this.domain = '',
    this.url = '',
    this.category = '',
    this.blocked = false,
    this.ts,
  });

  factory WebVisit.fromJson(Map<String, dynamic> json) => WebVisit(
        id: _str(json['id']),
        domain: _str(json['domain'], 'unknown'),
        url: _str(json['url']),
        category: _str(json['category']),
        blocked: _bool(json['blocked']),
        ts: DateTime.tryParse(_str(json['ts'] ?? json['createdAt'])),
      );
}

/// `GET /v1/reports/wellbeing/:childId` weekly score (feature #28). `breakdown` holds
/// the usage/social/safety sub-scores.
@immutable
class WellbeingScore {
  final String childId;
  final String week;
  final int score;
  final Map<String, int> breakdown;

  const WellbeingScore(
      {required this.childId,
      this.week = '',
      this.score = 0,
      this.breakdown = const {}});

  factory WellbeingScore.fromJson(Map<String, dynamic> json) {
    final score = _intOrNull(json['score']);
    if (score == null || score < 0 || score > 100) {
      throw const FormatException('Invalid wellbeing score');
    }
    final raw = json['breakdown'] is Map
        ? Map<String, dynamic>.from(json['breakdown'] as Map)
        : const <String, dynamic>{};
    return WellbeingScore(
      childId: _str(json['childId']),
      week: _str(json['week']),
      score: score,
      breakdown: {for (final e in raw.entries) e.key: _int(e.value)},
    );
  }
}

/// One digest recipient and whether it has proved the address (roadmap 2.7, osra-security#2).
/// A parent's own address is `confirmed` as it is; any other address is `pending` until the
/// single-use link in its email is used, and a pending address receives no digest. `unsent` means
/// the confirmation mail itself failed: nothing was delivered, and saving again retries.
@immutable
class DigestRecipientStatus {
  final String email;
  final String status;

  /// True when the save did not mail this address because the family already has too many
  /// confirmations waiting (#354 review). It is `pending` with nothing sent, so the screen must not
  /// claim a mail went out — the same distinction `unsent` makes for a failed send.
  final bool limited;

  const DigestRecipientStatus(
      {required this.email, this.status = 'pending', this.limited = false});

  bool get isConfirmed => status == 'confirmed';
  bool get isUnsent => status == 'unsent';
  bool get isLimited => limited && !isConfirmed;

  /// Anything that is not confirmed: the address receives no digest either way.
  bool get isPending => !isConfirmed;

  factory DigestRecipientStatus.fromJson(Map<String, dynamic> json) =>
      DigestRecipientStatus(
        email: _str(json['email']),
        status: _str(json['status'], 'pending'),
        limited: json['limited'] == true,
      );
}

/// `GET/PUT /v1/digests/prefs` notification preferences (feature #5).
@immutable
class DigestPrefs {
  final bool dailyEmail;
  final bool weeklyEmail;
  final bool pushEnabled;
  final List<String> emails;

  /// Per-address confirmation state; empty when the server did not send it.
  final List<DigestRecipientStatus> recipients;

  const DigestPrefs({
    this.dailyEmail = false,
    this.weeklyEmail = false,
    this.pushEnabled = true,
    this.emails = const [],
    this.recipients = const [],
  });

  factory DigestPrefs.fromJson(Map<String, dynamic> json) => DigestPrefs(
        dailyEmail: _bool(json['dailyEmail']),
        weeklyEmail: _bool(json['weeklyEmail']),
        pushEnabled: _bool(json['pushEnabled'], true),
        emails: _strList(json['emails']),
        recipients: [
          for (final r in (json['recipients'] is List
              ? json['recipients'] as List
              : const []))
            if (r is Map)
              DigestRecipientStatus.fromJson(Map<String, dynamic>.from(r)),
        ],
      );

  Map<String, dynamic> toJson() => {
        'dailyEmail': dailyEmail,
        'weeklyEmail': weeklyEmail,
        'pushEnabled': pushEnabled,
        'emails': emails,
      };
}

/// `GET /v1/insights/apps` curated insight (feature #12).
@immutable
class AppInsight {
  final String packageId;
  final String appName;
  final String ageRating;
  final List<String> risks;
  final List<String> alternatives;

  const AppInsight(
      {this.packageId = '',
      this.appName = '',
      this.ageRating = '',
      this.risks = const [],
      this.alternatives = const []});

  factory AppInsight.fromJson(Map<String, dynamic> json) => AppInsight(
        packageId: _str(json['packageId']),
        appName: _str(json['appName']),
        ageRating: _str(json['ageRating']),
        risks: _strList(json['risks']),
        alternatives: _strList(json['alternatives']),
      );
}

/// One `live_activity` WS payload (feature #29): which app the child is in
/// right now and for how long today.
@immutable
class LiveActivity {
  final String childId;
  final String app;
  final int minutesToday;
  final DateTime? ts;

  const LiveActivity(
      {required this.childId, this.app = '', this.minutesToday = 0, this.ts});

  factory LiveActivity.fromJson(Map<String, dynamic> json) => LiveActivity(
        childId: _str(json['childId']),
        app: _str(json['app']),
        minutesToday: _int(json['minutesToday']),
        ts: DateTime.tryParse(_str(json['ts'])),
      );

  /// Entries older than two minutes are treated as stale and hidden (#29).
  bool isFresh([DateTime? now]) {
    final at = ts;
    if (at == null) return false;
    final ref = now ?? DateTime.now();
    return ref.difference(at) < const Duration(minutes: 2);
  }
}

/// Ring color for a wellbeing score (#28): red under 50, amber under 75, green
/// at 75+.
Color wellbeingColor(int score) => score < 50
    ? Colors.red
    : score < 75
        ? Colors.amber
        : Colors.green;

/// Everything `GET /v1/family/me` returns for the signed-in parent.
@immutable
class FamilyOverview {
  final Family family;
  final Parent parent;
  final List<Child> children;
  final List<Device> devices;
  final List<Parent> parents;

  const FamilyOverview({
    required this.family,
    required this.parent,
    this.children = const [],
    this.devices = const [],
    this.parents = const [],
  });

  factory FamilyOverview.fromJson(Map<String, dynamic> json) {
    final familyJson = json['family'] is Map
        ? Map<String, dynamic>.from(json['family'] as Map)
        : <String, dynamic>{'id': '', 'name': '', 'region': 'US'};
    final parentJson = json['parent'] is Map
        ? Map<String, dynamic>.from(json['parent'] as Map)
        : <String, dynamic>{'id': '', 'email': ''};
    // NOTE: children/devices/parents may live at the root or nested under `family`.
    final childrenRaw = json['children'] ?? familyJson['children'];
    final devicesRaw = json['devices'] ?? familyJson['devices'];
    final parentsRaw = json['parents'] ?? familyJson['parents'];
    return FamilyOverview(
      family: Family.fromJson(familyJson),
      parent: Parent.fromJson(parentJson),
      children: [for (final c in _mapList(childrenRaw)) Child.fromJson(c)],
      devices: [for (final d in _mapList(devicesRaw)) Device.fromJson(d)],
      parents: [for (final p in _mapList(parentsRaw)) Parent.fromJson(p)],
    );
  }

  /// Devices belonging to one child.
  List<Device> devicesFor(String childId) =>
      devices.where((d) => d.childId == childId).toList();

  /// osra#2355: a child of this family has a connected device. The server lists a device only once it is paired;
  /// one whose protection a parent took off no longer counts.
  bool get hasConnectedDevice =>
      children.any((child) => devicesFor(child.id).any((device) => !device.protectionRemoved));
}

/// `POST /v1/auth/mfa/enroll` — a new TOTP secret and the `otpauth://` URL the
/// enrolment screen renders as a QR. The secret is not persisted by the app:
/// the server stores it (encrypted) on the next `/mfa/verify`.
@immutable
class MfaEnrollment {
  final String secret;
  final String otpauthUrl;

  const MfaEnrollment({required this.secret, required this.otpauthUrl});

  factory MfaEnrollment.fromJson(Map<String, dynamic> json) => MfaEnrollment(
        secret: _str(json['secret']),
        otpauthUrl: _str(json['otpauthUrl']),
      );
}

/// One batch of one-time recovery codes, as returned by `/mfa/verify` and
/// `/mfa/recovery-codes`. This is the only moment the plaintext exists — the
/// API stores hashes and has no route that returns a batch again.
@immutable
class RecoveryCodeBatch {
  final List<String> codes;
  final DateTime? issuedAt;

  /// #1443: `/mfa/verify` re-issued this phone's session (it has been stored),
  /// so turning two-step verification on signed out only the other devices.
  final bool sessionKept;

  const RecoveryCodeBatch(
      {this.codes = const [], this.issuedAt, this.sessionKept = false});

  factory RecoveryCodeBatch.fromJson(Map<String, dynamic> json) =>
      RecoveryCodeBatch(
        codes: _strList(json['recoveryCodes']),
        issuedAt: DateTime.tryParse(_str(json['recoveryCodesIssuedAt'])),
      );

  RecoveryCodeBatch withSessionKept() =>
      RecoveryCodeBatch(codes: codes, issuedAt: issuedAt, sessionKept: true);

  bool get isEmpty => codes.isEmpty;
}

/// `POST /v1/auth/mfa/reset/request` (ADR-0031 decision 2.1–2.2). The mailbox
/// link is the next step; [expiresAt] is its 30-minute deadline. [confirmToken]
/// is echoed only by a development server and is never used by the app.
@immutable
class MfaResetRequestResult {
  final String requestId;
  final DateTime? expiresAt;
  final String? confirmToken;

  const MfaResetRequestResult(
      {required this.requestId, this.expiresAt, this.confirmToken});

  factory MfaResetRequestResult.fromJson(Map<String, dynamic> json) =>
      MfaResetRequestResult(
        requestId: _str(json['requestId']),
        expiresAt: DateTime.tryParse(_str(json['expiresAt'])),
        confirmToken: _strOrNull(json['confirmToken']),
      );
}

/// `POST /v1/auth/mfa/reset/confirm` — the mailbox link was consumed and a
/// `show_reset_code` command went to every paired device. [witness] is
/// `device` (a code appeared on the children's phones) or `parent` (a second
/// owner/co-parent must approve); [codeExpiresAt] exists only for `device`.
@immutable
class MfaResetConfirmResult {
  final String requestId;
  final String witness;
  final DateTime? codeExpiresAt;

  const MfaResetConfirmResult(
      {required this.requestId, required this.witness, this.codeExpiresAt});

  factory MfaResetConfirmResult.fromJson(Map<String, dynamic> json) =>
      MfaResetConfirmResult(
        requestId: _str(json['requestId']),
        witness: _str(json['witness']),
        codeExpiresAt: DateTime.tryParse(_str(json['codeExpiresAt'])),
      );

  bool get usesDeviceCode => witness == 'device';
}

/// `POST /v1/auth/mfa/reset/witness` and `.../approve` — the witness step
/// passed and the 72-hour window opened. [state] is `witness_passed`.
@immutable
class MfaResetWitnessAccepted {
  final String state;
  final DateTime? windowEndsAt;

  const MfaResetWitnessAccepted({required this.state, this.windowEndsAt});

  factory MfaResetWitnessAccepted.fromJson(Map<String, dynamic> json) =>
      MfaResetWitnessAccepted(
        state: _str(json['state']),
        windowEndsAt: DateTime.tryParse(_str(json['windowEndsAt'])),
      );
}

/// `POST /v1/auth/mfa/reset/cancel` — the request's state after the call.
/// Cancelling is idempotent, so [state] can also be a state the request was
/// already in (`completed`, `expired`, ...).
@immutable
class MfaResetCancelResult {
  final String state;

  const MfaResetCancelResult({required this.state});

  factory MfaResetCancelResult.fromJson(Map<String, dynamic> json) =>
      MfaResetCancelResult(state: _str(json['state']));
}

/// `POST /v1/auth/mfa/reset/complete` — the 15-minute `purpose:"mfa_recovery"`
/// token, the same one `/mfa/recover` issues. It is handed to the enrolment
/// screen and never written to the session slot.
@immutable
class MfaResetCompleteResult {
  final String recoveryToken;

  const MfaResetCompleteResult({required this.recoveryToken});

  factory MfaResetCompleteResult.fromJson(Map<String, dynamic> json) =>
      MfaResetCompleteResult(recoveryToken: _str(json['recoveryToken']));
}

/// `POST /v1/auth/mfa/reset/status` — the requester's own request, read-only.
///
/// A derived field that does not apply to [state] is `null` from the API, never
/// stale: [mailboxLinkExpiresAt] exists only while `requested`,
/// [codeExpiresAt] and [attemptsRemaining] only while `mailbox_confirmed`, and
/// [windowEndsAt] only once the witness step passed. [outcomeAt] is set when
/// the request reached a terminal state.
@immutable
class MfaResetStatusView {
  final String requestId;
  final String state;
  final DateTime? createdAt;
  final DateTime? emailConfirmedAt;
  final DateTime? mailboxLinkExpiresAt;
  final DateTime? witnessDeadline;
  final DateTime? codeExpiresAt;
  final int? attemptsRemaining;
  final String? witnessKind;
  final DateTime? witnessAt;
  final DateTime? windowEndsAt;
  final DateTime? outcomeAt;

  const MfaResetStatusView({
    required this.requestId,
    required this.state,
    this.createdAt,
    this.emailConfirmedAt,
    this.mailboxLinkExpiresAt,
    this.witnessDeadline,
    this.codeExpiresAt,
    this.attemptsRemaining,
    this.witnessKind,
    this.witnessAt,
    this.windowEndsAt,
    this.outcomeAt,
  });

  factory MfaResetStatusView.fromJson(Map<String, dynamic> json) =>
      MfaResetStatusView(
        requestId: _str(json['requestId']),
        state: _str(json['state']),
        createdAt: DateTime.tryParse(_str(json['createdAt'])),
        emailConfirmedAt: DateTime.tryParse(_str(json['emailConfirmedAt'])),
        mailboxLinkExpiresAt:
            DateTime.tryParse(_str(json['mailboxLinkExpiresAt'])),
        witnessDeadline: DateTime.tryParse(_str(json['witnessDeadline'])),
        codeExpiresAt: DateTime.tryParse(_str(json['codeExpiresAt'])),
        attemptsRemaining: _intOrNull(json['attemptsRemaining']),
        witnessKind: _strOrNull(json['witnessKind']),
        witnessAt: DateTime.tryParse(_str(json['witnessAt'])),
        windowEndsAt: DateTime.tryParse(_str(json['windowEndsAt'])),
        outcomeAt: DateTime.tryParse(_str(json['outcomeAt'])),
      );
}

/// One entry of `GET /v1/auth/mfa/reset/pending` — another owner's or
/// co-parent's request that needs a witness.
///
/// [requesterName] and [requesterRole] are what the approval prompt names; the
/// address and `witnessRef` are deliberately absent from the route.
@immutable
class MfaResetPendingRequest {
  final String requestId;
  final String state;
  final String requesterParentId;
  final String requesterName;
  final String requesterRole;
  final DateTime? createdAt;
  final DateTime? emailConfirmedAt;
  final DateTime? witnessDeadline;
  final DateTime? windowEndsAt;

  const MfaResetPendingRequest({
    required this.requestId,
    required this.state,
    this.requesterParentId = '',
    this.requesterName = '',
    this.requesterRole = '',
    this.createdAt,
    this.emailConfirmedAt,
    this.witnessDeadline,
    this.windowEndsAt,
  });

  factory MfaResetPendingRequest.fromJson(Map<String, dynamic> json) {
    final requester = json['requester'] is Map
        ? Map<String, dynamic>.from(json['requester'] as Map)
        : const <String, dynamic>{};
    return MfaResetPendingRequest(
      requestId: _str(json['requestId']),
      state: _str(json['state']),
      requesterParentId: _str(requester['parentId']),
      requesterName: _str(requester['displayName']),
      requesterRole: _str(requester['role']),
      createdAt: DateTime.tryParse(_str(json['createdAt'])),
      emailConfirmedAt: DateTime.tryParse(_str(json['emailConfirmedAt'])),
      witnessDeadline: DateTime.tryParse(_str(json['witnessDeadline'])),
      windowEndsAt: DateTime.tryParse(_str(json['windowEndsAt'])),
    );
  }
}
