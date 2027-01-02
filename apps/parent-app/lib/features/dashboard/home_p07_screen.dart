import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../auth/sign_out.dart';
import '../children/awaiting_restart_notice.dart';
import '../children/pin_opening_notice.dart';
import '../children/command_messages.dart';
import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../api/phone_mfa_api.dart';
import '../../core/ltr_isolate.dart';
import '../../app_messenger.dart';
import '../help/help_requests_card.dart';
import '../../l10n/l10n.dart';
import '../plan/family_plan.dart';
import '../plan/plan_screen.dart';
import '../alerts/alert_acknowledge_button.dart' show kAckAccessibleUndoWindow, kAckUndoWindow;
import '../../providers/alerts_bulk_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/clock_provider.dart';
import '../../providers/controls_provider.dart';
import '../../providers/extra_time_hold.dart';
import '../../providers/family_provider.dart';
import '../../providers/family_deletion_provider.dart';
import '../../providers/help_requests_provider.dart';
import '../../providers/mfa_reset_provider.dart';
import '../../providers/onboarding_provider.dart';
import '../../providers/pairing_session_provider.dart';
import '../../providers/phone_mfa_provider.dart';
import '../../providers/world_class_provider.dart';
import '../../push/notification_permission_service.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/alerts_off_banner.dart';
import '../settings/timezone_question.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/unsaved_child_notice.dart';
import '../alerts/alert_review.dart';
import '../alerts/alerts_screen.dart';
import '../alerts/app_alert_presentation.dart';
import '../settings/phone_verify_screen.dart';
import '../settings/settings_screen.dart'
    show SettingsP22Body, p22SettingsEnabledProvider;
import '../alerts/time_request_actions.dart';
import '../auth/mfa_reset_approval_screen.dart';
import '../auth/mfa_reset_messages.dart';
import '../children/child_platform.dart' show noDeviceSendsMinutes;
import '../children/command_history_screen.dart' show formatCommandTime;
import '../children/internet_state.dart';
import '../family/family_screen.dart';
import '../pairing/pair_qr_screen.dart' show pairClaimDeviceLabel;
import '../rules/active_window.dart';
import '../rules/rules_editor_screen.dart' show kNoLimitMinutes;
import '../rules/screen_time_today.dart';
import 'child_location_row.dart';
import 'family_deletion_card.dart';
import 'dashboard_screen.dart' show childInternetReceiptLabel, InternetReceiptDetails, internetRetryButton, openAddChildFlow;

