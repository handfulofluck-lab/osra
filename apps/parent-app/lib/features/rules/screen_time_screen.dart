import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/controls_provider.dart';
import '../../providers/extra_time_hold.dart';
import '../../providers/family_provider.dart';
import '../children/child_platform.dart' show noDeviceSendsMinutes;
import '../dashboard/home_p07_screen.dart'
    show HomeTimeSummary, computeHomeTimeSummary, selectPrimaryHomeDevice;
import '../../providers/world_class_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/layout_helpers.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/fitting_text.dart';
import '../../widgets/unsaved_child_notice.dart';
import 'active_window.dart' show familyWallClock;
import 'app_display.dart';
import 'app_info_off_notice.dart';
import 'screen_time_today.dart'
    show
        ScreenTimeLimitKind,
        activeLimitKindFor,
        arabicDayRangeLabel,
        dayRangeLabel,
        otherLimitDays;
import 'rules_behind_banner.dart';
// #1677 finding 1: one definition of "no limit", the editor's.
import 'rules_editor_screen.dart' show kNoLimitMinutes;

/// "1 h 20 min", "40 min", "2 h": the way people say a length of screen time.
String formatScreenMinutes(AppLocalizations l10n, int minutes) {
  final m = minutes < 0 ? 0 : minutes;
  final h = m ~/ 60;
  final r = m % 60;
  if (h == 0) return l10n.minutesShort(r);
  if (r == 0) return l10n.hoursShort(h);
  return l10n.stHoursMinutes(l10n.hoursShort(h), l10n.minutesShort(r));
}

/// The limit the child's phone applies today, matching `RuleEngine.kt` on Android: no limit when the
/// school-day limit is 0; on Saturday and Sunday the weekend limit when it is set, otherwise the
/// school-day one. Today-only extra time is held on the phone, so it is not added here.
int limitForToday(ScreenTimeRule st, DateTime now) {
  final weekend = now.weekday == DateTime.saturday || now.weekday == DateTime.sunday;
  final chosen = weekend && st.weekendLimitMinutes > 0
      ? st.weekendLimitMinutes
      : st.dailyLimitMinutes;
  // #1677 finding 1 (after #1577): the rest of OSRA stores "no limit" as
  // `kNoLimitMinutes` (1440). A stored 1440 must read as no limit here, not as a 24 h cap —
  // and 0 stays accepted for rows written before #1577.
  return chosen >= kNoLimitMinutes ? 0 : chosen;
}

/// #1677 finding 4: one definition of the day-range label, used by both the rules editor and P-10.
/// The editor's own copy was a closure inside its build method, so "use the same helper" meant
/// lifting it here rather than writing a second one.
String screenTimeDaysText(BuildContext context, AppLocalizations l10n, List<int> days) {
  String dayName(int weekday) => switch (weekday) {
        DateTime.monday => l10n.weekdayMon,
        DateTime.tuesday => l10n.weekdayTue,
        DateTime.wednesday => l10n.weekdayWed,
        DateTime.thursday => l10n.weekdayThu,
        DateTime.friday => l10n.weekdayFri,
        DateTime.saturday => l10n.weekdaySat,
        _ => l10n.weekdaySun,
      };
  if (Localizations.localeOf(context).languageCode != 'ar') {
    return dayRangeLabel(days, l10n.weekdayShort);
  }
  return arabicDayRangeLabel(
    days,
    (first, last) => l10n.screenTimeDaysRange(dayName(first), dayName(last)),
    dayName,
  );
}

/// P-10 Screen time (UX final decisions, part 2 page 13): today's ring, today-only extra time and
/// pause, the two weekly limits, the apps that never count, and where today's time went.
///
/// Left out on purpose (Karim 26 Nov): banked minutes, sliders, "Weekend +1 h" and a time-zone line.
/// "Edit days" is left out too: the Android child treats Saturday and Sunday as the weekend.
class ScreenTimeScreen extends ConsumerStatefulWidget {
  final String childId;
  const ScreenTimeScreen({super.key, required this.childId});

