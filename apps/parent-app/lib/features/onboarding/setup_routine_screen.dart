import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../api/models.dart';
import '../../api/session_token_store.dart';
import '../../core/session_scope.dart';
import '../../api/permission_errors.dart';
import '../../core/limit_duration.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/layout_helpers.dart';
import '../rules/iphone_window.dart';
import '../rules/rules_editor_screen.dart' show formatTime, kNoLimitMinutes, parseTime;
import '../rules/screen_time_today.dart';

/// #1290 (UI/UX Bureau 7622779068): the parent confirms the daily routine while adding a child, so
/// nothing time-based is on unless the parent saw it. Three rows: daily screen time (on, 3 h), bedtime
/// (on, 21:00–07:00) and school hours (**off** until the parent switches them on; school days differ by
/// country and a wrong guess locks a child out). "Skip for now" turns all three off and leaves one card
/// on the child's Overview ([SetupRoutineCard]).
///
/// The safety defaults (blocked categories, SafeSearch) are not on this step and are never changed by it.

/// The limit a switched-on "Daily screen time" row starts from when the stored one is "no limit".
const int kSetupRoutineDefaultLimitMinutes = 180;

String _setupRoutineCardKey(String childId) => 'setup_routine_card:$childId';

/// True while the "Set up {child}'s routine" card is owed for [childId]: the parent skipped the step (or
/// continued with all three off) and has not dismissed the card. Kept on this phone only.
final setupRoutineCardPendingProvider = FutureProvider.family<bool, String>((ref, childId) async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_setupRoutineCardKey(childId)) ?? false;
});

Future<void> _writeRoutinePreference(
  SessionTokenStore? store,
  int? generation,
  Future<void> Function() write,
) {
  if (store == null) return write();
  return store.writePreferences(generation ?? store.generation, write);
}

Future<void> setSetupRoutineCardPending(
  String childId,
  bool pending, {
  SessionTokenStore? tokenStore,
  int? generation,
}) async {
  final sessionGeneration = generation ?? tokenStore?.generation;
  final prefs = await SharedPreferences.getInstance();
  await _writeRoutinePreference(tokenStore, sessionGeneration, () async {
    if (pending) {
      await prefs.setBool(_setupRoutineCardKey(childId), true);
    } else {
      await prefs.remove(_setupRoutineCardKey(childId));
    }
  });
}

String _setupRoutineOwedKey(String childId) => 'setup_routine_owed:$childId';

/// The routine step is owed for [childId]: the child was created on this phone and the parent has not
/// yet tapped Continue or Skip. Set at creation, cleared when the step finishes. A child that already
/// existed is never owed the step, so setup never touches its rules (Bureau rule 4; Codex on #1672).
Future<void> setSetupRoutineOwed(
  String childId,
  bool owed, {
  SessionTokenStore? tokenStore,
  int? generation,
}) async {
  if (childId.isEmpty) return;
  final sessionGeneration = generation ?? tokenStore?.generation;
  final prefs = await SharedPreferences.getInstance();
  await _writeRoutinePreference(tokenStore, sessionGeneration, () async {
    if (owed) {
      await prefs.setBool(_setupRoutineOwedKey(childId), true);
    } else {
      await prefs.remove(_setupRoutineOwedKey(childId));
    }
  });
}

Future<bool> isSetupRoutineOwed(String childId) async {
  if (childId.isEmpty) return false;
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_setupRoutineOwedKey(childId)) ?? false;
}

/// The dashboard's gate before pairing (#1290, Codex on #1672): a child created on this phone whose
/// stored daily limit could not yet be replaced by "nothing on" (the write failed, or the parent pressed
/// Back while it was running) must not reach pairing with a limit nobody confirmed. While the step is
/// owed this shows the "Daily routine" step in place of [child] (the pairing screen); [child] is built
/// only once the step is no longer owed. Wraps the shared `/child/:id/pair` route, so every dashboard
/// entry to pairing passes through it. The wizard has its own gate (it routes on the same flag).
class RoutineBeforePairing extends StatefulWidget {
  const RoutineBeforePairing({super.key, required this.childId, required this.child});

