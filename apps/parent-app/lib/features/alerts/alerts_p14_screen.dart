import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../api/permission_errors.dart';
import '../../core/digits.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/alerts_bulk_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../push/app_read_alerts.dart';
import '../../theme/app_tokens.dart';
import '../../widgets/time_entry.dart';
import '../../widgets/english_text.dart';
import '../../widgets/error_retry_view.dart';
import '../children/child_detail_screen.dart' show AlertTile, visibleBlockedSiteForTile;
import '../settings/notification_levels_screen.dart' show NotificationLevelsScreen;
import '../social/social_screen.dart' show socialAppLabel;
import 'alert_detail_screen.dart';
import 'alerts_overflow_menu.dart';
import 'alerts_screen.dart' show AlertsScreen, mergeAlertsInPlace;
import 'app_alert_presentation.dart';
import 'blocked_attempt_text.dart';
import 'late_crossing_text.dart';
import 'suggestive_site_action.dart';

/// Feature flag for P-14 Alerts list (#1231).
/// Enable at build time via `--dart-define=OSRA_UX_P14=true` or
/// `--dart-define=OSRA_UX_FINAL=true`, or override [p14AlertsEnabledProvider]
/// in tests.
const bool kP14AlertsDefault = bool.fromEnvironment(
  'OSRA_UX_P14',
  defaultValue: bool.fromEnvironment('OSRA_UX_FINAL', defaultValue: false),
);

final p14AlertsEnabledProvider = Provider<bool>((_) => kP14AlertsDefault);

/// Three parent-facing levels mapped 1:1 from server severity (gap check G9).
enum P14AlertLevel { urgent, checkSoon, info }

/// Maps server severity (`critical | warning | info`) 1:1 to P-14 levels (G9).
P14AlertLevel p14LevelForSeverity(String severity) {
  return switch (severity.toLowerCase()) {
    'critical' => P14AlertLevel.urgent,
    'warning' => P14AlertLevel.checkSoon,
    _ => P14AlertLevel.info,
  };
}

/// A request the parent decides, told by `requestType` / request category rather than severity (G9).
///
/// A newly installed app is none (#2544): the phone holds nothing back, whatever its category is called.
bool isP14RequestAlert(Alert alert) => isParentDecisionAlert(alert);

/// Whether an alert still waits for the parent (G9 + UI/UX Bureau #1179):
/// - Unacknowledged Urgent (`critical`) and Check soon (`warning`) alerts.
/// - Pending requests (even though their server severity is `info`).
/// - Plain `info` alerts (including ordinary blocked-app / blocked-site attempts) never do.
bool p14NeedsParent(Alert alert) {
  if (isP14RequestAlert(alert)) return isPendingParentRequest(alert);
  return !alert.acknowledged && p14LevelForSeverity(alert.severity) != P14AlertLevel.info;
}

/// Splits the feed into what waits for the parent and the rest. An alert the parent marked read leaves
/// the first group (an open SOS never does); a request leaves it only when it is decided.
///
/// The first group is ordered by what matters most: urgent, then requests, then check soon. Inside each,
/// and in the rest, the server's own order stays.
@visibleForTesting
({List<Alert> needsYou, List<Alert> rest}) splitP14Alerts(Iterable<Alert> alerts, AlertsBulkState marks) {
  final urgent = <Alert>[], requests = <Alert>[], checkSoon = <Alert>[], rest = <Alert>[];
  for (final alert in sortP14Alerts(alerts)) {
    final isRequest = isP14RequestAlert(alert);
    if (!p14NeedsParent(alert) || (!isRequest && marks.isCleared(alert))) {
      rest.add(alert);
    } else if (isRequest) {
      requests.add(alert);
    } else if (p14LevelForSeverity(alert.severity) == P14AlertLevel.urgent) {
      urgent.add(alert);
    } else {
      checkSoon.add(alert);
    }
  }
  return (needsYou: [...urgent, ...requests, ...checkSoon], rest: rest);
}