/// Feature switch for UX Final Decisions P-07 Home + P-07-RTL (#1179).
///
/// Enable at build time via `--dart-define=OSRA_UX_P07=true` or
/// `--dart-define=OSRA_UX_FINAL=true`, or override [p07HomeEnabledProvider] in
/// widget tests. When `false`, `DashboardScreen` renders the legacy fallback.
const bool kEnableUxP07Home = bool.fromEnvironment(
  'OSRA_UX_P07',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

final p07HomeEnabledProvider = Provider<bool>((ref) => kEnableUxP07Home);

final p07BonusHoldDurationProvider =
    Provider<Duration>((ref) => const Duration(seconds: 5));

String _arabicDualGenitive(String s) =>
    s.replaceAll('ساعتان', 'ساعتين').replaceAll('دقيقتان', 'دقيقتين');

String formatHomeDuration(
  AppLocalizations l10n,
  int totalMinutes, {
  bool genitive = false,
}) {
  final clamped = totalMinutes < 0 ? 0 : totalMinutes;
  final h = clamped ~/ 60;
  final m = clamped % 60;
  final String raw;
  if (h > 0 && m > 0) {
    raw = l10n.homeDurationHoursMinutes(
      l10n.hoursShort(h),
      l10n.minutesShort(m),
    );
  } else if (h > 0) {
    raw = l10n.hoursShort(h);
  } else {
    raw = l10n.minutesShort(m);
  }
  return genitive ? _arabicDualGenitive(raw) : raw;
}

String _formatRelativeAgo(AppLocalizations l10n, Duration age) {
  final mins = age.isNegative ? 0 : age.inMinutes;
  if (mins < 1) return l10n.relativeJustNow;
  if (mins < 60) return l10n.relativeMinutesAgo(mins);
  final hours = mins ~/ 60;
  if (hours < 24) return l10n.relativeHoursAgo(hours);
  return l10n.relativeDaysAgo(hours ~/ 24);
}

String formatHomeElapsed(
  AppLocalizations l10n,
  Duration age, {
  bool genitive = false,
}) {
  final mins = age.inMinutes < 1 ? 1 : age.inMinutes;
  final raw = mins < 60
      ? l10n.minutesShort(mins)
      : l10n.hoursShort(age.inHours < 1 ? 1 : age.inHours);
  return genitive ? _arabicDualGenitive(raw) : raw;
}

/// #1929: a supplied usage day must be a real YYYY-MM-DD calendar day that
/// round-trips unchanged; null means legacy UTC without a day.
bool isValidUsageDay(String? day) {
  if (day == null) return true;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(day);
  if (match == null) return false;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final date = int.parse(match.group(3)!);
  final parsed = DateTime.utc(year, month, date);
  return parsed.year == year && parsed.month == month && parsed.day == date;
}

@immutable
class HomeTimeSummary {
  final int usedMinutes;

  /// Today's stored limit before any extra time; `0` when none is set.
  final int baseLimitMinutes;
  final int effectiveLimitMinutes;
  final int remainingMinutes;
  final double progress;
  final bool amountAvailable;
  final bool limitAvailable;

  /// #442: there is no amount because no device of this child sends its screen time.
  final bool appInfoOff;

  const HomeTimeSummary({
    required this.usedMinutes,
    this.baseLimitMinutes = 0,
    required this.effectiveLimitMinutes,
    required this.remainingMinutes,
    required this.progress,
    this.amountAvailable = true,
    this.limitAvailable = true,
    this.appInfoOff = false,
  });
}

/// Computes P-07 daily time-left from today's base limit plus today's `acked`
/// `bonus_time` rows in [primaryDeviceHistory] (ignoring `ruleSet.bonusMinutesToday`,
/// which never resets across days on the server).
///
/// Window note (G5): `deviceCommandHistoryProvider` reads up to 100 recent
/// commands (the server's `listDeviceCommands` cap). If more than 100 commands
/// are issued to the same device in one day so an earlier same-day `acked`
/// grant ages past [primaryDeviceHistory], `effectiveLimitMinutes` conservatively
/// omits that aged-out grant and clamps `remainingMinutes` at `0` rather than
/// over-reporting from stale `bonusMinutesToday`.
HomeTimeSummary computeHomeTimeSummary({
  required int usedMinutes,
  String? usageDay,
  required RuleSet? rules,
  required DateTime now,
  required int? utcOffsetMinutes,
  required Iterable<DeviceCommand> primaryDeviceHistory,
  bool amountValid = true,
  bool rulesKnown = true,
  bool bonusHistoryKnown = true,
  bool appInfoOff = false,
}) {
  final offset = utcOffsetMinutes ?? (usageDay == null ? null : 0);
  final wallNow = familyWallClock(now, offset);
  final st = rules?.screenTime;
  final configuredDays = usageDay == null
      ? null
      : st?.schoolDays.where((d) => d >= 1 && d <= 7).toList();
  final schoolDays = configuredDays == null || configuredDays.isEmpty
      ? const [1, 2, 3, 4, 5]
      : configuredDays;
  final isWeekend =
      activeLimitKindFor(wallNow, schoolDays) == ScreenTimeLimitKind.weekend;
  final baseLimit = st == null || (usageDay != null && st.dailyLimitMinutes <= 0)
      ? 0
      : (isWeekend && st.weekendLimitMinutes > 0
          ? st.weekendLimitMinutes
          : st.dailyLimitMinutes);

  var ackedBonusToday = 0;
  for (final cmd in primaryDeviceHistory) {
    if (cmd.type != 'bonus_time' || cmd.status != 'acked') continue;
    final stamp = cmd.ackedAt ?? cmd.createdAt;
    if (stamp == null) continue;
    final wallStamp = familyWallClock(stamp, offset);
    if (wallStamp.year == wallNow.year &&
        wallStamp.month == wallNow.month &&
        wallStamp.day == wallNow.day) {
      final raw = cmd.payload?['minutes'];
      final mins = raw is int
          ? raw
          : (raw is num
              ? raw.toInt()
              : int.tryParse(raw?.toString() ?? '') ?? 0);
      if (mins > 0) ackedBonusToday += mins;
    }
  }

  final effectiveLimit = baseLimit > 0 ? baseLimit + ackedBonusToday : 0;
  final suppliedDayValid = isValidUsageDay(usageDay);
  DateTime? reportedDay;
  if (usageDay != null && suppliedDayValid) {
    final parts = usageDay.split('-');
    reportedDay = DateTime.utc(
      int.parse(parts[0]),
      int.parse(parts[1]),
      int.parse(parts[2]),
    );
  }
  final currentUsage = usageDay == null ||
      (suppliedDayValid &&
          reportedDay != null &&
          reportedDay.year == wallNow.year &&
          reportedDay.month == wallNow.month &&
          reportedDay.day == wallNow.day);
  // #442: minutes sent before the phone stopped sending are still true; a zero without a sender is not.
  final nothingSent =
      appInfoOff && !(amountValid && currentUsage && usedMinutes > 0);
  final amountAvailable = amountValid && currentUsage && !nothingSent;
  final safeUsed = amountAvailable && usedMinutes > 0 ? usedMinutes : 0;
  final remaining =
      effectiveLimit > safeUsed ? effectiveLimit - safeUsed : 0;
  final progress = effectiveLimit > 0
      ? (safeUsed / effectiveLimit).clamp(0.0, 1.0)
      : 0.0;
  final finiteBase = baseLimit > 0 && baseLimit < kNoLimitMinutes;
  final limitAvailable = rulesKnown && (!finiteBase || bonusHistoryKnown);
  return HomeTimeSummary(
    usedMinutes: safeUsed,
    baseLimitMinutes: baseLimit,
    effectiveLimitMinutes: effectiveLimit,
    remainingMinutes: remaining,
    progress: progress,
    amountAvailable: amountAvailable,
    limitAvailable: limitAvailable,
    appInfoOff: nothingSent,
  );
}

/// #1577: the value "Rest of today" sends.
///
/// The bonus endpoint *increments* a counter that resets daily (`routes/controls.ts:90`), and the
/// child treats base + bonus >= 1440 as no limit for that local day (`RuleEngine.kt:198-200`). So the
/// whole cap is the honest value: minutes-until-midnight would often leave a child who has already
/// used part of today still limited, while the card would already have said "No limit for the rest
/// of today."
const int kRestOfTodayMinutes = 1440;

/// #1577: whether "Rest of today" is worth showing on the Home card.
///
/// Hidden once today already has no limit, because the grant would change nothing a parent can see.
/// `computeHomeTimeSummary` already folds today's acked bonus into `effectiveLimitMinutes`, so this
/// is the same comparison the time-left block above makes — kept pure so the boundary is unit-tested
/// without pumping the screen.
bool showRestOfTodayExtra(HomeTimeSummary summary) =>
    summary.effectiveLimitMinutes < kNoLimitMinutes;

bool _inClockWindow(int minutesOfDay, String start, String end) {
  int? parse(String v) {
    final parts = v.trim().split(':');
    if (parts.length != 2) return null;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  final s = parse(start);
  final e = parse(end);
  if (s == null || e == null) return false;
  if (s <= e) return minutesOfDay >= s && minutesOfDay < e;
  return minutesOfDay >= s || minutesOfDay < e;
}

String resolveHomeChildStateLabel({
  required AppLocalizations l10n,
  required bool pausedOrLocked,
  required RuleSet? rules,
  required DateTime now,
  required int? utcOffsetMinutes,
}) {
  if (pausedOrLocked) return l10n.homeStatePaused;
  if (rules == null) return l10n.homeStateFreeTime;
  final wallNow = familyWallClock(now, utcOffsetMinutes);
  final day = wallNow.weekday;
  final mins = wallNow.hour * 60 + wallNow.minute;

  for (final routine in rules.routines) {
    if (!routine.days.contains(day)) continue;
    if (!_inClockWindow(mins, routine.startTime, routine.endTime)) continue;
    final lower = routine.name.trim().toLowerCase();
    if (lower == 'homework' || routine.name.contains('واجب')) {
      return l10n.homeStateHomework;
    }
    if (routine.name.trim().isNotEmpty) {
      return firstStrongIsolate(routine.name.trim());
    }
  }
  // #1172: a Bedtime or School hours switched off holds nothing shut on the child's device, so the
  // home tile does not name it either.
  if (rules.screenTime.bedtimeEnabled &&
      _inClockWindow(
        mins,
        rules.screenTime.bedtimeStart,
        rules.screenTime.bedtimeEnd,
      )) {
    return l10n.homeStateBedtime;
  }
  if (rules.screenTime.schoolHoursEnabled &&
      rules.screenTime.schoolDays.contains(day) &&
      _inClockWindow(
        mins,
        rules.screenTime.schoolStart,
        rules.screenTime.schoolEnd,
      )) {
    return l10n.homeStateAtSchool;
  }
  return l10n.homeStateFreeTime;
}

class HomeP07PreviewTile extends StatelessWidget {
  final String initials;
  final String childName;
  final String stateLabel;
  final String timeLeftText;
  final double progress;
  final bool showExampleBadge;

  const HomeP07PreviewTile({
    super.key,
    required this.initials,
    required this.childName,
    required this.stateLabel,
    required this.timeLeftText,
    required this.progress,
    this.showExampleBadge = true,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final l10n = context.l10n;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showExampleBadge) ...[
              Container(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: AppSpace.sm,
                  vertical: AppSpace.xxs,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceContainer,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: tokens.border),
                ),
                child: Text(
                  l10n.homeExampleBadge,
                  style: text.labelSmall?.copyWith(
                    color: tokens.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(height: AppSpace.xs),
            ],
            Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: tokens.primaryContainer,
                  foregroundColor: tokens.onPrimaryContainer,
                  child: Text(initials, style: text.labelMedium),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    firstStrongIsolate(childName),
                    style: text.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              stateLabel,
              style: text.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpace.xs),
            Text(timeLeftText, style: text.labelMedium),
            const SizedBox(height: AppSpace.xxs),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.xs),
              child: LinearProgressIndicator(
                value: progress.clamp(0.0, 1.0),
                minHeight: 6,
                color: tokens.primary,
                backgroundColor: tokens.surfaceContainer,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class HomeP07Screen extends ConsumerStatefulWidget {
  const HomeP07Screen({super.key});

  @override
  ConsumerState<HomeP07Screen> createState() => _HomeP07ScreenState();
}

class _HomeP07ScreenState extends ConsumerState<HomeP07Screen> {
  int _tabIndex = 0;
  String? _selectedChildId;
  /// Requests answered from this Home. Karim (6 Dec 2026): an answered extra-time request leaves Home
  /// at once and lives on only in the Alerts tab (the log). Held here so the card does not flash back
  /// while the unacknowledged list is still being refetched.
  final Set<String> _answeredRequestIds = <String>{};

  // Recalculate on text, theme, locale and viewport changes, not every badge update.
  late PreferredSizeWidget _homeBar;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _homeBar = _buildHomeAppBar(context);
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(wsProvider);
    final unread = ref.watch(alertsBadgeCountProvider);
    final badgeCount = unread.valueOrNull ?? 0;

    return Scaffold(
      appBar: _tabIndex == 0
          ? _homeBar
          : _tabIndex == 3
              ? AppBar(title: Text(context.l10n.homeTabSettings))
              : null,
      body: switch (_tabIndex) {
        0 => _buildHomeBody(context),
        1 => const AlertsScreen(),
        2 => const FamilyScreen(),
        _ => _HomeSettingsTab(
            onSignOut: () async {
              if (await signOutOrExplain(context, ref) && context.mounted) context.go('/login');
            },
          ),
      },
      bottomNavigationBar: _P07BottomNavigationBar(
        currentIndex: _tabIndex,
        alertsBadgeCount: badgeCount,
        onTap: (index) => setState(() {
          _tabIndex = index;
        }),
      ),
    );
  }

  PreferredSizeWidget _buildHomeAppBar(BuildContext context) {
    final l10n = context.l10n;
    final width = MediaQuery.sizeOf(context).width -
        MediaQuery.paddingOf(context).horizontal;
    final theme = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final bold = MediaQuery.boldTextOf(context);
    final direction = Directionality.of(context);
    final locale = Localizations.localeOf(context);
    TextPainter measure(String text, TextStyle? style, TextScaler scale,
        [double space = double.infinity]) {
      return TextPainter(
        text: TextSpan(
          text: text,
          style: bold ? style?.copyWith(fontWeight: FontWeight.bold) : style,
        ),
        textDirection: direction,
        textScaler: scale,
        locale: locale,
      )..layout(maxWidth: space);
    }

    // Preserve the title and both gutters, without shrinking the action text.
    final brand = measure(
        l10n.appName, theme.titleLarge, scaler.clamp(maxScaleFactor: 1.35));
    final maxActionWidth =
        (width - brand.width.ceil() - 2 * NavigationToolbar.kMiddleSpacing)
            .clamp(kMinInteractiveDimension, double.infinity);
    brand.dispose();

    // Account for the outer inset, both padding edges and the icon gap.
    const iconSize = 18.0;
    final labelWidth = (maxActionWidth - 4 * AppSpace.sm - iconSize)
        .clamp(1.0, double.infinity);
    final label = measure(l10n.addChild, theme.labelLarge, scaler, labelWidth);
    // A wrapped Nastaliq label can paint below its last baseline and into the icon.
    final wrappedRtl =
        direction == TextDirection.rtl && label.computeLineMetrics().length > 1;
    final extraGap = wrappedRtl ? AppSpace.md : 0.0;
    if (wrappedRtl) {
      label.layout(
          maxWidth: (labelWidth - extraGap).clamp(1.0, double.infinity));
    }
    final minHeight =
        scaler.scale(1) > 1.35 ? kToolbarHeight * 1.35 : kToolbarHeight;
    final toolbarHeight =
        (label.height + (wrappedRtl ? AppSpace.xl : AppSpace.sm))
            .clamp(minHeight, double.infinity);
    label.dispose();
    return AppBar(
      toolbarHeight: toolbarHeight,
      title: Text(l10n.appName),
      actions: [
        ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxActionWidth),
            child: Padding(
              padding: const EdgeInsetsDirectional.only(end: AppSpace.sm),
              child: TextButton.icon(
                key: const ValueKey('homeAddChildButton'),
                style: TextButton.styleFrom(
                  minimumSize: const Size(kMinInteractiveDimension, 48),
                  padding: const EdgeInsetsDirectional.symmetric(
                    horizontal: AppSpace.sm,
                  ),
                ),
                onPressed: () => openAddChildFlow(context, ref),
                icon: Padding(
                  padding: EdgeInsetsDirectional.only(end: extraGap),
                  child: const Icon(Icons.add, size: iconSize),
                ),
                label: Text(l10n.addChild, softWrap: true),
              ),
            )),
      ],
    );
  }

  Widget _buildHomeBody(BuildContext context) {
    final l10n = context.l10n;
    final family = ref.watch(familyProvider);
    return family.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => ErrorRetryView(
        message: friendlyErrorText(l10n, e, () => l10n.familyLoadFailed),
        onRetry: () => ref.invalidate(familyProvider),
      ),
      data: (overview) {
        final selectedExists = _selectedChildId != null &&
            overview.children.any((c) => c.id == _selectedChildId);
        final activeFilter = selectedExists ? _selectedChildId : null;
        final visibleChildren = activeFilter == null
            ? overview.children
            : overview.children.where((c) => c.id == activeFilter).toList();
        final showAlertsOff = ref.watch(
          notificationPermissionControllerProvider
              .select((s) => s.showAlertsOffBanner),
        );

        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(familyProvider);
            ref.invalidate(mfaResetPendingProvider);
            ref.invalidate(familyDeletionProvider);
            ref.invalidate(childInternetStatusProvider);
            ref.invalidate(unacknowledgedAlertsProvider);
            ref.invalidate(unacknowledgedCountProvider);
            ref.invalidate(helpRequestsProvider);
            final session = ref.read(activePairingSessionProvider);
            if (session != null) {
              ref.invalidate(activePairingClaimProvider(session.code));
            }
          },
          child: ListView(
            key: const ValueKey('p07HomeList'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsetsDirectional.fromSTEB(
              AppSpace.lg,
              AppSpace.sm,
              AppSpace.lg,
              AppSpace.xl,
            ),
            children: [
              const FamilyDeletionCard(),
              if (overview.family.timezoneQuestion != null)
                TimeZoneQuestionCard(
                  family: overview.family,
                  margin: const EdgeInsetsDirectional.only(bottom: AppSpace.md),
                ),
              if (overview.children.isNotEmpty) ...[
                _ChildFilterChipsRow(
                  children: overview.children,
                  selectedChildId: activeFilter,
                  onSelect: (id) => setState(() => _selectedChildId = id),
                ),
                const SizedBox(height: AppSpace.md),
              ],
              const PlanBanner(),
              if (showAlertsOff)
                const AlertsOffBanner(
                  margin: EdgeInsetsDirectional.only(bottom: AppSpace.md),
                ),
              _NeedsYouSection(
                overview: overview,
                selectedChildId: activeFilter,
                answeredRequestIds: _answeredRequestIds,
                onTimeRequestResolved: (updated) {
                  if (!mounted) return;
                  setState(() => _answeredRequestIds.add(updated.id));
                  // The card is gone, so the receipt it used to show becomes a short confirmation.
                  // UI/UX Bureau (#1573 7477495511): this parent's own tap gets a plain past tense
                  // ("Gave Alex 15 more minutes"); another caregiver's earlier answer (409) keeps
                  // the existing "Sarah already gave..." receipt.
                  ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
                    key: ValueKey('homeTimeRequestAnsweredSnack-${updated.id}'),
                    content: Text(
                      _homeTimeRequestSnackText(context.l10n, overview, updated),
                      key: const ValueKey('time-request-receipt'),
                    ),
                  ));
                },
              ),
              if (overview.children.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpace.xxl * 2),
                  child: Center(child: Text(l10n.noChildrenYet)),
                )
              else
                for (var i = 0; i < visibleChildren.length; i++) ...[
                  if (i > 0) const SizedBox(height: AppSpace.md),
                  HomeP07ChildCard(
                    key: ValueKey('homeChildCard-${visibleChildren[i].id}'),
                    child: visibleChildren[i],
                    overview: overview,
                  ),
                ],
              const HelpRequestsTile(),
            ],
          ),
        );
      },
    );
  }
}

class _ChildFilterChipsRow extends StatelessWidget {
  final List<Child> children;
  final String? selectedChildId;
  final ValueChanged<String?> onSelect;

  const _ChildFilterChipsRow({
    required this.children,
    required this.selectedChildId,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Wrap(
      key: const ValueKey('homeChildFilterChips'),
      spacing: AppSpace.sm,
      runSpacing: AppSpace.xs,
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: ChoiceChip(
            key: const ValueKey('homeFilterChip-all'),
            label: Text(l10n.homeFilterAll),
            selected: selectedChildId == null,
            onSelected: (_) => onSelect(null),
          ),
        ),
        for (final child in children)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: ChoiceChip(
              key: ValueKey('homeFilterChip-${child.id}'),
              // #1812 (UI/UX Bureau 7659133682): when selected, the Material check
              // replaces the avatar in the same leading slot so the initial is never covered.
              showCheckmark: true,
              avatar: selectedChildId == child.id
                  ? null
                  : CircleAvatar(
                      radius: 12,
                      child: Text(
                        child.initials,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                    ),
              label: Text(firstStrongIsolate(child.displayName)),
              selected: selectedChildId == child.id,
              onSelected: (_) => onSelect(child.id),
            ),
          ),
      ],
    );
  }
}

