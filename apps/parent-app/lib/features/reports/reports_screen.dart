import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Family;
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../core/ltr_isolate.dart';
import '../../l10n/l10n.dart';
import '../../providers/clock_provider.dart';
import '../../providers/family_provider.dart';
import '../../providers/social_provider.dart';
import '../../providers/world_class_provider.dart';
import '../../theme/app_tokens.dart';
import '../../api/permission_errors.dart';
import '../../widgets/error_retry_view.dart';
import '../../widgets/layout_helpers.dart';
import '../children/child_platform.dart';
import '../children/iphone_app_details_card.dart';
import '../rules/app_info_off_notice.dart';
import '../social/social_screen.dart' show CallsSmsSection;
import 'family_calendar.dart';
import 'insights_sections.dart';
import 'insights_v2_view.dart';

/// Feature #4 + Insights v2 (#1305 item 14): per-child activity & insights
/// screen. Uses `GET /v1/reports/insights` for per-category donut, time/category
/// sorting, daily trend line, limit rings, and chronological timeline, falling
/// back seamlessly to `GET /v1/reports/summary` if an older server returns 404.
class ReportsScreen extends ConsumerStatefulWidget {
  final String childId;
  const ReportsScreen({super.key, required this.childId});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen>
    with WidgetsBindingObserver {
  int _days = 7;
  bool _insightsAvailable = false;
  final _scrollController = ScrollController();
  final _sections = InsightsSectionControllers();
  final _callsAndTextsRowKey = GlobalKey();
  Timer? _midnightTimer;
  Family? _family;
  String? _lastSeenDayKey;
  String? _scheduledKey;
  bool _boundaryCheckScheduled = false;
  DateTime? _initialRequestInstant;

  @override
  void initState() {
    super.initState();
    _initialRequestInstant = ref.read(clockProvider)();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _midnightTimer?.cancel();
    _sections.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _onFamilyDayBoundary();
  }

  void _ensureMidnightTimer(Family? family) {
    _family = family;
    if (family == null || !mounted) return;
    final now = ref.read(clockProvider)();
    final dayKey = FamilyCalendar.dayKeyAt(now, family);
    final scheduleKey = '${FamilyCalendar.calendarKey(family)}|$dayKey';
    _lastSeenDayKey ??= _initialRequestInstant == null
        ? dayKey
        : FamilyCalendar.dayKeyAt(_initialRequestInstant!, family);
    if (_lastSeenDayKey != dayKey) _queueBoundaryCheck(family);
    if (_scheduledKey == scheduleKey && _midnightTimer != null) return;
    _scheduledKey = scheduleKey;
    _scheduleNextMidnight(now, family);
  }

  void _queueBoundaryCheck(Family family) {
    if (_boundaryCheckScheduled) return;
    final familyKey = FamilyCalendar.calendarKey(family);
    _boundaryCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _boundaryCheckScheduled = false;
      if (!mounted) return;
      final current = _family;
      if (current == null || FamilyCalendar.calendarKey(current) != familyKey) {
        return;
      }
      _onFamilyDayBoundary();
    });
  }

  void _scheduleNextMidnight(DateTime now, Family? family) {
    _midnightTimer?.cancel();
    if (family == null || !mounted) {
      _midnightTimer = null;
      return;
    }
    var delay =
        FamilyCalendar.nextMidnightAfter(now, family).difference(now.toUtc());
    if (delay <= Duration.zero) delay = const Duration(milliseconds: 100);
    _midnightTimer = Timer(delay, _onFamilyDayBoundary);
  }

  void _onFamilyDayBoundary() {
    _midnightTimer?.cancel();
    _midnightTimer = null;
    if (!mounted) return;
    final family = _family;
    if (family == null) return;
    final now = ref.read(clockProvider)();
    final dayKey = FamilyCalendar.dayKeyAt(now, family);
    _scheduledKey = '${FamilyCalendar.calendarKey(family)}|$dayKey';
    if (_lastSeenDayKey != null && dayKey != _lastSeenDayKey) {
      _lastSeenDayKey = dayKey;
      ref.invalidate(
        childInsightsProvider((childId: widget.childId, days: _days)),
      );
      ref.invalidate(
        reportSummaryProvider((childId: widget.childId, days: _days)),
      );
    } else {
      _lastSeenDayKey ??= dayKey;
    }
    _scheduleNextMidnight(now, family);
  }

  void _refresh() {
    ref.invalidate(familyProvider);
    ref.invalidate(
      childInsightsProvider((childId: widget.childId, days: _days)),
    );
    ref.invalidate(
      reportSummaryProvider((childId: widget.childId, days: _days)),
    );
    ref.invalidate(activityProvider((childId: widget.childId, days: _days)));
  }

  /// [summary] is null where the counts would mislead: an iPhone cannot report calls
  /// or texts, so "No calls" would not be true there.
  Widget _callsAndTextsRow(BuildContext context, ReportSummary? summary) {
    final l10n = context.l10n;
    return KeyedSubtree(
      key: _callsAndTextsRowKey,
      child: InsightsSectionRow(
        key: const ValueKey('insightsCallsAndTexts'),
        icon: Icons.forum_outlined,
        title: l10n.callsAndTexts,
        summary: summary == null
            ? null
            : l10n.insightsCallsAndTextsCount(
                l10n.callsCount(summary.calls),
                l10n.smsCount(summary.sms),
              ),
        controller: _sections[InsightsSection.callsAndTexts],
        child: CallsSmsSection(childId: widget.childId, days: _days),
      ),
    );
  }

  Widget _webRow(BuildContext context, ReportSummary summary) =>
      InsightsSectionRow(
        key: const ValueKey('insightsSection-web'),
        icon: Icons.public,
        title: context.l10n.webSection,
        // #830: with site-name rows this counts sites, not addresses.
        summary: context.l10n.webSitesSummary(summary.urlVisits),
        controller: _sections[InsightsSection.web],
        child: _WebSection(summary: summary),
      );

  Widget _socialRow(
    BuildContext context,
    ReportSummary summary, {
    bool calls = true,
  }) =>
      InsightsSectionRow(
        key: const ValueKey('insightsSection-social'),
        icon: Icons.chat_outlined,
        title: context.l10n.socialAndCommunication,
        summary: context.l10n.socialConcerns(summary.socialConcerns),
        controller: _sections[InsightsSection.social],
        child: _SocialSection(summary: summary, calls: calls),
      );

  /// Roadmap 3.5: the durable per-day trend and full browsing history remain one
  /// tap away on their own page.
  Future<void> _openHistory() async {
    await context.push('/child/${widget.childId}/history');
    if (mounted) _refresh();
  }

  Widget _historyRow(BuildContext context) => InsightsSectionRow(
        key: const ValueKey('usageHistoryButton'),
        icon: Icons.show_chart,
        title: context.l10n.screenTimeWebHistoryTooltip,
        summary: context.l10n.insightsHistoryRowNote,
        onOpenPage: _openHistory,
      );

  void _openTimelineItem(InsightsTimelineItem item) {
    if (item.kind == 'call' || item.kind == 'sms') {
      _sections[InsightsSection.callsAndTexts].expand();
      final row = _callsAndTextsRowKey.currentContext;
      if (row != null) {
        Scrollable.ensureVisible(
          row,
          duration: kThemeAnimationDuration,
          curve: Curves.easeOut,
        );
      }
      return;
    }
    final route = insightsTimelineRoute(widget.childId, item);
    if (route != null) GoRouter.maybeOf(context)?.push(route);
  }

  Widget _windowSelector(BuildContext context) => _FallbackWindowSelector(
        days: _days,
        onChanged: (d) => setState(() => _days = d),
      );

  Widget _pendingIndicator() => const Center(
        child: Padding(
          padding: EdgeInsets.all(AppSpace.lg),
          child: CircularProgressIndicator(),
        ),
      );

  Widget _familyErrorRetry(BuildContext context, Object? error) =>
      ErrorRetryView(
        message: friendlyErrorText(
          context.l10n,
          error ?? Exception('family_details_failed'),
          () => context.l10n.reportLoadFailed,
        ),
        onRetry: _refresh,
      );

  Widget _selectorList(List<Widget> children) => ListView(
        controller: _scrollController,
        padding: const EdgeInsets.all(AppSpace.lg),
        children: [
          if (_insightsAvailable) ...[
            _windowSelector(context),
            const SizedBox(height: AppSpace.md),
          ],
          ...children,
        ],
      );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final familyAsync = ref.watch(familyProvider);
    final overview = familyAsync.valueOrNull;
    _ensureMidnightTimer(overview?.family);
    final deviceKnown = overview != null;
    final familyFailed = !deviceKnown && familyAsync.hasError;
    final familyPending = !deviceKnown && !familyFailed;
    final devices = overview?.devicesFor(widget.childId) ?? const <Device>[];
    final iphoneOnly = deviceKnown && isIphoneOnlyChild(devices);
    final childName = overview?.children
            .where((c) => c.id == widget.childId)
            .firstOrNull
            ?.displayName ??
        '';
    final query = (childId: widget.childId, days: _days);
    final insightsAsync = ref.watch(childInsightsProvider(query));
    final insightsData = insightsAsync.valueOrNull;
    if (insightsData != null && !_insightsAvailable) {
      _insightsAvailable = true;
    }
    final insightsMode = _insightsAvailable;
    final showLegacyBar = !insightsMode;
    final textScaler = MediaQuery.textScalerOf(context);
    final legacyBarExtra = (textScaler.scale(14) - 14).clamp(0.0, 28.0);

    Widget familyPlaceholder() => familyPending
        ? _pendingIndicator()
        : _familyErrorRetry(context, familyAsync.error);

    // The history page stays reachable when there is no report to show a row in.
    var historyInBar = false;
    Widget statusBody(Widget body) {
      historyInBar = true;
      return insightsMode
          ? _selectorList([const SizedBox(height: AppSpace.xl), body])
          : body;
    }

    // #442: OSRA Kids from Google Play reads no calls or texts. What a phone sent before it changed to that
    // edition stays open to the parent.
    bool showsCalls(ReportSummary summary) =>
        !noDeviceReportsCalls(devices) || summary.calls > 0 || summary.sms > 0;

    Widget buildInsightsBody() {
      // The server sends this reader no single rows and zeros for calls and social concerns. A row that says
      // "none" would be wrong, so these rows aren't there.
      final withheld = insightsData!.timelineWithheld;
      if (iphoneOnly) {
        // #1046 (UI/UX Bureau 7120870405): never show "0 min" or an empty app-usage chart
        // for an iPhone-only child on Reports; show the neutral "stays on {child}'s iPhone" card.
        return _selectorList([
          IphoneAppDetailsCard(childName: childName),
          const SizedBox(height: AppSpace.md),
          InsightsSectionsCard(
            rows: [
              if (insightsData.summary.blockedDomainsVisible)
                _webRow(context, insightsData.summary),
              if (!withheld) _callsAndTextsRow(context, null),
              if (!withheld && !insightsData.summary.isEmpty)
                _socialRow(context, insightsData.summary),
              _historyRow(context),
            ],
          ),
        ]);
      }
      final placeholder = deviceKnown ? null : familyPlaceholder();
      if (placeholder != null && insightsData.isEmpty) {
        return statusBody(
          familyPending
              ? _pendingIndicator()
              : _familyErrorRetry(context, familyAsync.error),
        );
      }
      return InsightsV2View(
        insights: insightsData,
        days: _days,
        onDaysChanged: (d) => setState(() => _days = d),
        sectionControllers: _sections,
        scrollController: _scrollController,
        onTimelineItemTap: _openTimelineItem,
        usagePlaceholder: placeholder,
        appInfoOffNotice: AppInfoOffNotice.forDevices(devices),
        noMinutesSent: noDeviceSendsMinutes(devices),
        zeroUnproven: zeroMinutesUnproven(devices),
        webRow: insightsData.summary.blockedDomainsVisible
            ? _webRow(context, insightsData.summary)
            : null,
        callsAndTextsRow: !withheld && showsCalls(insightsData.summary)
            ? _callsAndTextsRow(
                context,
                deviceKnown ? insightsData.summary : null,
              )
            : null,
        socialRow: withheld
            ? null
            : _socialRow(
                context,
                insightsData.summary,
                calls: showsCalls(insightsData.summary),
              ),
        historyRow: _historyRow(context),
      );
    }

    Widget buildSummaryBody(ReportSummary data) {
      if (iphoneOnly) {
        // #1046 (UI/UX Bureau 7120870405): never show "0 min" or an empty app-usage list
        // for an iPhone-only child on Reports; show the neutral "stays on {child}'s iPhone" card.
        return _selectorList([
          IphoneAppDetailsCard(childName: childName),
          const SizedBox(height: AppSpace.md),
          InsightsSectionsCard(
            rows: [
              if (!data.isEmpty) _webRow(context, data),
              _callsAndTextsRow(context, null),
              if (!data.isEmpty) _socialRow(context, data),
              _historyRow(context),
            ],
          ),
        ]);
      }
      if (!deviceKnown) {
        if (data.isEmpty) {
          return statusBody(
            familyPending
                ? _pendingIndicator()
                : _familyErrorRetry(context, familyAsync.error),
          );
        }
        return _selectorList([
          familyPlaceholder(),
          const SizedBox(height: AppSpace.md),
          InsightsSectionsCard(
            rows: [
              _webRow(context, data),
              _callsAndTextsRow(context, null),
              _socialRow(context, data),
              _historyRow(context),
            ],
          ),
        ]);
      }
      return _selectorList([
        if (data.isEmpty)
          Center(child: Text(l10n.noActivityDays(_days)))
        else
          _UsageSection(summary: data, days: _days),
        const SizedBox(height: AppSpace.lg),
        InsightsSectionsCard(
          rows: [
            if (!data.isEmpty) _webRow(context, data),
            if (showsCalls(data)) _callsAndTextsRow(context, data),
            if (!data.isEmpty)
              _socialRow(context, data, calls: showsCalls(data)),
            _historyRow(context),
          ],
        ),
      ]);
    }

    Widget body;
    if (insightsAsync.hasError) {
      body = statusBody(
        ErrorRetryView(
          message: friendlyErrorText(
            l10n,
            insightsAsync.error ?? Exception('insights_details_failed'),
            () => l10n.reportLoadFailed,
          ),
          onRetry: _refresh,
        ),
      );
    } else if (insightsData != null) {
      body = buildInsightsBody();
    } else if (insightsAsync.isLoading && !insightsAsync.hasValue) {
      body = insightsMode
          ? _selectorList([_pendingIndicator()])
          : const Center(child: CircularProgressIndicator());
    } else {
      final summaryAsync = ref.watch(reportSummaryProvider(query));
      if (summaryAsync.hasError) {
        body = statusBody(
          ErrorRetryView(
            message: friendlyErrorText(
              l10n,
              summaryAsync.error ?? Exception('summary_details_failed'),
              () => l10n.reportLoadFailed,
            ),
            onRetry: _refresh,
          ),
        );
      } else {
        final data = summaryAsync.valueOrNull;
        if (data == null) {
          body = insightsMode
              ? _selectorList([_pendingIndicator()])
              : const Center(child: CircularProgressIndicator());
        } else {
          body = buildSummaryBody(data);
        }
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.reportsTitle),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: l10n.refresh,
            onPressed: _refresh,
          ),
          if (historyInBar)
            IconButton(
              key: const ValueKey('usageHistoryButton'),
              tooltip: l10n.screenTimeWebHistoryTooltip,
              icon: const Icon(Icons.show_chart, textDirection: TextDirection.ltr),
              onPressed: _openHistory,
            ),
        ],
        bottom: showLegacyBar
            ? PreferredSize(
                preferredSize: Size.fromHeight(48 + legacyBarExtra),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: AppSpace.sm),
                  child: _LegacyWindowSelector(
                    days: _days,
                    onChanged: (d) => setState(() => _days = d),
                  ),
                ),
              )
            : null,
      ),
      body: body,
    );
  }
}