  @override
  ConsumerState<ScreenTimeScreen> createState() => _ScreenTimeScreenState();
}

class _ScreenTimeScreenState extends ConsumerState<ScreenTimeScreen> {
  static const _step = 15;
  /// The editor's fallback when a switch goes off with no remembered value.
  static const _defaultLimited = 180;
  // #1677 finding 2: up to 24 h, as the editor allows since Karim's 6 Dec decision. 24 h itself is
  // "No limit" and belongs to the switch, so the steppers stop one step short, at 23 h 45 min.
  static const _max = kNoLimitMinutes - _step;

  late String _childId = widget.childId;
  bool _granting = false;
  bool _saving = false;
  bool _pausing = false;

  /// Shown while a limit change is on its way, so the stepper answers the tap at once.
  int? _pendingDaily;
  int? _pendingWeekend;

  /// #1677 finding 2: what to restore when a No limit switch goes off. Seeded from the stored
  /// values the first time the loaded rules arrive, and updated whenever a limited value is saved.
  int? _lastDailyLimited;

  /// #1677 (Claude 23:01): "Rest of today" is a 1440 bonus on the existing route, held for the same
  /// undo window as the home card's extras before it is sent.
  bool _restOfTodayPending = false;
  int? _lastWeekendLimited;

  /// Holds the rest-of-today grant behind an Undo, the same shape as the home card's extras.
  void _scheduleRestOfToday() {
    if (_restOfTodayPending || _granting) return;
    final l10n = context.l10n;
    // The parent chose this child. Picking another one during the hold must not move the extra time.
    final childId = _childId;
    setState(() => _restOfTodayPending = true);
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    final undoBar = messenger.showSnackBar(SnackBar(
      duration: const Duration(seconds: 4),
      content: Text(l10n.stRestOfTodayHold),
      action: SnackBarAction(
        label: l10n.undo,
        onPressed: () {
          cancelExtraTimeHold(childId);
          if (mounted) setState(() => _restOfTodayPending = false);
        },
      ),
    ));
    holdExtraTime(
      context,
      childId: childId,
      minutes: kNoLimitMinutes,
      hold: const Duration(seconds: 4),
      undoBar: undoBar,
      onPage: () => mounted,
      onReplaced: () => setState(() => _restOfTodayPending = false),
      send: () {
        setState(() => _restOfTodayPending = false);
        // _grant owns the messaging: on failure it shows the error and this line never appears, and on
        // success it shows the rest-of-today sentence instead of "+1440 minutes".
        _grant(kNoLimitMinutes, childId: childId, successLine: l10n.homeBonusRestOfTodayGranted);
      },
    );
  }