  final String childId;
  final Widget child;

  @override
  State<RoutineBeforePairing> createState() => _RoutineBeforePairingState();
}

class _RoutineBeforePairingState extends State<RoutineBeforePairing> {
  bool? _owed;

  @override
  void initState() {
    super.initState();
    isSetupRoutineOwed(widget.childId).then((owed) {
      if (mounted) setState(() => _owed = owed);
    });
  }

  @override
  Widget build(BuildContext context) {
    final owed = _owed;
    if (owed == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (!owed) return widget.child;
    return SetupRoutineScreen(
      childId: widget.childId,
      wizard: false,
      onDone: () => setState(() => _owed = false),
    );
  }
}

/// True when none of the three routine rules is on.
bool routineAllOff(ScreenTimeRule st) =>
    st.dailyLimitMinutes >= kNoLimitMinutes &&
    st.weekendLimitMinutes >= kNoLimitMinutes &&
    !st.bedtimeEnabled &&
    !st.schoolHoursEnabled;

ScreenTimeRule _with(
  ScreenTimeRule s, {
  int? dailyLimitMinutes,
  int? weekendLimitMinutes,
  String? bedtimeStart,
  String? bedtimeEnd,
  bool? bedtimeEnabled,
  bool? schoolHoursEnabled,
  bool? schoolHoursOnIphone,
  String? schoolStart,
  String? schoolEnd,
  List<int>? schoolDays,
}) =>
    ScreenTimeRule(
      dailyLimitMinutes: dailyLimitMinutes ?? s.dailyLimitMinutes,
      weekendLimitMinutes: weekendLimitMinutes ?? s.weekendLimitMinutes,
      bedtimeStart: bedtimeStart ?? s.bedtimeStart,
      bedtimeEnd: bedtimeEnd ?? s.bedtimeEnd,
      bedtimeEnabled: bedtimeEnabled ?? s.bedtimeEnabled,
      schoolHoursEnabled: schoolHoursEnabled ?? s.schoolHoursEnabled,
      schoolHoursOnIphone: schoolHoursOnIphone ?? s.schoolHoursOnIphone,
      schoolStart: schoolStart ?? s.schoolStart,
      schoolEnd: schoolEnd ?? s.schoolEnd,
      schoolDays: schoolDays ?? s.schoolDays,
    );

/// What the step shows before the parent touches it (Bureau decision): the stored daily limit, Bedtime
/// **on** at the stored times and School hours **off**, whatever the stored switches say. A new child is
/// stored with both windows off (#1172), so Bedtime only becomes real when the parent taps Continue.
ScreenTimeRule setupRoutineInitial(ScreenTimeRule stored) =>
    _with(stored, bedtimeEnabled: true, schoolHoursEnabled: false);

/// All three off, with the times kept so switching one on later in Edit rules starts from them.
ScreenTimeRule setupRoutineSkipped(ScreenTimeRule stored) => _with(
      stored,
      dailyLimitMinutes: kNoLimitMinutes,
      weekendLimitMinutes: kNoLimitMinutes,
      bedtimeEnabled: false,
      schoolHoursEnabled: false,
    );

class SetupRoutineScreen extends ConsumerStatefulWidget {
  const SetupRoutineScreen({super.key, this.childId, this.wizard = true, this.pickTime, this.onDone});

  /// Dashboard path only: called after Continue or Skip instead of popping the route (the pairing gate
  /// shows the step in place of the pairing screen and then carries on to it).
  final VoidCallback? onDone;

  /// The child being set up. Null in the wizard, which reads it from [onboardingProvider].
  final String? childId;

  /// True inside first-run setup (continues to `/setup/pair`); false when a child is added later from
  /// the dashboard (the route is popped).
  final bool wizard;

  /// Test seam for the platform time picker.
  final Future<TimeOfDay?> Function(BuildContext context, TimeOfDay initial)? pickTime;

  @override
  ConsumerState<SetupRoutineScreen> createState() => _SetupRoutineScreenState();
}

class _SetupRoutineScreenState extends ConsumerState<SetupRoutineScreen> {
  RuleSet? _saved;
  ScreenTimeRule? _draft;
  int _lastLimit = kSetupRoutineDefaultLimitMinutes;
  int _lastWeekendLimit = 300;
  bool _busy = false;
  String? _error;