/// Reveals the selected segment in a horizontal window scroll view after
/// layout. `ensureVisible` is not used because it would also move the vertical
/// report; this adjusts only the horizontal position.
void _revealSelectedSegment(
  ScrollController controller,
  GlobalKey scrollKey,
  GlobalKey? selectedKey,
) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!controller.hasClients) return;
    final scrollBox = scrollKey.currentContext?.findRenderObject();
    final targetBox = selectedKey?.currentContext?.findRenderObject();
    if (scrollBox is! RenderBox ||
        targetBox is! RenderBox ||
        !scrollBox.hasSize ||
        !targetBox.hasSize) {
      return;
    }
    final topLeft = targetBox.localToGlobal(Offset.zero, ancestor: scrollBox);
    final center = topLeft.dx + targetBox.size.width / 2;
    final delta = center - scrollBox.size.width / 2;
    final axis = controller.position.axisDirection;
    final desired = axis == AxisDirection.left
        ? controller.offset - delta
        : controller.offset + delta;
    final max = controller.position.maxScrollExtent;
    final next = desired.clamp(0.0, max < 0 ? 0.0 : max).toDouble();
    if ((next - controller.offset).abs() > 0.5) {
      controller.jumpTo(next);
    }
  });
}

/// 7/14/30 window control shown on a fallback or error after Insights has
/// already succeeded in this visit (#1932). Mirrors `_InsightsWindowSelector`
/// with a full localized duration announced for each compact segment.
class _FallbackWindowSelector extends StatelessWidget {
  static const _windows = [7, 14, 30];
  final int days;
  final ValueChanged<int> onChanged;