String _homeTimeRequestSnackText(
  AppLocalizations l10n,
  FamilyOverview overview,
  Alert answered,
) {
  final receipt = answered.timeRequestResolution;
  if (receipt == null && answered.timeRequestExpired) {
    return timeRequestExpiredText(l10n, answered);
  }
  if (receipt == null || receipt.decidedByViewer != true) {
    return timeRequestReceiptText(
      l10n,
      receipt,
      expired: answered.timeRequestExpired,
    );
  }
  final name = overview.children
          .where((c) => c.id == answered.childId)
          .firstOrNull
          ?.displayName
          .trim() ??
      '';
  final child = firstStrongIsolate(name.isEmpty ? l10n.childFallback : name);
  final minutes = receipt.grantedMinutes;
  return minutes == null
      ? l10n.homeTimeRequestDeclinedSnack(child)
      : l10n.homeTimeRequestGrantedSnack(child, minutes);
}

/// #1440: Only owners and co-parents populate `parentCall.contacts` in `ruleSync.ts`.
/// Show the Home "Needs you" prompt when their verified phone number is still missing,
/// and stay quiet while status is loading/unavailable or for guardians.
@visibleForTesting
bool shouldShowAddPhoneNeedsYouCard({
  required String? parentRole,
  required PhoneMfaStatus? phoneStatus,
}) {
  if (parentRole != 'owner' && parentRole != 'co-parent') return false;
  if (phoneStatus == null) return false;
  return !phoneStatus.phoneVerified;
}

class _NeedsYouSection extends ConsumerWidget {
  final FamilyOverview overview;
  final String? selectedChildId;
  final Set<String> answeredRequestIds;
  final ValueChanged<Alert> onTimeRequestResolved;

