import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:url_launcher/url_launcher.dart' show launchUrl, LaunchMode;

import '../../api/permission_errors.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../api/models.dart';
import '../../core/date_formatting.dart';
import '../../core/digits.dart';
import '../../core/session_scope.dart';
import '../../l10n/l10n.dart';
import '../../providers/alerts_bulk_provider.dart';
import '../../providers/auth_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/locale_provider.dart' show isRtlLanguageCode;
import '../../theme/app_tokens.dart';
import '../children/child_detail_screen.dart' show AlertTile;
import '../coach/coach_card_section.dart';
import '../coach/coach_content.dart';
import '../../widgets/english_text.dart';
import '../../widgets/error_retry_view.dart';
import 'after_restore_text.dart';
import 'alert_review.dart';
import 'alert_detail_screen.dart';
import 'alerts_overflow_menu.dart';
import 'app_alert_presentation.dart';
import 'blocked_attempt_text.dart';
import 'late_crossing_text.dart';
import 'sos_alert_actions.dart';
import 'suggestive_site_action.dart';
import '../map/family_map_screen.dart'
    show FamilyMapScreen, MapFocus, mapAvailableProvider;
import '../../push/app_read_alerts.dart';
import '../../push/sos_fix_text.dart';
import '../../push/sos_pressed_text.dart';
import '../social/social_direction.dart';
import '../../core/phone_clock.dart';

/// U45: formats the alert detail dialog timestamp using the #889 time keys
/// (`alertAtTime`, `alertYesterdayAtTime`, `alertOnDateAtTime`), the phone's own
/// 12 or 24-hour clock without seconds, Western `0-9` digits, and isolation. The SOS notification (#2027)
/// and a late notification (osra#2088) use it too, so all say the same time.
String formatAlertDetailTime(
  DateTime createdAt, {
  required AppLocalizations l10n,
  required String localeName,
  required bool use24Hour,
  DateTime? now,
}) =>
    alertTimeByDay(createdAt,
        localeName: localeName,
        use24Hour: use24Hour,
        now: now,
        today: l10n.alertAtTime,
        yesterday: l10n.alertYesterdayAtTime,
        onDate: l10n.alertOnDateAtTime);

/// The clock time, and the date when it was neither today nor yesterday, put into the text for that day.
String alertTimeByDay(
  DateTime createdAt, {
  required String localeName,
  required bool use24Hour,
  required DateTime? now,
  required String Function(String time) today,
  required String Function(String time) yesterday,
  required String Function(String date, String time) onDate,
}) {
  final localTime = createdAt.toLocal();
  final refLocal = (now ?? DateTime.now()).toLocal();
  final localDay = DateTime.utc(localTime.year, localTime.month, localTime.day);
  final refDay = DateTime.utc(refLocal.year, refLocal.month, refLocal.day);
  final dayBefore =
      DateTime.utc(refLocal.year, refLocal.month, refLocal.day - 1);

  final isolatedClock =
      phoneClockText(localTime, localeName: localeName, use24Hour: use24Hour);

  if (localDay == refDay) {
    return today(isolatedClock);
  }
  if (localDay == dayBefore) {
    return yesterday(isolatedClock);
  }
  final isRtl = isRtlLanguageCode(localeName);
  final sameYear = localTime.year == refLocal.year;
  final pattern = isRtl
      ? (sameYear ? 'd MMMM' : 'd MMMM y')
      : (sameYear ? 'd MMM' : 'd MMM y');
  final resolvedLocale = DateFormat.localeExists(localeName)
      ? localeName
      : (isRtl ? 'ar' : 'en');
  final dateLabel = normalizeDigits(
    DateFormat(pattern, resolvedLocale).format(localTime),
  );
  return onDate(dateLabel, isolatedClock);
}

/// #1029: Returns true when [incoming] is a stale aggregate snapshot of [existing]
/// (e.g. an older periodic-refresh response arriving after a newer realtime update).
bool _isStaleSocialAggregate(Alert existing, Alert incoming) {
  if (!existing.isSocialAlert || !incoming.isSocialAlert) return false;
  if (incoming.socialMessageCount < existing.socialMessageCount) return true;
  if (incoming.socialMessageCount == existing.socialMessageCount) {
    final prevTs = existing.effectiveTimestamp;
    final nextTs = incoming.effectiveTimestamp;
    if (prevTs != null && nextTs != null && nextTs.isBefore(prevTs)) {
      return true;
    }
  }
  return false;
}