  const _FallbackWindowSelector({required this.days, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget label(int d) => Semantics(
          label: l10n.reportWindowDays(d),
          excludeSemantics: true,
          child: Text(l10n.daysShort(d)),
        );
    if (isCupertinoInsights(context)) {
      return SizedBox(
        width: double.infinity,
        child: CupertinoSlidingSegmentedControl<int>(
          key: const ValueKey('reportsWindowControlIos'),
          groupValue: days,
          children: {
            for (final d in _windows)
              d: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.sm,
                  vertical: AppSpace.xs,
                ),
                child: label(d),
              ),
          },
          onValueChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      );
    }
    return SegmentsOrWrap(
      labels: [for (final d in _windows) l10n.daysShort(d)],
      wrapped: Wrap(
        key: const ValueKey('reportsWindowControl'),
        spacing: AppSpace.sm,
        runSpacing: AppSpace.sm,
        children: [
          for (final d in _windows)
            ChoiceChip(
              label: label(d),
              showCheckmark: false,
              selected: days == d,
              onSelected: (_) => onChanged(d),
            ),
        ],
      ),
      segmented: SegmentedButton<int>(
        key: const ValueKey('reportsWindowControl'),
        showSelectedIcon: false,
        segments: [
          for (final d in _windows) ButtonSegment(value: d, label: label(d)),
        ],
        selected: {days},
        onSelectionChanged: (s) => onChanged(s.first),
      ),
    );
  }
}