  const _NeedsYouSection({
    required this.overview,
    required this.selectedChildId,
    required this.answeredRequestIds,
    required this.onTimeRequestResolved,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final now = ref.watch(clockProvider)();

    final pendingResets = selectedChildId == null
        ? (ref.watch(mfaResetPendingProvider).valueOrNull ??
            const <MfaResetPendingRequest>[])
        : const <MfaResetPendingRequest>[];

    final pairSession = ref.watch(activePairingSessionProvider);
    final showPairClaimForFilter = pairSession != null &&
        !pairSession.isExpiredAt(now) &&
        (selectedChildId == null || pairSession.childId == selectedChildId);
    final pairClaim = showPairClaimForFilter
        ? ref.watch(activePairingClaimProvider(pairSession.code)).valueOrNull
        : null;
    final hasPendingPairClaim =
        pairClaim != null && pairClaim['status'] == 'pending';

    final finishSetupWidget = _buildFinishSetupBanner(context, ref);

    final parentRole = ref.watch(authProvider.select((s) => s.parent?.role));
    final phoneStatus = (parentRole == 'owner' || parentRole == 'co-parent')
        ? ref.watch(phoneMfaStatusProvider).valueOrNull
        : null;
    final showAddPhoneCard = shouldShowAddPhoneNeedsYouCard(
      parentRole: parentRole,
      phoneStatus: phoneStatus,
    );

    final unacked = ref.watch(unacknowledgedAlertsProvider).valueOrNull?.items ??
        const <Alert>[];
    final bulk = ref.watch(alertsBulkProvider);
    final filteredUnacked = [
      for (final a in unacked)
        if (!a.acknowledged &&
            (selectedChildId == null || a.childId == selectedChildId))
          a,
    ];
    final seenRequestIds = <String>{};
    // #1433: an answered access request is a decision already taken. The 10-minute summary used to
    // stamp such a row unacknowledged again; even for rows already in that state, Home must not offer
    // the card a second time (the Alerts tab and the detail screen already read the resolution).
    // Karim (6 Dec 2026): the same holds for extra-time requests. Once granted or declined, by this
    // parent or another caregiver, the card leaves Home and the answer stays only in the Alerts log;
    // before this, every answered card stayed on Home with its receipt until the tab was left.
    final requestAlerts = <Alert>[
      for (final a in filteredUnacked)
        if (isParentDecisionAlert(a) &&
            a.accessRequestResolution == null &&
            a.timeRequestResolution == null &&
            !a.timeRequestExpired &&
            !answeredRequestIds.contains(a.id) &&
            seenRequestIds.add(a.id))
          a,
    ];
    final safetyAlerts = [
      for (final a in filteredUnacked)
        if (!isParentDecisionAlert(a) &&
            !bulk.isCleared(a) &&
            (a.severity == 'critical' || a.severity == 'warning'))
          a,
    ];

    // #2031: only what this parent has not opened yet; the rest is behind the tile at the end of Home.
    final openedHelp = ref.watch(helpRequestsOpenedProvider);
    final newHelp = [
      for (final item in ref.watch(helpRequestsProvider).valueOrNull ??
          const <HelpRequestSummary>[])
        if (!openedHelp.contains(item.id) &&
            (selectedChildId == null || item.childId == selectedChildId))
          item,
    ];

    final cards = <Widget>[
      if (newHelp.isNotEmpty) HelpRequestsNewCard(items: newHelp),
      if (pendingResets.isNotEmpty)
        _buildMfaResetBanner(context, pendingResets),
      if (pairSession != null && hasPendingPairClaim)
        _HomePairingClaimCard(session: pairSession, claim: pairClaim),
      if (finishSetupWidget != null) finishSetupWidget,
      if (showAddPhoneCard) _buildAddPhoneBanner(context, ref),
      for (final req in requestAlerts)
        _HomeChildRequestCard(
          key: ValueKey('homeRequestCard-${req.id}'),
          alert: req,
          overview: overview,
          onTimeRequestResolved: onTimeRequestResolved,
        ),
      if (safetyAlerts.isNotEmpty)
        _HomeSafetyAlertsCard(
          alerts: safetyAlerts,
          overview: overview,
          now: now,
        ),
    ];

    if (cards.isEmpty) return const SizedBox.shrink();

    return Padding(
      key: const ValueKey('homeNeedsYouSection'),
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            header: true,
            child: Text(
              l10n.homeNeedsYou,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
          const SizedBox(height: AppSpace.sm),
          for (var i = 0; i < cards.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpace.sm),
            cards[i],
          ],
        ],
      ),
    );
  }

  Widget _buildMfaResetBanner(
    BuildContext context,
    List<MfaResetPendingRequest> requests,
  ) {
    final l10n = context.l10n;
    final first = requests.first;
    final name = first.requesterName.trim().isEmpty
        ? l10n.mfaResetRoleFamilyMember
        : firstStrongIsolate(first.requesterName.trim());
    final role = mfaResetRoleName(l10n, first.requesterRole);
    void openApproval() {
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MfaResetApprovalScreen(
            requestId: first.requestId,
            requesterName: first.requesterName,
            requesterRole: first.requesterRole,
            pendingState: first.state,
            pendingWindowEndsAt: first.windowEndsAt,
          ),
        ),
      );
    }

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          key: const ValueKey('mfaResetPendingBanner'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.lock_reset, size: 20),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.mfaResetPendingBanner(
                          name,
                          role.isEmpty ? l10n.mfaResetRoleFamilyMember : role,
                        ),
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                      if (requests.length > 1) ...[
                        const SizedBox(height: AppSpace.xxs),
                        Text(
                          l10n.mfaResetPendingMore(requests.length - 1),
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.tonal(
                key: const ValueKey('mfaResetPendingReview'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(kMinInteractiveDimension, 48),
                ),
                onPressed: openApproval,
                child: Text(l10n.mfaResetPendingReview),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAddPhoneBanner(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Card(
      key: const ValueKey('homeAddPhoneCard'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.phone_outlined, size: 20),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.homeAddPhoneTitle,
                        style: theme.textTheme.titleSmall,
                      ),
                      const SizedBox(height: AppSpace.xxs),
                      Text(
                        l10n.homeAddPhoneBody,
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.tonal(
                key: const ValueKey('homeAddPhoneButton'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(kMinInteractiveDimension, 48),
                ),
                onPressed: () async {
                  await Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => const PhoneVerifyScreen(isChange: false),
                    ),
                  );
                  if (context.mounted) {
                    ref.invalidate(phoneMfaStatusProvider);
                  }
                },
                child: Text(l10n.phoneAddButton),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget? _buildFinishSetupBanner(BuildContext context, WidgetRef ref) {
    final onboarding = ref.watch(onboardingProvider);
    final childId = onboarding.childId;
    if (!onboarding.pairingPending || childId == null) return null;
    if (selectedChildId != null && selectedChildId != childId) return null;
    final child = overview.children.where((c) => c.id == childId).firstOrNull;
    if (child == null) return null;
    if (overview.devicesFor(child.id).isNotEmpty) return null;

    final l10n = context.l10n;
    return Card(
      key: const ValueKey('finishSetupBanner'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.onboardingFinishSetupTitle,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              l10n.onboardingFinishSetupBody(
                firstStrongIsolate(child.displayName),
              ),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: AppSpace.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FilledButton.tonal(
                key: const ValueKey('finishSetupPairNow'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(kMinInteractiveDimension, 48),
                ),
                onPressed: () async {
                  await context.push('/child/${child.id}/pair');
                  if (!context.mounted) return;
                  ref.invalidate(familyProvider);
                  try {
                    final refreshed = await ref.read(familyProvider.future);
                    if (refreshed.devicesFor(child.id).isNotEmpty) {
                      await ref
                          .read(onboardingProvider.notifier)
                          .clearPairingPending();
                    }
                  } catch (_) {}
                },
                child: Text(l10n.onboardingPairNow),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
class _HomePairingClaimCard extends ConsumerStatefulWidget {
  final ActivePairingSession session;
  final Map<String, dynamic> claim;

  const _HomePairingClaimCard({
    required this.session,
    required this.claim,
  });

  @override
  ConsumerState<_HomePairingClaimCard> createState() =>
      _HomePairingClaimCardState();
}

class _HomePairingClaimCardState extends ConsumerState<_HomePairingClaimCard> {
  bool _deciding = false;
  bool _failed = false;

  Future<void> _decide(bool allow) async {
    final claimId = widget.claim['claimId']?.toString();
    if (claimId == null || claimId.isEmpty || _deciding) return;
    setState(() {
      _deciding = true;
      _failed = false;
    });
    try {
      await ref.read(apiClientProvider).raw.post(
            '/v1/devices/pair/claims/$claimId/${allow ? 'approve' : 'deny'}',
          );
      if (!mounted) return;
      ref.read(activePairingSessionProvider.notifier).state = null;
      ref.invalidate(familyProvider);
    } catch (_) {
      if (mounted) {
        setState(() {
          _deciding = false;
          _failed = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final deviceLabel = ltrIsolate(pairClaimDeviceLabel(widget.claim));
    return Card(
      key: const ValueKey('homePairingClaimBanner'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.pairClaimTitle,
              style: Theme.of(context).textTheme.titleSmall,
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              l10n.pairClaimBody(deviceLabel),
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            if (widget.claim['dataCleared'] == true) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.pairClaimDataCleared,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: tokens.danger),
              ),
            ],
            if (_failed) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.pairClaimError,
                style: Theme.of(context)
                    .textTheme
                    .bodySmall
                    ?.copyWith(color: tokens.danger),
              ),
            ],
            const SizedBox(height: AppSpace.sm),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                OutlinedButton(
                  key: const ValueKey('homePairClaimDeny'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, 48),
                  ),
                  onPressed: _deciding ? null : () => _decide(false),
                  child: Text(l10n.pairClaimDeny),
                ),
                FilledButton(
                  key: const ValueKey('homePairClaimAllow'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, 48),
                  ),
                  onPressed: _deciding ? null : () => _decide(true),
                  child: Text(l10n.allowAction),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _HomeChildRequestCard extends ConsumerStatefulWidget {
  final Alert alert;
  final FamilyOverview overview;
  final ValueChanged<Alert>? onTimeRequestResolved;

  const _HomeChildRequestCard({
    super.key,
    required this.alert,
    required this.overview,
    this.onTimeRequestResolved,
  });

  @override
  ConsumerState<_HomeChildRequestCard> createState() =>
      _HomeChildRequestCardState();
}

class _HomeChildRequestCardState extends ConsumerState<_HomeChildRequestCard> {
  bool _busy = false;

  bool get _isTimeRequest => widget.alert.requestedScreenTimeMinutes != null;

  int get _requestedMinutes => widget.alert.requestedScreenTimeMinutes ?? 15;

  String get _packageId =>
      widget.alert.metadata['packageId']?.toString().trim() ?? '';

  String get _appLabel {
    final appName = widget.alert.metadata['appName']?.toString().trim() ?? '';
    if (appName.isNotEmpty) return appName;
    if (_packageId.isNotEmpty) return _packageId;
    return widget.alert.title;
  }

  Future<void> _ackOnly() async {
    if (_busy) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final alertId = widget.alert.id;
    setState(() => _busy = true);
    try {
      await container
          .read(apiClientProvider)
          .raw
          .post('/v1/alerts/$alertId/ack');
      container
          .read(alertsSeenProvider.notifier)
          .markAcknowledged(alertId, reviewed: widget.alert);
      container.invalidate(unacknowledgedAlertsProvider);
      container.invalidate(unacknowledgedCountProvider);
      container.invalidate(alertsProvider);
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(context.l10n, e, () => context.l10n.acknowledgeFailed),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }


  Future<void> _allowAppAndAck() async {
    if (_busy) return;
    final l10n = context.l10n;
    if (_packageId.isEmpty) {
      await _ackOnly();
      return;
    }
    // #1532: PATCH /v1/rules reconciles pending access requests and emits a WS
    // alert frame before returning, which can unmount this Home card mid-await.
    // Capture ProviderContainer and IDs before awaiting so rulesProvider(childId)
    // and related providers still invalidate even if this card is disposed.
    final container = ProviderScope.containerOf(context, listen: false);
    final childId = widget.alert.childId;
    final alertId = widget.alert.id;
    final packageId = _packageId;
    final appLabel = _appLabel;
    setState(() => _busy = true);
    try {
      final api = container.read(apiClientProvider).raw;
      final res = await api.get('/v1/rules/$childId');
      final saved = RuleSet.fromJson(Map<String, dynamic>.from(res.data as Map));
      final updatedRules = [...saved.appRules];
      final nextRule = AppRule(
        packageId: packageId,
        appName: appLabel,
        action: 'allow',
      );
      final existingIdx =
          updatedRules.indexWhere((r) => r.packageId == packageId);
      if (existingIdx == -1) {
        updatedRules.add(nextRule);
      } else {
        updatedRules[existingIdx] = nextRule;
      }
      final submitted = saved.copyWith(appRules: updatedRules);
      await api.patch(
        '/v1/rules/$childId',
        data: submitted.changesFrom(saved),
      );
      final devices = container
              .read(familyProvider)
              .valueOrNull
              ?.devicesFor(childId) ??
          const <Device>[];
      container.invalidate(rulesProvider(childId));
      container.invalidate(familyProvider);
      container.invalidate(reportSummaryProvider);
      container.invalidate(childInsightsProvider);
      container.invalidate(webHistoryProvider);
      for (final device in devices) {
        container.invalidate(deviceCommandHistoryProvider(device.id));
      }
      await api.post('/v1/alerts/$alertId/ack');
      container
          .read(alertsSeenProvider.notifier)
          .markAcknowledged(alertId, reviewed: widget.alert);
      container.invalidate(unacknowledgedAlertsProvider);
      container.invalidate(unacknowledgedCountProvider);
      container.invalidate(alertsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.appAllowedSnack(ltrIsolate(appLabel)))),
        );
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.blockFailed),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final child = widget.overview.children
        .where((c) => c.id == widget.alert.childId)
        .firstOrNull;
    final childName = firstStrongIsolate(
      child?.displayName.trim().isNotEmpty == true
          ? child!.displayName.trim()
          : l10n.childFallback,
    );
    final title = _isTimeRequest
        ? l10n.timeRequestTitle(childName, _requestedMinutes)
        : l10n.homeAccessRequestTitle(childName, ltrIsolate(_appLabel));

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: AppSpace.sm),
            // #1787: an iPhone answers a time request too. Whether this device can take the minutes is decided in
            // one place, `TimeRequestActions` (`canGrantTimeOn`), so Home and the alert screens cannot disagree.
            if (_isTimeRequest)
              TimeRequestActions(
                key: ValueKey('homeTimeRequestActions-${widget.alert.id}'),
                alert: widget.alert,
                onResolved: widget.onTimeRequestResolved,
              )
            else
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                children: [
                  FilledButton(
                    key: ValueKey('homeReqAllow-${widget.alert.id}'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(kMinInteractiveDimension, 48),
                    ),
                    onPressed: _busy ? null : _allowAppAndAck,
                    child: Text(l10n.allowAction),
                  ),
                  OutlinedButton(
                    key: ValueKey('homeReqKeepBlocked-${widget.alert.id}'),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(kMinInteractiveDimension, 48),
                    ),
                    onPressed: _busy ? null : _ackOnly,
                    child: Text(l10n.homeKeepBlocked),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _HomeSafetyAlertsCard extends ConsumerStatefulWidget {
  final List<Alert> alerts;
  final FamilyOverview overview;
  final DateTime now;

  const _HomeSafetyAlertsCard({
    required this.alerts,
    required this.overview,
    required this.now,
  });

  @override
  ConsumerState<_HomeSafetyAlertsCard> createState() =>
      _HomeSafetyAlertsCardState();
}

class _HomeSafetyAlertsCardState extends ConsumerState<_HomeSafetyAlertsCard> {
  bool _acknowledging = false;

  /// The versions reviewed here, by alert id. A version that arrives later stays on the card.
  final Map<String, Alert> _reviewed = {};

  bool _isReviewed(Alert alert) {
    final reviewed = _reviewed[alert.id];
    return reviewed != null && !alert.isNewerThan(reviewed);
  }

  bool get _allCurrentAcknowledged =>
      widget.alerts.isNotEmpty &&
      widget.alerts.every((a) => a.acknowledged || _isReviewed(a));

  @override
  void didUpdateWidget(_HomeSafetyAlertsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final currentIds = {for (final a in widget.alerts) a.id};
    _reviewed.removeWhere((id, _) => !currentIds.contains(id));
  }

  /// #1562 (UI/UX Bureau 7447294404): Mark (all) as reviewed hides the alerts here at once and offers
  /// Undo for [kAckUndoWindow]; the acks go to the server only when the snackbar closes without Undo,
  /// because the server clears them from every parent's Home and there is no un-ack.
  Future<void> _markReviewed() async {
    if (_acknowledging || _allCurrentAcknowledged) return;
    final l10n = context.l10n;
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final targets = [
      for (final alert in widget.alerts)
        if (!alert.acknowledged && !_isReviewed(alert)) alert,
    ];
    if (targets.isEmpty) return;
    setState(() {
      _acknowledging = true;
      for (final alert in targets) {
        _reviewed[alert.id] = alert;
      }
    });

    if (messenger != null) {
      final reason = await showUndoSnackBar(
        messenger,
        key: const ValueKey('homeAckUndoSnack'),
        message: l10n.alertReviewed,
        undoLabel: l10n.undo,
        duration: kAckUndoWindow,
        // #1738: the acks wait for this to close, so it ends after the accessible window and when the app
        // goes to the background. See [showUndoSnackBar].
        accessibleWindow: kAckAccessibleUndoWindow,
        onUndo: () {},
      ).closed;
      if (reason == SnackBarClosedReason.action) {
        if (mounted) {
          setState(() {
            for (final alert in targets) {
              _reviewed.remove(alert.id);
            }
            _acknowledging = false;
          });
        }
        return;
      }
    }

    (Alert, Object)? firstError;
    (Alert, Object)? firstChanged;
    var reviewedAny = false;
    final kept = <String>[];
    try {
      for (final alert in targets) {
        // It grew while Undo was on the screen: the parent has not seen this version.
        final newer = mounted &&
            widget.alerts.any((a) => a.id == alert.id && a.isNewerThan(alert));
        try {
          if (newer) throw AlertChangedException(grew: alert.isSocialAlert);
          await postAlertReview(container, alert);
          container.invalidate(alertByIdProvider(alert.id));
          reviewedAny = true;
        } on AlertChangedException catch (e) {
          firstChanged ??= (alert, e);
          kept.add(alert.id);
        } catch (e) {
          firstError ??= (alert, e);
          kept.add(alert.id);
        }
      }
      if (kept.isNotEmpty && mounted) {
        setState(() => _reviewed.removeWhere((id, _) => kept.contains(id)));
      }
      if (reviewedAny || firstChanged != null) {
        container.invalidate(unacknowledgedAlertsProvider);
        container.invalidate(unacknowledgedCountProvider);
        container.invalidate(alertsProvider);
        container.invalidate(familyProvider);
      }
      final problem = firstError ?? firstChanged;
      if (problem != null && messenger != null && messenger.mounted) {
        messenger.showSnackBar(SnackBar(
          content: Text(alertReviewErrorText(l10n, problem.$2, problem.$1)),
        ));
      }
    } finally {
      if (mounted) setState(() => _acknowledging = false);
    }
  }

  String _categoryLabel(AppLocalizations l10n, String category) =>
      switch (category) {
        'sos' => l10n.alertCategorySos,
        'tamper' => l10n.alertCategoryTamper,
        'social_concern' => l10n.alertCategorySocialConcern,
        'gaming_chat' => l10n.alertCategoryGamingChat,
        'cyberbullying' => l10n.alertCategoryCyberbullying,
        'self_harm' => l10n.alertCategorySelfHarm,
        'helpline_visit' => l10n.alertCategoryHelplineVisit,
        'device_pin_reset' => l10n.commandResetPin,
        'grooming' => l10n.alertCategoryGrooming,
        'web_threat' => l10n.alertCategoryWebThreat,
        'suggestive_site' => l10n.alertTitleSuggestiveSite,
        'vpn_detected' => l10n.alertCategoryVpnDetected,
        'geofence' => l10n.alertCategoryGeofence,
        'device_restarted' => l10n.alertCategoryDeviceRestarted,
        _ => l10n.alertCategoryAiConcern,
      };

  @override
  Widget build(BuildContext context) {
    // #1562 (UI/UX Bureau 7447294404, Codex #1562 review): an alert marked reviewed leaves the card at once,
    // during the Undo window too; Undo brings it back. Only the rest of the list stays on the card.
    final alerts =
        widget.alerts.where((a) => !_isReviewed(a)).toList();
    if (alerts.isEmpty) return const SizedBox.shrink();
    final overview = widget.overview;
    final now = widget.now;
    final l10n = context.l10n;
    final tokens = context.tokens;
    final newest = alerts.first;
    final child =
        overview.children.where((c) => c.id == newest.childId).firstOrNull;
    final childName = firstStrongIsolate(
      child?.displayName.trim().isNotEmpty == true
          ? child!.displayName.trim()
          : l10n.childFallback,
    );
    final hasCritical = alerts.any((a) => a.severity == 'critical');
    final accent =
        hasCritical ? tokens.severityCriticalText : tokens.severityWarningText;
    final dotColor =
        hasCritical ? tokens.severityCritical : tokens.severityWarning;

    final ts = newest.effectiveTimestamp ?? newest.createdAt;
    final ageStr = ts == null
        ? null
        : _formatRelativeAgo(l10n, now.difference(ts.toLocal()));
    final subtitleParts = <String>[
      childName,
      _categoryLabel(l10n, newest.category),
      if (ageStr != null) ageStr,
    ];
    final acknowledged = _allCurrentAcknowledged;
    final ackLabel = acknowledged
        ? l10n.alertReviewed
        : (alerts.length == 1
            ? l10n.alertMarkReviewed
            : l10n.alertMarkAllReviewed);

    return Card(
      key: const ValueKey('homeSafetyAlertsCard'),
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: dotColor.withValues(alpha: 0.5)),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(Icons.warning_amber_rounded,
                      size: 20, color: accent),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.homeSafetyAlertsToReview(alerts.length),
                        style: Theme.of(context)
                            .textTheme
                            .titleSmall
                            ?.copyWith(color: accent),
                      ),
                      const SizedBox(height: AppSpace.xxs),
                      Text(
                        subtitleParts.join(' · '),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpace.sm),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpace.sm,
              runSpacing: AppSpace.xs,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('homeSafetyAlertsMarkReviewedButton'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, 48),
                  ),
                  onPressed:
                      (_acknowledging || acknowledged) ? null : _markReviewed,
                  icon: _acknowledging
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          acknowledged
                              ? Icons.check_circle_outline
                              : Icons.check,
                          size: 18,
                        ),
                  label: Text(ackLabel, softWrap: true),
                ),
                FilledButton.tonal(
                  key: const ValueKey('homeSafetyAlertsReviewButton'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(kMinInteractiveDimension, 48),
                  ),
                  onPressed: () {
                    if (alerts.length == 1) {
                      context.push('/alerts/${newest.id}', extra: newest);
                    } else {
                      context.push('/alerts');
                    }
                  },
                  child: Text(l10n.mfaResetPendingReview),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
/// #1454 item 1: picks the primary device shown for a child's Home card Seen/battery line.
///
/// Prefers non-iOS devices when present (matching existing control selection), and within
/// the candidate pool prefers an online device over an offline one and the newest `lastSeen`
/// over an older stale row so an active phone is never masked by a 103h-old row.
Device? selectPrimaryHomeDevice(List<Device> devices) {
  if (devices.isEmpty) return null;
  final nonIos = [
    for (final d in devices)
      if (d.platform.toLowerCase() != 'ios') d,
  ];
  final pool = nonIos.isNotEmpty ? nonIos : devices;
  Device best = pool.first;
  for (var i = 1; i < pool.length; i++) {
    final candidate = pool[i];
    if (candidate.isOnline != best.isOnline) {
      if (candidate.isOnline) best = candidate;
      continue;
    }
    final candSeen = candidate.lastSeen;
    final bestSeen = best.lastSeen;
    if (candSeen != null && (bestSeen == null || candSeen.isAfter(bestSeen))) {
      best = candidate;
    }
  }
  return best;
}

class HomeP07ChildCard extends ConsumerStatefulWidget {
  final Child child;
  final FamilyOverview overview;

  const HomeP07ChildCard({
    super.key,
    required this.child,
    required this.overview,
  });

  @override
  ConsumerState<HomeP07ChildCard> createState() => _HomeP07ChildCardState();
}

class _HomeP07ChildCardState extends ConsumerState<HomeP07ChildCard> {
  int? _pendingBonusMinutes;
  bool _grantingBonus = false;
  bool _bonusSentWaitingAck = false;
  bool _busyInternet = false;
  bool _busyLock = false;
  bool? _optimisticLocked;
  int _lockSend = 0;

  void _cancelPendingBonus(String childId) {
    cancelExtraTimeHold(childId);
    if (mounted) {
      setState(() => _pendingBonusMinutes = null);
    }
  }

  /// #1577: grants extra screen time today. [restOfToday] is the fifth extra, which sends the
  /// maximum the endpoint accepts (1440) rather than a duration the parent picked, and therefore
  /// words its hold and sent lines differently from the +15/+30/+1 h/+2 h buttons.
  void _scheduleBonusGrant(int minutes, {bool restOfToday = false}) {
    if (_pendingBonusMinutes != null || _grantingBonus) return;
    final l10n = context.l10n;
    final hold = ref.read(p07BonusHoldDurationProvider);
    final childId = widget.child.id;
    setState(() {
      _pendingBonusMinutes = minutes;
      _bonusSentWaitingAck = false;
    });

    final undoBar = showUndoSnackBar(
      ScaffoldMessenger.of(context),
      leavesWithPage: false,
      duration: hold > Duration.zero ? hold : const Duration(seconds: 4),
      message: restOfToday
          ? l10n.stRestOfTodayHold
          : l10n.homeSendingBonusSnack(
              formatHomeDuration(l10n, minutes, genitive: true),
            ),
      undoLabel: l10n.undo,
      onUndo: () => _cancelPendingBonus(childId),
    );

    if (hold <= Duration.zero) {
      unawaited(_executeBonusGrant(minutes, restOfToday: restOfToday));
    } else {
      holdExtraTime(
        context,
        childId: childId,
        minutes: minutes,
        hold: hold,
        undoBar: undoBar,
        onPage: () => mounted,
        onReplaced: () => setState(() => _pendingBonusMinutes = null),
        send: () => unawaited(_executeBonusGrant(minutes, restOfToday: restOfToday)),
      );
    }
  }

  Future<void> _executeBonusGrant(int minutes, {bool restOfToday = false}) async {
    final l10n = context.l10n;
    final childId = widget.child.id;
    final container = ProviderScope.containerOf(context, listen: false);
    final unsaved = UnsavedChildNotice.of(context, childId: childId, page: 'screen-time');
    setState(() {
      _pendingBonusMinutes = null;
      _grantingBonus = true;
    });
    try {
      await sendExtraTime(container, childId, minutes);
      if (mounted) {
        setState(() => _bonusSentWaitingAck = true);
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                restOfToday
                    ? l10n.homeBonusRestOfTodayGranted
                    : l10n.bonusGranted(minutes),
              ),
            ),
          );
      }
    } catch (e) {
      if (mounted && pageIsShown(context)) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.bonusFailed),
        );
      } else {
        unsaved.show();
      }
    } finally {
      if (mounted) setState(() => _grantingBonus = false);
    }
  }

  Future<void> _toggleChildInternet(bool currentlyPaused) async {
    if (_busyInternet || ref.read(internetPostingProvider(widget.child.id))) return;
    final l10n = context.l10n;
    final childId = widget.child.id;
    final devices = widget.overview.devicesFor(childId);
    final container = ProviderScope.containerOf(context, listen: false);
    final unsent = UnsavedChildNotice.internet(context, childId: childId, pause: !currentlyPaused);
    setState(() => _busyInternet = true);
    try {
      if (currentlyPaused) {
        await resumeInternet(ref, childId);
      } else {
        await pauseInternet(ref, childId);
      }
      for (final d in devices) {
        container.invalidate(deviceCommandHistoryProvider(d.id));
      }
      if (mounted) {
        final nextLabel = currentlyPaused
            ? l10n.homeResumeInternet
            : l10n.homePauseInternet;
        showUndoSnackBar(
          ScaffoldMessenger.of(context),
          message: '$nextLabel · ${l10n.homeSentToPhone}',
          undoLabel: l10n.undo,
          onUndo: () => unawaited(_toggleChildInternet(!currentlyPaused)),
        );
      }
    } catch (e) {
      if (mounted && pageIsShown(context)) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e is ControlsRefusal ? e.error : e, () => l10n.internetChangeFailed),
        );
      } else {
        unsent.show();
      }
    } finally {
      if (mounted) setState(() => _busyInternet = false);
    }
  }

  Future<void> _toggleChildLock(
    List<Device> devices,
    bool currentlyLocked,
  ) async {
    // [devices] can hold a computer that is there only to be unlocked; a new lock never goes to it.
    final targets = currentlyLocked
        ? devices
        : [for (final d in devices) if (deviceRunsControl(d, 'lock_screen')) d];
    if (_busyLock || targets.isEmpty) return;
    final l10n = context.l10n;
    final command = currentlyLocked ? 'unlock' : 'lock';
    final send = ++_lockSend;
    setState(() {
      _busyLock = true;
      _optimisticLocked = !currentlyLocked;
    });
    try {
      final api = ref.read(apiClientProvider).raw;
      // The server answers 200 also when it refuses the command at once (`status: failed` and a reason).
      String? refusal;
      for (final d in targets) {
        final body = (await api.post(
          '/v1/devices/${d.id}/command',
          data: {'command': command},
        ))
            .data;
        if (body is Map && body['status'] == 'failed') {
          final name = resolveDeviceDisplayName(d, ref.read(deviceDisplayNameOverridesProvider)).effectiveName;
          refusal ??= commandRefusalText(l10n, command, name, body['reason'], devicePlatform: d.platform);
        }
        ref.invalidate(deviceCommandHistoryProvider(d.id));
      }
      if (mounted && refusal != null) {
        showErrorSnackBar(context, refusal);
      } else if (mounted) {
        final actionText = currentlyLocked
            ? l10n.homeUnlockAllDevices
            : l10n.homeLockAllDevices;
        showUndoSnackBar(
          ScaffoldMessenger.of(context),
          message: '$actionText · ${l10n.homeSentToPhone}',
          undoLabel: l10n.undo,
          onUndo: () => unawaited(_toggleChildLock(targets, !currentlyLocked)),
        );
      }
    } catch (e) {
      if (mounted) {
        showErrorSnackBar(
          context,
          friendlyErrorText(l10n, e, () => l10n.commandFailed),
        );
      }
    } finally {
      if (mounted) setState(() => _busyLock = false);
      // From here the command history decides what the button offers, once it holds this command. An Undo in
      // the meantime is a send of its own and settles this itself.
      for (final d in targets) {
        if (!mounted) break;
        try {
          await ref.read(deviceCommandHistoryProvider(d.id).future);
        } catch (_) {}
      }
      if (mounted && send == _lockSend) setState(() => _optimisticLocked = null);
    }
  }

  /// The newest Lock or Unlock of a device, when it failed or ran out within the last day. An older one is
  /// history, which the child's page keeps. One that the server ended because the phone was opened with the parent
  /// PIN meanwhile (`superseded`) didn't fail, so it is not told.
  DeviceCommand? _lateRefusal(List<DeviceCommand> history, DateTime now) {
    DeviceCommand? newest;
    for (final c in history) {
      final created = c.createdAt;
      if (created == null || (c.type != 'lock' && c.type != 'unlock')) continue;
      if (newest == null || created.isAfter(newest.createdAt!)) newest = c;
    }
    if (newest == null || (newest.status != 'failed' && newest.status != 'expired')) return null;
    if (newest.result?['reason'] == 'superseded') return null;
    return now.difference(newest.createdAt!) < const Duration(days: 1) ? newest : null;
  }

  bool _isDeviceAckedLocked(List<DeviceCommand> history) {
    DeviceCommand? newestAcked;
    for (final c in history) {
      if (c.type != 'lock' && c.type != 'unlock') continue;
      if (c.status != 'acked') continue;
      final after = newestAcked?.createdAt;
      if (newestAcked == null ||
          after == null ||
          (c.createdAt?.isAfter(after) ?? false)) {
        newestAcked = c;
      }
    }
    return newestAcked?.type == 'lock';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final now = ref.watch(clockProvider)();
    final child = widget.child;
    final devices = widget.overview.devicesFor(child.id);
    final nonIosDevices = [
      for (final d in devices)
        if (d.platform.toLowerCase() != 'ios') d,
    ];
    final iosOnly = devices.isNotEmpty && nonIosDevices.isEmpty;
    // #1089: an iPhone joins Lock / Pause internet only once its own report says `ready`.
    final lockableDevices = [
      for (final d in devices)
        if (deviceRunsControl(d, 'lock_screen') ||
            // A computer that can no longer lock can still be unlocked.
            (_isComputer(d) &&
                standingLock(ref.watch(deviceCommandHistoryProvider(d.id)).valueOrNull ?? const []) ==
                    StandingLock.locked))
          d,
    ];
    final iosLockReady = iosOnly && lockableDevices.isNotEmpty;
    // U104: +15/+30 on an iPhone needs #1278 proven on a device first; flip once its row passes.
    const iosBonusReady = false;
    final iosInternetReady =
        iosOnly && devices.any((d) => deviceRunsControl(d, 'pause_internet'));
    final primaryDevice = selectPrimaryHomeDevice(devices);
    final historyAsync = primaryDevice != null
        ? ref.watch(deviceCommandHistoryProvider(primaryDevice.id))
        : null;
    final primaryHistory =
        historyAsync?.valueOrNull ?? const <DeviceCommand>[];
    // #1929: a failed (or not yet resolved) bonus history cannot confirm a
    // finite limit; a failed refresh keeps hasError even when valueOrNull
    // still holds the cached list.
    final bonusHistoryKnown = historyAsync == null ||
        (historyAsync.hasValue && !historyAsync.hasError);

    final internetStatus = (ref.watch(childInternetStatusProvider(child.id)).valueOrNull ??
            const ChildInternetStatus()).forDevices(devices.map((d) => d.id));
    final internetPaused = internetStatus.paused;
    final internetReceipt = childInternetReceiptLabel(l10n, internetStatus);
    final rulesAsync = ref.watch(rulesProvider(child.id));
    final rules = rulesAsync.valueOrNull;
    final rulesKnown = rulesAsync.hasValue && !rulesAsync.hasError;
    final locationValue = ref.watch(locationProvider(child.id));
    final location = locationValue.valueOrNull;
    final locationRefused = locationValue.hasError &&
        ReadPermissionRequired.isRefusal(locationValue.error!);
    final places = location != null && !locationRefused
        ? ref.watch(geofencesProvider(child.id)).valueOrNull ??
            const <Geofence>[]
        : const <Geofence>[];

    final lockHistories = [
      for (final d in lockableDevices)
        commandsSincePin(d, ref.watch(deviceCommandHistoryProvider(d.id)).valueOrNull ?? const []),
    ];
    // "Paused" under the child's name is a fact: every device has confirmed the lock.
    final isLocked = lockHistories.isNotEmpty && lockHistories.every(_isDeviceAckedLocked);
    // The button offers the way back as soon as a lock is on its way. A device that refused it doesn't count.
    final standing = lockHistories.map(standingLock).toList();
    final offersUnlock = _optimisticLocked ??
        (isLocked || (standing.contains(StandingLock.locked) && !standing.contains(StandingLock.none)));
    // A button that does nothing is worse than none: a computer shows only what it can do (#627).
    final onlyComputers = devices.isNotEmpty && devices.every(_isComputer);
    final showLock = !onlyComputers || lockableDevices.isNotEmpty;
    final showInternet = !onlyComputers ||
        internetPaused ||
        devices.any((d) => deviceRunsControl(d, 'pause_internet'));

    final stateLabel = resolveHomeChildStateLabel(
      l10n: l10n,
      pausedOrLocked: isLocked,
      rules: rules,
      now: now,
      utcOffsetMinutes: widget.overview.family.utcOffsetMinutes,
    );

    final timeSummary = computeHomeTimeSummary(
      usedMinutes: child.screenTimeTodayMinutes,
      usageDay: child.screenTimeUsageDay,
      rules: rules,
      now: now,
      utcOffsetMinutes: widget.overview.family.utcOffsetMinutes,
      primaryDeviceHistory: primaryHistory,
      amountValid: child.screenTimeTodayMinutesValid,
      rulesKnown: rulesKnown,
      bonusHistoryKnown: bonusHistoryKnown,
      appInfoOff: noDeviceSendsMinutes(devices),
    );

    final offlineDevices = [for (final d in devices) if (!d.isOnline && !d.awaitingRestart) d];
    final awaitingDevices = [for (final d in devices) if (d.awaitingRestart) d];
    final seenLine = _buildSeenAndBatteryLine(l10n, primaryDevice, now);

    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsetsDirectional.all(AppSpace.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              key: ValueKey('homeChildHeader-${child.id}'),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              onTap: () => context.push('/child/${child.id}'),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.xxs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      backgroundColor: tokens.primaryContainer,
                      foregroundColor: tokens.onPrimaryContainer,
                      child: Text(child.initials),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            firstStrongIsolate(child.displayName),
                            style: text.titleMedium,
                          ),
                          // Not while no device has come back: then no rule is known to act.
                          if (awaitingDevices.isEmpty || awaitingDevices.length < devices.length) ...[
                            const SizedBox(height: AppSpace.xxs),
                            Text(
                              stateLabel,
                              key: ValueKey('homeChildState-${child.id}'),
                              style: text.labelMedium?.copyWith(
                                color: isLocked
                                    ? tokens.warn
                                    : tokens.onSurfaceVariant,
                              ),
                            ),
                          ],
                          if (seenLine != null) ...[
                            const SizedBox(height: AppSpace.xxs),
                            Text(
                              seenLine,
                              style: text.bodySmall?.copyWith(
                                color: tokens.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const Icon(Icons.chevron_right, size: 20),
                  ],
                ),
              ),
            ),
            for (final d in awaitingDevices)
              Padding(
                padding: const EdgeInsets.only(top: AppSpace.sm),
                child: AwaitingRestartNotice(
                  device: d,
                  deviceName: resolveDeviceDisplayName(d, ref.watch(deviceDisplayNameOverridesProvider)).effectiveName,
                ),
              ),
            for (final d in devices)
              PinOpeningNotice(
                device: d,
                deviceName: devices.length > 1
                    ? resolveDeviceDisplayName(d, ref.watch(deviceDisplayNameOverridesProvider)).effectiveName
                    : null,
                padding: const EdgeInsets.only(top: AppSpace.sm),
              ),
            if (offlineDevices.isNotEmpty) ...[
              const SizedBox(height: AppSpace.sm),
              for (final d in offlineDevices)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.xxs),
                  child: _OfflineDevicePill(device: d, now: now),
                ),
            ],
            const SizedBox(height: AppSpace.sm),
            ChildLocationRow(
              child: child,
              fix: location,
              places: places,
              refused: locationRefused,
              devices: devices,
            ),
            const SizedBox(height: AppSpace.md),
            if (iosOnly && timeSummary.usedMinutes == 0)
              Text(
                l10n.homeNotYetOnIphone,
                key: ValueKey('homeIosTimeNotYet-${child.id}'),
                style: text.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
              )
            else
              _HomeTimeLeftBlock(
                childId: child.id,
                summary: timeSummary,
                devices: devices,
              ),
            if (_bonusSentWaitingAck) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.homeSentToPhone,
                key: ValueKey('homeSentToPhone-${child.id}'),
                style: text.labelSmall?.copyWith(color: tokens.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: AppSpace.md),
            // U104 (UI/UX 7223975287): the banner names only what is unready and hides once everything is
            // ready. Bonus +15/+30 is not live on an iPhone yet (`iosBonusReady`), so for now it always shows:
            // "Extra time isn't available on iPhone yet." once Lock and Pause internet are ready, otherwise the
            // generic "Not yet available on iPhone".
            if (iosOnly && !(iosLockReady && iosInternetReady && iosBonusReady)) ...[
              Container(
                key: ValueKey('homeIosControlsNotYet-${child.id}'),
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: AppSpace.sm,
                  vertical: AppSpace.xs,
                ),
                decoration: BoxDecoration(
                  color: tokens.surfaceContainer,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: tokens.border),
                ),
                child: Row(
                  children: [
                    Icon(Icons.info_outline,
                        size: 16, color: tokens.onSurfaceVariant),
                    const SizedBox(width: AppSpace.xs),
                    Expanded(
                      child: Text(
                        iosLockReady && iosInternetReady
                            ? l10n.homeIosExtraTimeNotYet
                            : l10n.homeNotYetOnIphone,
                        style: text.bodySmall?.copyWith(
                          color: tokens.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: AppSpace.xs),
            ],
            _ChildActionGroup(
              childId: child.id,
              iosOnly: iosOnly,
              showBonusNotice: iosOnly && !iosBonusReady,
              iosLockReady: iosLockReady,
              iosInternetReady: iosInternetReady,
              hasDevices: lockableDevices.isNotEmpty,
              bonusBusy: _pendingBonusMinutes != null || _grantingBonus,
              internetBusy: _busyInternet || ref.watch(internetPostingProvider(child.id)),
              internetPaused: internetPaused,
              lockBusy: _busyLock,
              isLocked: offersUnlock,
              showLock: showLock,
              showInternet: showInternet,
              onPlus15: () => _scheduleBonusGrant(15),
              onPlus30: () => _scheduleBonusGrant(30),
              onPlus60: () => _scheduleBonusGrant(60),
              onPlus120: () => _scheduleBonusGrant(120),
              // #1577 / Claude 23:40: the endpoint increments a daily-reset bonus, so "rest of today"
              // is the whole cap (1440) rather than the minutes left on the clock — the latter would
              // often leave the child still limited, contradicting the line the parent is shown.
              showRestOfToday: showRestOfTodayExtra(timeSummary),
              onRestOfToday: () => _scheduleBonusGrant(
                kRestOfTodayMinutes,
                restOfToday: true,
              ),
              onToggleInternet: () => _toggleChildInternet(internetPaused),
              onToggleLock: () => _toggleChildLock(lockableDevices, offersUnlock),
              onIosNotYetTap: () {
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(
                    SnackBar(content: Text(l10n.homeNotYetOnIphone)),
                  );
              },
            ),
            for (final (i, d) in lockableDevices.indexed)
              if (_lateRefusal(lockHistories[i], now) case final refused?)
                _LockRefusedLine(command: refused, device: d, named: devices.length > 1),
            if (internetReceipt != null) ...[
              const SizedBox(height: AppSpace.xs),
              Semantics(
                container: true,
                liveRegion: true,
                child: Text(
                  internetReceipt,
                  key: ValueKey('homeInternetReceipt-${child.id}'),
                  style: text.bodySmall?.copyWith(
                    color: switch (internetStatus.state) {
                      InternetState.partial => tokens.severityWarningText,
                      InternetState.confirmed when internetPaused => tokens.danger,
                      _ => tokens.onSurfaceVariant,
                    },
                  ),
                ),
              ),
              InternetReceiptDetails(status: internetStatus, devices: devices),
              if (!_busyInternet && internetStatus.state == InternetState.partial)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: internetRetryButton(context, ref, child, internetStatus, devices),
                ),
              if (internetStatus.state == InternetState.partial)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                    onPressed: () => context.push('/child/${child.id}/commands'),
                    child: Text(l10n.commandDeliveryTitle),
                  ),
                ),
            ],
            // #1275: an iPhone Lock or Pause lifts by itself after 24 hours (force-quit safety net); UI/UX
            // 7223625900: one bodySmall line under the row, only while one of them is live.
            if (iosLockReady || iosInternetReady) ...[
              const SizedBox(height: AppSpace.xs),
              Text(
                l10n.homeIosAutoLiftNote,
                key: ValueKey('homeIosAutoLiftNote-${child.id}'),
                style: text.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String? _buildSeenAndBatteryLine(
    AppLocalizations l10n,
    Device? device,
    DateTime now,
  ) {
    if (device == null) return null;
    final parts = <String>[];
    if (device.lastSeen != null) {
      final age = now.difference(device.lastSeen!.toLocal());
      if (age.inMinutes < 1) {
        parts.add(l10n.homeSeenJustNow);
      } else {
        parts.add(l10n.homeSeenAgo(formatHomeElapsed(l10n, age, genitive: true)));
      }
    }
    if (device.batteryPct > 0) {
      parts.add(l10n.homeBatteryPct(ltrIsolate('${device.batteryPct}%')));
    }
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// A Lock or Unlock that a device refused or never answered, in the words of the child's page.
class _LockRefusedLine extends ConsumerWidget {
  final DeviceCommand command;
  final Device device;
  final bool named;

  const _LockRefusedLine({required this.command, required this.device, required this.named});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final style = Theme.of(context).textTheme.bodySmall;
    final name = resolveDeviceDisplayName(device, ref.watch(deviceDisplayNameOverridesProvider)).effectiveName;
    final latest = l10n.latestCommand(
      l10n.commandType(command.type),
      l10n.commandStatus(command.status),
      formatCommandTime(context, command.createdAt),
    );
    final reason = command.refusalReason;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpace.xs),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Column(
          key: ValueKey('homeLockRefused-${device.id}'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              named ? '${firstStrongIsolate(name)} · $latest' : latest,
              style: style?.copyWith(color: context.tokens.onSurfaceVariant),
            ),
            if (reason != null)
              Text(
                commandRefusalText(l10n, command.type, name, reason, devicePlatform: device.platform),
                style: style?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    );
  }
}

class _OfflineDevicePill extends ConsumerWidget {
  final Device device;
  final DateTime now;

  const _OfflineDevicePill({required this.device, required this.now});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final resolved = resolveDeviceDisplayName(
      device,
      ref.watch(deviceDisplayNameOverridesProvider),
    );
    final ageText = resolved.lastSeen == null
        ? l10n.statusOffline
        : l10n.homeOfflineFor(
            formatHomeElapsed(l10n, now.difference(resolved.lastSeen!.toLocal()), genitive: true),
          );
    final label = resolved.effectiveName.trim().isEmpty
        ? ageText
        : '${firstStrongIsolate(resolved.effectiveName.trim())} · $ageText';

    return Container(
      key: ValueKey('homeOfflinePill-${device.id}'),
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: AppSpace.sm,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        color: tokens.severityWarning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: tokens.warn),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(Icons.cloud_off, size: 16, color: tokens.warn),
          const SizedBox(width: AppSpace.xs),
          Expanded(
            child: Text(
              label,
              style: Theme.of(context)
                  .textTheme
                  .labelMedium
                  ?.copyWith(color: tokens.warn),
            ),
          ),
        ],
      ),
    );
  }
}