/// Sorts alerts descending by [Alert.effectiveTimestamp] (`lastActivityAt` ->
/// `latestAt` -> `lastAt` -> `updatedAt` -> `createdAt`) with `id` descending
/// tie-breaker so grouped rows updated in place stay in exact server order (#1139 / #1222 / #1349).
@visibleForTesting
List<Alert> sortP14Alerts(Iterable<Alert> alerts) {
  final sorted = alerts.toList();
  sorted.sort((a, b) {
    final ta = a.effectiveTimestamp;
    final tb = b.effectiveTimestamp;
    if (ta == null && tb == null) return b.id.compareTo(a.id);
    if (ta == null) return 1;
    if (tb == null) return -1;
    final byTime = tb.compareTo(ta);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  });
  return sorted;
}

/// Effective repeat count for a grouped alert row (#1139 / #1222).
int p14GroupCount(Alert alert) =>
    alert.isSocialAlert ? alert.socialMessageCount : alert.attemptCount;

/// Formats a P-14 Alerts list day header (U92, #650):
/// - Local today -> [AppLocalizations.p14DayToday] ("Today" / "اليوم")
/// - Local yesterday -> [AppLocalizations.p14DayYesterday] ("Yesterday" / "أمس")
/// - Same year -> `DateFormat.MMMEd` (no year)
/// - Different year -> `DateFormat.yMMMEd` (with year)
/// Always wrapped with `firstStrongIsolate(normalizeDigits(...))` so digits are
/// Western `0-9` and Arabic RTL day/month order is preserved (never `ltrIsolate`).
@visibleForTesting
String formatP14DayHeader(
  DateTime day, {
  required AppLocalizations l10n,
  required String localeName,
  DateTime? now,
}) {
  final refLocal = (now ?? DateTime.now()).toLocal();
  final today = DateTime(refLocal.year, refLocal.month, refLocal.day);
  final yesterday = DateTime(refLocal.year, refLocal.month, refLocal.day - 1);
  final target = DateTime(day.year, day.month, day.day);

  if (target == today) return l10n.p14DayToday;
  if (target == yesterday) return l10n.p14DayYesterday;

  final isArabic = localeName.toLowerCase().startsWith('ar');
  final resolvedLocale = DateFormat.localeExists(localeName)
      ? localeName
      : (isArabic ? 'ar' : 'en');
  final formatted = target.year == today.year
      ? DateFormat.MMMEd(resolvedLocale).format(target)
      : DateFormat.yMMMEd(resolvedLocale).format(target);
  return firstStrongIsolate(normalizeDigits(formatted));
}

/// Routes `/alerts` to [AlertsP14Screen] when `OSRA_UX_P14` is enabled, or
/// falls back to the legacy [AlertsScreen] when switched off.
class AlertsRouteEntry extends ConsumerWidget {
  const AlertsRouteEntry({
    super.key,
    this.initialChildId,
  });

  final String? initialChildId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(p14AlertsEnabledProvider)) {
      return AlertsP14Screen(initialChildId: initialChildId);
    }
    return const AlertsScreen();
  }
}

/// P-14 Alerts list (#1231):
/// - One list. "Needs you" comes first with a count: urgent alerts, then requests with their buttons,
///   then check soon. Everything else follows as smaller rows, grouped by local day.
/// - Child filter chips (A25).
/// - Grouped rows show count + latest time and sort by `latestAt` (#1139/#1222).
/// - Pull-to-refresh (#1214) and live refresh on `/v1/ws` updates.
/// - Opening an alert opens P-15 (`AlertDetailScreen`) without marking it
///   reviewed; no swipe-to-dismiss.
/// - The Alerts menu offers **Mark all as read** for the current child scope.
///   Undo restores the local marks without sending an acknowledgement.
class AlertsP14Screen extends ConsumerStatefulWidget {
  const AlertsP14Screen({
    super.key,
    this.initialChildId,
    @visibleForTesting this.nowProvider,
    @visibleForTesting this.liveRefreshInterval = const Duration(seconds: 30),
  });

  final String? initialChildId;
  final DateTime Function()? nowProvider;
  final Duration liveRefreshInterval;

  @override
  ConsumerState<AlertsP14Screen> createState() => _AlertsP14ScreenState();
}

class _AlertsP14ScreenState extends ConsumerState<AlertsP14Screen> {
  final List<Alert> _items = [];