/// Initial legacy 7/30 AppBar control (#1932). Labels stay `sevenDays` /
/// `thirtyDays`; it scrolls horizontally and reveals the selected segment.
class _LegacyWindowSelector extends StatefulWidget {
  final int days;
  final ValueChanged<int> onChanged;

  const _LegacyWindowSelector({
    required this.days,
    required this.onChanged,
  });

  @override
  State<_LegacyWindowSelector> createState() => _LegacyWindowSelectorState();
}

class _LegacyWindowSelectorState extends State<_LegacyWindowSelector> {
  static const _windows = [7, 30];
  final _scrollController = ScrollController();
  final _scrollKey = GlobalKey();
  final Map<int, GlobalKey> _keys = {
    for (final d in _windows) d: GlobalKey(),
  };

  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(covariant _LegacyWindowSelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.days != widget.days) _reveal();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _reveal() =>
      _revealSelectedSegment(_scrollController, _scrollKey, _keys[widget.days]);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SingleChildScrollView(
      key: _scrollKey,
      controller: _scrollController,
      scrollDirection: Axis.horizontal,
      child: SegmentedButton<int>(
        segments: [
          ButtonSegment(
            value: 7,
            label: KeyedSubtree(
              key: _keys[7],
              child: Text(l10n.sevenDays),
            ),
          ),
          ButtonSegment(
            value: 30,
            label: KeyedSubtree(
              key: _keys[30],
              child: Text(l10n.thirtyDays),
            ),
          ),
        ],
        selected: {widget.days},
        onSelectionChanged: (s) => widget.onChanged(s.first),
      ),
    );
  }
}

