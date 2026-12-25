import '../../api/models.dart';

/// Which rule is holding an app shut right now (#456).
enum WindowKind {
  /// `screenTime.schoolHours`, restricted to its configured days.
  school,

  /// `screenTime.bedtimeStart`–`bedtimeEnd`, every day.
  bedtime,

  /// A named routine's window, from `RuleSet.routines`.
  routine,
}

/// The window that is currently in force for one app, and when it ends.
class ActiveWindow {
  final WindowKind kind;

  /// The routine's own name for [WindowKind.routine]; null for the two screen-time windows, whose
  /// label is localised by the caller (`l10n.schoolHours` / `l10n.bedtime`).
  final String? routineName;

  /// The window's end as the rules carry it (`HH:mm`), so the sentence reads "until 15:00".
  final String endsAt;

  const ActiveWindow({required this.kind, required this.endsAt, this.routineName});

  @override
  bool operator ==(Object other) =>
      other is ActiveWindow &&
      other.kind == kind &&
      other.routineName == routineName &&
      other.endsAt == endsAt;

  @override
  int get hashCode => Object.hash(kind, routineName, endsAt);

  @override
  String toString() => 'ActiveWindow($kind, ${routineName ?? '-'}, until $endsAt)';
}

/// Issue #456: why a parent's screen says an app is openable but the phone refuses it.
///
/// **This mirrors the child agent's own order, and only the part the parent can know.** The agent's
/// `RuleEngine.evaluate` (`apps/child-android/.../data/RuleEngine.kt`) runs: always-allowed, pause,
/// routines, per-app rules, blocklist category, global time limit, bedtime, school hours. The parent
/// app has no usage counters, no blocklist pack and no paused/paired state, so this function answers
/// only the three questions that depend on the clock: is a **routine** holding this package, and — if
/// it has no per-app rule of its own — is it **bedtime** or **school hours**?
///
/// The two consequences a reader must not miss, because they are the agent's behaviour rather than a
/// simplification here:
///
/// 1. **An explicit per-app `allow` beats bedtime and school hours** (`RuleEngine.kt:64-74` returns
///    ALLOW before either window is read). So an app the parent set to *allowed* is never described
///    as blocked by school hours — only a routine can override it, and routine windows are evaluated
///    before per-app rules (`RuleEngine.kt:49-59`).
/// 2. **`time_limit` and `block` return null on purpose**: those are the app's own rule, not a
///    routine overriding an allowed one, and a time limit needs today's usage, which the parent app
///    does not have. Saying "blocked now by school hours" next to an app the parent blocked would be
///    a wrong reason, which is worse than no reason.
///
/// [now] is the wall clock of the device the rules apply to: the caller passes [familyWallClock] of the
/// parent's clock, so a parent travelling in another zone reads the window the child's phone applies.
ActiveWindow? activeWindowFor({
  required String packageId,
  required RuleSet rules,
  required DateTime now,
}) {
  // 0. Parent-mandated exemptions win over every window (`RuleEngine.kt:41`).
  if (rules.alwaysAllowedApps.contains(packageId)) return null;

  final appRule = rules.appRules.where((r) => r.packageId == packageId).firstOrNull;

  // 0b. #474 review: an app the parent blocked stays blocked when the routine ends, so naming the
  //     routine would promise it opens at 19:00. The row already says "Blocked"; no window sentence
  //     is the honest answer. `time_limit` is different — there the app does open again, and the
  //     sentence is true.
  if (appRule?.action == 'block') return null;

  final day = now.weekday; // 1 = Monday … 7 = Sunday, same as Kotlin's DayOfWeek.value.
  final time = _minutesOfDay(now);

  // 1. Routine windows, in the agent's order: allow-list membership wins inside the same routine,
  //    an explicit blockedApps entry blocks, and a routine with an allow-list blocks everything it
  //    does not name. Anything else leaves the app untouched by that routine.
  for (final routine in rules.routines) {
    if (!routine.days.contains(day)) continue;
    if (!_inWindow(time, routine.startTime, routine.endTime)) continue;
    if (routine.allowedApps.contains(packageId)) continue;
    if (routine.blockedApps.contains(packageId)) {
      return ActiveWindow(kind: WindowKind.routine, routineName: routine.name, endsAt: routine.endTime);
    }
    if (routine.allowedApps.isNotEmpty) {
      return ActiveWindow(kind: WindowKind.routine, routineName: routine.name, endsAt: routine.endTime);
    }
  }

  // 2. #1444: an explicit `allow` (including apps approved from a child access request) still
  //    obeys bedtime and school hours (`RuleEngine.kt` only skips step 3 category/VPN defaults for
  //    `allow`, while `alwaysAllowedApps` in step 0 is the exemption). Only `block` (handled above)
  //    and `time_limit` suppress the window sentence here.
  if (appRule != null && appRule.action != 'allow') return null;

  // 3. Bedtime, every day — the agent reads it before school hours. #1172: only when switched on; the
  //    server sends the agent blank times for a Bedtime that is off.
  if (rules.screenTime.bedtimeEnabled &&
      _inWindow(time, rules.screenTime.bedtimeStart, rules.screenTime.bedtimeEnd)) {
    return ActiveWindow(kind: WindowKind.bedtime, endsAt: rules.screenTime.bedtimeEnd);
  }

  // 4. School hours, only on the configured days. #1172: only when switched on; the server sends the agent
  //    no school days for School hours that are off, while the parent keeps them for the limits.
  if (rules.screenTime.schoolHoursEnabled &&
      rules.screenTime.schoolDays.contains(day) &&
      _inWindow(time, rules.screenTime.schoolStart, rules.screenTime.schoolEnd)) {
    return ActiveWindow(kind: WindowKind.school, endsAt: rules.screenTime.schoolEnd);
  }

  return null;
}