class _HomeTimeLeftBlock extends StatelessWidget {
  final String childId;
  final HomeTimeSummary summary;
  final List<Device> devices;

  const _HomeTimeLeftBlock({
    required this.childId,
    required this.summary,
    required this.devices,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final text = Theme.of(context).textTheme;
    final scale = MediaQuery.textScalerOf(context).scale(1.0);
    final width = MediaQuery.sizeOf(context).width;
    final stackVertically = scale > 1.35 || width < 350;
    final usedStr = formatHomeDuration(l10n, summary.usedMinutes);
    final limitStr = formatHomeDuration(l10n, summary.effectiveLimitMinutes);
    final caveat = l10n.insightsRecordedMayBeIncomplete;
    final recordedOnly = l10n.homeRecordedOnly(usedStr);
    final limitOnly = l10n.homeLimitOnly(limitStr);
    final noLimitToday = l10n.homeNoLimitToday;
    final noDailyLimitSet = l10n.homeNoDailyLimitSet;
    final limitUnavailable = l10n.homeLimitUnavailable;

    final List<Widget> children;
    final String spoken;

    if (!summary.amountAvailable) {
      final unavailable = summary.appInfoOff
          ? l10n.appInfoOffTitle
          : l10n.homeRecordedUnavailable;
      final limitLine = !summary.limitAvailable
          ? limitUnavailable
          : summary.effectiveLimitMinutes >= kNoLimitMinutes
              ? noLimitToday
              : summary.effectiveLimitMinutes <= 0
                  ? noDailyLimitSet
                  : limitOnly;
      spoken = summary.appInfoOff
          ? '$unavailable. $limitLine'
          : '$unavailable $limitLine';
      children = [
        Text(
          unavailable,
          key: ValueKey('homeTimeRecordedUnavailable-$childId'),
          style: text.bodyMedium,
        ),
        const SizedBox(height: AppSpace.xxs),
        Text(
          limitLine,
          key: ValueKey('homeTimeLimit-$childId'),
          style: text.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
        ),
      ];
    } else {
      final bool finiteLimit = summary.limitAvailable &&
          summary.effectiveLimitMinutes > 0 &&
          summary.effectiveLimitMinutes < kNoLimitMinutes;
      final bool showBar = finiteLimit;
      final String firstText;
      final String? secondText;
      final String spokenPrefix;

      if (!summary.limitAvailable) {
        firstText = recordedOnly;
        secondText = limitUnavailable;
        spokenPrefix = '$recordedOnly${l10n.listSeparator}$limitUnavailable';
      } else if (summary.effectiveLimitMinutes >= kNoLimitMinutes) {
        if (stackVertically) {
          firstText = recordedOnly;
          secondText = noLimitToday;
        } else {
          firstText = l10n.homeRecordedNoLimit(usedStr);
          secondText = null;
        }
        spokenPrefix = '$recordedOnly${l10n.listSeparator}$noLimitToday';
      } else if (summary.effectiveLimitMinutes <= 0) {
        firstText = recordedOnly;
        secondText = noDailyLimitSet;
        spokenPrefix = '$recordedOnly${l10n.listSeparator}$noDailyLimitSet';
      } else {
        if (stackVertically) {
          firstText = recordedOnly;
          secondText = limitOnly;
        } else {
          firstText = l10n.homeRecordedOfLimit(usedStr, limitStr);
          secondText = null;
        }
        spokenPrefix = '$recordedOnly${l10n.listSeparator}$limitOnly';
      }

      children = [
        Text(
          firstText,
          key: ValueKey('homeTimeRecorded-$childId'),
          style: text.titleSmall,
        ),
        if (secondText != null) ...[
          const SizedBox(height: AppSpace.xxs),
          Text(
            secondText,
            key: ValueKey('homeTimeLimit-$childId'),
            style: text.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
          ),
        ],
        if (showBar) ...[
          const SizedBox(height: AppSpace.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.xs),
            child: ExcludeSemantics(
              child: LinearProgressIndicator(
                key: ValueKey('homeTimeProgress-$childId'),
                value: summary.progress,
                minHeight: 8,
                color: tokens.onSurfaceVariant,
                backgroundColor: tokens.border,
              ),
            ),
          ),
        ],
        const SizedBox(height: AppSpace.xs),
        Text(
          caveat,
          key: ValueKey('homeTimeCaveat-$childId'),
          style: text.labelSmall?.copyWith(color: tokens.onSurfaceVariant),
        ),
      ];
      spoken = '$spokenPrefix. $caveat';
    }

    // #442: a total that misses a phone says which one.
    final missing = summary.appInfoOff
        ? const <String>[]
        : [
            for (final d in devices)
              if (d.appInfoOff)
                devices.length > 1 && d.effectiveName.trim().isNotEmpty
                    ? '${isolateDeviceLabel(d.effectiveName.trim())} · ${l10n.appInfoOffTitle}'
                    : l10n.appInfoOffTitle,
          ];

    return Semantics(
      container: true,
      // Each part is read as its own sentence, so a phone's name doesn't run on from the limit.
      label: [
        for (final part in [spoken, ...missing]) RegExp(r'[.۔]$').hasMatch(part) ? part : '$part.',
      ].join(' '),
      excludeSemantics: true,
      child: Column(
        key: ValueKey('homeTimeBlock-$childId'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...children,
          for (final (i, line) in missing.indexed) ...[
            const SizedBox(height: AppSpace.xs),
            Text(
              line,
              key: ValueKey('homeTimeMissingPhone-$childId-$i'),
              style: text.bodySmall?.copyWith(color: tokens.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }
}

/// #1089: whether [device] can run the control behind [feature] (`lock_screen`, `pause_internet`).
///
/// Android always can. A Windows PC or a Mac can when its own report says `ready` or `degraded` (#627). An iPhone can only once its own capability report says `ready`: the server keeps
/// answering `not_supported` from its table until the iOS build really shields (Screen Time), so the
/// buttons stay "Not yet available on iPhone" until then and never send a command the phone would refuse.
/// The legacy dashboard uses the same capability rule for retries.
bool deviceRunsControl(Device device, String feature) {
  final state = device.setup?.feature(feature);
  if (_isComputer(device)) return state == 'ready' || state == 'degraded';
  return device.platform.toLowerCase() != 'ios' || state == 'ready';
}

bool _isComputer(Device device) => const {'windows', 'macos'}.contains(device.platform.toLowerCase());

/// The commands that still say something about a device's lock. A phone opened with the parent PIN is open, whatever
/// was confirmed before, until it reports that it locked again (#2248).
List<DeviceCommand> commandsSincePin(Device device, List<DeviceCommand> history) {
  final opening = device.pinOpening, opened = opening?.openedAt;
  if (opened == null || opening!.lockedAgainAt != null) return history;
  return [for (final c in history) if (c.createdAt?.isAfter(opened) ?? false) c];
}

/// What the newest lock or unlock of one device amounts to for Home's button: a lock that is confirmed or on
/// its way, one that failed or expired, or nothing to undo.
enum StandingLock { none, locked, refused }

StandingLock standingLock(List<DeviceCommand> history) {
  DeviceCommand? newest;
  for (final c in history) {
    if (c.type != 'lock' && c.type != 'unlock') continue;
    // An unlock that never worked leaves the lock before it in place.
    if (c.type == 'unlock' && (c.status == 'failed' || c.status == 'expired')) continue;
    final created = c.createdAt, latest = newest?.createdAt;
    if (newest == null || (created != null && (latest == null || created.isAfter(latest)))) newest = c;
  }
  return switch ((newest?.type, newest?.status)) {
    ('lock', 'pending' || 'delivered' || 'acked') => StandingLock.locked,
    ('lock', _) => StandingLock.refused,
    _ => StandingLock.none,
  };
}

class _ChildActionGroup extends StatelessWidget {
  final String childId;
  final bool iosOnly;
  final bool showBonusNotice;
  final bool iosLockReady;
  final bool iosInternetReady;
  final bool hasDevices;
  final bool bonusBusy;
  final bool internetBusy;
  final bool internetPaused;
  final bool lockBusy;
  final bool isLocked;
  final bool showLock;
  final bool showInternet;
  final VoidCallback onPlus15;
  final VoidCallback onPlus30;
  final VoidCallback onPlus60;
  final VoidCallback onPlus120;

  /// #1577: the fifth extra, "Rest of today", is full width under the four duration buttons and is
  /// hidden when today already has no limit — the grant would change nothing a parent can see.
  final bool showRestOfToday;
  final VoidCallback onRestOfToday;
  final VoidCallback onToggleInternet;
  final VoidCallback onToggleLock;
  final VoidCallback onIosNotYetTap;

  const _ChildActionGroup({
    required this.childId,
    required this.iosOnly,
    required this.showBonusNotice,
    this.iosLockReady = false,
    this.iosInternetReady = false,
    required this.hasDevices,
    required this.bonusBusy,
    required this.internetBusy,
    required this.internetPaused,
    required this.lockBusy,
    required this.isLocked,
    this.showLock = true,
    this.showInternet = true,
    required this.onPlus15,
    required this.onPlus30,
    required this.onPlus60,
    required this.onPlus120,
    required this.showRestOfToday,
    required this.onRestOfToday,
    required this.onToggleInternet,
    required this.onToggleLock,
    required this.onIosNotYetTap,
  });

  Widget _actionButton(
    BuildContext context, {
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback? onPressed,
    bool highlighted = false,
    bool iosReady = false,
  }) {
    final l10n = context.l10n;
    if (iosOnly && !iosReady) {
      final faded =
          Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45);
      return Semantics(
        button: true,
        label: '$label, ${l10n.homeNotYetOnIphone}',
        onTap: onIosNotYetTap,
        excludeSemantics: true,
        child: OutlinedButton.icon(
          key: key,
          onPressed: onIosNotYetTap,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(kMinInteractiveDimension, 48),
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: AppSpace.sm,
              vertical: AppSpace.xs,
            ),
            foregroundColor: faded,
            side: BorderSide(color: context.tokens.border),
            alignment: AlignmentDirectional.centerStart,
          ),
          icon: Icon(icon, size: 18, color: faded),
          label: Text(label, softWrap: true),
        ),
      );
    }

    if (highlighted) {
      return FilledButton.icon(
        key: key,
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          minimumSize: const Size(kMinInteractiveDimension, 48),
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: AppSpace.sm,
            vertical: AppSpace.xs,
          ),
          alignment: AlignmentDirectional.centerStart,
        ),
        icon: Icon(icon, size: 18),
        label: Text(label, softWrap: true),
      );
    }

    return FilledButton.tonalIcon(
      key: key,
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        minimumSize: const Size(kMinInteractiveDimension, 48),
        padding: const EdgeInsetsDirectional.symmetric(
          horizontal: AppSpace.sm,
          vertical: AppSpace.xs,
        ),
        alignment: AlignmentDirectional.centerStart,
      ),
      icon: Icon(icon, size: 18),
      label: Text(label, softWrap: true),
    );
  }