  /// Sends one bonus. Returns true only when the server accepted it, and shows [successLine] (or the
  /// ordinary "+N minutes" line) only on success — a failed grant must never read as a granted one.
  ///
  /// [childId] is the child the parent chose, for a send that comes later than the tap (a hold or a Retry).
  Future<bool> _grant(int minutes, {String? childId, String? successLine}) async {
    if (!mounted) return false;
    final l10n = context.l10n;
    final target = childId ?? _childId;
    final unsaved = UnsavedChildNotice.of(context, childId: target, page: 'screen-time');
    // The parent may leave while this is on its way, and `ref` ends with the page.
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _granting = true);
    try {
      await sendExtraTime(container, target, minutes);
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(successLine ?? l10n.bonusGranted(minutes))));
      }
      return true;
    } catch (e) {
      if (!mounted || target != _childId) {
        unsaved.show();
      } else {
        showErrorSnackBar(context, friendlyErrorText(l10n, e, () => l10n.bonusFailed),
            onRetry: () => _grant(minutes, childId: target, successLine: successLine));
      }
      return false;
    } finally {
      if (mounted) setState(() => _granting = false);
    }
  }

  Future<void> _togglePause(bool paused) async {
    final l10n = context.l10n;
    final target = _childId;
    final unsent = UnsavedChildNotice.internet(context, childId: target, pause: !paused);
    setState(() => _pausing = true);
    try {
      if (paused) {
        await resumeInternet(ref, target);
      } else {
        await pauseInternet(ref, target);
      }
    } catch (e) {
      if (mounted && target == _childId) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e is ControlsRefusal ? e.error : e, () => l10n.commandFailed),
        );
      } else {
        unsent.show();
      }
    } finally {
      if (mounted) setState(() => _pausing = false);
    }
  }

  /// [childId] is the child the parent changed, for a Retry tapped after another child was picked.
  Future<void> _saveLimit({int? daily, int? weekend, String? childId}) async {
    if (!mounted) return;
    final l10n = context.l10n;
    final target = childId ?? _childId;
    final unsaved = UnsavedChildNotice.of(context, childId: target, page: 'screen-time');
    // The parent may leave while this is on its way, and `ref` ends with the page.
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() {
      _saving = true;
      if (target == _childId) {
        _pendingDaily = daily ?? _pendingDaily;
        _pendingWeekend = weekend ?? _pendingWeekend;
      }
    });
    try {
      // A partial screenTime patch: the server merges it into the stored rules (`rules.ts`), so bedtime,
      // school hours and the other limit stay as they are.
      await container.read(apiClientProvider).raw.patch('/v1/rules/$target', data: {
        'screenTime': {
          if (daily != null) 'dailyLimitMinutes': daily,
          if (weekend != null) 'weekendLimitMinutes': weekend,
        },
      });
      container.invalidate(rulesProvider(target));
      container.invalidate(familyProvider);
      // Keep showing the new value until the refetched rules arrive, so the stepper does not flick back.
      try {
        await container.read(rulesProvider(target).future);
      } catch (_) {}
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(l10n.stSaved)));
      }
    } catch (e) {
      if (!mounted || target != _childId) {
        unsaved.show();
      } else {
        showErrorSnackBar(context, friendlyErrorText(l10n, e, () => l10n.stSaveFailed),
            onRetry: () => _saveLimit(daily: daily, weekend: weekend, childId: target));
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          if (target == _childId) {
            _pendingDaily = null;
            _pendingWeekend = null;
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final overviewAsync = ref.watch(familyProvider);
    return Scaffold(
      appBar: AppBar(title: Text(l10n.screenTime)),
      body: overviewAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => ErrorRetryView(
          key: const ValueKey('screenTimeLoadFailed'),
          message: l10n.stLoadFailed,
          onRetry: () => ref.invalidate(familyProvider),
        ),
        data: (overview) {
          final child = overview.children.where((c) => c.id == _childId).firstOrNull;
          if (child == null) {
            return ErrorRetryView(
              key: const ValueKey('screenTimeLoadFailed'),
              message: l10n.stLoadFailed,
              onRetry: () => ref.invalidate(familyProvider),
            );
          }
          final hasIphone = overview.devicesFor(_childId).any((d) => d.platform == 'ios');
          return ListView(
            padding: const EdgeInsets.all(AppSpace.lg),
            children: [
              if (overview.children.length > 1) ...[
                _ChildChips(
                  children: overview.children,
                  selectedId: _childId,
                  onSelected: (id) => setState(() {
                    _childId = id;
                    _pendingDaily = null;
                    _pendingWeekend = null;
                    // The remembered limits are the other child's: "No limit" off would restore them here.
                    _lastDailyLimited = null;
                    _lastWeekendLimited = null;
                  }),
                ),
                const SizedBox(height: AppSpace.md),
              ],
              if (hasIphone) ...[
                Card(
                  key: const ValueKey('screenTimeIphoneNote'),
                  child: ListTile(
                    leading: const Icon(Icons.info_outline),
                    title: Text(l10n.stIphoneNotYet),
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
              ],
              ..._rulesSection(context, child),
              const SizedBox(height: AppSpace.sm),
              _WhereTimeWent(childId: _childId),
            ],
          );
        },
      ),
    );
  }

  List<Widget> _rulesSection(BuildContext context, Child child) {
    final l10n = context.l10n;
    final overview = ref.watch(familyProvider).valueOrNull;
    final rulesAsync = ref.watch(rulesProvider(_childId));
    final rules = rulesAsync.valueOrNull;
    if (rules == null) {
      if (rulesAsync.hasError) {
        return [
          ErrorRetryView(
            key: const ValueKey('screenTimeRulesFailed'),
            message: l10n.stLoadFailed,
            onRetry: () => ref.invalidate(rulesProvider(_childId)),
          ),
        ];
      }
      return [const Padding(padding: EdgeInsets.all(AppSpace.xl), child: Center(child: CircularProgressIndicator()))];
    }
    final st = rules.screenTime;
    final daily = _pendingDaily ?? st.dailyLimitMinutes;
    final weekendStored = _pendingWeekend ?? st.weekendLimitMinutes;
    final weekend = weekendStored > 0 ? weekendStored : daily;
    // #1677 (Bureau 23:40, required 2): the ring and the fifth button use the home card's own
    // calculation, so today's acked bonuses show here too and the two screens cannot disagree.
    // Not the server's `bonusMinutesToday`: it is a running total that never resets (#1700).
    final stDevices = overview?.devicesFor(_childId) ?? const <Device>[];
    final primaryDevice = selectPrimaryHomeDevice(stDevices);
    final historyAsync = primaryDevice != null
        ? ref.watch(deviceCommandHistoryProvider(primaryDevice.id))
        : null;
    // The home card's own tests for "can this number be shown as true" (#1929): a usage day that has
    // passed, or rules or extra time that failed to load, must not become "left today" here while
    // the home card says that the figure isn't available.
    final now = ref.watch(clockProvider)();
    final utcOffsetMinutes = overview?.family.utcOffsetMinutes;
    final timeSummary = computeHomeTimeSummary(
      usedMinutes: child.screenTimeTodayMinutes,
      usageDay: child.screenTimeUsageDay,
      rules: rules,
      now: now,
      utcOffsetMinutes: utcOffsetMinutes,
      primaryDeviceHistory: historyAsync?.valueOrNull ?? const <DeviceCommand>[],
      amountValid: child.screenTimeTodayMinutesValid,
      rulesKnown: rulesAsync.hasValue && !rulesAsync.hasError,
      bonusHistoryKnown:
          historyAsync == null || (historyAsync.hasValue && !historyAsync.hasError),
      appInfoOff: noDeviceSendsMinutes(stDevices),
    );
    // A stored or granted limit at or above 1440 is No limit, exactly as the child and the home card
    // read it.
    final limit = timeSummary.effectiveLimitMinutes >= kNoLimitMinutes
        ? 0
        : timeSummary.effectiveLimitMinutes;
    final paused = ref.watch(childInternetStatusProvider(_childId)).valueOrNull?.paused ?? false;
    // #1677 findings 1 and 2: "no limit" is kNoLimitMinutes (or the legacy 0) for either row, and the
    // switch restores the last limited value rather than dropping the parent to a made-up default.
    final dailyNoLimit = daily == 0 || daily >= kNoLimitMinutes;
    // The weekend is its own limit (Claude 23:01). Only the legacy `0` means "same as school days",
    // and only then does it inherit the school-day state.
    final weekendNoLimit =
        weekendStored == 0 ? dailyNoLimit : weekendStored >= kNoLimitMinutes;
    _lastDailyLimited ??= dailyNoLimit ? null : daily;
    _lastWeekendLimited ??= weekendStored > 0 && weekendStored < kNoLimitMinutes ? weekendStored : null;
    final schoolDays = st.schoolDays;
    final otherDays = otherLimitDays(schoolDays);
    // #1552: mark the row in force today using the same family wall clock and school-day
    // normalization as computeHomeTimeSummary so the active chip agrees with the ring above.
    final wallNow = familyWallClock(
      now,
      utcOffsetMinutes ?? (child.screenTimeUsageDay == null ? null : 0),
    );
    final configuredDays = schoolDays.where((d) => d >= 1 && d <= 7).toList();
    final activeLimitKind = activeLimitKindFor(
      wallNow,
      configuredDays.isEmpty ? const [1, 2, 3, 4, 5] : configuredDays,
    );
    final buttonStyle = OutlinedButton.styleFrom(minimumSize: const Size(48, 48));

    return [
      // #442: with one phone switched off, today's minutes are not the whole story.
      if (AppInfoOffNotice.forDevices(stDevices) case final notice?) notice,
      _TodayRing(summary: timeSummary),
      const SizedBox(height: AppSpace.sm),
      RulesBehindBanner(childId: _childId),
      // The whole card is hidden when today already has no limit: more time on top of no limit means nothing.
      if (limit > 0) ...[
        Card(
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l10n.stAddTimeHeader, style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: AppSpace.sm),
                Wrap(
                  spacing: AppSpace.sm,
                  runSpacing: AppSpace.sm,
                  children: [
                    // #1677 finding 3: the home card's choices, so a parent sees the same set in both
                    // places. "Rest of today" is deliberately absent until the lead says what it grants.
                    // #1677 (Bureau 23:40, required 1): the home card's own labels, so a parent never
                    // reads "+60" here and "+1 h" on the other screen.
                    for (final minutes in const [15, 30, 60, 120])
                        OutlinedButton(
                          key: ValueKey('screenTimeAdd$minutes'),
                          style: buttonStyle,
                          onPressed: _granting ? null : () => _grant(minutes),
                          child: Text(switch (minutes) {
                            15 => l10n.homeBonusPlus15,
                            30 => l10n.homeBonusPlus30,
                            60 => l10n.homeBonusPlus1h,
                            _ => l10n.homeBonusPlus2h,
                          }),
                        ),
                  ],
                ),
                // #1677 (Claude 23:01): the fifth choice, full width. A 1440 bonus on the existing route,
                // which lifts today's limit only — bedtime and blocked apps are separate rules and stay on.
                const SizedBox(height: AppSpace.sm),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    key: const ValueKey('screenTimeRestOfToday'),
                    style: buttonStyle,
                    onPressed: _granting || _restOfTodayPending ? null : _scheduleRestOfToday,
                    child: Semantics(
                      button: true,
                      label: l10n.stRestOfTodayLabel,
                      hint: l10n.stRestOfTodayHint,
                      child: Text(l10n.homeBonusRestOfToday, textAlign: TextAlign.center),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpace.sm),
      ],
      // Its own button, because pausing is not a way to add time. Inset to line up with the cards.
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            key: const ValueKey('screenTimePause'),
            style: buttonStyle,
            onPressed: _pausing || ref.watch(internetPostingProvider(_childId))
                ? null
                : () => _togglePause(paused),
            icon: Icon(paused ? Icons.wifi : Icons.wifi_off),
            label: Text(paused ? l10n.commandResumeInternet : l10n.commandPauseInternet),
          ),
        ),
      ),
      const SizedBox(height: AppSpace.sm),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.stEveryWeekHeader, style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: AppSpace.xs),
              _LimitStepper(
                keyName: 'schoolDays',
                label: l10n.stSchoolDays,
                range: screenTimeDaysText(context, l10n, schoolDays),
                value: dailyNoLimit ? l10n.stNoLimit : formatScreenMinutes(l10n, daily),
                isToday: activeLimitKind == ScreenTimeLimitKind.daily,
                noLimit: dailyNoLimit,
                onNoLimit: _saving
                    ? null
                    : (on) => on
                        ? _saveLimit(daily: kNoLimitMinutes)
                        : _saveLimit(daily: _lastDailyLimited ?? _defaultLimited),
                onLess: _saving || dailyNoLimit || daily <= _step
                    ? null
                    : () {
                        final next = (daily - _step).clamp(_step, _max);
                        _lastDailyLimited = next;
                        _saveLimit(daily: next);
                      },
                onMore: _saving || dailyNoLimit || daily >= _max
                    ? null
                    : () {
                        final next = (daily + _step).clamp(_step, _max);
                        _lastDailyLimited = next;
                        _saveLimit(daily: next);
                      },
              ),
              const Divider(),
              _LimitStepper(
                keyName: 'weekend',
                label: l10n.stWeekend,
                // #1677 (Claude 23:01): the two limits are independent on main
                // (`ChildHomePolicyTest.kt:88-93`: weekday 1440, weekend 180 stays 180), so P-10 never
                // hides the weekend row or asks for a school-day limit first.
                range: weekendStored == 0
                    ? '${screenTimeDaysText(context, l10n, otherDays)} · ${l10n.stSameAsSchoolDays}'
                    : screenTimeDaysText(context, l10n, otherDays),
                value: weekendNoLimit ? l10n.stNoLimit : formatScreenMinutes(l10n, weekend),
                isToday: activeLimitKind == ScreenTimeLimitKind.weekend,
                noLimit: weekendNoLimit,
                onNoLimit: _saving
                    ? null
                    : (on) => on
                        ? _saveLimit(weekend: kNoLimitMinutes)
                        : _saveLimit(weekend: _lastWeekendLimited ?? _defaultLimited),
                // The weekend steps on its own: school days at No limit must not grey it.
                onLess: _saving || weekendNoLimit || weekend <= _step
                    ? null
                    : () {
                        final next = (weekend - _step).clamp(_step, _max);
                        _lastWeekendLimited = next;
                        _saveLimit(weekend: next);
                      },
                onMore: _saving || weekendNoLimit || weekend >= _max
                    ? null
                    : () {
                        final next = (weekend + _step).clamp(_step, _max);
                        _lastWeekendLimited = next;
                        _saveLimit(weekend: next);
                      },
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: AppSpace.sm),
      Card(
        child: Builder(builder: (context) {
          // With large text there is no width for "View" beside the words: the title then broke
          // mid-word ("counte / d"). From 130 % text up, "View" goes on its own line under them.
          final stacked = MediaQuery.textScalerOf(context).scale(1) >= 1.3;
          final view = TextButton(
            key: const ValueKey('screenTimeNeverCountedView'),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () => context.push('/child/$_childId/rules?tab=apps'),
            child: Text(l10n.stView),
          );
          final detail = Text(rules.alwaysAllowedApps.isEmpty
              ? l10n.stNeverCountedNone
              : l10n.stNeverCountedCount(rules.alwaysAllowedApps.length));
          return ListTile(
            key: const ValueKey('screenTimeNeverCounted'),
            // The icon is decoration; with large text its width goes to the words.
            leading: stacked ? null : const Icon(Icons.all_inclusive),
            title: Text(l10n.stNeverCounted),
            subtitle: stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      detail,
                      Align(alignment: AlignmentDirectional.centerStart, child: view),
                    ],
                  )
                : detail,
            trailing: stacked ? null : view,
          );
        }),
      ),
    ];
  }
}