/// "Total X · avg Y" on one line when it fits, two lines when it does not.
///
/// #841 Arabic Language Bureau (22:22Z): at 320 px / 200 % the average wrapped and left the separator at
/// the end of the first line — «الإجمالي: 315 دقيقة ·» — and in RTL a dot at the end of a line reads as a
/// stray mark. So the separator is only drawn when both halves share the line; otherwise the two halves
/// are two lines and there is no dot. The halves come from the localized string itself (split on the
/// separator glyph both locales use), so no new string had to be authored for this.
class _TotalAndAverage extends StatelessWidget {
  final int total;
  final int avg;
  const _TotalAndAverage({required this.total, required this.avg});

  static final _separator = RegExp(r'\s*\u00B7\s*');

  /// The two halves of the localized line, or null when the string has no separator at all.
  static (String, String)? halves(String combined) {
    final parts = combined.split(_separator);
    if (parts.length < 2) return null;
    return (parts.first.trim(), parts.sublist(1).join(' \u00B7 ').trim());
  }

  @override
  Widget build(BuildContext context) {
    final combined = context.l10n.totalAverage(total, avg);
    final split = halves(combined);
    if (split == null) return Text(combined);
    final (left, right) = split;
    return LayoutBuilder(
      builder: (context, constraints) {
        final style = DefaultTextStyle.of(context).style;
        final scaler = MediaQuery.textScalerOf(context);
        bool fits(String text) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: style),
            textDirection: Directionality.of(context),
            textScaler: scaler,
            maxLines: 1,
          )..layout(maxWidth: constraints.maxWidth);
          return !painter.didExceedMaxLines;
        }

