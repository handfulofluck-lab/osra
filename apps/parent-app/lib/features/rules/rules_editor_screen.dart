import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/digits.dart';
import '../../core/limit_duration.dart';
import '../../api/models.dart';
import '../../core/localized_list.dart';
import '../../l10n/l10n.dart';
import '../../providers/clock_provider.dart';
import 'screen_time_today.dart';

import '../../api/permission_errors.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/world_class_provider.dart';
import 'rules_behind_banner.dart';
import 'app_display.dart';
import 'app_picker.dart';
import 'iphone_window.dart';
import 'web_filter_p12_screen.dart' show WebFilterP12Screen, p12WebFilterEnabledProvider;
import '../../theme/app_tokens.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/layout_helpers.dart';
import '../../widgets/time_entry.dart';

const kLegacyWebCategories = ['pornography', 'gambling', 'violence', 'drugs', 'social_media', 'chat']; // legacy extras; the recommended 13 live in kRecommendedCategories (models.dart)

/// Parses "HH:mm" into a [TimeOfDay]; falls back to [fallback].
///
/// #771: a time typed on an Arabic or Urdu keyboard arrives in Arabic-Indic or Extended Arabic-Indic
/// digits, which `int.tryParse` does not read. Normalise first so ٢٢:٣٠ and ۲۲:۳۰ mean 22:30, exactly
/// like 22:30; display stays Western.
TimeOfDay parseTime(String value, TimeOfDay fallback) {
  final parts = normalizeDigits(value).split(':');
  if (parts.length != 2) return fallback;
  final h = int.tryParse(parts[0]);
  final m = int.tryParse(parts[1]);
  if (h == null || m == null) return fallback;
  return TimeOfDay(hour: h.clamp(0, 23), minute: m.clamp(0, 59));
}

String formatTime(TimeOfDay t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// #1613 (Claude, UI/UX Bureau, 22:05 UAE): a time is *shown* in the phone's own clock — 12-hour with
/// AM/PM where the phone is set that way, 24-hour otherwise — and always with Western digits, because the
/// Arabic localizations format with Arabic-Indic numerals and the product shows `0–9` everywhere.
String displayTimeOnPhoneClock(BuildContext context, TimeOfDay t) => normalizeDigits(
      MaterialLocalizations.of(context)
          .formatTimeOfDay(t, alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context)),
    );

/// Rules editor for one child (spec §7.9): Screen time / Web filter /
/// Apps / Routines. Save PUTs the full RuleSet to /v1/rules/:childId.
/// Issue #172 / ADR-0035: the payment surfaces the decision names. The list is a *suggestion* for the
/// shortcut, not a policy: nothing here is exempt from bedtime, and the parent confirms the package name
/// in the dialog before it becomes an always-allowed app.
const List<String> walletSuggestions = <String>[
  'com.samsung.android.spay',
  'com.google.android.apps.walletnfcrel',
  'com.samsung.android.samsungpay.gear',
];

/// #505/#1577: the screen-time sliders' range, in minutes, now to a whole day (Karim's 6 Dec decision).
/// The API accepts 0-1440, so a stored value still clamps only the thumb: the title and draft keep it.
const double kLimitSliderMin = 15;
const double kLimitSliderMax = 1440;

/// #1577: a day is the ceiling, so 1440 is stored as "no limit" rather than a 24 h number.
const int kNoLimitMinutes = 1440;

/// The value the switch falls back to when "No limit" is turned off before any limited value was
/// seen this session: two hours, the old default the slider opened at.
const int kDefaultLimitedMinutes = 120;

/// #505: where the slider's thumb sits for a stored limit. `Slider` throws for a value outside
/// `[min, max]`, which took the whole editor down for a child with 1440 stored, so the thumb is clamped.
/// Only the thumb: the title and label keep showing the stored value, and the draft keeps it until the
/// parent moves the slider, so saving another rule never rewrites the limit.
double limitSliderPosition(int minutes) => minutes.toDouble().clamp(kLimitSliderMin, kLimitSliderMax);

class RulesEditorScreen extends ConsumerStatefulWidget {
  final String childId;
  final int initialTab;
  const RulesEditorScreen({super.key, required this.childId, this.initialTab = 0});

  /// Tab index of the Web filter tab, where P-12 dispatches when its switch is on.
  static const int webFilterTab = 1;

  @override
  ConsumerState<RulesEditorScreen> createState() => _RulesEditorScreenState();
}

class _RulesEditorScreenState extends ConsumerState<RulesEditorScreen> {
  /// #1577: the last limited value per card, so the "No limit" switch round-trips (1440 ⇄ last).
  final Map<ScreenTimeLimitKind, int> _lastLimited = <ScreenTimeLimitKind, int>{};
  RuleSet _draft = const RuleSet();
  RuleSet? _saved;
  RuleSet? _lastLoadedRuleSet;
  /// #1552: the limit the parent edited that is not the one in force today, so the note and the
  /// one-tap action can appear under it and disappear when the limits match or the screen is left.
  ScreenTimeLimitKind? _editedNonToday;
  /// The snackbar this screen shows after the one-tap. It lives in the app-level ScaffoldMessenger, so
  /// it outlives a route pop unless the editor closes it on dispose (Codex, #1558 review).
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _todaySnackbar;
  bool _saving = false;
  String? _error;
  final _allowedDomains = TextEditingController();
  final _blockedDomains = TextEditingController();

  @override
  void dispose() {
    // `close()` is not idempotent: once the bar's action dismissed it, the messenger's queue is empty
    // and closing again throws "Bad state: No element" (hosted test, #1558). A failed close here means
    // it is already gone, which is the outcome we wanted.
    try {
      _todaySnackbar?.close();
    } catch (_) {}
    _todaySnackbar = null;
    _allowedDomains.dispose();
    _blockedDomains.dispose();
    super.dispose();
  }

  /// U33 (#868): the child's display name, for the picker's subtitle; null until the overview loads.
  String? get _childName {
    final overview = ref.watch(familyProvider).valueOrNull;
    if (overview == null) return null;
    for (final child in overview.children) {
      if (child.id == widget.childId) return child.displayName;
    }
    return null;
  }

  /// U33 (#868): reported package id → the app the phone described, for the chips and rows that render
  /// a choice the parent already made. A package the phone no longer reports is absent from this map and
  /// its chip falls back to the id — the only place an id can still surface, and only for what is saved.
  /// Codex's #872 finding: a missing id is *confirmed absent* only when a report exists. Before any
  /// device reports, the honest state is "pending" and the Bureaus' second line says so.
  bool get _reportKnown => _reportIsComplete(ref, widget.childId);

  Map<String, InstalledApp> get _appIndex {
    final report = ref.watch(installedAppsProvider(widget.childId)).valueOrNull;
    return {
      for (final app in report?.apps ?? const <InstalledApp>[])
        app.packageId: app,
    };
  }

  // #872 condition 2, Claude's data shape (05:16Z): the name comes from the installed-apps report at
  // display time; when nothing reports the id, the Bureaus' line and a "?" avatar replace it. The id is
  // never shown to a parent — that was the finding.
  String _nameOf(Map<String, InstalledApp> apps, String packageId) =>
      appDisplayName(context, apps, packageId, reportKnown: _reportKnown);

  Widget _chipIcon(Map<String, InstalledApp> apps, String packageId) =>
      appDisplayAvatar(apps, packageId);

  void _applyLoaded(RuleSet ruleSet) {
    final previous = _saved;
    final lastLoaded = _lastLoadedRuleSet;
    if (previous != null && lastLoaded != null) {
      // #1532: refresh a mounted, clean RulesEditorScreen when rulesProvider reloads
      // with a server-side change (for example after allowing an app from an alert),
      // without clobbering unsaved edits or re-applying an unchanged stale snapshot.
      final domainsDirty =
          _allowedDomains.text != previous.webFilter.allowedDomains.join(', ') ||
              _blockedDomains.text != previous.webFilter.blockedDomains.join(', ');
      if (identical(lastLoaded, ruleSet) ||
          ruleSet.changesFrom(lastLoaded).isEmpty ||
          domainsDirty ||
          _draft.changesFrom(previous).isNotEmpty) {
        return;
      }
    }
    _lastLoadedRuleSet = ruleSet;
    _saved = ruleSet;
    _draft = ruleSet;
    _allowedDomains.text = ruleSet.webFilter.allowedDomains.join(', ');
    _blockedDomains.text = ruleSet.webFilter.blockedDomains.join(', ');
  }