  /// Unreviewed alerts the server reported beyond the loaded pages, so an old one still shows under
  /// "Needs you". Kept apart from [_items], whose length drives paging.
  List<Alert> _older = const [];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  bool _liveRefreshing = false;
  Timer? _liveRefreshTimer;
  String? _error;
  ReadPermissionRequired? _refused;

  String? _selectedChildId;

  @override
  void initState() {
    super.initState();
    _selectedChildId =
        (widget.initialChildId != null && widget.initialChildId!.trim().isNotEmpty)
            ? widget.initialChildId!.trim()
            : null;
    _loadMore();
    if (widget.liveRefreshInterval > Duration.zero) {
      _liveRefreshTimer = Timer.periodic(
        widget.liveRefreshInterval,
        (_) => _refreshLivePage(),
      );
    }
  }

  @override
  void dispose() {
    _liveRefreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshLivePage() async {
    if (!mounted || _loading || _liveRefreshing || _refused != null) return;
    _liveRefreshing = true;
    try {
      final res = await ref
          .read(apiClientProvider)
          .raw
          .get('/v1/alerts', queryParameters: {'page': 1, 'limit': 20});
      if (!mounted) return;
      final pageData = AlertsPage.fromJson(res.data);
      if (ModalRoute.of(context)?.isCurrent ?? true) noteAlertsSeen(pageData.items);
      setState(() {
        final merged = sortP14Alerts(mergeAlertsInPlace(_items, pageData.items));
        _items
          ..clear()
          ..addAll(merged);
        if (_page == 0) _page = 1;
        _hasMore = pageData.items.isNotEmpty && _items.length < pageData.total;
      });
    } on DioException {
      // Transient background refresh failure keeps the visible feed intact.
    } finally {
      _liveRefreshing = false;
    }
  }

  Future<void> _loadMore() async {
    if (_loading || !_hasMore) return;
    setState(() {
      _loading = true;
      _error = null;
      _refused = null;
    });
    try {
      final res = await ref
          .read(apiClientProvider)
          .raw
          .get('/v1/alerts', queryParameters: {'page': _page + 1, 'limit': 20});
      if (!mounted) return;
      final pageData = AlertsPage.fromJson(res.data);
      final isFirstPage = _page == 0;
      setState(() {
        _page++;
        final merged = sortP14Alerts(mergeAlertsInPlace(_items, pageData.items));
        _items
          ..clear()
          ..addAll(merged);
        _hasMore = pageData.items.isNotEmpty && _items.length < pageData.total;
      });
      if (isFirstPage) {
        final summary = ref.read(unacknowledgedAlertsProvider).valueOrNull;
        ref.read(alertsSeenProvider.notifier).markFeedViewed(
              pageData.items,
              feedTotal: pageData.total,
              unackedTotalSnapshot: summary?.total,
              unackedItemsSnapshot: summary?.items,
            );
      } else if (mounted && (ModalRoute.of(context)?.isCurrent ?? true)) {
        // markFeedViewed does this for the first page.
        noteAlertsSeen(pageData.items);
      }
    } on DioException catch (e) {
      if (!mounted) return;
      final refused = ReadPermissionRequired.from(e);
      setState(() {
        _refused = refused;
        _error = refused == null
            ? friendlyErrorText(
                context.l10n,
                e,
                () => context.l10n.alertsLoadFailed,
              )
            : null;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _refresh() async {
    setState(() {
      _items.clear();
      _page = 0;
      _hasMore = true;
      _error = null;
      _refused = null;
    });
    ref.invalidate(unacknowledgedAlertsProvider);
    await _loadMore();
  }

  void _openDetail(Alert alert) {
    // Opening an alert opens P-15 without marking it reviewed/acknowledged.
    if (alert.isSocialAlert) {
      ref.read(alertsSeenProvider.notifier).markAlertOpened(alert);
    }
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.push('/alerts/${Uri.encodeComponent(alert.id)}', extra: alert);
    } else {
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => AlertDetailScreen(
            alertId: alert.id,
            initialAlert: alert,
            nowProvider: widget.nowProvider,
          ),
        ),
      );
    }
  }

  void _requestResolved(Alert alert, String resolution, DateTime at) {
    final updated = alert.copyWith(
      acknowledged: true,
      updatedAt: at,
      metadata: {
        ...alert.metadata,
        'resolution': resolution,
        'resolvedAt': at.toUtc().toIso8601String(),
      },
    );
    _mergeRequestResolution(updated);
  }

  void _mergeRequestResolution(Alert updated) {
    if (!_items.any((a) => a.id == updated.id)) {
      setState(() => _older = mergeAlertsInPlace(_older, [updated]));
      return;
    }
    final merged = sortP14Alerts(mergeAlertsInPlace(_items, [updated]));
    setState(() {
      _items
        ..clear()
        ..addAll(merged);
    });
  }

  /// "Mark all as read" (epic #1305): [targets] stop counting on the bell and lose the unreviewed
  /// marker; every row stays in the feed. The mark lives on this device — see
  /// `alerts_bulk_provider.dart` for why it is not `POST /v1/alerts/:id/ack`.
  void _markAllRead(List<Alert> targets) {
    final notifier = ref.read(alertsBulkProvider.notifier);
    notifier.markRead(targets);
    final ids = [for (final alert in targets) alert.id];
    showAlertsMenuSnackBar(
      context,
      message: context.l10n.alertsMarkedRead(targets.length),
      onUndo: () => notifier.restoreRead(ids),
    );
  }

  String _dayLabel(BuildContext context, String key) {
    if (key == 'Unknown') return context.l10n.unknown;
    final d = DateTime.tryParse(key);
    if (d == null) return key;
    return formatP14DayHeader(
      d,
      l10n: context.l10n,
      localeName: context.localeName,
      now: widget.nowProvider?.call(),
    );
  }

  String _levelLabel(AppLocalizations l10n, P14AlertLevel level) {
    return switch (level) {
      P14AlertLevel.urgent => l10n.p14LevelUrgent,
      P14AlertLevel.checkSoon => l10n.p14LevelCheckSoon,
      P14AlertLevel.info => l10n.p14LevelInfo,
    };
  }

  Color _levelColor(BuildContext context, P14AlertLevel level) {
    final tokens = context.tokens;
    return switch (level) {
      P14AlertLevel.urgent => tokens.danger,
      P14AlertLevel.checkSoon => tokens.warn,
      P14AlertLevel.info => Theme.of(context).colorScheme.primary,
    };
  }

  Widget _row(
    Alert alert,
    Map<String, String> childNames,
    AlertsSeenState seen,
    AlertsBulkState bulk, {
    required bool compact,
  }) {
    if (isP14RequestAlert(alert)) {
      return Padding(
        key: ValueKey('p14-row-${alert.id}'),
        padding: const EdgeInsets.symmetric(horizontal: AppSpace.md),
        child: AlertTile(
          alert: alert,
          onRequestResolved: (resolution, at) => _requestResolved(alert, resolution, at),
          onTimeRequestResolved: _mergeRequestResolution,
          onTap: () => _openDetail(alert),
        ),
      );
    }
    final level = p14LevelForSeverity(alert.severity);
    final ts = alert.effectiveTimestamp;
    final clock = ts == null ? null : phoneClockLabel(context, ts);
    final day = _dayLabel(context, alertLocalDayKey(alert));
    return _P14AlertRowCard(
      key: ValueKey('p14-row-${alert.id}'),
      alert: alert,
      compact: compact,
      levelLabel: _levelLabel(context.l10n, level),
      levelColor: _levelColor(context, level),
      childName: childNames[alert.childId],
      latestClock: clock,
      // Under a day heading the clock is enough; "Needs you" mixes days, so an older alert names its own.
      when: clock == null || compact || day == context.l10n.p14DayToday
          ? clock
          : context.l10n.alertsDayAndTime(day, clock),
      newSinceCount: computeSocialNewSinceCount(alert, seen),
      read: bulk.isRead(alert),
      now: widget.nowProvider?.call(),
      onTap: () => _openDetail(alert),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final seen = ref.watch(alertsSeenProvider);
    final bulk = ref.watch(alertsBulkProvider);
    final family = ref.watch(familyProvider).valueOrNull;
    final children = family?.children ?? const [];
    final childNames = <String, String>{
      for (final c in children) c.id: c.displayName,
    };

    // Realtime /v1/ws updates merge in place and re-sort by effectiveTimestamp.
    ref.listen<AsyncValue<AlertsPage>>(alertsProvider(const AlertFilter()),
        (_, next) {
      if (next is! AsyncData<AlertsPage> || !mounted) return;
      final merged = sortP14Alerts(mergeAlertsInPlace(_items, next.value.items));
      setState(() {
        _items
          ..clear()
          ..addAll(merged);
      });
    });

    final unreviewed = ref.watch(unacknowledgedAlertsProvider);
    ref.listen<AsyncValue<UnacknowledgedAlertsSummary>>(unacknowledgedAlertsProvider, (_, next) {
      if (next is! AsyncData<UnacknowledgedAlertsSummary> || !mounted) return;
      // What the parent just decided here stays decided until the server's list says so too.
      setState(() => _older = mergeAlertsInPlace(
            [for (final a in _older) if (a.acknowledged) a],
            next.value.items,
          ));
    });

    // The loaded feed, plus older alerts that still wait. An older `info` alert is not added: it would
    // stand in the day list with gaps around it, and "Load more" brings it in its place.
    final loadedIds = {for (final a in _items) a.id};
    final feed = [
      ..._items,
      for (final a in _older)
        if (!loadedIds.contains(a.id) && (a.acknowledged || (p14NeedsParent(a) && !bulk.isCleared(a)))) a,
    ];
    final visible = bulk.visibleAlerts(
      _selectedChildId == null ? feed : feed.where((a) => a.childId == _selectedChildId),
    );
    final (:needsYou, :rest) = splitP14Alerts(visible, bulk);
    // Neither the loaded pages nor the unreviewed list (50 at most) is the whole feed, so the count says
    // "at least" while the server holds more than both.
    final mayHoldMore = _hasMore &&
        (unreviewed.hasError ||
            (unreviewed.valueOrNull != null &&
                unreviewed.requireValue.total > unreviewed.requireValue.items.length));

    // The read action follows the current child filter. Requests are decided, never marked read.
    final markReadTargets = [
      for (final alert in visible)
        if (!isP14RequestAlert(alert) && !alert.acknowledged && !bulk.isRead(alert)) alert,
    ];
    final selectedChildName = _selectedChildId == null
        ? null
        : children
            .where((child) => child.id == _selectedChildId)
            .firstOrNull
            ?.displayName
            .trim();
    final scopedChildName = selectedChildName == null || selectedChildName.isEmpty
        ? null
        : firstStrongIsolate(selectedChildName);

    // Group the rest by local day using effectiveTimestamp (latestAt).
    final groups = <String, List<Alert>>{};
    final dayOrder = <String>[];
    for (final a in rest) {
      final day = alertLocalDayKey(a);
      if (!groups.containsKey(day)) {
        groups[day] = [];
        dayOrder.add(day);
      }
      groups[day]!.add(a);
    }
    dayOrder.sort((a, b) {
      if (a == 'Unknown' && b == 'Unknown') return 0;
      if (a == 'Unknown') return 1;
      if (b == 'Unknown') return -1;
      return b.compareTo(a);
    });

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.alertsTitle),
        actions: [
          AlertsOverflowMenu(
            markAllReadLabel: scopedChildName == null
                ? l10n.alertsMarkAllRead
                : l10n.alertsMarkAllReadFor(scopedChildName),
            canMarkAllRead: markReadTargets.isNotEmpty,
            onMarkAllRead: () => _markAllRead(markReadTargets),
          ),
        ],
      ),
      body: _refused != null && _items.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.xl),
                child: Text(
                  l10n.readPermissionRequired,
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : _error != null && _items.isEmpty
              ? ErrorRetryView(message: _error!, onRetry: _refresh)
              : Column(
                  children: [
                    if (children.isNotEmpty)
                      SizedBox(
                        width: double.infinity,
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpace.lg,
                            vertical: AppSpace.xs,
                          ),
                          child: Row(
                            children: [
                              Padding(
                                padding: const EdgeInsetsDirectional.only(
                                  end: AppSpace.sm,
                                ),
                                child: FilterChip(
                                  key: const ValueKey('p14-child-all'),
                                  label: Text(l10n.p14FilterAll),
                                  selected: _selectedChildId == null,
                                  onSelected: (_) =>
                                      setState(() => _selectedChildId = null),
                                ),
                              ),
                              for (final child in children)
                                Padding(
                                  padding: const EdgeInsetsDirectional.only(
                                    end: AppSpace.sm,
                                  ),
                                  child: FilterChip(
                                    key: ValueKey('p14-child-${child.id}'),
                                    label: Text(
                                      firstStrongIsolate(child.displayName),
                                    ),
                                    selected: _selectedChildId == child.id,
                                    onSelected: (_) => setState(
                                      () => _selectedChildId = child.id,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: _refresh,
                        child: ListView(
                          key: const ValueKey('p14-alerts-list'),
                          physics: const AlwaysScrollableScrollPhysics(),
                          padding: const EdgeInsets.only(bottom: AppSpace.xl),
                          children: [
                            if (_loading && _items.isEmpty)
                              const Padding(
                                padding: EdgeInsets.only(top: 120),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              )
                            else if (visible.isEmpty && !_loading)
                              Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  AppSpace.xl,
                                  120,
                                  AppSpace.xl,
                                  AppSpace.xl,
                                ),
                                child: Center(
                                  child: Text(
                                    l10n.noAlertsYet,
                                    key: const ValueKey('p14-empty-state'),
                                    textAlign: TextAlign.center,
                                    style:
                                        Theme.of(context).textTheme.bodyLarge,
                                  ),
                                ),
                              )
                            else ...[
                              _NeedsYouHeading(
                                count: needsYou.length,
                                atLeast: mayHoldMore,
                              ),
                              for (final alert in needsYou)
                                _row(alert, childNames, seen, bulk, compact: false),
                              for (final day in dayOrder) ...[
                                Padding(
                                  padding: const EdgeInsetsDirectional.fromSTEB(
                                    AppSpace.lg,
                                    AppSpace.md,
                                    AppSpace.lg,
                                    AppSpace.xs,
                                  ),
                                  child: Semantics(
                                    header: true,
                                    child: Text(
                                      _dayLabel(context, day),
                                      style: Theme.of(context).textTheme.titleSmall,
                                    ),
                                  ),
                                ),
                                for (final alert in groups[day]!)
                                  _row(alert, childNames, seen, bulk, compact: true),
                              ],
                            ],
                            if (_loading && _items.isNotEmpty)
                              const Padding(
                                padding: EdgeInsets.all(AppSpace.lg),
                                child: Center(
                                  child: CircularProgressIndicator(),
                                ),
                              ),
                            if (!_loading && _hasMore && _items.isNotEmpty)
                              Center(
                                child: TextButton(
                                  key: const ValueKey('p14-load-more'),
                                  onPressed: _loadMore,
                                  child: Text(l10n.loadMore),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

/// The heading of the first group, with how many alerts and requests wait; or one calm line when none do.
class _NeedsYouHeading extends StatelessWidget {
  const _NeedsYouHeading({required this.count, required this.atLeast});

  final int count;

  /// The server holds more than the app has loaded, so [count] is the least there can be.
  final bool atLeast;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tokens = context.tokens;
    final textTheme = Theme.of(context).textTheme;
    const padding = EdgeInsetsDirectional.fromSTEB(AppSpace.lg, AppSpace.sm, AppSpace.lg, AppSpace.xs);
    if (count == 0) {
      return Padding(
        key: const ValueKey('p14-nothing-needs-you'),
        padding: padding,
        child: Row(
          children: [
            Icon(Icons.check_circle_outline, size: 20, color: tokens.primary),
            const SizedBox(width: AppSpace.sm),
            Expanded(child: Text(l10n.alertsNothingNeedsYou, style: textTheme.bodyMedium)),
          ],
        ),
      );
    }
    final number = normalizeDigits('$count');
    return Padding(
      key: const ValueKey('p14-needs-you'),
      padding: padding,
      child: Semantics(
        header: true,
        child: MergeSemantics(
          child: Wrap(
            spacing: AppSpace.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(l10n.alertsNeedsYou, style: textTheme.titleMedium),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: AppSpace.sm, vertical: 1),
                decoration: BoxDecoration(color: tokens.primary, borderRadius: BorderRadius.circular(999)),
                child: Text(
                  atLeast ? ltrIsolate(l10n.alertsCountAtLeast(number)) : number,
                  key: const ValueKey('p14-needs-you-count'),
                  style: textTheme.labelMedium?.copyWith(color: tokens.onPrimary, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _P14AlertRowCard extends ConsumerWidget {
  const _P14AlertRowCard({
    super.key,
    required this.alert,
    required this.levelLabel,
    required this.levelColor,
    required this.childName,
    required this.latestClock,
    required this.when,
    required this.compact,
    required this.newSinceCount,
    required this.read,
    required this.now,
    required this.onTap,
  });

  final Alert alert;
  final String levelLabel;
  final Color levelColor;
  final String? childName;
  final String? latestClock;

  /// [latestClock], with the day in front where no day heading says it.
  final String? when;

  /// The smaller row used below "Needs you": no card around it, and no chip for the plain Info level.
  final bool compact;
  final int newSinceCount;

  /// Marked read from the Alerts ⋮ menu (epic #1305). Still shown, but no longer "unreviewed".
  final bool read;
  final DateTime? now;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final isAppBlocked = alert.category == 'app_blocked';
    final isChildDeleted = alert.category == 'child_deleted';

    String title;
    if (isAppBlocked) {
      final installed = alertInstalledAppsReport(
        ref.watch(installedAppsByDeviceProvider(alert.childId)).valueOrNull,
        alert.deviceId,
      );
      final identity = resolveAppAlertIdentity(
        alert,
        installed,
        fallbackName: l10n.alertCategoryAppBlocked,
      );
      title = appAlertTitle(
        alert: alert,
        l10n: l10n,
        childName: childName,
        identity: identity,
      );
    } else if (isChildDeleted) {
      title = formatChildDeletedAlertTitle(
        alert,
        l10n,
        isEnglish: context.localeName.startsWith('en'),
      );
    } else if (alert.hasSocialCountSummary) {
      final appKey =
          alert.metadata['app']?.toString().trim().toLowerCase() ?? '';
      final isSecondCopy = alert.metadata['secondCopy'] == true;
      final appLabel = socialAppLabel(appKey, l10n, isSecondCopy);
      title = l10n.socialAlertCountTitleFor(
        alert,
        count: alert.socialMessageCount,
        appLabel: firstStrongIsolate(appLabel),
      );
    } else {
      title = l10n.alertTitleFor(
        alert.category,
        alert.title,
        isEnglish: context.localeName.startsWith('en'),
        tamperType: alert.metadata['type']?.toString(),
        childName: childName ??
            (alert.metadata['bodyParams'] as Map?)?['childName']?.toString(),
        computer: (alert.metadata['bodyParams'] as Map?)?['computer']?.toString(),
      );
    }

    final blockedAttemptLine = blockedAttemptCountLine(context, alert);
    final groupCount = p14GroupCount(alert);
    final isGroupedBlockedSite = alert.category == 'web_threat' &&
        (blockedAttemptLine != null || (groupCount > 1 && latestClock != null));
    // #2519 (UI/UX 8182778483): on a grouped blocked-site card (2+ tries), show the canonical
    // site on its own line under the title above the count line; for 1 try the sentence already
    // carries the name, and withheld/deleted/off names stay hidden via visibleBlockedSiteForTile.
    final blockedSiteLine =
        isGroupedBlockedSite ? visibleBlockedSiteForTile(alert) : null;
    String? subtitle;
    if (blockedAttemptLine != null) {
      subtitle = blockedAttemptLine;
    } else if (groupCount > 1 && latestClock != null) {
      subtitle = l10n.p14GroupedCount(groupCount, latestClock!);
    } else if (isAppBlocked) {
      subtitle = appAlertBody(
        alert: alert,
        l10n: l10n,
        childName: childName,
      );
    } else {
      final body = formatGeneralAlertBody(
        alert,
        l10n: l10n,
        localeName: context.localeName,
        use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
        now: now,
        childName: childName,
        viewerIsOwner:
            ref.watch(familyProvider).valueOrNull?.parent.role == 'owner',
      );
      if (body.isNotEmpty) subtitle = withCrossingTime(context, alert, body, now: now);
    }

    final level = p14LevelForSeverity(alert.severity);
    final unreviewed = !alert.acknowledged &&
        !read &&
        (level == P14AlertLevel.urgent || level == P14AlertLevel.checkSoon);

    final content = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: AppSpace.sm,
                runSpacing: AppSpace.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!compact || level != P14AlertLevel.info)
                    Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.sm,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: switch (level) {
                        P14AlertLevel.urgent => context.tokens.urgentTint,
                        P14AlertLevel.checkSoon => context.tokens.waitingTint,
                        P14AlertLevel.info => levelColor.withValues(alpha: 0.14),
                      },
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (unreviewed) ...[
                          Container(
                            key: ValueKey('p14-unread-dot-${alert.id}'),
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              color: levelColor,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 5),
                        ],
                        Flexible(
                          child: Text(
                            levelLabel,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: levelColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (!isChildDeleted &&
                      childName != null && childName!.trim().isNotEmpty)
                    Text(
                      firstStrongIsolate(childName!.trim()),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  if (when != null)
                    Text(
                      when!,
                      key: ValueKey('p14-time-${alert.id}'),
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  if (newSinceCount > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        l10n.socialAlertNewSince(newSinceCount),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onPrimaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: AppSpace.xs),
              Text(
                title,
                style: compact
                    ? theme.textTheme.bodyLarge
                    : theme.textTheme.titleSmall?.copyWith(
                        fontWeight: unreviewed ? FontWeight.w700 : FontWeight.w600,
                      ),
              ),
              if (blockedSiteLine != null) ...[
                const SizedBox(height: 2),
                Text(
                  blockedSiteLine,
                  key: ValueKey('p14-blocked-site-${alert.id}'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
              if (subtitle != null && subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                if (isAlertTextOnlyInEnglish(alert, subtitle, context.localeName))
                  EnglishText(
                    subtitle,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  )
                else
                  Text(
                    subtitle,
                    // Same rule as AlertTile: only the ring line keeps its two-line limit.
                    maxLines: alert.category == 'ring' ? 2 : null,
                    overflow: alert.category == 'ring' ? TextOverflow.ellipsis : null,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
              if (suggestiveSiteDomain(alert) != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpace.xs),
                  child: SuggestiveSiteAction(
                    key: ValueKey(alert.id),
                    alert: alert,
                  ),
                ),
            ],
          );

    final tokens = context.tokens;
    final (Color tint, Color ink) = switch (level) {
      P14AlertLevel.urgent => (tokens.urgentTint, tokens.danger),
      P14AlertLevel.checkSoon => (tokens.waitingTint, tokens.warn),
      P14AlertLevel.info => (tokens.primaryContainer, tokens.onPrimaryContainer),
    };
    final icon = Icon(
      isChildDeleted ? Icons.person_remove : NotificationLevelsScreen.iconFor(alert.category),
      key: isChildDeleted ? ValueKey('p14-child-deleted-icon-${alert.id}') : null,
      size: 22,
      color: compact ? tokens.onSurfaceVariant : ink,
    );
    // At large text the words need the width more than the picture does.
    final showIcon = MediaQuery.textScalerOf(context).scale(1) < 1.5;
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showIcon) ...[
          SizedBox(
            width: 40,
            height: 40,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: compact ? null : tint,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: icon,
            ),
          ),
          const SizedBox(width: AppSpace.md),
        ],
        Expanded(child: content),
      ],
    );

    if (compact) {
      return Semantics(
        button: true,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.sm),
            child: row,
          ),
        ),
      );
    }
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: AppSpace.xs),
      child: Semantics(
        button: true,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: onTap,
          child: Padding(padding: const EdgeInsets.all(AppSpace.md), child: row),
        ),
      ),
    );
  }
}