        // Mutant: always return the single Text, and the Arabic frame ends its first line on «·» again.
        if (fits(combined)) return Text(combined);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [Text(left), Text(right)],
        );
      },
    );
  }
}

/// App usage: total + average text and a bar chart of the top apps (minutes).
class _UsageSection extends StatelessWidget {
  final ReportSummary summary;
  final int days;
  const _UsageSection({required this.summary, required this.days});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final avg = days > 0 ? (summary.totalAppMinutes / days).round() : 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.appUsage, style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: AppSpace.xs),
        _TotalAndAverage(total: summary.totalAppMinutes, avg: avg),
        if (summary.topApps.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpace.md),
            child: Text(
              summary.totalAppMinutes > 0
                  ? l10n.noPerAppBreakdown
                  : l10n.noAppUsage,
            ),
          )
        else ...[
          const SizedBox(height: AppSpace.md),
          TopAppsChart(apps: summary.topApps),
        ],
      ],
    );
  }
}

/// The top-apps bar chart, sized for the text scale it is drawn at.
///
/// #841 condition 4 (UI/UX Bureau). At 320 px with 200 % text the chart collided with itself in three
/// ways: the value axis reserved a fixed 64 px whatever the text size, every app name was cut to eight
/// characters with an ellipsis, and the labels had no width of their own to wrap into. The three fixes
/// are the three knobs: [tickIntervalFor] keeps the value axis to at most three labels,
/// [axisWidthFor] reserves what the widest label actually measures at this scale, and each bottom
/// label is given its own slot to wrap inside.
///
/// Public (like `UsageBar`) so a widget test can assert the two sizing rules directly instead of
/// guessing them from a screenshot.
class TopAppsChart extends StatelessWidget {
  final List<TopApp> apps;
  const TopAppsChart({super.key, required this.apps});

  /// Height of the plot alone; the labels strip is added to it in [build].
  static const double plotHeight = 140;

  /// The value the axis tops out at: the busiest app plus headroom, so the tallest bar is not flush
  /// with the top edge. Never 0 — fl_chart divides by the range.
  static double maxYFor(List<TopApp> apps) {
    final top = apps.fold<int>(0, (m, a) => a.minutes > m ? a.minutes : m);
    return top <= 0 ? 1 : top * 1.1;
  }

  /// The interval that draws **at most three** value labels (0 is not drawn), however tall the text.
  static double tickIntervalFor(List<TopApp> apps) => maxYFor(apps) / 2;