/// #1029: Upserts [incoming] alerts into [existing] by `id` (never duplicating a card),
/// reconciles social aggregate versions by freshness so out-of-order responses never roll
/// a contact card backwards, and sorts descending by [Alert.effectiveTimestamp] so an alert
/// updated in place during a throttle window moves to the top of the feed.
List<Alert> mergeAlertsInPlace(List<Alert> existing, Iterable<Alert> incoming) {
  final byId = <String, Alert>{
    for (final a in existing) a.id: a,
  };
  for (final a in incoming) {
    final prev = byId[a.id];
    if (prev != null && _isStaleSocialAggregate(prev, a)) continue;
    // A delayed fetch can repeat the identical group before its review.
    // Carry only the review bit. Keep incoming presentation and metadata.
    if (prev != null &&
        prev.acknowledged &&
        !a.acknowledged &&
        a.isSocialAlert &&
        a.category == prev.category &&
        a.childId.isNotEmpty &&
        a.childId == prev.childId &&
        a.deviceId == prev.deviceId &&
        a.attemptCount == prev.attemptCount &&
        a.socialMessageCount == prev.socialMessageCount &&
        a.newestSocialEventId == prev.newestSocialEventId &&
        a.effectiveTimestamp == prev.effectiveTimestamp) {
      byId[a.id] = a.copyWith(acknowledged: true);
      continue;
    }
    if (prev != null &&
        prev.requestedScreenTimeMinutes != null &&
        (prev.acknowledged || prev.timeRequestResolution != null) &&
        (!a.acknowledged ||
            (prev.timeRequestResolution != null &&
                a.timeRequestResolution == null))) {
      continue;
    }
    if (prev != null &&
        isAccessRequestAlert(prev) &&
        (prev.acknowledged || hasParentRequestResolution(prev)) &&
        (!a.acknowledged ||
            (hasParentRequestResolution(prev) &&
                !hasParentRequestResolution(a)))) {
      continue;
    }
    if (prev != null &&
        prev.requestedScreenTimeMinutes != null &&
        prev.timeRequestExpired &&
        !a.timeRequestExpired) {
      continue;
    }
    final earlierReceipt = prev?.timeRequestResolution;
    final nextReceipt = a.timeRequestResolution;
    byId[a.id] = earlierReceipt?.decidedByViewer == true &&
            nextReceipt != null &&
            nextReceipt.decidedByViewer == null &&
            earlierReceipt!.resolvedAt == nextReceipt.resolvedAt
        ? a.copyWith(timeRequestResolution: earlierReceipt)
        : a;
  }
  final merged = byId.values.toList();
  merged.sort((a, b) {
    final aPinned = isParentDecisionAlert(a) && isPendingParentRequest(a);
    final bPinned = isParentDecisionAlert(b) && isPendingParentRequest(b);
    if (aPinned != bPinned) return aPinned ? -1 : 1;
    final ta = a.effectiveTimestamp;
    final tb = b.effectiveTimestamp;
    if (ta == null && tb == null) return b.id.compareTo(a.id);
    if (ta == null) return 1;
    if (tb == null) return -1;
    // The server's own order (`lastActivityAt desc, id desc`), so rows with one time never swap.
    final byTime = tb.compareTo(ta);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  });
  return merged;
}

/// Alerts feed: grouped by day, severity-colored, swipe-to-acknowledge with
/// optimistic removal, detail dialog per category, and paged "load more".
class AlertsScreen extends ConsumerStatefulWidget {
  const AlertsScreen({
    super.key,
    @visibleForTesting this.nowProvider,
    @visibleForTesting this.liveRefreshInterval = const Duration(seconds: 30),
  });

  final DateTime Function()? nowProvider;