/// `RuleEngine.inWindow`: `[start, end)` when start ≤ end, and the overnight wrap `[start, 24h) ∪
/// [0, end)` when start > end. Equal times are an empty window, which `start ≤ end` gives for free
/// (`time >= s && time < s`), and a malformed time is not in any window.
bool _inWindow(int minutes, String start, String end) {
  final s = _parseHhMm(start);
  final e = _parseHhMm(end);
  if (s == null || e == null) return false;
  if (s <= e) return minutes >= s && minutes < e;
  return minutes >= s || minutes < e;
}

/// Whether the window [start]–[end] is running at [now], the family's wall clock. With [days], a window past midnight
/// belongs to the day it started on, as the iPhone judges it.
bool windowRunning(DateTime now, String start, String end, [List<int>? days]) {
  final minutes = _minutesOfDay(now);
  if (!_inWindow(minutes, start, end)) return false;
  final sinceYesterday = _parseHhMm(start)! > minutes;
  return days == null || days.contains(sinceYesterday ? (now.weekday + 5) % 7 + 1 : now.weekday);
}

int _minutesOfDay(DateTime now) => now.hour * 60 + now.minute;

int? _parseHhMm(String value) {
  final parts = value.trim().split(':');
  if (parts.length != 2) return null;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null) return null;
  if (h < 0 || h > 23 || m < 0 || m > 59) return null;
  return h * 60 + m;
}

/// #476: [now] read on the family's clock. The child's phone enforces routines in its own zone, so a
/// parent in another zone has to shift by the family zone's UTC offset (from `GET /v1/family/me`)
/// before a window is checked. With no offset (no family zone set) the parent's own clock is kept.
///
/// The result is a UTC `DateTime` whose fields are the family's wall time: `weekday`, `hour` and
/// `minute` are what [activeWindowFor] reads.
DateTime familyWallClock(DateTime now, int? utcOffsetMinutes) =>
    utcOffsetMinutes == null ? now : now.toUtc().add(Duration(minutes: utcOffsetMinutes));