  String get _childId => widget.childId ?? ref.read(onboardingProvider).childId ?? '';

  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _prepare());
  }

  /// Loads the child's rules and, for a child just created on this phone, first stores "nothing
  /// time-based on" (a new child is stored with a daily limit). From then on a parent who leaves the step
  /// any way other than Continue (Back, closing the app) has a child with no limit, bedtime or school
  /// hours and the Overview card, exactly as after Skip. Nothing is on until the parent confirms it.
  Future<void> _prepare() async {
    final childId = _childId;
    final tokenStore = ref.read(sessionScopeControllerProvider).tokenStore;
    final generation = tokenStore.generation;
    if (mounted) setState(() => _loadFailed = false);
    try {
      final rules = await ref.read(rulesProvider(childId).future);
      final st = rules.screenTime;
      if (st.dailyLimitMinutes < kNoLimitMinutes) _lastLimit = st.dailyLimitMinutes;
      if (st.weekendLimitMinutes < kNoLimitMinutes) _lastWeekendLimit = st.weekendLimitMinutes;
      var saved = rules;
      if (await isSetupRoutineOwed(childId)) {
        final neutral = rules.copyWith(screenTime: setupRoutineSkipped(st));
        final patch = neutral.changesFrom(rules);
        if (patch.isNotEmpty) {
          await ref.read(apiClientProvider).raw.patch('/v1/rules/$childId', data: patch);
        }
        await setSetupRoutineCardPending(
          childId,
          true,
          tokenStore: tokenStore,
          generation: generation,
        );
        // From the dashboard the step is no longer owed once "nothing on" is stored: Back is then the
        // same as Skip. Until it is stored the child stays owed, and `RoutineBeforePairing` keeps
        // it away from pairing. The wizard keeps the flag until Continue or Skip (it routes on it).
        if (!widget.wizard) {
          await setSetupRoutineOwed(
            childId,
            false,
            tokenStore: tokenStore,
            generation: generation,
          );
        }
        if (mounted) ref.invalidate(setupRoutineCardPendingProvider(childId));
        saved = neutral;
      }
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _draft = _with(
          setupRoutineInitial(st),
          dailyLimitMinutes: _lastLimit,
          weekendLimitMinutes: _lastWeekendLimit < _lastLimit ? _lastLimit : _lastWeekendLimit,
        );
      });
    } catch (_) {
      if (mounted) setState(() => _loadFailed = true);
    }
  }

  void _update(ScreenTimeRule next) => setState(() {
        _draft = next;
        _error = null;
      });

  Future<TimeOfDay?> _pick(TimeOfDay initial) =>
      widget.pickTime?.call(context, initial) ?? showTimePicker(context: context, initialTime: initial);

  static bool _schoolHoursTooShort(ScreenTimeRule st) => iphoneWindowTooShort(
        parseTime(st.schoolStart, const TimeOfDay(hour: 8, minute: 0)),
        parseTime(st.schoolEnd, const TimeOfDay(hour: 15, minute: 0)),
      );

  Future<void> _finish(ScreenTimeRule chosen) async {
    final saved = _saved;
    if (saved == null || _busy) return;
    final l10n = context.l10n;
    if (chosen.schoolHoursEnabled && chosen.schoolHoursOnIphone && _schoolHoursTooShort(chosen)) {
      setState(() => _error = l10n.iphoneWindowTooShort);
      return;
    }
    final childId = _childId;
    final tokenStore = ref.read(sessionScopeControllerProvider).tokenStore;
    final generation = tokenStore.generation;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final patch = saved.copyWith(screenTime: chosen).changesFrom(saved);
      if (patch.isNotEmpty) {
        await ref.read(apiClientProvider).raw.patch('/v1/rules/$childId', data: patch);
        ref.invalidate(rulesProvider(childId));
        ref.invalidate(familyProvider);
      }
      await setSetupRoutineOwed(
        childId,
        false,
        tokenStore: tokenStore,
        generation: generation,
      );
      await setSetupRoutineCardPending(
        childId,
        routineAllOff(chosen),
        tokenStore: tokenStore,
        generation: generation,
      );
      ref.invalidate(setupRoutineCardPendingProvider(childId));
      if (!mounted) return;
      if (widget.wizard) {
        await ref.read(onboardingProvider.notifier).routineFinished();
        if (mounted) context.go('/setup/pair');
      } else if (widget.onDone != null) {
        widget.onDone!();
      } else {
        Navigator.of(context).pop();
      }
    } on DioException catch (e) {
      if (mounted) setState(() => _error = friendlyErrorText(l10n, e, () => l10n.saveFailed));
    } catch (_) {
      if (mounted) setState(() => _error = l10n.saveFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editLimit() async {
    final draft = _draft;
    if (draft == null) return;
    final picked = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      builder: (_) => _LimitSheet(initial: draft.dailyLimitMinutes),
    );
    if (picked == null || !mounted) return;
    _lastLimit = picked;
    final weekend = draft.weekendLimitMinutes < picked ? picked : draft.weekendLimitMinutes;
    _lastWeekendLimit = weekend;
    _update(_with(draft, dailyLimitMinutes: picked, weekendLimitMinutes: weekend));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final childId = _childId;
    final child = ref.watch(familyProvider).valueOrNull?.children.where((c) => c.id == childId).firstOrNull;
    final draft = _draft;
    // Before a device is paired nobody knows what it will be, so the parent decides for an iPhone too.
    final phones = childPhones(ref, childId);
    final maybeIphone = phones.iphone || phones.none;

    Widget body;
    if (draft == null) {
      body = _loadFailed
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xl),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.onboardingNoNetwork, textAlign: TextAlign.center),
                    const SizedBox(height: AppSpace.md),
                    FilledButton.tonal(
                      onPressed: () {
                        ref.invalidate(rulesProvider(childId));
                        _prepare();
                      },
                      child: Text(l10n.tryAgain),
                    ),
                  ],
                ),
              ),
            )
          : const Center(child: CircularProgressIndicator());
    } else {
      final theme = Theme.of(context);
      final limitOn = draft.dailyLimitMinutes < kNoLimitMinutes;
      final isAr = Localizations.localeOf(context).languageCode == 'ar';
      String dayName(int weekday) => switch (weekday) {
            DateTime.monday => l10n.weekdayMon,
            DateTime.tuesday => l10n.weekdayTue,
            DateTime.wednesday => l10n.weekdayWed,
            DateTime.thursday => l10n.weekdayThu,
            DateTime.friday => l10n.weekdayFri,
            DateTime.saturday => l10n.weekdaySat,
            _ => l10n.weekdaySun,
          };
      final daysText = isAr
          ? arabicDayRangeLabel(
              draft.schoolDays,
              (first, last) => l10n.screenTimeDaysRange(dayName(first), dayName(last)),
              dayName,
            )
          : dayRangeLabel(draft.schoolDays, l10n.weekdayShort);

      Widget timeRow(String keyName, String label, String value, ValueChanged<String> onPicked) => Padding(
            padding: const EdgeInsetsDirectional.only(start: AppSpace.xxl + AppSpace.lg, bottom: AppSpace.xs),
            child: LabelValueRow(
              key: ValueKey(keyName),
              label: label,
              value: value,
              labelStyle: theme.textTheme.bodyLarge,
              onValueTap: _busy
                  ? null
                  : () async {
                      final t = await _pick(parseTime(value, const TimeOfDay(hour: 12, minute: 0)));
                      if (t != null && mounted) onPicked(formatTime(t));
                    },
            ),
          );

      body = SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
          Text(
            l10n.setupRoutineBody(firstStrongIsolate(child?.displayName ?? '')),
            style: theme.textTheme.bodyLarge,
          ),
          const SizedBox(height: AppSpace.md),
          SwitchListTile(
            key: const ValueKey('setupRoutineLimitSwitch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.hourglass_bottom_outlined),
            title: Text(l10n.setupRoutineDailyLimit, style: theme.textTheme.titleMedium),
            value: limitOn,
            onChanged: _busy
                ? null
                : (on) => _update(_with(
                      draft,
                      dailyLimitMinutes: on ? _lastLimit : kNoLimitMinutes,
                      weekendLimitMinutes: on ? _lastWeekendLimit : kNoLimitMinutes,
                    )),
          ),
          if (limitOn)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: AppSpace.xxl + AppSpace.lg, bottom: AppSpace.xs),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  key: const ValueKey('setupRoutineLimitSummary'),
                  style: TextButton.styleFrom(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(48, 48),
                    alignment: AlignmentDirectional.centerStart,
                  ),
                  onPressed: _busy ? null : _editLimit,
                  child: Text(l10n.dailyLimitDuration(formatLimitDuration(l10n, draft.dailyLimitMinutes))),
                ),
              ),
            ),
          const Divider(),
          SwitchListTile(
            key: const ValueKey('setupRoutineBedtimeSwitch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.bedtime_outlined),
            title: Text(l10n.bedtime, style: theme.textTheme.titleMedium),
            value: draft.bedtimeEnabled,
            onChanged: _busy ? null : (on) => _update(_with(draft, bedtimeEnabled: on)),
          ),
          if (draft.bedtimeEnabled) ...[
            timeRow('setupRoutineBedtimeStart', l10n.starts, draft.bedtimeStart,
                (v) => _update(_with(draft, bedtimeStart: v))),
            timeRow('setupRoutineBedtimeEnd', l10n.ends, draft.bedtimeEnd,
                (v) => _update(_with(draft, bedtimeEnd: v))),
          ],
          const Divider(),
          SwitchListTile(
            key: const ValueKey('setupRoutineSchoolSwitch'),
            contentPadding: EdgeInsets.zero,
            secondary: const Icon(Icons.school_outlined),
            title: Text(l10n.schoolHours, style: theme.textTheme.titleMedium),
            value: draft.schoolHoursEnabled,
            onChanged: _busy
                ? null
                : (on) => _update(_with(draft, schoolHoursEnabled: on, schoolHoursOnIphone: on && maybeIphone)),
          ),
          if (draft.schoolHoursEnabled) ...[
            if (maybeIphone)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: AppSpace.xxl + AppSpace.lg, bottom: AppSpace.xs),
                child: IphoneWindowSwitch(
                  key: const ValueKey('setupRoutineSchoolIphoneSwitch'),
                  childId: childId,
                  value: draft.schoolHoursOnIphone,
                  onChanged: _busy ? null : (on) => _update(_with(draft, schoolHoursOnIphone: on)),
                  onText: l10n.schoolHoursIphoneOn,
                  offText: l10n.schoolHoursIphoneOff,
                  tooShort: _schoolHoursTooShort(draft),
                ),
              ),
            timeRow('setupRoutineSchoolStart', l10n.starts, draft.schoolStart,
                (v) => _update(_with(draft, schoolStart: v))),
            timeRow('setupRoutineSchoolEnd', l10n.ends, draft.schoolEnd,
                (v) => _update(_with(draft, schoolEnd: v))),
            Padding(
              padding: const EdgeInsetsDirectional.only(start: AppSpace.xxl + AppSpace.lg, bottom: AppSpace.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (daysText.isNotEmpty)
                    Text(daysText, key: const ValueKey('setupRoutineSchoolDays'), style: theme.textTheme.bodyMedium),
                  const SizedBox(height: AppSpace.xs),
                  Wrap(
                    spacing: AppSpace.sm,
                    children: [
                      for (var i = 1; i <= 7; i++)
                        FilterChip(
                          key: ValueKey('setupRoutineSchoolDay$i'),
                          label: Text(l10n.weekdayShort(i)),
                          selected: draft.schoolDays.contains(i),
                          onSelected: _busy
                              ? null
                              : (sel) {
                                  final days = {...draft.schoolDays};
                                  sel ? days.add(i) : days.remove(i);
                                  _update(_with(draft, schoolDays: days.toList()..sort()));
                                },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppSpace.md),
            Semantics(
              liveRegion: true,
              child: Text(
                _error!,
                key: const ValueKey('setupRoutineError'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ],
          const SizedBox(height: AppSpace.xl),
          FilledButton(
            key: const ValueKey('setupRoutineContinue'),
            onPressed: _busy ? null : () => _finish(draft),
            child: Text(l10n.continueLabel),
          ),
          const SizedBox(height: AppSpace.sm),
          TextButton(
            key: const ValueKey('setupRoutineSkip'),
            onPressed: _busy ? null : () => _finish(setupRoutineSkipped(draft)),
            child: Text(l10n.setupRoutineSkip),
          ),
        ],
        ),
      );
    }

    // In the wizard Back must never leave a half-set-up account outside it (#1363): the arrow returns to
    // the child step, which offers "continue with this child" and comes straight back here while the
    // step is owed. From the dashboard Back simply leaves: once "nothing on" is stored that is the same
    // as Skip for now, and until it is stored the child stays owed and cannot reach pairing
    // (`RoutineBeforePairing`).
    return PopScope(
      canPop: !widget.wizard,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !widget.wizard) return;
        ref.read(onboardingProvider.notifier).backToChild();
        context.go('/setup/child');
      },
      child: Scaffold(
        appBar: AppBar(title: Text(l10n.setupRoutineTitle)),
        body: SafeArea(child: body),
      ),
    );
  }
}