  /// #1029: bounded live refresh interval while the feed is open so running counts
  /// update in place without requiring a pull-to-refresh gesture.
  final Duration liveRefreshInterval;

  @override
  ConsumerState<AlertsScreen> createState() => _AlertsScreenState();
}

class _AlertsScreenState extends ConsumerState<AlertsScreen> {
  final List<Alert> _items = [];
  int _page = 0;
  bool _hasMore = true;
  bool _loading = false;
  bool _liveRefreshing = false;
  Timer? _liveRefreshTimer;
  String? _error;

  /// A read this guardian's invite does not cover (ADR-0014 amendment, decision 7). Kept apart
  /// from [_error] so the screen names the fix instead of printing "failed to load".
  ReadPermissionRequired? _refused;

  @override
  void initState() {
    super.initState();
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

  /// #1029: silent bounded page-1 refresh so an open feed updates running counts,
  /// moves updated cards to the top, and shows "+N new" without a manual gesture.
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
        final merged = mergeAlertsInPlace(_items, pageData.items);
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
      if (!mounted) return; // the parent left the page, or signed out, before the answer came
      final pageData = AlertsPage.fromJson(res.data);
      final isFirstPage = _page == 0;
      setState(() {
        _page++;
        // #1029: upsert by id and sort by effectiveTimestamp desc so in-place
        // updated social alerts refresh their count and move to the top without duplicating.
        final merged = mergeAlertsInPlace(_items, pageData.items);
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
                context.l10n, e, () => context.l10n.alertsLoadFailed)
            : null;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _ack(Alert alert) async {
    // Refresh or another swipe can move this row while the animation runs.
    if (!mounted) return;
    final current = _items.indexWhere((item) => item.id == alert.id);
    if (current < 0) return;
    if (alert.isSocialAlert &&
        _items[current].attemptCount != alert.attemptCount) {
      // The newer group has its own Dismissible key. Ignore the old gesture.
      return;
    }
    setState(() => _items.removeAt(current));
    final container = ProviderScope.containerOf(context, listen: false);
    void putBack() {
      if (_items.any((item) => item.id == alert.id)) return;
      setState(() => _items.insert(current.clamp(0, _items.length), alert));
    }

    try {
      // Keep the legacy feed's own optimistic removal. Invalidating its full
      // page here can reinsert the swiped row from a stale snapshot.
      await postAlertReview(container, alert);
      if (!mounted) return;
      ref.invalidate(unacknowledgedAlertsProvider);
      ref.invalidate(unacknowledgedCountProvider);
    } on AlertChangedException catch (e) {
      if (!mounted) return;
      putBack();
      _showReviewError(alert, e);
      await _refreshLivePage();
    } on DioException catch (e) {
      if (!mounted) return;
      putBack();
      _showReviewError(alert, e);
    }
  }

  void _showReviewError(Alert alert, Object error) {
    showErrorSnackBar(
      context,
      alertReviewErrorText(context.l10n, error, alert),
      onRetry: alertReviewOutcomeOf(error, alert).canRetry
          ? () => _ack(alert)
          : null,
    );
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
    final merged = mergeAlertsInPlace(_items, [updated]);
    setState(() {
      _items
        ..clear()
        ..addAll(merged);
    });
  }

  /// "Mark all as read" (epic #1305): [targets] stop counting on the bell; every card stays in the
  /// feed. The mark is this device's — see `alerts_bulk_provider.dart` for why it is not
  /// `POST /v1/alerts/:id/ack`.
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

  /// Feature #8: an install_request alert offers Block (append a block
  /// appRule to the child's ruleset) and Allow (just dismiss) actions.
  void _showDetail(Alert alert) {
    // #972: social/gaming chat alerts open the dedicated full-screen scrollable detail route
    // so 200% text size, authorized Social activity action, and unavailable-preview states stay accessible.
    if (isSocialAlertCategory(alert.category)) {
      // #1029: opening the social alert clears any "+N new" badge until more messages arrive.
      ref.read(alertsSeenProvider.notifier).markAlertOpened(alert);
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
      return;
    }
    if (alert.category == 'app_blocked' ||
        alert.category == 'child_deleted' ||
        alert.category == afterRestoreCategory ||
        alert.category == suggestiveSiteCategory) {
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
      return;
    }
    // Feature #16: conversation-coach card for AI/social alert categories.
    // UI/UX Bureau (#760, #1297): only a concern with a dedicated card is coached; ring, a blocked
    // site or app, requests, tamper and anything unknown get none.
    final coachCard = coachCardForAlert(
      alert.category,
      _concernTypesOf(alert),
      alertFlaggedDirection(alert),
      alert.senderIsService,
      alert.severity,
    );
    showDialog(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        return AlertDialog(
          scrollable: true,
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          title: Row(
            children: [
              Icon(Icons.circle,
                  size: 12,
                  color:
                      AlertTile.severityColor(alert.severity, dialogContext)),
              const SizedBox(width: AppSpace.sm),
              Expanded(
                  child: Text(
                      l10n.alertTitleFor(
                        alert.category,
                        alert.title,
                        isEnglish: dialogContext.localeName.startsWith('en'),
                        tamperType: alert.metadata['type']?.toString(),
                        childName: (alert.metadata['bodyParams'] as Map?)?[
                                'childName']
                            ?.toString(),
                        computer: (alert.metadata['bodyParams'] as Map?)?['computer']?.toString(),
                      ),
                      style: Theme.of(dialogContext).textTheme.titleMedium)),
            ],
          ),
          content: _AlertDetailDialogContent(
            alert: alert,
            coachCard: coachCard,
            nowProvider: widget.nowProvider,
          ),
          actions: [
            if (alert.category == 'install_request') ...[
              OutlinedButton(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  ScaffoldMessenger.of(context)
                      .showSnackBar(SnackBar(content: Text(l10n.allowedSnack)));
                },
                child: Text(l10n.allowAction),
              ),
              FilledButton(
                onPressed: () => _blockRequestedApp(dialogContext, alert),
                child: Text(l10n.blockThisApp),
              ),
            ],
            // #1066 Part E: a first-use alert is not a request — the app is installed and already
            // open — so it offers only Block. Allow would be a promise the app can keep only by
            // rewriting a rule the child already obeyed.
            if (alert.category == 'app_first_used')
              FilledButton(
                onPressed: () => _blockRequestedApp(dialogContext, alert),
                child: Text(l10n.blockThisApp),
              ),
            // #672 UI/UX: an SOS that carried a fix gets one tap to the place, on the same family map the
            // tab shows. One **filled** button, and it is the one that works (#743 UI/UX review): on a build
            // #672/#743 UI/UX: the one filled button is the one that works, and the stacked order is set in
            // sosAlertActions rather than inherited from the action row. That file carries the why.
            if (alert.category == 'sos' && alert.location != null)
              ...sosAlertActions(
                l10n: l10n,
                mapAvailable:
                    ref.watch(mapAvailableProvider)(Theme.of(dialogContext).platform),
                onShowOnMap: () {
                  final fix = alert.location!;
                  final text = SosFixText.of(alert, fix, DateTime.now());
                  final title = l10n.alertTitleFor(
                    alert.category,
                    alert.title,
                    isEnglish: dialogContext.localeName.startsWith('en'),
                  );
                  Navigator.of(dialogContext).pop();
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => FamilyMapScreen(
                        focus: MapFocus.fromFix(
                          fix,
                          label: text.pinCaption(l10n, title),
                          accuracyM: fix.accuracyM,
                        ),
                      ),
                    ),
                  );
                },
                onOpenInMaps: () => _openInMaps(alert),
                onCopy: () async {
                  await Clipboard.setData(
                      ClipboardData(text: alert.location!.copyText));
                  if (!dialogContext.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text(l10n.alertCoordinatesCopied)),
                  );
                },
              ),
            TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(l10n.close)),
          ],
        );
      },
    );
  }

  /// #672 UI/UX: hand the fix to the phone's own maps app. `geo:` is Android's, `maps.apple.com` is iOS's,
  /// and both render a place name we cannot — which is the point of the fallback.
  Future<void> _openInMaps(Alert alert) async {
    final fix = alert.location;
    if (fix == null) return;
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    final label = Uri.encodeComponent(fix.copyText);
    final uri = isAndroid
        ? Uri.parse('geo:${fix.lat},${fix.lng}?q=${fix.lat},${fix.lng}($label)')
        : Uri.parse(
            'https://maps.apple.com/?ll=${fix.lat},${fix.lng}&q=$label');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // A phone with no maps app: the copy button above is the remaining route, and it is always there.
    }
  }

  /// Metadata `concernTypes` of a social_concern alert, normalized to strings.
  List<String> _concernTypesOf(Alert alert) {
    final raw = alert.metadata['concernTypes'];
    if (raw is List) return [for (final t in raw) '$t'];
    return const [];
  }

  /// Appends `{packageId, appName, action: 'block'}` to the child's appRules
  /// (preserving everything else the ruleset carries, incl. always-allowed).
  Future<void> _blockRequestedApp(
      BuildContext dialogContext, Alert alert) async {
    final l10n = context.l10n;
    final api = ref.read(apiClientProvider).raw;
    try {
      final res = await api.get('/v1/rules/${alert.childId}');
      final ruleSet =
          RuleSet.fromJson(Map<String, dynamic>.from(res.data as Map));
      final pkg = '${alert.metadata['packageId'] ?? ''}'.trim();
      if (pkg.isEmpty)
        throw StateError('${alert.category} alert has no packageId');
      final nextAppRules = [
        for (final r in ruleSet.appRules) r.toJson(),
        {
          'packageId': pkg,
          'appName': '${alert.metadata['appName'] ?? pkg}',
          'action': 'block',
        },
      ];
      // Narrow PATCH of appRules only (#1856 / osra-security#157): preserves concurrent updates
      // to socialMonitoring (including in_app_search opt-outs) and all other rule sections.
      await api.patch('/v1/rules/${alert.childId}', data: {
        'appRules': nextAppRules,
      });
      ref.invalidate(alertsProvider);
      ref.invalidate(rulesProvider(alert.childId));
      // Issue #475 follow-up: this screen writes rules, so the family snapshot must be refetched —
      // otherwise right after a save the app believes `applied == rules` and the "not picked up yet"
      // line never appears at the moment it is earned (#501 review).
      ref.invalidate(familyProvider);
      if (!dialogContext.mounted) return;
      Navigator.of(dialogContext).pop();
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.appBlockedSnack)));
    } catch (e) {
      if (dialogContext.mounted) {
        showErrorSnackBar(
          dialogContext,
          friendlyErrorText(l10n, e, () => l10n.blockFailed),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final seen = ref.watch(alertsSeenProvider);
    final bulk = ref.watch(alertsBulkProvider);
    // #1029: when the realtime /v1/ws alert invalidation path reloads alertsProvider,
    // merge the fresh page into the open feed immediately without requiring a gesture.
    ref.listen<AsyncValue<AlertsPage>>(alertsProvider(const AlertFilter()),
        (prev, next) {
      if (next is! AsyncData<AlertsPage> || !mounted || _items.isEmpty) return;
      final page = next.value;
      setState(() {
        final merged = mergeAlertsInPlace(_items, page.items);
        _items
          ..clear()
          ..addAll(merged);
      });
    });
    final visible = bulk.visibleAlerts(_items);
    final pinned = visible
        .where((alert) =>
            isParentDecisionAlert(alert) && isPendingParentRequest(alert))
        .toList();
    // Group the remainder by local day; unanswered requests stay ahead of every day header.
    final groups = <String, List<Alert>>{};
    final order = <String>[];
    for (final a in visible) {
      if (pinned.any((request) => request.id == a.id)) continue;
      final day = alertLocalDayKey(a);
      if (!groups.containsKey(day)) {
        groups[day] = [];
        order.add(day);
      }
      groups[day]!.add(a);
    }
    order.sort((a, b) => b.compareTo(a));

    // The read action leaves pending requests for their dedicated controls.
    final bulkCandidates = [
      for (final alert in visible)
        if (!isParentDecisionAlert(alert)) alert,
    ];
    final markReadTargets = [
      for (final alert in bulkCandidates)
        if (!alert.acknowledged && !bulk.isRead(alert)) alert,
    ];

    Widget alertCard(Alert alert) {
      final tile = AlertTile(
        alert: alert,
        newSinceCount: computeSocialNewSinceCount(alert, seen),
        onRequestResolved: (resolution, at) =>
            _requestResolved(alert, resolution, at),
        onTimeRequestResolved: _mergeRequestResolution,
        onTap: () => _showDetail(alert),
      );
      if (alert.requestedScreenTimeMinutes != null) return tile;
      return Dismissible(
        key: alert.isSocialAlert
            ? ValueKey((alert.id, alert.attemptCount))
            : ValueKey(alert.id),
        background: Container(
          color: context.tokens.ok,
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsetsDirectional.only(start: AppSpace.xl),
          child: Icon(Icons.check, color: context.tokens.onOk),
        ),
        onDismissed: (_) => _ack(alert),
        child: tile,
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.alertsTitle),
        actions: [
          AlertsOverflowMenu(
            markAllReadLabel: l10n.alertsMarkAllRead,
            canMarkAllRead: markReadTargets.isNotEmpty,
            onMarkAllRead: () => _markAllRead(markReadTargets),
          ),
        ],
      ),
      body: _refused != null && _items.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(l10n.readPermissionRequired,
                    textAlign: TextAlign.center),
              ),
            )
          : _error != null && _items.isEmpty
              ? ErrorRetryView(message: _error!, onRetry: _loadMore)
              : RefreshIndicator(
                  onRefresh: () async {
                    setState(() {
                      _items.clear();
                      _page = 0;
                      _hasMore = true;
                    });
                    await _loadMore();
                  },
                  child: ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.only(bottom: AppSpace.xl),
                    children: [
                      // NOTE: explicit empty state — without it an empty feed was a blank screen.
                      // 200 is a deliberate vertical centring offset, not a gap on the scale.
                      if (visible.isEmpty && !_loading)
                        Padding(
                          padding: const EdgeInsets.only(top: 200),
                          child: Center(child: Text(l10n.noAlertsYet)),
                        ),
                      for (final alert in pinned) alertCard(alert),
                      for (final day in order)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsetsDirectional.fromSTEB(
                                  AppSpace.lg,
                                  AppSpace.lg,
                                  AppSpace.lg,
                                  AppSpace.xs),
                              child: Text(
                                _dayLabel(context, day),
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                            ),
                            for (final alert in groups[day]!) alertCard(alert),
                          ],
                        ),
                      if (_loading)
                        const Padding(
                            padding: EdgeInsets.all(AppSpace.lg),
                            child: Center(child: CircularProgressIndicator())),
                      if (!_loading && _hasMore)
                        Center(
                          child: TextButton(
                              onPressed: _loadMore, child: Text(l10n.loadMore)),
                        ),
                    ],
                  ),
                ),
    );
  }

  String _dayLabel(BuildContext context, String key) {
    if (key == 'Unknown') return context.l10n.unknown;
    final d = DateTime.tryParse(key);
    if (d == null) return key;
    return formatDayHeader(d, context.localeName);
  }
}