  /// The width the value axis needs for the widest label it will draw, measured rather than guessed:
  /// «210 دقائق» at 200 % is more than twice what "210 min" is at 100 %.
  static double axisWidthFor(BuildContext context, List<TopApp> apps) {
    final painter = TextPainter(
      text: TextSpan(
        text: context.l10n.minutesShort(maxYFor(apps).round()),
        style: AppType.chartTick,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    return painter.width.ceilToDouble() + AppSpace.sm;
  }

  /// How many lines [name] needs at [width], capped at [maxLines]; measured with the chart's own face,
  /// because a widget test's font is not the handset's and a guess is not a layout.
  static int linesNeededFor(
    String name,
    double width,
    int maxLines,
    TextScaler scaler,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: name, style: AppType.chartTick),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: maxLines,
    )..layout(maxWidth: width);
    if (!painter.didExceedMaxLines) {
      // The count is the number of line boxes the painter produced.
      final boxes = painter.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: name.length),
      );
      return boxes.map((b) => b.top.round()).toSet().length;
    }
    return maxLines + 1;
  }

  /// The gap between one label's slot and the next, so two neighbours never touch.
  static const double labelGap = 6;

  /// At most this many lines under a bar before the labels stop being readable as labels.
  static const int labelMaxLines = 3;

  /// Two lines of the tick face at the current scale, plus the gap above them.
  static double labelHeightFor(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context)
        .scale(AppType.chartTick.fontSize ?? 10);
    return scaled * 2 * (AppType.chartTick.height ?? 1.2) + AppSpace.xs;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final axisWidth = axisWidthFor(context, apps);
    final labelHeight = labelHeightFor(context);
    final interval = tickIntervalFor(apps);
    final scaler = MediaQuery.textScalerOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // Condition 4 (UI/UX Bureau, Codex's retake): the slot is the real bar spacing minus a gap, and the
        // names are measured rather than assumed to fit. Slots were `plotWidth / bars` with no gap, so with
        // 200 % text one label's last word sat against the next label's first — «FictionaReading».
        final slot =
            ((constraints.maxWidth - axisWidth) / apps.length) - labelGap;
        final widest = apps.fold<int>(1, (m, a) {
          final lines = linesNeededFor(a.name, slot, labelMaxLines, scaler);
          return lines > m ? lines : m;
        });
        // Condition 4's second half: "a readable full-name layout when labels do not fit". Under a bar there
        // is room for three lines and no more; beyond that the names move below the chart as a legend, where
        // every one is drawn whole and left to right instead of being shortened to fit a 30 px slot.
        final legend = widest > labelMaxLines;
        final legendHeight = legend ? _legendHeightFor(context) : 0.0;

        final chart = SizedBox(
          // NOTE: fixed height — BarChart throws inside an unbounded height. It grows with the label strip
          // so a 200 % text scale gets the room the labels need instead of squeezing the plot.
          height: plotHeight + (legend ? 0 : labelHeight),
          child: BarChart(
            key: const ValueKey('usageBarChart'),
            BarChartData(
              maxY: maxYFor(apps),
              barGroups: [
                for (var i = 0; i < apps.length; i++)
                  // Codex's follow-up on the frames: the rod colour was implicit (fl_chart's own cyan) while the
                  // legend swatch used `tokens.primary`, so the cue pointed at the wrong colour. Both now draw
                  // from the token, which is also what the design system expects of a chart.
                  BarChartGroupData(
                    x: i,
                    barRods: [
                      BarChartRodData(
                        toY: apps[i].minutes.toDouble(),
                        width: 18,
                        color: context.tokens.primary,
                      ),
                    ],
                  ),
              ],
              titlesData: FlTitlesData(
                bottomTitles: legend
                    ? const AxisTitles(
                        sideTitles: SideTitles(showTitles: false),
                      )
                    : AxisTitles(
                        sideTitles: SideTitles(
                          showTitles: true,
                          reservedSize: labelHeight,
                          getTitlesWidget: (value, _) {
                            final i = value.toInt();
                            if (i < 0 || i >= apps.length)
                              return const SizedBox.shrink();
                            return SizedBox(
                              width: slot,
                              child: Padding(
                                padding: const EdgeInsets.only(
                                  top: AppSpace.xxs,
                                ),
                                child: Text(
                                  // A Latin app name inside an Arabic chart needs its own first-strong
                                  // isolate, exactly as the host rows do (Arabic Language Bureau, 22:22Z).
                                  ltrIsolate(apps[i].name),
                                  style: AppType.chartTick,
                                  textAlign: TextAlign.center,
                                  maxLines: labelMaxLines,
                                  softWrap: true,
                                  overflow: TextOverflow.clip,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                // NOTE: the default left axis drew bare minute numbers with no
                // unit — an unexplained "120" next to the tallest bar. Label
                // the ticks with the minute unit so the value is self-describing.
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: axisWidth,
                    interval: interval,
                    getTitlesWidget: (value, _) => value <= 0
                        ? const SizedBox.shrink()
                        : Text(
                            l10n.minutesShort(value.toInt()),
                            style: AppType.chartTick,
                            textAlign: TextAlign.center,
                          ),
                  ),
                ),
                topTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
                rightTitles: const AxisTitles(
                  sideTitles: SideTitles(showTitles: false),
                ),
              ),
              // Grid lines follow the same interval, so a line always means a label.
              gridData: FlGridData(horizontalInterval: interval),
              borderData: FlBorderData(show: false),
            ),
          ),
        );

        if (!legend) return chart;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            chart,
            SizedBox(height: legendHeight),
            for (final app in apps)
              Padding(
                key: ValueKey('usageChartLegend-${app.name}'),
                padding: const EdgeInsets.only(bottom: AppSpace.xxs),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: context.tokens.primary,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        // The Bureau's condition on the legend: in Arabic the bars run right to left, so a
                        // top-to-bottom list is easy to map the wrong way round. The row carries its own
                        // minutes, so it identifies its bar by value rather than by position.
                        l10n.chartLegendRow(ltrIsolate(app.name), app.minutes),
                        style: AppType.chartTick,
                        softWrap: true,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  /// One wrapped line per legend row at the current scale, plus the gap above the list.
  static double _legendHeightFor(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(AppType.chartTick.fontSize ?? 10) *
          (AppType.chartTick.height ?? 1.2) +
      AppSpace.xs;
}

/// Web activity, under its row: top blocked domains and the YouTube
/// SafeSearch NOTE (#7 — pure copy, no behavior).
class _WebSection extends StatelessWidget {
  final ReportSummary summary;
  const _WebSection({required this.summary});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (summary.topBlockedDomains.isEmpty)
          Text(l10n.noBlockedDomains)
        else
          for (final d in summary.topBlockedDomains)
            _BlockedDomainTile(domain: d.domain, count: d.count),
        const SizedBox(height: AppSpace.sm),
        Card(
          color: context.tokens.surfaceVariant,
          child: ListTile(
            leading: isTightForWords(context) ? null : const Icon(Icons.info_outline),
            title: Text(l10n.safeSearchForced),
            subtitle: Text(l10n.restrictedModeNote),
          ),
        ),
      ],
    );
  }
}

/// One blocked host and how often it was blocked.
///
/// #841 condition 5 (UI/UX Bureau): at a narrow width or a large text scale the count must sit on its
/// own line under the host instead of being a trailing column, where the two compete for the same
/// pixels and the host is the part that gets cut. The threshold is the same one the Bureau named —
/// a 320 px phone, or text over 130 % — and the host keeps the same full-text, break-at-dot treatment
/// as the history rows (#841 condition 2).
class _BlockedDomainTile extends StatelessWidget {
  final String domain;
  final int count;
  const _BlockedDomainTile({required this.domain, required this.count});

  /// The width and text scale at which the count stops fitting beside the host.
  static bool stacksAt(BuildContext context) =>
      MediaQuery.sizeOf(context).width < 360 ||
      MediaQuery.textScalerOf(context).scale(1) > 1.3;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final stacks = stacksAt(context);
    return ListTile(
      key: ValueKey('blockedDomain-$domain'),
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.block, size: 16),
      title: Text(ltrIsolateHost(domain)),
      subtitle: stacks ? Text(l10n.blockedTimes(count)) : null,
      trailing: stacks ? null : Text(l10n.blockedTimes(count)),
    );
  }
}