class _LimitSheet extends StatefulWidget {
  const _LimitSheet({required this.initial});
  final int initial;

  @override
  State<_LimitSheet> createState() => _LimitSheetState();
}

class _LimitSheetState extends State<_LimitSheet> {
  static const double _min = 15;
  static const double _max = 720;
  late double _value = widget.initial.toDouble().clamp(_min, _max);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final minutes = (_value / 15).round() * 15;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(AppSpace.lg, 0, AppSpace.lg, AppSpace.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.dailyLimitDuration(formatLimitDuration(l10n, minutes)),
              key: const ValueKey('setupRoutineLimitSheetValue'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Slider(
              key: const ValueKey('setupRoutineLimitSlider'),
              min: _min,
              max: _max,
              divisions: ((_max - _min) / 15).round(),
              value: _value,
              label: formatLimitDuration(l10n, minutes),
              onChanged: (v) => setState(() => _value = v),
            ),
            const SizedBox(height: AppSpace.sm),
            FilledButton(
              key: const ValueKey('setupRoutineLimitSheetSave'),
              onPressed: () => Navigator.of(context).pop(minutes),
              child: Text(l10n.save),
            ),
          ],
        ),
      ),
    );
  }
}

/// The Overview card owed after a skipped routine step (rule 2 of the Bureau decision): shown while the
/// card is pending on this phone and none of the three is on; gone once one is on or the parent dismisses it.
class SetupRoutineCard extends ConsumerWidget {
  const SetupRoutineCard({super.key, required this.childId, required this.childName});