  Widget _extraButton(
    BuildContext context, {
    required Key key,
    required String label,
    required VoidCallback? onPressed,
  }) {
    if (showBonusNotice) {
      return _actionButton(
        context,
        key: key,
        icon: Icons.more_time,
        label: label,
        onPressed: onPressed,
      );
    }
    return FilledButton.tonal(
        key: key,
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          minimumSize: const Size(kMinInteractiveDimension, 48),
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xs,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.more_time, size: 18),
            Text(label, textAlign: TextAlign.center),
          ],
        ),
      );
  }

  Widget _restOfTodayButton(BuildContext context) {
    final l10n = context.l10n;
    final onPressed = bonusBusy ? null : onRestOfToday;
    final button = _extraButton(
      context,
      key: ValueKey('homeActionRestOfToday-$childId'),
      label: l10n.homeBonusRestOfToday,
      onPressed: onPressed,
    );
    // The iPhone-only placeholder already supplies its availability notice
    // and tap action. Keep that same experience for screen-reader users.
    if (showBonusNotice) return button;

    // #1577. The short caption needs the full label, bedtime hint and
    // matching enabled state when replacing the inner button semantics.
    return Semantics(
      // A disabled action must not merge into the tappable child card.
      container: true,
      button: true,
      enabled: onPressed != null,
      label: l10n.stRestOfTodayLabel,
      hint: l10n.stRestOfTodayHint,
      onTap: onPressed,
      excludeSemantics: true,
      child: button,
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = MediaQuery.textScalerOf(context).scale(1.0);
    final buttons = <Widget>[
      _extraButton(
        context,
        key: ValueKey('homeActionPlus15-$childId'),
        label: l10n.homeBonusPlus15,
        onPressed: bonusBusy ? null : onPlus15,
      ),
      _extraButton(
        context,
        key: ValueKey('homeActionPlus30-$childId'),
        label: l10n.homeBonusPlus30,
        onPressed: bonusBusy ? null : onPlus30,
      ),
      // #1577 (Karim 6 Dec): bigger extras. The label reuses the approved duration words, so the
      // button needs no new string; "+" is the same prefix the 15/30 buttons already carry.
      _extraButton(
        context,
        key: ValueKey('homeActionPlus60-$childId'),
        label: l10n.homeBonusPlus1h,
        onPressed: bonusBusy ? null : onPlus60,
      ),
      _extraButton(
        context,
        key: ValueKey('homeActionPlus120-$childId'),
        label: l10n.homeBonusPlus2h,
        onPressed: bonusBusy ? null : onPlus120,
      ),
      if (showInternet) _actionButton(
        context,
        key: ValueKey('homeActionPauseInternet-$childId'),
        icon: internetPaused ? Icons.wifi : Icons.wifi_off,
        label: internetPaused
            ? l10n.homeResumeInternet
            : l10n.homePauseInternet,
        onPressed: internetBusy ? null : onToggleInternet,
        highlighted: internetPaused,
        iosReady: iosInternetReady,
      ),
      if (showLock) _actionButton(
        context,
        key: ValueKey('homeActionLock-$childId'),
        icon: isLocked ? Icons.lock_open : Icons.lock_outline,
        label: isLocked
            ? l10n.homeUnlockAllDevices
            : l10n.homeLockAllDevices,
        onPressed: (!hasDevices || lockBusy) ? null : onToggleLock,
        highlighted: isLocked,
        iosReady: iosLockReady,
      ),
    ];

    return LayoutBuilder(
      key: ValueKey('homeActionGroup-$childId'),
      builder: (context, constraints) {
        final singleColumn = constraints.maxWidth < 290 || scale > 1.35;
        // UI/UX (7 Dec): the four time extras share one row, then the remaining actions pair up.
        // A single column would orphan the fifth tile, so the extras go 2x2 first in that mode.
        Widget pairRow(List<Widget> rowButtons) => IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var j = 0; j < rowButtons.length; j++) ...[
                    if (j > 0) const SizedBox(width: AppSpace.xs),
                    Expanded(child: rowButtons[j]),
                  ],
                ],
              ),
            );

        final extras = buttons.take(4).toList();
        final rest = buttons.skip(4).toList();
        return Column(
          children: [
            if (singleColumn) ...[
              pairRow(extras.sublist(0, 2)),
              const SizedBox(height: AppSpace.xs),
              pairRow(extras.sublist(2, 4)),
            ] else
              pairRow(extras),
            if (showRestOfToday) ...[
              const SizedBox(height: AppSpace.xs),
              // #1577 / UI/UX: full width under the four duration extras, same hold-and-Undo flow.
              SizedBox(
                width: double.infinity,
                child: _restOfTodayButton(context),
              ),
            ],
            if (rest.isNotEmpty) const SizedBox(height: AppSpace.xs),
            if (singleColumn)
              for (var i = 0; i < rest.length; i++) ...[
                if (i > 0) const SizedBox(height: AppSpace.xs),
                rest[i],
              ]
            else if (rest.length >= 2)
              pairRow(rest)
            else if (rest.isNotEmpty)
              SizedBox(width: double.infinity, child: rest.first),
          ],
        );
      },
    );
  }
}