/// Social-monitoring concerns plus call/SMS counts as compact chips.
class _SocialSection extends StatelessWidget {
  final ReportSummary summary;

  /// Whether the child's devices can report calls and texts (#442).
  final bool calls;

  const _SocialSection({required this.summary, required this.calls});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Wrap(
      spacing: AppSpace.sm,
      runSpacing: AppSpace.xs,
      children: [
        _CountPill(
          icon: Icons.flag_outlined,
          label: l10n.socialConcerns(summary.socialConcerns),
        ),
        if (calls) ...[
          _CountPill(
            icon: Icons.call_outlined,
            label: l10n.callsCount(summary.calls),
          ),
          _CountPill(
            icon: Icons.sms_outlined,
            label: l10n.smsCount(summary.sms),
          ),
        ],
      ],
    );
  }
}

/// A count with its icon. Unlike a `Chip` its text wraps, so a long language is not
/// cut at large text sizes.
class _CountPill extends StatelessWidget {
  final IconData icon;
  final String label;

  const _CountPill({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final tokens = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpace.md,
        vertical: AppSpace.xs,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: tokens.border),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isTightForWords(context)) ...[
            Icon(icon, size: 16, color: tokens.primary),
            const SizedBox(width: AppSpace.sm),
          ],
          Flexible(
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
        ],
      ),
    );
  }
}