  /// #1221: the form differs from the rules last loaded or saved. Save is offered only then, and
  /// leaving asks first. Typed domains reach [_draft] on every keystroke, so the draft is the whole form.
  bool get _dirty {
    final saved = _saved;
    return saved != null && _draft.changesFrom(saved).isNotEmpty;
  }

  /// #1221: Back with unsaved edits asks once. "Leave anyway" drops the edits and leaves; "Stay" keeps
  /// the form as it is. The wording is the app's existing leave prompt, in every language.
  Future<void> _confirmDiscard() async {
    final l10n = context.l10n;
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        key: const ValueKey('rules-discard-dialog'),
        title: Text(l10n.mfaCodesLeaveTitle),
        // UI/UX Bureau (#1664): Stay is the default action, so it is the filled button and holds focus;
        // leaving is the deliberate, quieter choice.
        actions: [
          TextButton(
            key: const ValueKey('rules-discard-leave'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(l10n.mfaCodesLeave),
          ),
          FilledButton(
            key: const ValueKey('rules-discard-stay'),
            autofocus: true,
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(l10n.mfaCodesStay),
          ),
        ],
      ),
    );
    if (leave != true || !mounted) return;
    final saved = _saved;
    setState(() {
      if (saved != null) {
        _draft = saved;
        _allowedDomains.text = saved.webFilter.allowedDomains.join(', ');
        _blockedDomains.text = saved.webFilter.blockedDomains.join(', ');
      }
      _error = null;
    });
    // The pop must wait for the rebuild that turns `canPop` back on.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Navigator.of(context).maybePop();
    });
  }

  static bool _schoolHoursTooShort(ScreenTimeRule st) => iphoneWindowTooShort(
        parseTime(st.schoolStart, const TimeOfDay(hour: 8, minute: 0)),
        parseTime(st.schoolEnd, const TimeOfDay(hour: 15, minute: 0)),
      );

  Future<void> _save() async {
    final saved = _saved;
    if (saved == null || _saving) return;
    final submitted = _draft;
    // #1221: nothing changed, so there is nothing to send; a needless PATCH would bump `rulesVersion`
    // and push another `rules_updated` to the phone.
    if (submitted.changesFrom(saved).isEmpty) return;
    final l10n = context.l10n;
    final st = submitted.screenTime;
    if (st.schoolHoursEnabled && st.schoolHoursOnIphone && _schoolHoursTooShort(st)) {
      setState(() => _error = l10n.iphoneWindowTooShort);
      return;
    }
    // #1532: capture ProviderContainer and childId before awaiting PATCH so
    // leaving RulesEditorScreen while Save is in flight still invalidates
    // rulesProvider(childId) and related caches for other mounted views.
    final container = ProviderScope.containerOf(context, listen: false);
    final childId = widget.childId;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await container.read(apiClientProvider).raw.patch(
        '/v1/rules/$childId',
        data: submitted.changesFrom(saved),
      );
      final savedDevices =
          container.read(familyProvider).valueOrNull?.devicesFor(childId) ??
              const <Device>[];
      container.invalidate(rulesProvider(childId));
      // Issue #475: saving bumps `rulesVersion` on the server, and the banner compares that number with
      // what the phone applied. Without this the family snapshot still carries the pre-save version, so
      // right after Save `applied == rules` and the line the parent just earned never appears — which is
      // exactly the "I changed it, why is Meet still blocked?" moment it exists for.
      container.invalidate(familyProvider);
      // Issue #1439: keep web-filter blocked-site lists and reports fresh after any rule change.
      container.invalidate(reportSummaryProvider);
      container.invalidate(childInsightsProvider);
      container.invalidate(webHistoryProvider);
      // #876: the save queues a `rules_updated` command, so every delivery list on this child is stale from
      // this moment. The family snapshot already carries the devices, so refresh each one's history — the
      // list used to change only after leaving the screen and coming back.
      for (final device in savedDevices) {
        container.invalidate(deviceCommandHistoryProvider(device.id));
      }
      if (!mounted) return;
      _saved = submitted;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(l10n.rulesSaved)));
    } on DioException catch (e) {
      if (!mounted) return;
      // Issue #437 & U43: consent refusals name consent, offline errors keep connection wording,
      // and server refusals keep edits intact with saveFailedServer.
      setState(() => _error = saveErrorText(l10n, e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<TimeOfDay?> _pickTime(TimeOfDay initial) => showOsraTimeEntry(context, initial: initial);

  ({bool fits, double toolbarHeight}) _measureAppBarTitle(
    BuildContext context,
    AppLocalizations l10n,
  ) {
    final textScaler = MediaQuery.textScalerOf(context);
    final titleStyle = Theme.of(context).appBarTheme.titleTextStyle ??
        Theme.of(context).textTheme.titleLarge ??
        const TextStyle(fontSize: 22);
    const leadingAllowance = kToolbarHeight + AppSpace.lg;
    final availableTitleWidth = math.max(0.0, MediaQuery.sizeOf(context).width - leadingAllowance - AppSpace.lg);
    if (availableTitleWidth <= 0) return (fits: false, toolbarHeight: kToolbarHeight);
    final titlePainter = TextPainter(
      text: TextSpan(text: l10n.editRules, style: titleStyle),
      textDirection: Directionality.of(context),
      textScaler: textScaler,
      maxLines: 2,
    )..layout(maxWidth: availableTitleWidth);
    final neededHeight = (titlePainter.height + AppSpace.lg).ceilToDouble();
    final maxToolbar = math.max(kToolbarHeight, textScaler.scale(kToolbarHeight + AppSpace.sm));
    final fits = !titlePainter.didExceedMaxLines && neededHeight <= maxToolbar;
    return (fits: fits, toolbarHeight: fits ? math.max(kToolbarHeight, neededHeight) : kToolbarHeight);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rules = ref.watch(rulesProvider(widget.childId));
    ref.listen(rulesProvider(widget.childId), (_, next) => next.whenData(_applyLoaded));
    final appBarMetrics = _measureAppBarTitle(context, l10n);
    // #1221: the system Back and the AppBar arrow both come through PopScope, so unsaved edits are never
    // dropped silently. A save in flight is left alone: `_save` finishes whether or not the screen stays.
    return PopScope(
      canPop: !_dirty || _saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmDiscard();
      },
      child: _buildScaffold(context, l10n, rules, appBarMetrics),
    );
  }

  Widget _buildScaffold(
    BuildContext context,
    AppLocalizations l10n,
    AsyncValue<RuleSet> rules,
    ({bool fits, double toolbarHeight}) appBarMetrics,
  ) {
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: appBarMetrics.toolbarHeight,
        title: appBarMetrics.fits ? Text(l10n.editRules, maxLines: 2, overflow: TextOverflow.ellipsis) : null,
      ),
      body: rules.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => ErrorRetryView(
          message: friendlyErrorText(l10n, e, () => l10n.rulesLoadFailed),
          onRetry: () => ref.invalidate(rulesProvider(widget.childId)),
        ),
        data: (ruleSet) {
          _applyLoaded(ruleSet);
          return _buildTabs(context, showHeading: !appBarMetrics.fits);
        },
      ),
      bottomNavigationBar: rules.valueOrNull != null ? _buildSaveFooter(context, l10n) : null,
    );
  }

  Widget _pageHeading(BuildContext context, AppLocalizations l10n) => Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.xs),
        child: Semantics(
          header: true,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text(l10n.editRules, style: Theme.of(context).textTheme.titleLarge),
          ),
        ),
      );

  Widget _buildTabs(BuildContext context, {required bool showHeading}) {
    final l10n = context.l10n;
    // Issue #475: the child's phones report the rules version they have SAVED AND APPLIED, and this is the
    // screen where a parent changes the rules — so it is where "the phone hasn't picked this up yet" has to
    // appear. The child comes from the overview the app already loads (#475 review: no extra request).
    // The widget renders nothing when the child is current, so the column below is unconditional.
    return Column(
      children: [
        if (showHeading) _pageHeading(context, l10n),
        RulesBehindBanner(childId: widget.childId),
        Expanded(child: _editorBody(l10n)),
      ],
    );
  }

  Widget _buildSaveFooter(BuildContext context, AppLocalizations l10n) {
    final tokens = context.tokens;
    final maxFooterHeight = MediaQuery.sizeOf(context).height * 0.56;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxFooterHeight),
        child: Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: tokens.surface,
            border: Border(top: BorderSide(color: tokens.border)),
          ),
          padding: const EdgeInsets.fromLTRB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.sm),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) ...[
                Flexible(
                  child: SingleChildScrollView(
                    child: _SaveErrorBanner(
                      message: _error!,
                      saving: _saving,
                      onRetry: _save,
                      onDismiss: () => setState(() => _error = null),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpace.sm),
              ],
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  key: const ValueKey('rules-save-button'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52),
                  ),
                  // #1221: enabled only while the form differs from the saved rules.
                  onPressed: (_dirty && !_saving) ? _save : null,
                  child: _saving
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: tokens.onPrimary,
                          ),
                        )
                      : Text(l10n.save),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _editorBody(AppLocalizations l10n) {
    // #1238 review (Codex, 11:25): the flag must follow the SELECTED tab, not the
    // one the editor was constructed with. /child/:id/rules starts on Screen time,
    // so gating on `initialTab` meant the Web filter tab never showed P-12 in real
    // navigation — only in tests that passed `initialTab`.
    final p12Enabled = ref.watch(p12WebFilterEnabledProvider);
    return DefaultTabController(
      length: 4,
      initialIndex: widget.initialTab.clamp(0, 3),
      child: Column(
        children: [
          FadingScrollableTabBar(
            tabBar: TabBar(
              isScrollable: true,
              // U95 (#650): without this the strip centres itself when it fits and
              // left-aligns when it overflows, so the first tab visibly shifts.
              tabAlignment: TabAlignment.start,
              tabs: FadingScrollableTabBar.scaledTabs(context, [
                l10n.tabScreenTime,
                l10n.tabWebFilter,
                l10n.tabApps,
                l10n.tabRoutines,
              ]),
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                _buildScreenTime(),
                // P-12 renders its controls over THIS screen's draft, so the footer
                // Save below (the only Save on the screen) submits what the parent
                // sees — #1238 review.
                if (p12Enabled)
                  WebFilterP12Screen(
                    childId: widget.childId,
                    webFilter: _draft.webFilter,
                    onChanged: (webFilter) =>
                        setState(() => _draft = _draft.copyWith(webFilter: webFilter)),
                  )
                else
                  _buildWebFilter(),
                _buildApps(),
                _buildRoutines(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---- Screen time tab ----

  Widget _buildScreenTime() {
    final l10n = context.l10n;
    // Before a device is paired nobody knows what it will be, so the parent decides for an iPhone too.
    final phones = childPhones(ref, widget.childId);
    final maybeIphone = phones.iphone || phones.none;
    final st = _draft.screenTime;
    void update(ScreenTimeRule Function(ScreenTimeRule) f) =>
        setState(() => _draft = RuleSet(id: _draft.id, childId: _draft.childId, screenTime: f(st), webFilter: _draft.webFilter, appRules: _draft.appRules, routines: _draft.routines, socialMonitoring: _draft.socialMonitoring, contactAllowlist: _draft.contactAllowlist, alwaysAllowedApps: _draft.alwaysAllowedApps, appGroupRules: _draft.appGroupRules, updatedAt: _draft.updatedAt));

    Widget timeTile(String label, String value, ValueChanged<TimeOfDay> onPicked) => Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
          child: LabelValueRow(
            label: label,
            // Shown in the phone's clock (#1613), stored as the `HH:mm` the server keeps.
            value: displayTimeOnPhoneClock(context, parseTime(value, const TimeOfDay(hour: 12, minute: 0))),
            labelStyle: Theme.of(context).textTheme.bodyLarge,
            onValueTap: () async {
              final t = await _pickTime(parseTime(value, const TimeOfDay(hour: 12, minute: 0)));
              if (t != null) onPicked(t);
            },
          ),
        );

    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        // #1552 (Karim, 5 Dec): both limits sit side by side at the top and neither is hidden, with
        // the days each one covers written from the family's own school-day setting. The active one is
        // emphasised; the "Today" wording waits for the Bureaus because it is user-facing copy.
        Builder(builder: (context) {
          // The family's clock, injectable so a test can stand on a weekday or a weekend day.
          final now = ref.watch(clockProvider)();
          final active = activeLimitKindFor(now, st.schoolDays);
          final activeMinutes = active == ScreenTimeLimitKind.daily
              ? st.dailyLimitMinutes
              : st.weekendLimitMinutes;
          final activeName = active == ScreenTimeLimitKind.daily
              ? l10n.screenTimeLimitDaily
              : l10n.screenTimeLimitWeekend;
          final otherKind = active == ScreenTimeLimitKind.daily
              ? ScreenTimeLimitKind.weekend
              : ScreenTimeLimitKind.daily;
          String dayName(int weekday) => switch (weekday) {
                DateTime.monday => l10n.weekdayMon,
                DateTime.tuesday => l10n.weekdayTue,
                DateTime.wednesday => l10n.weekdayWed,
                DateTime.thursday => l10n.weekdayThu,
                DateTime.friday => l10n.weekdayFri,
                DateTime.saturday => l10n.weekdaySat,
                _ => l10n.weekdaySun,
              };
          String daysText(List<int> days) {
            if (Localizations.localeOf(context).languageCode != 'ar') {
              return dayRangeLabel(days, l10n.weekdayShort);
            }
            return arabicDayRangeLabel(
              days,
              (first, last) => l10n.screenTimeDaysRange(dayName(first), dayName(last)),
              dayName,
            );
          }

          // #1552: the one-tap applies the edited value to today's limit; Undo restores what today's
          // limit was before the tap (the UI/UX Bureau's rule), so a mis-tap costs one action.
          void applyToToday() {
            final editedValue = otherKind == ScreenTimeLimitKind.daily
                ? st.dailyLimitMinutes
                : st.weekendLimitMinutes;
            final previousToday = activeMinutes;
            void writeToday(int value) {
              // Undo can be tapped after the editor was popped; closing the snackbar on dispose is the
              // main guard, and this one covers a tap already in flight.
              if (!mounted) return;
              setState(() => _draft = RuleSet(
                    id: _draft.id,
                    childId: _draft.childId,
                    screenTime: active == ScreenTimeLimitKind.daily
                        ? ScreenTimeRule(
                            dailyLimitMinutes: value,
                            weekendLimitMinutes: _draft.screenTime.weekendLimitMinutes,
                            bedtimeStart: _draft.screenTime.bedtimeStart,
                            bedtimeEnd: _draft.screenTime.bedtimeEnd,
                            bedtimeEnabled: _draft.screenTime.bedtimeEnabled,
                            schoolHoursEnabled: _draft.screenTime.schoolHoursEnabled, schoolHoursOnIphone: _draft.screenTime.schoolHoursOnIphone,
                            schoolStart: _draft.screenTime.schoolStart,
                            schoolEnd: _draft.screenTime.schoolEnd,
                            schoolDays: _draft.screenTime.schoolDays,
                          )
                        : ScreenTimeRule(
                            dailyLimitMinutes: _draft.screenTime.dailyLimitMinutes,
                            weekendLimitMinutes: value,
                            bedtimeStart: _draft.screenTime.bedtimeStart,
                            bedtimeEnd: _draft.screenTime.bedtimeEnd,
                            bedtimeEnabled: _draft.screenTime.bedtimeEnabled,
                            schoolHoursEnabled: _draft.screenTime.schoolHoursEnabled, schoolHoursOnIphone: _draft.screenTime.schoolHoursOnIphone,
                            schoolStart: _draft.screenTime.schoolStart,
                            schoolEnd: _draft.screenTime.schoolEnd,
                            schoolDays: _draft.screenTime.schoolDays,
                          ),
                    webFilter: _draft.webFilter,
                    appRules: _draft.appRules,
                    routines: _draft.routines,
                    socialMonitoring: _draft.socialMonitoring,
                    contactAllowlist: _draft.contactAllowlist,
                    alwaysAllowedApps: _draft.alwaysAllowedApps,
                    appGroupRules: _draft.appGroupRules,
                    updatedAt: _draft.updatedAt,
                  ));
            }

            writeToday(editedValue);
            setState(() => _editedNonToday = null);
            final messenger = ScaffoldMessenger.of(context);
            messenger.hideCurrentSnackBar();
            _todaySnackbar = messenger.showSnackBar(SnackBar(
              content: Text(l10n.screenTimeTodayChanged(formatLimitDuration(l10n, editedValue))),
              action: SnackBarAction(label: l10n.undo, onPressed: () => writeToday(previousToday)),
            ));
          }

          Widget limitColumn({
            required ScreenTimeLimitKind kind,
            required int minutes,
            required List<int> days,
            required ValueChanged<int> onChanged,
          }) {
            final titles = Theme.of(context).textTheme;
            final isActive = kind == active;
            return
              // Each limit keeps its own semantics node: the two sliders share a row when space allows,
              // and without this the screen's container merges them so a screen reader announced only the first.
              Semantics(
                container: true,
                explicitChildNodes: true,
                child: Container(
                  padding: const EdgeInsets.all(AppSpace.sm),
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: isActive ? Theme.of(context).colorScheme.primary : Theme.of(context).dividerColor,
                      width: isActive ? 2 : 1,
                    ),
                    borderRadius: BorderRadius.circular(AppSpace.sm),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        minutes >= kNoLimitMinutes
                            ? l10n.appsNoLimit
                            : kind == ScreenTimeLimitKind.daily
                                ? l10n.dailyLimitDuration(formatLimitDuration(l10n, minutes))
                                : l10n.weekendLimitDuration(formatLimitDuration(l10n, minutes)),
                        style: titles.titleSmall,
                      ),
                      Text(daysText(days), style: titles.bodySmall),
                      if (isActive)
                        Padding(
                          padding: const EdgeInsets.only(top: AppSpace.xxs),
                          child: Container(
                            key: const ValueKey('screenTimeTodayChip'),
                            padding: const EdgeInsets.symmetric(horizontal: AppSpace.xs, vertical: 2),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.primary,
                              borderRadius: BorderRadius.circular(AppSpace.sm),
                            ),
                            child: Text(
                              l10n.screenTimeTodayChip,
                              style: titles.labelSmall?.copyWith(color: Theme.of(context).colorScheme.onPrimary),
                            ),
                          ),
                        ),
                      // #1577: a stored 1440 means "no limit"; the switch flips between that and the
                      // last limited value, so turning it off does not drop the parent at zero.
                      SwitchListTile.adaptive(
                        key: ValueKey('screenTimeNoLimit-${kind.name}'),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: minutes >= kNoLimitMinutes,
                        title: Text(l10n.appsNoLimit, style: titles.bodySmall),
                        onChanged: (on) {
                          if (on) {
                            if (minutes < kNoLimitMinutes) _lastLimited[kind] = minutes;
                            onChanged(kNoLimitMinutes);
                          } else {
                            onChanged(_lastLimited[kind] ?? kDefaultLimitedMinutes);
                          }
                          if (!isActive) setState(() => _editedNonToday = kind);
                        },
                      ),
                      Slider(
                        value: limitSliderPosition(minutes),
                        min: kLimitSliderMin,
                        max: kLimitSliderMax,
                        divisions: 95,
                        // UI/UX (7 Dec): with No limit on, the slider greys out rather than disappearing.
                        onChanged: minutes >= kNoLimitMinutes ? null : (v) {
                          final next = v.round();
                          if (next >= kNoLimitMinutes) _lastLimited[kind] = minutes;
                          onChanged(next);
                          if (!isActive) setState(() => _editedNonToday = kind);
                        },
                        // The value bubble would cover the day-range label; the card title already
                        // carries the live value (#1558 Bureau polish). Semantics keep the full words.
                        semanticFormatterCallback: (v) => formatLimitDuration(l10n, v.round()),
                      ),
                    ],
                  ),
                ),
              );
          }

          // The UI/UX Bureau's rule (#1558, from the 320/200 frames): one column when each card would be
          // narrower than about 160 dp of inner width, or when the text is scaled >= 1.3 — otherwise the
          // slider thumb is too small to drag and the Arabic Weekend title wraps one word per line. 390 dp
          // leaves ~173 dp per card and stays a row; 320 dp leaves ~138 and stacks.
          Widget cards() {
            final scale = MediaQuery.textScalerOf(context).scale(1);
            return LayoutBuilder(builder: (context, constraints) {
              final perCard = (constraints.maxWidth - AppSpace.sm) / 2;
              final stack = perCard < 160 || scale >= 1.3;
              final dailyCard = limitColumn(
                kind: ScreenTimeLimitKind.daily,
                minutes: st.dailyLimitMinutes,
                days: st.schoolDays,
                onChanged: (v) => update((s) => ScreenTimeRule(dailyLimitMinutes: v, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays)),
              );
              final weekendCard = limitColumn(
                kind: ScreenTimeLimitKind.weekend,
                minutes: st.weekendLimitMinutes,
                days: otherLimitDays(st.schoolDays),
                onChanged: (v) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: v, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays)),
              );
              if (stack) {
                return Column(
                  key: const ValueKey('screenTimeLimitsStacked'),
                  children: [
                    dailyCard,
                    const SizedBox(height: AppSpace.sm),
                    weekendCard,
                  ],
                );
              }
              return Row(
                key: const ValueKey('screenTimeLimitsRow'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: dailyCard),
                  const SizedBox(width: AppSpace.sm),
                  Expanded(child: weekendCard),
                ],
              );
            });
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.screenTimeTodayBadge(dayName(now.weekday), activeName, formatLimitDuration(l10n, activeMinutes)),
                key: const ValueKey('screenTimeTodayBadgeText'),
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: AppSpace.sm),
              cards(),
              if (_editedNonToday != null && st.dailyLimitMinutes != st.weekendLimitMinutes) ...[
                const SizedBox(height: AppSpace.sm),
                Text(
                  l10n.screenTimeNotTodayNote(
                    daysText(otherKind == ScreenTimeLimitKind.daily ? st.schoolDays : otherLimitDays(st.schoolDays)),
                    // "Today uses the … limit" names the limit in force today, not the one just edited.
                    activeName,
                  ),
                  key: const ValueKey('screenTimeNotTodayNoteText'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const ValueKey('screenTimeAlsoChangeTodayButton'),
                    onPressed: applyToToday,
                    child: Text(l10n.screenTimeAlsoChangeToday),
                  ),
                ),
              ],
            ],
          );
        }),
        const Divider(height: AppSpace.xxl),
        // #1172: Bedtime has an off switch, and a new child starts with it off. The times stay, so turning it
        // back on restores them.
        SwitchListTile(
          key: const ValueKey('bedtimeEnabledSwitch'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.bedtime, style: Theme.of(context).textTheme.titleMedium),
          value: st.bedtimeEnabled,
          onChanged: (on) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: on, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays)),
        ),
        if (st.bedtimeEnabled) timeTile(l10n.starts, st.bedtimeStart, (t) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: formatTime(t), bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays))),
        if (st.bedtimeEnabled) timeTile(l10n.ends, st.bedtimeEnd, (t) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: formatTime(t), bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays))),
        const Divider(height: AppSpace.xxl),
        // #1172: School-hours blocking has an off switch too, and a new child starts with it off. The times
        // stay, so turning it back on restores them. The day chips stay visible either way: they are the
        // family's school days, which also say which daily limit covers which days (#1552, above).
        SwitchListTile(
          key: const ValueKey('schoolHoursEnabledSwitch'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.schoolHours, style: Theme.of(context).textTheme.titleMedium),
          value: st.schoolHoursEnabled,
          onChanged: (on) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: on, schoolHoursOnIphone: on && maybeIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays)),
        ),
        if (st.schoolHoursEnabled && maybeIphone)
          IphoneWindowSwitch(
            key: const ValueKey('schoolHoursIphoneSwitch'),
            childId: widget.childId,
            value: st.schoolHoursOnIphone,
            onChanged: (on) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: on, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: s.schoolDays)),
            onText: l10n.schoolHoursIphoneOn,
            offText: l10n.schoolHoursIphoneOff,
            tooShort: _schoolHoursTooShort(st),
          ),
        if (st.schoolHoursEnabled) timeTile(l10n.starts, st.schoolStart, (t) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: formatTime(t), schoolEnd: s.schoolEnd, schoolDays: s.schoolDays))),
        if (st.schoolHoursEnabled) timeTile(l10n.ends, st.schoolEnd, (t) => update((s) => ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: formatTime(t), schoolDays: s.schoolDays))),
        const SizedBox(height: AppSpace.sm),
        Wrap(
          spacing: AppSpace.sm,
          children: [
            for (var i = 1; i <= 7; i++)
              FilterChip(
                label: Text(l10n.weekdayShort(i)),
                selected: st.schoolDays.contains(i),
                onSelected: (sel) => update((s) {
                  final days = {...s.schoolDays};
                  sel ? days.add(i) : days.remove(i);
                  return ScreenTimeRule(dailyLimitMinutes: s.dailyLimitMinutes, weekendLimitMinutes: s.weekendLimitMinutes, bedtimeStart: s.bedtimeStart, bedtimeEnd: s.bedtimeEnd, bedtimeEnabled: s.bedtimeEnabled, schoolHoursEnabled: s.schoolHoursEnabled, schoolHoursOnIphone: s.schoolHoursOnIphone, schoolStart: s.schoolStart, schoolEnd: s.schoolEnd, schoolDays: days.toList()..sort());
                }),
              ),
          ],
        ),
      ],
    );
  }

  // ---- Web filter tab ----

  /// Recommended-protection switch state: ON only when every recommended
  /// category is blocked; any partial selection renders OFF (tristate-off).
  bool get _recommendedOn => kRecommendedCategories.every(_draft.webFilter.blockedCategories.contains);

  Future<void> _toggleRecommended(bool enable, void Function(WebFilterRule Function(WebFilterRule)) apply) async {
    final l10n = context.l10n;
    if (enable) {
      apply((w) {
        final cats = {...w.blockedCategories, ...kRecommendedCategories};
        return w.copyWith(blockedCategories: cats.toList());
      });
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(l10n.recommendedProtection),
        content: Text(l10n.disablingRecommended),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(l10n.cancel)),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(l10n.continueLabel)),
        ],
      ),
    );
    if (confirmed == true) {
      if (!mounted) return;
      apply((w) {
        final cats = {...w.blockedCategories}..removeAll(kRecommendedCategories);
        return w.copyWith(blockedCategories: cats.toList());
      });
    }
  }

  Widget _buildWebFilter() {
    final l10n = context.l10n;
    final wf = _draft.webFilter;
    void update(WebFilterRule Function(WebFilterRule) f) =>
        setState(() => _draft = RuleSet(id: _draft.id, childId: _draft.childId, screenTime: _draft.screenTime, webFilter: f(wf), appRules: _draft.appRules, routines: _draft.routines, socialMonitoring: _draft.socialMonitoring, contactAllowlist: _draft.contactAllowlist, alwaysAllowedApps: _draft.alwaysAllowedApps, appGroupRules: _draft.appGroupRules, updatedAt: _draft.updatedAt));

    // Recommended categories first, then any legacy extras still editable.
    final categories = [...kRecommendedCategories, ...kOptionalWebCategories, for (final c in kLegacyWebCategories) if (!kRecommendedCategories.contains(c)) c];

    return ListView(
      key: const ValueKey('webFilterList'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        SwitchListTile(
          title: Text(l10n.recommendedProtection),
          subtitle: Text(l10n.recommendedProtectionSubtitle),
          value: _recommendedOn,
          onChanged: (v) => _toggleRecommended(v, update),
        ),
        const Divider(height: AppSpace.xl),
        Text(l10n.blockedCategories, style: Theme.of(context).textTheme.titleMedium),
        for (final c in categories)
          CheckboxListTile(
            key: ValueKey('category-$c'),
            dense: true,
            title: Text(l10n.webCategory(c)),
            value: wf.blockedCategories.contains(c),
            onChanged: (v) => update((w) {
              final cats = {...w.blockedCategories};
              v == true ? cats.add(c) : cats.remove(c);
              return w.copyWith(blockedCategories: cats.toList());
            }),
          ),
        const SizedBox(height: AppSpace.sm),
        TextField(
          controller: _allowedDomains,
          decoration: InputDecoration(labelText: l10n.allowedDomainsLabel, border: const OutlineInputBorder()),
          onChanged: (v) => update((w) => w.copyWith(allowedDomains: splitLocalizedList(v, stripDirectionMarks: true))),
        ),
        const SizedBox(height: AppSpace.md),
        TextField(
          controller: _blockedDomains,
          decoration: InputDecoration(labelText: l10n.blockedDomainsLabel, border: const OutlineInputBorder()),
          onChanged: (v) => update((w) => w.copyWith(blockedDomains: splitLocalizedList(v, stripDirectionMarks: true))),
        ),
        SwitchListTile(
          title: Text(l10n.enforceSafeSearch),
          value: wf.safeSearchEnforced,
          onChanged: (v) => update((w) => w.copyWith(safeSearchEnforced: v)),
        ),
        const SizedBox(height: AppSpace.sm),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.youtubeRestrictedMode, style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.youtubeRestrictedDesc,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: AppSpace.sm),
              SegmentedButton<String>(
                segments: [
                  ButtonSegment(value: 'strict', label: Text(l10n.strict)),
                  ButtonSegment(value: 'moderate', label: Text(l10n.moderate)),
                  ButtonSegment(value: 'off', label: Text(l10n.off)),
                ],
                selected: {wf.youtubeRestrictedMode},
                onSelectionChanged: (sel) => update((w) => w.copyWith(youtubeRestrictedMode: sel.first)),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ---- Apps tab ----

  Widget _buildApps() {
    final l10n = context.l10n;
    final names = _appIndex;
    // ADR-0037 decision 3: on an iPhone a blocked app id is hidden, not shielded; the rows say so.
    final (:iphone, :android, none: _) = childPhones(ref, widget.childId);
    final childHasIphone = iphone;
    final childHasAndroid = android;
    // #1627: iOS gives OSRA Kids no way to keep an app open by its name, so no always-allowed app works there.
    final iphoneOnly = iphone && !android;
    void update(List<AppRule> rules) =>
        setState(() => _draft = RuleSet(id: _draft.id, childId: _draft.childId, screenTime: _draft.screenTime, webFilter: _draft.webFilter, appRules: rules, routines: _draft.routines, socialMonitoring: _draft.socialMonitoring, contactAllowlist: _draft.contactAllowlist, alwaysAllowedApps: _draft.alwaysAllowedApps, appGroupRules: _draft.appGroupRules, updatedAt: _draft.updatedAt));

    void updateAlwaysAllowed(List<String> apps) =>
        setState(() => _draft = RuleSet(id: _draft.id, childId: _draft.childId, screenTime: _draft.screenTime, webFilter: _draft.webFilter, appRules: _draft.appRules, routines: _draft.routines, socialMonitoring: _draft.socialMonitoring, contactAllowlist: _draft.contactAllowlist, alwaysAllowedApps: apps, appGroupRules: _draft.appGroupRules, updatedAt: _draft.updatedAt));

    return ListView(
      key: const ValueKey('appsRulesList'),
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        // Feature #9: apps that stay open during bedtime, school time,
        // pause and routines.
        Text(l10n.alwaysAllowed, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        if (!iphoneOnly)
          Text(
            l10n.alwaysAllowedDesc,
            key: const ValueKey('always-allowed-desc'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        if (iphone && android) ...[
          const SizedBox(height: AppSpace.xs),
          Text(
            l10n.alwaysAllowedAndroidOnly,
            key: const ValueKey('always-allowed-android-only'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: AppSpace.xs),
        ],
        if (iphone) AlwaysOpenOnIphone(childId: widget.childId),
        // The saved list stays in the draft untouched, so it is back when an Android device joins.
        if (!iphoneOnly) ...[
          const SizedBox(height: AppSpace.sm),
          if (_draft.alwaysAllowedApps.isEmpty)
            Text(l10n.noAlwaysAllowedApps)
          else
            Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                // U33 (#868): the chip carries the app's name and icon, never the package id the parent
                // would have had to type. An id whose app the phone no longer reports falls back to the id.
                for (final pkg in _draft.alwaysAllowedApps)
                  if (names.containsKey(pkg))
                    InputChip(
                      avatar: _chipIcon(names, pkg),
                      label: Text(_nameOf(names, pkg)),
                      onDeleted: () => updateAlwaysAllowed([..._draft.alwaysAllowedApps]..remove(pkg)),
                    )
                  else
                    // Codex's AR 320/200 % frames (#872): `InputChip` constrains its label to one line's
                    // height (`chip.dart`, `maxHeight: contentSize`), so the Bureaus' fallback sentence was
                    // cut mid-phrase even with `softWrap: true`. The one case whose label is a sentence gets
                    // a chip that grows with it — two lines in Arabic, three in English in the dialog; a
                    // real name keeps the Material chip unchanged.
                    _FallbackChip(
                      avatar: _chipIcon(names, pkg),
                      label: _nameOf(names, pkg),
                      tooltip: appRemoveLabel(context, reportKnown: _reportKnown),
                      onDeleted: () => updateAlwaysAllowed([..._draft.alwaysAllowedApps]..remove(pkg)),
                    ),
              ],
            ),
          const SizedBox(height: AppSpace.sm),
          // #172 / ADR-0035: payment surfaces stay blocked at bedtime, and this is where a family that
          // needs one fixes it. The sentence and the shortcut sit together on purpose — the decision is
          // only defensible if the way out of it is one tap away.
          // #643: Samsung Pay and Google Wallet are Android package ids. Hidden only when the child has NO
          // Android device — a mixed child (an iPhone and a tablet) must keep it for the tablet.
          if (childHasAndroid || !childHasIphone)
            Text(
              l10n.bedtimeBlocksPayments,
              key: const ValueKey('bedtime-blocks-payments'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          const SizedBox(height: AppSpace.sm),
          OutlinedButton.icon(
            icon: const Icon(Icons.add),
            label: Text(l10n.addApp),
            onPressed: () async {
              final chosen = await showAppPicker(
                context,
                childId: widget.childId,
                childName: _childName,
                selected: {..._draft.alwaysAllowedApps},
                disabled: {
                  for (final pkg in _draft.alwaysAllowedApps) pkg: l10n.alreadyRuled,
                },
              );
              if (chosen == null) return;
              updateAlwaysAllowed([
                ..._draft.alwaysAllowedApps,
                for (final app in chosen)
                  if (!_draft.alwaysAllowedApps.contains(app.packageId)) app.packageId,
              ]);
            },
          ),
          const SizedBox(height: AppSpace.xs),
          TextButton.icon(
            key: const ValueKey('add-payment-app'),
            icon: const Icon(Icons.credit_card),
            label: Text(l10n.addPaymentApp),
            onPressed: () async {
              // #172 / U33: the shortcut opens the same picker with the wallet apps the phone actually
              // reports at the top of the list, so the choice is still made from real, named apps.
              var pinned = walletSuggestions;
              try {
                final installed = await ref.read(installedAppsProvider(widget.childId).future);
                final available = installed.apps.map((a) => a.packageId).toSet();
                final onPhone = [
                  for (final pkg in walletSuggestions)
                    if (available.contains(pkg)) pkg,
                ];
                if (onPhone.isNotEmpty) pinned = onPhone;
              } catch (_) {
                // A phone that has not reported, or an offline read: the full suggestion order stays.
              }
              if (!mounted) return;
              final chosen = await showAppPicker(
                context,
                childId: widget.childId,
                childName: _childName,
                selected: {..._draft.alwaysAllowedApps},
                pinnedFirst: pinned,
                disabled: {
                  for (final pkg in _draft.alwaysAllowedApps) pkg: l10n.alreadyRuled,
                },
              );
              if (chosen == null) return;
              updateAlwaysAllowed([
                ..._draft.alwaysAllowedApps,
                for (final app in chosen)
                  if (!_draft.alwaysAllowedApps.contains(app.packageId)) app.packageId,
              ]);
            },
          ),
        ],
        const Divider(height: AppSpace.xxl),
        for (var i = 0; i < _draft.appRules.length; i++)
          _AppRuleTile(
            key: ValueKey(_draft.appRules[i].packageId),
            rule: _draft.appRules[i],
            app: names[_draft.appRules[i].packageId],
            reportKnown: _reportKnown,
            childHasIphone: childHasIphone,
            onChanged: (r) => update([..._draft.appRules]..[i] = r),
            onRemove: () => update([..._draft.appRules]..removeAt(i)),
          ),
        const SizedBox(height: AppSpace.sm),
        // #643: iOS never reports an app list, so the picker is a dead end for an iPhone-only child. A
        // mixed child keeps it for the Android device, and the sentence explains the iPhone path beside it.
        if (childHasIphone)
          Padding(
            key: const ValueKey('iosAppsExplained'),
            padding: const EdgeInsets.only(bottom: AppSpace.sm),
            child: Text(l10n.appGroupsEditorNote, style: Theme.of(context).textTheme.bodyMedium),
          ),
        // U33 (#868): the only way to add a rule is the picker — the package-id dialog is gone, because
        // an app the phone has not reported is not one a parent can meaningfully rule on yet.
        if (childHasAndroid || !childHasIphone)
          OutlinedButton.icon(
            key: const ValueKey('pickInstalledApp'),
            icon: const Icon(Icons.apps),
            label: Text(l10n.chooseInstalledApp),
            onPressed: () async {
              final chosen = await showAppPicker(
                context,
                childId: widget.childId,
                childName: _childName,
                disabled: {
                  for (final rule in _draft.appRules)
                    rule.packageId: rule.action == 'time_limit'
                        ? l10n.dailyLimitDuration(formatLimitDuration(l10n, rule.dailyLimitMinutes ?? 0))
                        : rule.action == 'block'
                            ? l10n.blocked
                            : l10n.alreadyRuled,
                },
              );
              if (chosen == null || chosen.isEmpty) return;
              update([
                ..._draft.appRules,
                for (final app in chosen)
                  if (!_draft.appRules.any((r) => r.packageId == app.packageId))
                    AppRule(packageId: app.packageId, appName: app.label, action: 'allow'),
              ]);
            },
          ),
      ],
    );
  }

  // ---- Routines tab ----

  Widget _buildRoutines() {
    final l10n = context.l10n;
    void update(List<Routine> routines) =>
        setState(() => _draft = RuleSet(id: _draft.id, childId: _draft.childId, screenTime: _draft.screenTime, webFilter: _draft.webFilter, appRules: _draft.appRules, routines: routines, socialMonitoring: _draft.socialMonitoring, contactAllowlist: _draft.contactAllowlist, alwaysAllowedApps: _draft.alwaysAllowedApps, appGroupRules: _draft.appGroupRules, updatedAt: _draft.updatedAt));

    Future<void> edit([Routine? existing]) async {
      final result = await showDialog<Routine>(
        context: context,
        builder: (_) => _RoutineDialog(existing: existing, childId: widget.childId),
      );
      if (result == null) return;
      if (existing == null) {
        update([..._draft.routines, result]);
      } else {
        update([for (final r in _draft.routines) r.id == existing.id ? result : r]);
      }
    }

    return ListView(
      padding: const EdgeInsets.all(AppSpace.lg),
      children: [
        for (final r in _draft.routines)
          Card(
            child: ListTile(
              leading: const Icon(Icons.schedule),
              title: Text(r.name),
              subtitle: Text('${r.startTime}–${r.endTime} · ${r.days.map(l10n.weekdayShort).join(' ')}'),
              trailing: IconButton(icon: const Icon(Icons.delete_outline), onPressed: () => update([..._draft.routines]..remove(r))),
              onTap: () => edit(r),
            ),
          ),
        const SizedBox(height: AppSpace.sm),
        OutlinedButton.icon(icon: const Icon(Icons.add), label: Text(l10n.addRoutine), onPressed: () => edit()),
      ],
    );
  }
}

/// One editable app-rule row: allow/block/time_limit segmented control plus
/// a minutes field shown for time_limit rules.
class _AppRuleTile extends StatefulWidget {
  final AppRule rule;

  /// U33 (#868): the app as the phone described it (icon, name). Null for a rule saved before the
  /// picker existed and whose app the phone no longer reports; the row then draws a letter avatar from
  /// the stored name, so no row ever shows a package id.
  final InstalledApp? app;

  final ValueChanged<AppRule> onChanged;
  final VoidCallback onRemove;
  final bool childHasIphone;

  /// Whether a device has reported its app list at all — Codex's #872 split: without one, a missing name
  /// is pending, not "no longer installed".
  final bool reportKnown;
  const _AppRuleTile({super.key, required this.rule, required this.onChanged, required this.onRemove, this.app, this.childHasIphone = false, this.reportKnown = true});

  @override
  State<_AppRuleTile> createState() => _AppRuleTileState();
}

/// The allow / block / time-limit choice for one app rule.
///
/// The Arabic Language Bureau's #931 block: «السماح», «حظر» and «حد زمني» do not fit as three segments at
/// 320 px with 200 % text, and a segmented label that does not fit breaks **mid-word** — a word split in
/// Arabic cursive is not readable, so hiding it behind an ellipsis would be worse than the overflow. When
/// the three labels cannot fit on one line each, this falls back to the stacked selector
/// `appearance_screen.dart` already uses, in the same order the segments read, so the meaning does not
/// shift between screen sizes. The wording is unchanged: the Bureau signs the text, this only decides how
/// it is laid out.
class AppActionSelector extends StatelessWidget {
  final String packageId;
  final String action;
  final ValueChanged<String> onChanged;

  const AppActionSelector({required this.packageId, required this.action, required this.onChanged});

  /// Reading order in both directions: allow, block, time limit.
  static const _values = ['allow', 'block', 'time_limit'];

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final labels = [l10n.appActionAllow, l10n.appActionBlock, l10n.appActionTimeLimit];
    return LayoutBuilder(
      builder: (context, constraints) {
        final labelStyle = Theme.of(context).textTheme.labelLarge;
        final direction = Directionality.of(context);
        final scaler = MediaQuery.textScalerOf(context);
        double measure(String label) => (TextPainter(
              text: TextSpan(text: label, style: labelStyle),
              maxLines: 1,
              textDirection: direction,
              textScaler: scaler,
            )..layout())
                .width;
        final widest = labels.map(measure).reduce((a, b) => a > b ? a : b);
        final fits = constraints.maxWidth > 0 && widest * 3 + _chromeWidth <= constraints.maxWidth;
        if (fits) {
          return SegmentedButton<String>(
            key: ValueKey('appActionSegments-$packageId'),
            segments: [
              for (final (i, value) in _values.indexed)
                ButtonSegment(value: value, label: Text(labels[i])),
            ],
            selected: {action},
            onSelectionChanged: (sel) => onChanged(sel.first),
          );
        }
        final tokens = context.tokens;
        return Column(
          key: ValueKey('appActionStacked-$packageId'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, value) in _values.indexed)
              Padding(
                padding: EdgeInsetsDirectional.only(bottom: i == _values.length - 1 ? 0 : AppSpace.sm),
                child: Semantics(
                  inMutuallyExclusiveGroup: true,
                  selected: action == value,
                  button: true,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(52),
                      padding: const EdgeInsetsDirectional.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.md),
                      alignment: AlignmentDirectional.centerStart,
                      backgroundColor: action == value ? tokens.primaryContainer : null,
                      foregroundColor: action == value ? tokens.onPrimaryContainer : tokens.onSurface,
                      side: BorderSide(color: action == value ? tokens.primary : tokens.border),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(AppRadius.md)),
                    ),
                    onPressed: () => onChanged(value),
                    child: Row(
                      children: [
                        Icon(
                          action == value ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                          color: action == value ? tokens.primary : tokens.onSurfaceVariant,
                        ),
                        const SizedBox(width: AppSpace.md),
                        Expanded(
                          child: Text(
                            labels[i],
                            style: labelStyle?.copyWith(
                              color: action == value ? tokens.onPrimaryContainer : tokens.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// What the segmented row draws around its labels: 12 px horizontal padding on each side of three
  /// segments (72), two 1 px dividers (4), and the 18 px check icon plus its 8 px gap on the selected
  /// segment (26). Measured from the real widget in `app_action_selector_test.dart`, which sweeps widths
  /// and text scales and asserts a label never breaks across lines in either mode.
  static const double _chromeWidth = 102;
}

/// Whether the child's inventory is **complete**: at least one device, every device has reported, and no
/// report is truncated.
///
/// Antigravity's #872 finding 3: the old check asked only the merged report's `reportedAt`, so a truncated
/// list or a second phone that had not checked in yet still counted as "a report exists" — and an app
/// missing from that partial list was labelled «App no longer installed», which is a claim about the child's
/// phone that a partial list cannot support.
bool _reportIsComplete(WidgetRef ref, String childId) {
  final groups = ref.watch(installedAppsByDeviceProvider(childId)).valueOrNull;
  if (groups == null || groups.isEmpty) return false;
  return groups.every((g) => g.report.reportedAt != null && !g.report.truncated);
}

/// True when a stored `appName` is a name a parent would recognise — not blank, not the package id.
bool _hasRealName(String appName, String packageId) {
  final name = appName.trim();
  return name.isNotEmpty && name != packageId;
}

class _AppRuleTileState extends State<_AppRuleTile> {
  late final TextEditingController _minutes = TextEditingController(text: widget.rule.dailyLimitMinutes?.toString() ?? '');

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final r = widget.rule;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                // #872 condition 2: a rule whose app nothing reports any more names itself with the
                // Bureaus' line and a "?" avatar — the package id is not a name, and it was the finding.
                appDisplayAvatar(
                  {if (widget.app != null) r.packageId: widget.app!},
                  r.packageId,
                  size: 28,
                  savedName: r.appName,
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    appDisplayName(
                      context,
                      {if (widget.app != null) r.packageId: widget.app!},
                      r.packageId,
                      savedName: r.appName,
                      reportKnown: widget.reportKnown,
                    ),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline),
                  // Antigravity's #872 finding 2: a rule with a real saved name shows that name, so its
                  // remove action must not announce "Name not available yet". Only a row without a name
                  // carries the state's label.
                  tooltip: widget.app != null || _hasRealName(r.appName, r.packageId)
                      ? null
                      : appRemoveLabel(context, reportKnown: widget.reportKnown),
                  onPressed: widget.onRemove,
                ),
              ],
            ),
            // U33 (#868): the row names the app and shows its icon; the package id is not shown.
            const SizedBox(height: AppSpace.xs),
            AppActionSelector(
              packageId: r.packageId,
              action: r.action,
              onChanged: (action) => widget.onChanged(AppRule(packageId: r.packageId, appName: r.appName, action: action, dailyLimitMinutes: r.dailyLimitMinutes)),
            ),
            if (r.action == 'block' && widget.childHasIphone) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.appRuleHiddenOnIphone,
                key: ValueKey('hiddenOnIphone-${r.packageId}'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            if (r.action == 'time_limit') ...[
              const SizedBox(height: AppSpace.sm),
              TextField(
                controller: _minutes,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(labelText: l10n.limitPerDayLabel, border: const OutlineInputBorder(), isDense: true),
                onChanged: (v) => widget.onChanged(AppRule(packageId: r.packageId, appName: r.appName, action: r.action, dailyLimitMinutes: int.tryParse(normalizeDigits(v)))),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Create/edit dialog for a Routine (name, window, weekday chips, app picks).
///
/// U33 (#868): the app lists are chosen from the picker and shown as chips. No comma-separated field
/// and no package id a parent would have to know — a routine's apps are the child's own reported apps.
class _RoutineDialog extends ConsumerStatefulWidget {
  final Routine? existing;
  final String childId;
  const _RoutineDialog({this.existing, required this.childId});

  @override
  ConsumerState<_RoutineDialog> createState() => _RoutineDialogState();
}

class _RoutineDialogState extends ConsumerState<_RoutineDialog> {
  /// The same split as the editor: no report yet is "pending", a report without the id is "gone".
  bool get _reportKnown => _reportIsComplete(ref, widget.childId);

  late final TextEditingController _name = TextEditingController(text: widget.existing?.name ?? '');
  late final Set<String> _blocked = {...?widget.existing?.blockedApps};
  late final Set<String> _allowed = {...?widget.existing?.allowedApps};
  late TimeOfDay _start = parseTime(widget.existing?.startTime ?? '17:00', const TimeOfDay(hour: 17, minute: 0));
  late TimeOfDay _end = parseTime(widget.existing?.endTime ?? '19:00', const TimeOfDay(hour: 19, minute: 0));
  late Set<int> _days = {...?widget.existing?.days};

  /// Null until the parent moves the switch.
  bool? _blocksIphone;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pick(bool isStart) async {
    final t = await showTimePicker(context: context, initialTime: isStart ? _start : _end);
    if (t != null) setState(() => isStart ? _start = t : _end = t);
  }

  /// One routine list. [other] holds the ids in the sibling list: an app in both would be blocked and
  /// allowed at once, so the picker greys those out instead of letting a parent create the conflict.
  Future<void> _choose({required bool blockedList}) async {
    final l10n = context.l10n;
    final current = blockedList ? _blocked : _allowed;
    final other = blockedList ? _allowed : _blocked;
    final chosen = await showAppPicker(
      context,
      childId: widget.childId,
      selected: {...current},
      disabled: {for (final id in other) id: l10n.alreadyRuled},
    );
    if (chosen == null) return;
    setState(() {
      current
        ..clear()
        ..addAll([for (final app in chosen) app.packageId]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final report = ref.watch(installedAppsProvider(widget.childId)).valueOrNull;
    final apps = {
      for (final app in report?.apps ?? const <InstalledApp>[]) app.packageId: app,
    };
    final (:iphone, :android, :none) = childPhones(ref, widget.childId);
    // A new routine is on for the iPhone unless the child has an Android device too. A saved one that was never asked
    // shows what it does today.
    final existing = widget.existing;
    final blocksIphone = _blocksIphone ??
        (existing == null ? !android : routineBlocksIphone(existing));
    return AlertDialog(
      scrollable: true,
      title: Text(widget.existing == null ? l10n.addRoutine : l10n.editRoutine),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(controller: _name, decoration: InputDecoration(labelText: l10n.nameLabel, border: const OutlineInputBorder())),
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.sm,
            runSpacing: AppSpace.sm,
            children: [
              OutlinedButton(onPressed: () => _pick(true), child: Text(l10n.startTimeButton(formatTime(_start)))),
              OutlinedButton(onPressed: () => _pick(false), child: Text(l10n.endTimeButton(formatTime(_end)))),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          Wrap(
            spacing: AppSpace.sm,
            children: [
              for (var i = 1; i <= 7; i++)
                FilterChip(
                  label: Text(l10n.weekdayShort(i)),
                  selected: _days.contains(i),
                  onSelected: (sel) => setState(() => sel ? _days.add(i) : _days.remove(i)),
                ),
            ],
          ),
          const SizedBox(height: AppSpace.md),
          // #1627: iOS gives no token for an app chosen by name, so for an iPhone a routine is all or nothing.
          if (iphone || none) ...[
            IphoneWindowSwitch(
              key: const ValueKey('routineIphoneSwitch'),
              childId: widget.childId,
              value: blocksIphone,
              onChanged: (on) => setState(() => _blocksIphone = on),
              onText: l10n.routineIphoneOn,
              offText: l10n.routineIphoneOff,
              tooShort: iphoneWindowTooShort(_start, _end),
            ),
            const SizedBox(height: AppSpace.md),
          ],
          // The lists of a child with only an iPhone would do nothing. Saved apps stay in the routine.
          if (!iphone || android) ...[
            _RoutineAppsField(
              keyPrefix: 'routineBlocked',
              title: l10n.blocked,
              packageIds: _blocked,
              reportKnown: _reportKnown,
              apps: apps,
              onPick: () => _choose(blockedList: true),
              onRemove: (id) => setState(() => _blocked.remove(id)),
            ),
            const SizedBox(height: AppSpace.md),
            _RoutineAppsField(
              keyPrefix: 'routineAllowed',
              title: l10n.alwaysAllowed,
              packageIds: _allowed,
              reportKnown: _reportKnown,
              apps: apps,
              onPick: () => _choose(blockedList: false),
              onRemove: (id) => setState(() => _allowed.remove(id)),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l10n.cancel)),
        FilledButton(
          onPressed: () {
            if (_name.text.trim().isEmpty) return;
            final asked = iphone || none;
            if (asked && blocksIphone && iphoneWindowTooShort(_start, _end)) return;
            Navigator.of(context).pop(Routine(
              id: widget.existing?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
              name: _name.text.trim(),
              startTime: formatTime(_start),
              endTime: formatTime(_end),
              days: _days.toList()..sort(),
              blockedApps: _blocked.toList()..sort(),
              allowedApps: _allowed.toList()..sort(),
              blocksIphone: asked ? blocksIphone : existing?.blocksIphone,
            ));
          },
          child: Text(l10n.save),
        ),
      ],
    );
  }
}

/// One app list in the routine dialog: the chosen apps as icon chips, and the button that opens the
/// picker. An id whose app the phone no longer reports keeps the id as its chip label (a saved value
/// that still has to be removable); nothing here ever *asks* for one.
class _RoutineAppsField extends StatelessWidget {
  final String keyPrefix;
  final String title;
  final Set<String> packageIds;
  final bool reportKnown;
  final Map<String, InstalledApp> apps;
  final VoidCallback onPick;
  final ValueChanged<String> onRemove;

  const _RoutineAppsField({
    required this.keyPrefix,
    required this.title,
    required this.packageIds,
    required this.reportKnown,
    required this.apps,
    required this.onPick,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleSmall),
        if (packageIds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.xs),
            child: Wrap(
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                for (final id in packageIds)
                  if (apps.containsKey(id))
                    InputChip(
                      key: ValueKey('$keyPrefix-$id'),
                      avatar: appDisplayAvatar(apps, id),
                      label: Text(appDisplayName(context, apps, id, reportKnown: reportKnown)),
                      onDeleted: () => onRemove(id),
                    )
                  else
                    _FallbackChip(
                      key: ValueKey('$keyPrefix-$id'),
                      avatar: appDisplayAvatar(apps, id),
                      label: appDisplayName(context, apps, id, reportKnown: reportKnown),
                      tooltip: appRemoveLabel(context, reportKnown: reportKnown),
                      onDeleted: () => onRemove(id),
                    ),
              ],
            ),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: ValueKey('$keyPrefix-pick'),
            icon: const Icon(Icons.apps),
            label: Text(l10n.chooseInstalledApp),
            onPressed: onPick,
          ),
        ),
      ],
    );
  }
}

/// A chip for a name that is a **sentence**: the Bureaus' pending / no-longer-installed line.
///
/// `InputChip` cannot carry one. Its label is laid out with `maxHeight: contentSize`
/// (`material/chip.dart`), which is a single line, and the label's default `softWrap: false` fades the
/// rest — so at AR 320 / 200 % «تطبيق لم يعد مثبّتًا» was cut mid-phrase. Codex's frames for #872 show
/// it on the Always-allowed list and inside the routine dialog. This keeps the chip's shape and the
/// remove control (with the Bureaus' remove label as its tooltip) and lets the label take two lines.
class _FallbackChip extends StatelessWidget {
  const _FallbackChip({
    super.key,
    required this.avatar,
    required this.label,
    required this.tooltip,
    required this.onDeleted,
  });

  final Widget avatar;
  final String label;
  final String tooltip;
  final VoidCallback onDeleted;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Material(
      color: tokens.surfaceVariant,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(AppSpace.sm, AppSpace.xs, 0, AppSpace.xs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            avatar,
            const SizedBox(width: AppSpace.xs),
            Flexible(
              // No `maxLines` and no ellipsis: Codex measured the English label needing **three**
              // lines inside the routine dialog at 320 px / 200 %, so a two-line cap only moved the cut
              // to a different screen. The sentence is short; letting it take what it needs is the only
              // setting that cannot hide part of it.
              child: Text(
                label,
                softWrap: true,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              tooltip: tooltip,
              onPressed: onDeleted,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }
}

/// Inline save-error banner anchored directly above the rules Save button (`U43`, R-ID-1).
/// Keeps edited rules intact on screen while giving the parent an immediate Retry path.
class _SaveErrorBanner extends StatelessWidget {
  final String message;
  final bool saving;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  const _SaveErrorBanner({
    required this.message,
    required this.saving,
    required this.onRetry,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        key: const ValueKey('rules-save-error-banner'),
        decoration: BoxDecoration(
          color: tokens.danger.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: tokens.danger),
        ),
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md, vertical: AppSpace.sm),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline, color: tokens.severityCriticalText, size: 20),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    message,
                    softWrap: true,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: tokens.onSurface),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                alignment: WrapAlignment.end,
                children: [
                  TextButton(
                    onPressed: onDismiss,
                    child: Text(l10n.dismiss),
                  ),
                  FilledButton.tonalIcon(
                    key: const ValueKey('rules-save-retry'),
                    onPressed: saving ? null : onRetry,
                    icon: const Icon(Icons.refresh, size: 18),
                    label: Text(l10n.retry),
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