/// Test seam exposing [_AlertDetailDialogContent] so same-key widget-update
/// transitions (e.g. permitted -> withheld/deleted) can be verified directly.
@visibleForTesting
Widget buildAlertDetailDialogContentForTest({
  Key? key,
  required Alert alert,
  CoachCard? coachCard,
  DateTime Function()? nowProvider,
}) =>
    _AlertDetailDialogContent(
      key: key,
      alert: alert,
      coachCard: coachCard,
      nowProvider: nowProvider,
    );

/// Stateful dialog body for inline alert details so grouped blocked-site alerts retain their
/// freshest accepted count and activity time across subsequent refreshes, loading reloads, and
/// stale responses while still respecting access loss (#2517).
class _AlertDetailDialogContent extends ConsumerStatefulWidget {
  const _AlertDetailDialogContent({
    super.key,
    required this.alert,
    required this.coachCard,
    required this.nowProvider,
  });

  final Alert alert;
  final CoachCard? coachCard;
  final DateTime Function()? nowProvider;

  @override
  ConsumerState<_AlertDetailDialogContent> createState() =>
      _AlertDetailDialogContentState();
}

class _AlertDetailDialogContentState
    extends ConsumerState<_AlertDetailDialogContent> {
  Alert? _retainedBlockedAlert;
  AlertsNetworkEpoch? _openedReadEpoch;
  int _openedAtReadSeq = 0;

  void _captureReadBaseline() {
    final epoch = ref.read(alertsNetworkEpochProvider);
    _openedReadEpoch = epoch;
    _openedAtReadSeq = epoch.current;
  }

  bool _isPostOpenFreshLookup(AlertLookupResult result) =>
      result.readProvenance?.isPostOpenNetworkRead(
        openedEpoch: _openedReadEpoch,
        openedAtSeq: _openedAtReadSeq,
        currentSessionGeneration:
            ref.read(sessionScopeControllerProvider).generation,
      ) ??
      false;

  @override
  void initState() {
    super.initState();
    _captureReadBaseline();
  }

  @override
  void didUpdateWidget(covariant _AlertDetailDialogContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.alert.id != oldWidget.alert.id ||
        widget.alert.childId != oldWidget.alert.childId ||
        widget.alert.category != oldWidget.alert.category) {
      _retainedBlockedAlert = null;
      _captureReadBaseline();
    } else {
      final next = widget.alert;
      if (isGroupedBlockedAlert(next)) {
        final changedSnapshot = !identical(next, oldWidget.alert);
        final nextWithheld = next.metadata['siteNameWithheld'] == true;
        final nextDeleted = next.metadata['siteNameDeleted'] == true;
        final prevWithheld = oldWidget.alert.metadata['siteNameWithheld'] == true;
        final prevDeleted = oldWidget.alert.metadata['siteNameDeleted'] == true;
        final retainedWasWithheld =
            _retainedBlockedAlert?.metadata['siteNameWithheld'] == true;
        final retainedWasDeleted =
            _retainedBlockedAlert?.metadata['siteNameDeleted'] == true;
        final becameWithheld = nextWithheld &&
            (!prevWithheld ||
                (changedSnapshot &&
                    _retainedBlockedAlert != null &&
                    !retainedWasWithheld));
        final becameDeleted = nextDeleted &&
            (!prevDeleted ||
                (changedSnapshot &&
                    _retainedBlockedAlert != null &&
                    !retainedWasDeleted));
        if (becameWithheld) {
          _captureReadBaseline();
        }
        if ((becameWithheld || becameDeleted) && _retainedBlockedAlert != null) {
          _retainedBlockedAlert = selectFresherBlockedAlert(
            _retainedBlockedAlert!,
            next,
            allowWithheldRestore: false,
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final Alert activeAlert;
    if (isGroupedBlockedAlert(widget.alert)) {
      final remote = ref.watch(alertByIdProvider(widget.alert.id));
      final baseline = _retainedBlockedAlert ?? widget.alert;
      if (remote.hasError) {
        final remoteError = remote.error;
        if (remoteError is DioException &&
            ReadPermissionRequired.from(remoteError) != null) {
          return Text(l10n.readPermissionRequired);
        }
        activeAlert = baseline;
      } else if (remote.isLoading) {
        activeAlert = baseline;
      } else if (remote.hasValue &&
          remote.value?.status == AlertLookupStatus.found &&
          remote.value?.alert != null) {
        final lookup = remote.value!;
        final selected = selectFresherBlockedAlert(
          baseline,
          lookup.alert,
          allowWithheldRestore: _isPostOpenFreshLookup(lookup),
        );
        _retainedBlockedAlert = selected;
        activeAlert = selected;
      } else {
        activeAlert = baseline;
      }
    } else {
      activeAlert = widget.alert;
    }

    final blockedAttemptLine = blockedAttemptCountLine(context, activeAlert);
    final family = ref.watch(familyProvider).valueOrNull;
    final childName = family?.children
        .where((c) => c.id == activeAlert.childId)
        .firstOrNull
        ?.displayName;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // #1128: an alert is not a rule change, so no RulesBehindBanner belongs here.
        // #755 Arabic Bureau (6868533968): SOS already states the event in its localized title and
        // place lines, so never repeat the child agent's raw English sentence.
        // #889 Arabic Bureau (6997818132): an unkeyed restart row in Arabic renders no body at all
        // inside the app dialog (the title already states it), never raw English or the push prompt.
        Builder(builder: (_) {
          final localizedBody = formatGeneralAlertBody(
            activeAlert,
            l10n: l10n,
            localeName: context.localeName,
            use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
            now: widget.nowProvider?.call(),
            childName: childName,
            viewerIsOwner: family?.parent.role == 'owner',
          );
          if (localizedBody.isEmpty) return const SizedBox.shrink();
          if (!isAlertTextOnlyInEnglish(
              activeAlert, localizedBody, context.localeName)) {
            return Text(withCrossingTime(
                context, activeAlert, localizedBody,
                now: widget.nowProvider?.call()));
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              EnglishText(localizedBody),
              const SizedBox(height: AppSpace.sm),
              Text(
                l10n.alertOnlyInEnglish,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).hintColor,
                    ),
              ),
            ],
          );
        }),
        // #672: where, in words and in the Bureau's sentence, in the alert the parent opened
        // deliberately — the lock screen carries neither. The coordinates are isolated (LRI/PDI)
        // so they keep their order in Arabic; the accuracy clause only when the fix has one.
        if (activeAlert.category == 'sos' && activeAlert.location != null) ...[
          const SizedBox(height: AppSpace.sm),
          Builder(builder: (_) {
            final fix = activeAlert.location!;
            final text = SosFixText.of(activeAlert, fix, DateTime.now());
            final accuracy = text.accuracyClause(l10n, fix);
            return Column(
              key: const ValueKey('alert-sos-location'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // #743 UI/UX: the place is a sentence a parent reads, so it takes the dialog's
                // default body style — the same weight as the alert's own body. Only the accuracy
                // is a detail, and it stays small and muted under it.
                Text(
                  text.locationLine(l10n, fix.isolatedCoords),
                  key: const ValueKey('alert-sos-location-line'),
                ),
                if (accuracy != null)
                  Text(accuracy,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).hintColor,
                          )),
              ],
            );
          }),
        ],
        // #444: the agent cannot end another app's VoIP call, so this alert must say the call
        // kept going rather than let the parent assume the block ended it. Only for the call
        // layout: a split-screen or PiP bypass already reads correctly from the body.
        if (activeAlert.category == 'tamper' &&
            activeAlert.metadata['type']?.toString() == 'block_bypass' &&
            activeAlert.metadata['layout']?.toString() == 'call') ...[
          const SizedBox(height: AppSpace.sm),
          Text(
            l10n.alertCallBypassNote,
            key: const ValueKey('alert-call-bypass-note'),
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.error,
                ),
          ),
        ],
        const SizedBox(height: AppSpace.sm),
        if (childName != null && childName.isNotEmpty)
          Text(l10n.alertChildLabel(childName)),
        Text(l10n.categoryLabel(l10n.alertCategory(activeAlert.category))),
        if (activeAlert.createdAt != null) ...[
          Builder(
            builder: (_) {
              final formatted = formatAlertDetailTime(
                activeAlert.createdAt!,
                l10n: l10n,
                localeName: context.localeName,
                use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
                now: widget.nowProvider?.call(),
              );
              return Text(
                sosPressedText(activeAlert,
                        l10n: l10n,
                        use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
                        now: widget.nowProvider?.call()) ??
                    (isParentDecisionAlert(activeAlert)
                        ? l10n.alertDetailSent(formatted)
                        : l10n.alertDetailRecorded(formatted)),
                key: const ValueKey('alert-detail-time'),
              );
            },
          ),
        ],
        if (blockedAttemptLine != null)
          Text(
            blockedAttemptLine,
            key: const ValueKey('alert-detail-attempt-count'),
          ),
        if (widget.coachCard != null) ...[
          const Divider(),
          CoachCardSection(card: widget.coachCard!, compact: true),
        ],
      ],
    );
  }
}