class _HomeSettingsTab extends ConsumerWidget {
  final Future<void> Function() onSignOut;

  const _HomeSettingsTab({required this.onSignOut});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    // U103 (#650, UI/UX 7219547601): when P-22 is on, render P-22's grouped Settings body
    // directly inside the P-07 Settings tab (no "Settings -> Settings" extra tap) while keeping
    // "Privacy and data" (`homeSettingsPrivacy`) and Sign out reachable.
    if (ref.watch(p22SettingsEnabledProvider)) {
      return SettingsP22Body(
        key: const ValueKey('homeSettingsP22Body'),
        onSignOut: onSignOut,
        includePrivacyRow: true,
      );
    }
    final items = <(Key, IconData, String, VoidCallback)>[
      if (ref.watch(planEnabledProvider))
        (
          const ValueKey('homeSettingsPlan'),
          Icons.workspace_premium_outlined,
          l10n.planTitle,
          () => context.push('/settings/plan'),
        ),
      (
        const ValueKey('homeSettingsPermissions'),
        Icons.fact_check_outlined,
        l10n.familyPermissions,
        () => context.push('/settings/permissions'),
      ),
      (
        const ValueKey('homeSettingsAppearance'),
        Icons.palette_outlined,
        l10n.appearanceMenu,
        () => context.push('/settings/appearance'),
      ),
      (
        const ValueKey('homeSettingsDigests'),
        Icons.mail_outline,
        l10n.digestPreferencesMenu,
        () => context.push('/settings/digests'),
      ),
      (
        const ValueKey('homeSettingsMfa'),
        Icons.security_outlined,
        l10n.mfaMenu,
        () => context.push('/settings/mfa'),
      ),
      (
        const ValueKey('homeSettingsDeleteAccount'),
        Icons.delete_outline,
        l10n.deleteAccountTitle,
        () => context.push('/settings/delete-account'),
      ),
      (
        const ValueKey('homeSettingsPrivacy'),
        Icons.privacy_tip_outlined,
        l10n.privacyMenu,
        () => context.push('/settings/privacy'),
      ),
      (
        const ValueKey('homeSettingsSignOut'),
        Icons.logout,
        l10n.signOutTooltip,
        onSignOut,
      ),
    ];