class _ChildChips extends StatelessWidget {
  final List<Child> children;
  final String selectedId;
  final ValueChanged<String> onSelected;
  const _ChildChips({required this.children, required this.selectedId, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.sm,
      children: [
        for (final c in children)
          ChoiceChip(
            key: ValueKey('screenTimeChild-${c.id}'),
            label: Text(firstStrongIsolate(c.displayName)),
            selected: c.id == selectedId,
            onSelected: (_) => onSelected(c.id),
          ),
      ],
    );
  }
}

class _TodayRing extends StatelessWidget {
  final HomeTimeSummary summary;
  const _TodayRing({required this.summary});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final used = summary.usedMinutes;
    final effective = summary.effectiveLimitMinutes;
    // Only a limit that is known, and measured against a known amount, gets a ring and "left".
    final limit = summary.amountAvailable && summary.limitAvailable && effective < kNoLimitMinutes
        ? effective
        : 0;
    // A grant for the rest of today is not "no daily limit is set": the stored limit is back tomorrow.
    final liftedToday = effective >= kNoLimitMinutes && summary.baseLimitMinutes < kNoLimitMinutes;
    final limitLine = !summary.limitAvailable
        ? l10n.homeLimitUnavailable
        : liftedToday
            ? l10n.homeNoLimitToday
            : effective <= 0 || effective >= kNoLimitMinutes
                ? l10n.stNoLimitSet
                : l10n.homeLimitOnly(formatScreenMinutes(l10n, effective));
    final String headline;
    final String? detail;
    if (summary.appInfoOff) {
      // #442: the notice above says why there is no amount.
      headline = limitLine;
      detail = null;
    } else if (!summary.amountAvailable) {
      headline = l10n.homeRecordedUnavailable;
      detail = limitLine;
    } else if (limit <= 0) {
      headline = l10n.stUsedToday(formatScreenMinutes(l10n, used));
      detail = limitLine;
    } else if (used <= limit) {
      headline = l10n.stLeftToday(formatScreenMinutes(l10n, limit - used));
      detail = l10n.stUsedOf(formatScreenMinutes(l10n, used), formatScreenMinutes(l10n, limit));
    } else {
      headline = l10n.stOverLimit(formatScreenMinutes(l10n, used - limit));
      detail = l10n.stUsedOf(formatScreenMinutes(l10n, used), formatScreenMinutes(l10n, limit));
    }
    final progress = limit > 0 ? (used / limit).clamp(0.0, 1.0) : 0.0;
    final over = limit > 0 && used > limit;
    return Card(
      key: const ValueKey('screenTimeToday'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          children: [
            // With no limit there is nothing for a ring to measure, so it and its space go.
            if (limit > 0) ...[
              ExcludeSemantics(
                child: SizedBox(
                  key: const ValueKey('screenTimeRing'),
                  width: 112,
                  height: 112,
                  child: CircularProgressIndicator(
                    value: progress,
                    strokeWidth: 10,
                    backgroundColor: theme.colorScheme.surfaceContainerHighest,
                    color: over ? theme.colorScheme.error : theme.colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.md),
            ],
            Text(headline, textAlign: TextAlign.center, style: theme.textTheme.titleLarge),
            if (detail != null) ...[
              const SizedBox(height: AppSpace.xxs),
              Text(detail, textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
            ],
            if (summary.amountAvailable) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.insightsRecordedMayBeIncomplete,
                key: const ValueKey('screenTimeCaveat'),
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _LimitStepper extends StatelessWidget {
  final String keyName;
  final String label;
  final String range;
  final String value;
  final bool isToday;
  final VoidCallback? onLess;
  final VoidCallback? onMore;
  /// #1677 finding 2: a real No limit control. "Less time" must never be the road to unlimited.
  final bool noLimit;
  final ValueChanged<bool>? onNoLimit;
  const _LimitStepper({
    required this.keyName,
    required this.label,
    required this.range,
    required this.value,
    required this.onLess,
    required this.onMore,
    this.isToday = false,
    this.noLimit = false,
    this.onNoLimit,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final names = [
      Wrap(
        spacing: AppSpace.xs,
        runSpacing: AppSpace.xxs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(label, style: theme.textTheme.titleSmall),
          if (isToday)
            Container(
              key: const ValueKey('screenTimeTodayChip'),
              padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: 2),
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: BorderRadius.circular(AppSpace.sm),
              ),
              child: Text(
                l10n.screenTimeTodayChip,
                style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.onPrimary),
              ),
            ),
        ],
      ),
      Text(range, style: theme.textTheme.bodySmall),
      const SizedBox(height: AppSpace.xxs),
    ];
    // Beside the buttons a long word such as the Malay "persekolahan" would break in the middle.
    final namesAbove = isTightForWords(context);
    return Padding(
      key: ValueKey('screenTimeRow-$keyName'),
      padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (namesAbove) ...names,
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!namesAbove) ...names,
                    Text(value, key: ValueKey('screenTimeValue-$keyName'), style: theme.textTheme.bodyLarge),
                    // #1677 finding 2: the switch lives under the value, not beside the steppers. At 320 px
                    // with 200 % text the row has no width left for a fourth control, and a control that
                    // clips is worse than one that wraps.
                    if (onNoLimit != null)
                      // One stop for a screen reader: whose limit it is, and "No limit".
                      MergeSemantics(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Transform.scale(
                              scale: 0.8,
                              child: Semantics(
                                label: label,
                                child: Switch(
                                  key: ValueKey('screenTimeNoLimit-$keyName'),
                                  value: noLimit,
                                  onChanged: onNoLimit,
                                ),
                              ),
                            ),
                            Flexible(
                              child: Text(l10n.appsNoLimit,
                                  key: ValueKey('screenTimeNoLimitLabel-$keyName'),
                                  style: theme.textTheme.labelSmall),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                key: ValueKey('screenTimeLess-$keyName'),
                tooltip: l10n.stLess(label),
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: onLess,
                icon: const Icon(Icons.remove_circle_outline),
              ),
              IconButton(
                key: ValueKey('screenTimeMore-$keyName'),
                tooltip: l10n.stMore(label),
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: onMore,
                icon: const Icon(Icons.add_circle_outline),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Today's top apps from the usage rollup (`GET /v1/reports/usage?days=1`), named from the child's
/// installed-apps report so a parent never reads a package id.
class _WhereTimeWent extends ConsumerWidget {
  final String childId;
  const _WhereTimeWent({required this.childId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final usage = ref.watch(usageReportProvider((childId: childId, days: 1)));
    final installed = ref.watch(installedAppsProvider(childId)).valueOrNull;
    final names = {for (final a in installed?.apps ?? const <InstalledApp>[]) a.packageId: a};
    final apps = [...?usage.valueOrNull?.series.lastOrNull?.apps.where((a) => a.minutes > 0)]
      ..sort((a, b) => b.minutes.compareTo(a.minutes));
    final top = apps.take(5).toList();
    final most = top.isEmpty ? 1 : top.first.minutes;
    return Card(
      key: const ValueKey('screenTimeWhere'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.stWhereTimeWent, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpace.sm),
            if (usage.isLoading && top.isEmpty)
              const LinearProgressIndicator()
            else if (top.isEmpty)
              Text(l10n.stNoUseYet, style: theme.textTheme.bodyMedium)
            else
              for (final a in top)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.xs),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      () {
                        final name = Text(
                          firstStrongIsolate(appDisplayName(
                            context,
                            names,
                            a.app,
                            savedName: a.app.contains('.') ? null : a.app,
                            reportKnown: names.isNotEmpty,
                          )),
                          style: theme.textTheme.bodyLarge,
                        );
                        final time = Text(formatScreenMinutes(l10n, a.minutes), style: theme.textTheme.bodyMedium);
                        // Beside its time a long word would break at large text.
                        return isLargeText(context)
                            ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [name, time])
                            : Row(children: [Expanded(child: name), const SizedBox(width: AppSpace.sm), time]);
                      }(),
                      const SizedBox(height: AppSpace.xxs),
                      ExcludeSemantics(
                        child: LinearProgressIndicator(value: a.minutes / most, minHeight: 6),
                      ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