  final String childId;
  final String childName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pending = ref.watch(setupRoutineCardPendingProvider(childId)).valueOrNull ?? false;
    final rules = ref.watch(rulesProvider(childId)).valueOrNull;
    if (!pending || rules == null || !routineAllOff(rules.screenTime)) return const SizedBox.shrink();
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('setupRoutineCard'),
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n.setupRoutineCardTitle(firstStrongIsolate(childName)), style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpace.xs),
            Text(l10n.setupRoutineCardBody, style: theme.textTheme.bodyMedium),
            const SizedBox(height: AppSpace.sm),
            Wrap(
              spacing: AppSpace.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.tonal(
                  key: const ValueKey('setupRoutineCardAction'),
                  onPressed: () => context.push('/child/$childId/rules'),
                  child: Text(l10n.setupRoutineCardAction),
                ),
                TextButton(
                  key: const ValueKey('setupRoutineCardDismiss'),
                  onPressed: () async {
                    final store = ref.read(sessionScopeControllerProvider).tokenStore;
                    await setSetupRoutineCardPending(
                      childId,
                      false,
                      tokenStore: store,
                      generation: store.generation,
                    );
                    ref.invalidate(setupRoutineCardPendingProvider(childId));
                  },
                  child: Text(l10n.dismiss),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