    return ListView.separated(
      key: const ValueKey('homeSettingsList'),
      padding: const EdgeInsetsDirectional.all(AppSpace.lg),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: AppSpace.sm),
      itemBuilder: (context, index) {
        final (key, icon, label, onTap) = items[index];
        return Card(
          margin: EdgeInsets.zero,
          child: ListTile(
            key: key,
            minVerticalPadding: AppSpace.md,
            leading: Icon(icon),
            title: Text(label),
            trailing: const Icon(Icons.chevron_right),
            onTap: onTap,
          ),
        );
      },
    );
  }
}

class _P07BottomNavigationBar extends StatelessWidget {
  final int currentIndex;
  final int alertsBadgeCount;
  final ValueChanged<int> onTap;

  const _P07BottomNavigationBar({
    required this.currentIndex,
    required this.alertsBadgeCount,
    required this.onTap,
  });

  Widget _tabItem(
    BuildContext context, {
    required Key key,
    required int index,
    required IconData icon,
    required IconData selectedIcon,
    required String label,
    int badgeCount = 0,
  }) {
    final tokens = context.tokens;
    final selected = currentIndex == index;
    final fg = selected ? tokens.onPrimaryContainer : tokens.onSurfaceVariant;
    final bg = selected ? tokens.primaryContainer : Colors.transparent;

    Widget iconWidget = Icon(selected ? selectedIcon : icon, size: 22, color: fg);
    if (badgeCount > 0) {
      // U86 (#650, UI/UX 7214846306): clamp the badge's text scale so the count
      // pill never obscures the bell icon at 200% text while keeping Material's
      // default top-end offset.
      iconWidget = MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.3,
        child: Badge(
          key: const ValueKey('p07AlertsBadge'),
          isLabelVisible: true,
          largeSize: 16,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          textStyle: Theme.of(context).textTheme.labelSmall?.copyWith(fontSize: 10, fontWeight: FontWeight.w700),
          label: Text(ltrIsolate('$badgeCount')),
          child: iconWidget,
        ),
      );
    }

    final isCompact = MediaQuery.sizeOf(context).width < 340 ||
        MediaQuery.textScalerOf(context).scale(1.0) > 1.35;

    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        onTap: () => onTap(index),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
          child: Container(
            padding: EdgeInsetsDirectional.symmetric(
              horizontal: isCompact ? 2 : AppSpace.xs,
              vertical: AppSpace.xs,
            ),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                iconWidget,
                const SizedBox(height: 2),
                MediaQuery(
                  data: MediaQuery.of(context).copyWith(
                    textScaler: MediaQuery.textScalerOf(context)
                        .clamp(maxScaleFactor: 1.25),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      label,
                      maxLines: 1,
                      softWrap: false,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: fg,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w400,
                          ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;

    final tabs = <Widget>[
      _tabItem(
        context,
        key: const ValueKey('p07Tab-home'),
        index: 0,
        icon: Icons.home_outlined,
        selectedIcon: Icons.home,
        label: l10n.homeTabHome,
      ),
      _tabItem(
        context,
        key: const ValueKey('p07Tab-alerts'),
        index: 1,
        icon: Icons.notifications_outlined,
        selectedIcon: Icons.notifications,
        label: l10n.tabAlerts,
        badgeCount: alertsBadgeCount,
      ),
      _tabItem(
        context,
        key: const ValueKey('p07Tab-family'),
        index: 2,
        icon: Icons.people_outline,
        selectedIcon: Icons.people,
        label: l10n.homeTabFamily,
      ),
      _tabItem(
        context,
        key: const ValueKey('p07Tab-settings'),
        index: 3,
        icon: Icons.settings_outlined,
        selectedIcon: Icons.settings,
        label: l10n.homeTabSettings,
      ),
    ];

    return Material(
      key: const ValueKey('p07BottomNav'),
      color: tokens.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: tokens.border)),
          ),
          padding: const EdgeInsetsDirectional.symmetric(
            horizontal: AppSpace.xs,
            vertical: AppSpace.xs,
          ),
          // U86 (#650): always keep the bottom navigation bar on one compact row,
          // including at 320 px width and 200% text scale.
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < tabs.length; i++) ...[
                  if (i > 0) const SizedBox(width: AppSpace.xxs),
                  Expanded(child: tabs[i]),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
